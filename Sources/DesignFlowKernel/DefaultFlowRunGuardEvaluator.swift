import CircuiteFoundation
import Foundation

public struct DefaultFlowRunGuardEvaluator: Sendable {
    private let snapshotBuilder: DefaultFlowRunLoopSnapshotBuilder
    private let persistence: any FlowArtifactPersisting

    public init(
        snapshotBuilder: DefaultFlowRunLoopSnapshotBuilder,
        persistence: any FlowArtifactPersisting
    ) {
        self.snapshotBuilder = snapshotBuilder
        self.persistence = persistence
    }

    public func evaluateRunGuard(
        runID: String,
        workspaceID: FlowWorkspaceID,
        profile: FlowAgentLoopProfile = .makeDefault(),
        generatedAt: Date = Date(),
        persist: Bool = true
    ) async throws -> FlowRunGuardEvaluationResult {
        let summary = try await snapshotBuilder.summarizeLoop(
            runID: runID,
            workspaceID: workspaceID,
            profile: profile,
            generatedAt: generatedAt,
            persist: persist
        )
        let foundationArtifactReferences = summary.artifactReferences
        let verdict = buildVerdict(
            runID: runID,
            workspaceID: workspaceID,
            profile: profile,
            snapshot: summary.snapshot,
            iterations: summary.iterations,
            generatedAt: generatedAt,
            artifactReferences: foundationArtifactReferences
        )
        var artifactReferences = foundationArtifactReferences
        if persist {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let content = try encoder.encode(verdict)
            let verdictArtifact = try await persistence.persistArtifact(
                content: content,
                logicalID: "run-guard-verdict",
                relativePath: FlowArtifactPath.relative(
                    "runs/\(runID)/loop/guard-verdict.json"
                ),
                descriptor: ArtifactDescriptor(
                    role: .output,
                    kind: .report,
                    format: .json
                ),
                runID: runID,
                mode: .replaceable
            )
            artifactReferences.append(verdictArtifact.reference)
        }
        return FlowRunGuardEvaluationResult(
            runID: runID,
            profileID: profile.profileID,
            snapshot: summary.snapshot,
            verdict: verdict,
            artifactReferences: artifactReferences
        )
    }

    private func buildVerdict(
        runID: String,
        workspaceID: FlowWorkspaceID,
        profile: FlowAgentLoopProfile,
        snapshot: FlowAgentLoopSnapshot,
        iterations: [FlowLoopIterationSummary],
        generatedAt: Date,
        artifactReferences: [ArtifactReference]
    ) -> FlowRunGuardVerdict {
        var detectors: [FlowRunGuardVerdict.DetectorResult] = []

        if detectorEnabled("budgetExceeded", profile: profile),
           !snapshot.budgetUsage.exceededBudgetIDs.isEmpty {
            detectors.append(
                detector(
                    "budgetExceeded",
                    severity: .warning,
                    reason: "loop budget exceeded: \(snapshot.budgetUsage.exceededBudgetIDs.joined(separator: ", "))"
                )
            )
        }

        if detectorEnabled("missingRequiredEvidence", profile: profile),
           snapshot.evidenceCoverage.missingCount > 0 {
            let missing = snapshot.evidenceCoverage.items.filter { $0.status == .missing }
            detectors.append(
                detector(
                    "missingRequiredEvidence",
                    severity: .warning,
                    reason: "required evidence is missing",
                    artifactIDs: missing.compactMap(\.artifactID)
                )
            )
        }

        if detectorEnabled("staleEvidence", profile: profile),
           snapshot.evidenceCoverage.staleCount > 0 {
            let stale = snapshot.evidenceCoverage.items.filter { $0.status == .stale }
            detectors.append(
                detector(
                    "staleEvidence",
                    severity: .warning,
                    reason: "required evidence is stale",
                    artifactIDs: stale.flatMap { item in item.artifactReferences.compactMap(\.artifactID) }
                )
            )
        }

        if detectorEnabled("approvalRequired", profile: profile),
           snapshot.approvalState.status == .pending || snapshot.approvalState.status == .rejected {
            let severity: FlowRunGuardSeverity = snapshot.approvalState.status == .rejected ? .error : .warning
            detectors.append(
                detector(
                    "approvalRequired",
                    severity: severity,
                    reason: "human approval is \(snapshot.approvalState.status.rawValue)",
                    stageIDs: snapshot.approvalState.pendingStageIDs + snapshot.approvalState.rejectedStageIDs
                )
            )
        }

        if detectorEnabled("toolFailureBurst", profile: profile) {
            let threshold = Int(detectorThreshold("toolFailureBurst", profile: profile) ?? 3)
            if snapshot.diagnosticTrend.failedDiagnosticCount >= threshold {
                detectors.append(
                    detector(
                        "toolFailureBurst",
                        severity: .warning,
                        reason: "failed diagnostics reached \(snapshot.diagnosticTrend.failedDiagnosticCount)",
                        diagnosticCodes: Array(snapshot.diagnosticTrend.repeatedCodes.keys).sorted()
                    )
                )
            }
        }

        if detectorEnabled("repeatedAction", profile: profile) {
            let threshold = Int(detectorThreshold("repeatedAction", profile: profile) ?? 3)
            let repeated = repeatedActionKinds(iterations: iterations, threshold: threshold)
            if !repeated.isEmpty {
                detectors.append(
                    detector(
                        "repeatedAction",
                        severity: .warning,
                        reason: "same action kind repeated without enough new evidence",
                        diagnosticCodes: repeated
                    )
                )
            }
        }

        if detectorEnabled("noProgress", profile: profile) {
            let threshold = Int(detectorThreshold("noProgress", profile: profile) ?? 5)
            if snapshot.actionCount >= threshold
                && snapshot.metricTrend.acceptedCount == 0
                && (snapshot.metricTrend.rejectedCount + snapshot.metricTrend.needsHumanReviewCount + snapshot.metricTrend.blockedCount) > 0 {
                detectors.append(
                    detector(
                        "noProgress",
                        severity: .warning,
                        reason: "loop has actions and failing evaluation signals but no accepted evaluation"
                    )
                )
            }
        }

        if detectorEnabled("worseningTrend", profile: profile),
           snapshot.metricTrend.rejectedCount > 0 || snapshot.metricTrend.blockedCount > 0 {
            detectors.append(
                detector(
                    "worseningTrend",
                    severity: .warning,
                    reason: "rejected or blocked evaluation results are present",
                    diagnosticCodes: snapshot.metricTrend.channelIDs
                )
            )
        }

        if detectorEnabled("verificationBypass", profile: profile),
           snapshot.budgetUsage.designChangeCount > 0,
           snapshot.evidenceCoverage.availableArtifactIDs.isEmpty {
            detectors.append(
                detector(
                    "verificationBypass",
                    severity: .error,
                    reason: "design changed but no verification evidence is available"
                )
            )
        }

        if detectorEnabled("changeMagnitudeExceeded", profile: profile),
           snapshot.budgetUsage.exceededBudgetIDs.contains("maxDesignChanges")
            || snapshot.budgetUsage.exceededBudgetIDs.contains("maxChangedFiles") {
            detectors.append(
                detector(
                    "changeMagnitudeExceeded",
                    severity: .warning,
                    reason: "design change magnitude exceeded profile budget"
                )
            )
        }

        let status = verdictStatus(snapshot: snapshot, detectors: detectors)
        return FlowRunGuardVerdict(
            verdictID: "guard-\(runID)",
            runID: runID,
            profileID: profile.profileID,
            snapshotID: snapshot.snapshotID,
            status: status,
            generatedAt: generatedAt,
            triggeredDetectors: detectors,
            artifactReferences: artifactReferences
        )
    }

    private func verdictStatus(
        snapshot: FlowAgentLoopSnapshot,
        detectors: [FlowRunGuardVerdict.DetectorResult]
    ) -> FlowRunGuardVerdict.Status {
        if snapshot.resumeReadiness.reasons.contains("run is cancelled") {
            return .cancelled
        }
        if detectors.contains(where: { $0.severity >= .error }) {
            return .blocked
        }
        if !detectors.isEmpty || snapshot.resumeReadiness.status == .needsHumanReview {
            return .needsHumanReview
        }
        return .continue
    }

    private func detector(
        _ detectorID: String,
        severity: FlowRunGuardSeverity,
        reason: String,
        actionIDs: [String] = [],
        stageIDs: [String] = [],
        artifactIDs: [String] = [],
        diagnosticCodes: [String] = []
    ) -> FlowRunGuardVerdict.DetectorResult {
        FlowRunGuardVerdict.DetectorResult(
            detectorID: detectorID,
            severity: severity,
            reason: reason,
            actionIDs: actionIDs,
            stageIDs: stableUnique(stageIDs),
            artifactIDs: stableUnique(artifactIDs),
            diagnosticCodes: stableUnique(diagnosticCodes)
        )
    }

    private func detectorEnabled(_ detectorID: String, profile: FlowAgentLoopProfile) -> Bool {
        profile.detectors.first { $0.detectorID == detectorID }?.enabled ?? true
    }

    private func detectorThreshold(_ detectorID: String, profile: FlowAgentLoopProfile) -> Double? {
        profile.detectors.first { $0.detectorID == detectorID }?.threshold
    }

    private func repeatedActionKinds(
        iterations: [FlowLoopIterationSummary],
        threshold: Int
    ) -> [String] {
        let kinds = iterations.flatMap(\.actionKinds)
        return Dictionary(grouping: kinds, by: { $0 })
            .mapValues(\.count)
            .filter { $0.value >= threshold }
            .map(\.key)
            .sorted()
    }

    private func stableUnique(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for value in values where !value.isEmpty && !seen.contains(value) {
            seen.insert(value)
            result.append(value)
        }
        return result
    }
}
