import Foundation
import CircuiteFoundation

private struct RetainedHistoryReviewSignal {
    var artifactPaths: Set<String> = []
    var diagnosticCodes: Set<String> = []
    var needsReview = false
    var hasFailure = false
}

public struct DefaultFlowRunReviewBundler: FlowRunReviewBundling {
    private let loader: any FlowRunReviewLedgerLoading
    private let summarizer: any FlowRunLedgerSummarizing
    private let persistence: any FlowArtifactPersisting
    private let identifierPolicy = FlowRunReviewIdentifierPolicy()

    public init(
        loader: any FlowRunReviewLedgerLoading,
        summarizer: any FlowRunLedgerSummarizing = DefaultFlowRunLedgerSummarizer(),
        persistence: any FlowArtifactPersisting
    ) {
        self.loader = loader
        self.summarizer = summarizer
        self.persistence = persistence
    }

    public func makeReviewBundle(runID: String, workspaceID: FlowWorkspaceID) async throws -> FlowRunReviewBundle {
        let ledger = try await loader.loadRunLedgerForReview(runID: runID)
        var summary = summarizer.summarize(ledger)
        summary.actionCount = ledger.actions.lazy.filter(isRunSemanticAction).count
        let integrityByPath = await artifactIntegrityByPath(from: ledger)
        let contentsByPath = try await loadArtifactContents(from: ledger)
        let agentLoopSnapshot = try decodeOptionalRunJSON(
            FlowAgentLoopSnapshot.self,
            artifactID: "agent-loop-snapshot",
            ledger: ledger,
            contentsByPath: contentsByPath
        )
        let runGuardVerdict = try decodeOptionalRunJSON(
            FlowRunGuardVerdict.self,
            artifactID: "run-guard-verdict",
            ledger: ledger,
            contentsByPath: contentsByPath
        )
        let crossArtifactEvaluation = try decodeOptionalRunJSON(
            FlowCrossArtifactEvaluation.self,
            artifactID: "cross-artifact-evaluation",
            ledger: ledger,
            contentsByPath: contentsByPath
        )
        let artifacts = reviewArtifacts(
            from: ledger,
            integrityByPath: integrityByPath
        )
        let items = reviewItems(
            from: ledger,
            summary: summary,
            artifacts: artifacts,
            contentsByPath: contentsByPath,
            agentLoopSnapshot: agentLoopSnapshot,
            runGuardVerdict: runGuardVerdict,
            crossArtifactEvaluation: crossArtifactEvaluation
        )
        let decisionActions = try reviewDecisionActions(from: ledger.actions)
        return FlowRunReviewBundle(
            runID: ledger.runID,
            status: summary.status,
            summary: summary,
            reviewItems: items,
            artifacts: artifacts,
            approvals: ledger.approvals,
            decisionActions: decisionActions,
            coverageRefs: coverageRefs(
                from: artifacts,
                reviewItems: items,
                approvals: ledger.approvals,
                decisionActions: decisionActions
            ),
            agentLoopSnapshot: agentLoopSnapshot,
            runGuardVerdict: runGuardVerdict,
            crossArtifactEvaluation: crossArtifactEvaluation
        )
    }

    private func isRunSemanticAction(_ action: FlowRunActionRecord) -> Bool {
        !action.actionKind.hasPrefix("review.")
            && !action.actionKind.hasPrefix("release.")
    }

    private func reviewArtifacts(
        from ledger: FlowRunLedger,
        integrityByPath: [String: ArtifactIntegrity]
    ) -> [FlowRunReviewArtifact] {
        let recordedReferencesByPath = recordedReferencesByPath(from: ledger)
        var artifacts: [FlowRunReviewArtifact] = []
        appendRunArtifact(
            purpose: .runManifest,
            runID: ledger.runID,
            relativePath: "manifest.json",
            recordedReferencesByPath: recordedReferencesByPath,
            integrityByPath: integrityByPath,
            into: &artifacts
        )
        if ledger.plan != nil {
            appendRunArtifact(
                purpose: .plan,
                runID: ledger.runID,
                relativePath: "plan.json",
                recordedReferencesByPath: recordedReferencesByPath,
                integrityByPath: integrityByPath,
                into: &artifacts
            )
        }
        if ledger.toolchain != nil {
            appendRunArtifact(
                purpose: .toolchain,
                runID: ledger.runID,
                relativePath: "toolchain.json",
                recordedReferencesByPath: recordedReferencesByPath,
                integrityByPath: integrityByPath,
                into: &artifacts
            )
        }
        if !ledger.progressEvents.isEmpty {
            appendRunArtifact(
                purpose: .runProgress,
                runID: ledger.runID,
                relativePath: FlowRunProgressStore.progressRelativePath,
                recordedReferencesByPath: recordedReferencesByPath,
                integrityByPath: integrityByPath,
                into: &artifacts
            )
        }
        if ledger.cancellationRequest != nil {
            appendRunArtifact(
                purpose: .runCancellationRequest,
                runID: ledger.runID,
                relativePath: FlowRunProgressStore.cancellationRelativePath,
                recordedReferencesByPath: recordedReferencesByPath,
                integrityByPath: integrityByPath,
                into: &artifacts
            )
        }
        if ledger.designDiff != nil {
            appendRunArtifact(
                purpose: .designDiff,
                runID: ledger.runID,
                relativePath: "design-diff.json",
                recordedReferencesByPath: recordedReferencesByPath,
                integrityByPath: integrityByPath,
                into: &artifacts
            )
        }
        if !ledger.actions.isEmpty {
            appendRunArtifact(
                purpose: .actionLedger,
                runID: ledger.runID,
                relativePath: "actions.jsonl",
                recordedReferencesByPath: recordedReferencesByPath,
                integrityByPath: integrityByPath,
                into: &artifacts
            )
        }
        appendRunArtifact(
            purpose: .agentLoopSnapshot,
            runID: ledger.runID,
            relativePath: "loop/snapshot.json",
            recordedReferencesByPath: recordedReferencesByPath,
            integrityByPath: integrityByPath,
            into: &artifacts
        )
        appendRunArtifact(
            purpose: .runGuardVerdict,
            runID: ledger.runID,
            relativePath: "loop/guard-verdict.json",
            recordedReferencesByPath: recordedReferencesByPath,
            integrityByPath: integrityByPath,
            into: &artifacts
        )
        appendRunArtifact(
            purpose: .crossArtifactEvaluation,
            runID: ledger.runID,
            relativePath: "reports/cross-artifact-evaluation.json",
            recordedReferencesByPath: recordedReferencesByPath,
            integrityByPath: integrityByPath,
            into: &artifacts
        )
        for approval in ledger.approvals {
            appendRunArtifact(
                purpose: .approval,
                runID: ledger.runID,
                relativePath: "approvals/\(approval.stageID).json",
                recordedReferencesByPath: recordedReferencesByPath,
                integrityByPath: integrityByPath,
                stageID: approval.stageID,
                into: &artifacts
            )
        }
        for stage in ledger.stages {
            appendRunArtifact(
                purpose: .stageResult,
                runID: ledger.runID,
                relativePath: "stages/\(stage.stageID)/result.json",
                recordedReferencesByPath: recordedReferencesByPath,
                integrityByPath: integrityByPath,
                stageID: stage.stageID,
                into: &artifacts
            )
            artifacts.append(
                contentsOf: stage.artifacts.map { binding in
                    return FlowRunReviewArtifact(
                        binding: binding,
                        purpose: reviewRole(for: binding),
                        stageID: stage.stageID,
                        integrity: artifactIntegrity(
                            for: binding,
                            stageID: stage.stageID,
                            integrity: integrityByPath[binding.availabilityDescription]
                        )
                    )
                }
            )
        }
        appendRunManifestArtifacts(
            from: ledger,
            integrityByPath: integrityByPath,
            into: &artifacts
        )
        return artifacts
    }

    private func reviewRole(for binding: FlowArtifactBinding) -> FlowRunReviewArtifactPurpose {
        let artifactID = binding.logicalID
        if artifactID == "agent-loop-snapshot" {
            return .agentLoopSnapshot
        }
        if artifactID == "run-guard-verdict" {
            return .runGuardVerdict
        }
        if artifactID == "cross-artifact-evaluation" {
            return .crossArtifactEvaluation
        }
        if let role = retainedHistoryReviewRole(for: binding) {
            return role
        }
        if artifactID.hasSuffix("-summary") {
            return .stageSummary
        }
        if artifactID.hasSuffix("-attempts") {
            return .stageAttempts
        }
        if artifactID == "post-layout-comparison" {
            return .postLayoutComparison
        }
        return .stageArtifact
    }

    private func recordedReferencesByPath(
        from ledger: FlowRunLedger
    ) -> [String: FlowArtifactBinding] {
        var references: [String: FlowArtifactBinding] = [:]
        let bindings = ledger.runManifest.artifacts
            + ledger.artifacts
            + ledger.stages.flatMap(\.artifacts)
        for binding in bindings {
            for path in artifactPathAliases(for: binding, runID: ledger.runID) {
                references[path] = binding
            }
        }
        return references
    }

    private func artifactPathAliases(
        for binding: FlowArtifactBinding,
        runID: String
    ) -> [String] {
        var paths = [binding.availabilityDescription]
        if case .local(_, _, let relativePath) = binding.availability {
            paths.append(relativePath.stringValue)
            if let runRelativePath = runRelativePath(for: relativePath.stringValue, runID: runID) {
                paths.append(runRelativePath)
            }
        }
        return paths
    }

    private func runRelativePath(for path: String, runID: String) -> String? {
        let runPath = "runs/\(runID)/"
        guard let range = path.range(of: runPath) else {
            return nil
        }
        return String(path[range.lowerBound...])
    }

    private func reviewDecisionActions(
        from actions: [FlowRunActionRecord]
    ) throws -> [FlowRunReviewDecision] {
        var decisions: [FlowRunReviewDecision] = []
        for action in actions {
            if let decision = try FlowRunReviewDecision(record: action) {
                decisions.append(decision)
            }
        }
        return decisions.sorted { left, right in
            if left.decidedAt != right.decidedAt {
                return left.decidedAt < right.decidedAt
            }
            return left.actionRecordID < right.actionRecordID
        }
    }

    private func coverageRefs(
        from artifacts: [FlowRunReviewArtifact],
        reviewItems: [FlowRunReviewItem],
        approvals: [FlowApprovalRecord],
        decisionActions: [FlowRunReviewDecision]
    ) -> [FlowRunReviewBundle.CoverageRef] {
        let reviewItemsByArtifactPath = reviewItemIDsByArtifactPath(reviewItems)
        var refs: [FlowRunReviewBundle.CoverageRef] = artifacts.map { artifact in
            FlowRunReviewBundle.CoverageRef(
                domain: coverageDomain(for: artifact),
                role: artifact.purpose.rawValue,
                stageID: artifact.stageID,
                artifactID: artifact.binding.logicalID,
                path: artifact.binding.availabilityDescription,
                integrityStatus: artifact.integrity?.status,
                reviewItemIDs: reviewItemsByArtifactPath[artifact.binding.availabilityDescription, default: []]
            )
        }
        refs.append(contentsOf: artifacts.compactMap { artifact in
            guard artifact.integrity != nil else {
                return nil
            }
            return FlowRunReviewBundle.CoverageRef(
                domain: "integrity",
                role: artifact.purpose.rawValue,
                stageID: artifact.stageID,
                artifactID: artifact.binding.logicalID,
                path: artifact.binding.availabilityDescription,
                integrityStatus: artifact.integrity?.status,
                reviewItemIDs: reviewItemsByArtifactPath[artifact.binding.availabilityDescription, default: []]
            )
        })
        refs.append(contentsOf: approvals.map { approval in
            FlowRunReviewBundle.CoverageRef(
                domain: "approval",
                role: "approval-record",
                stageID: approval.stageID,
                path: identifierPolicy.approvalArtifactPath(runID: approval.runID, stageID: approval.stageID)
            )
        })
        refs.append(contentsOf: decisionActions.map { decision in
            FlowRunReviewBundle.CoverageRef(
                domain: coverageDomain(for: decision.decisionKind),
                role: decision.decisionKind.rawValue,
                stageID: decision.stageID,
                path: decision.targetPath,
                decisionActionIDs: [decision.actionRecordID]
            )
        })
        return refs.sorted { left, right in
            if left.domain != right.domain {
                return left.domain < right.domain
            }
            if (left.stageID ?? "") != (right.stageID ?? "") {
                return (left.stageID ?? "") < (right.stageID ?? "")
            }
            return (left.path ?? left.role) < (right.path ?? right.role)
        }
    }

    private func reviewItemIDsByArtifactPath(
        _ reviewItems: [FlowRunReviewItem]
    ) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for item in reviewItems {
            for path in item.artifactPaths {
                result[path, default: []].append(item.itemID)
            }
        }
        return result.mapValues { $0.sorted() }
    }

    private func coverageDomain(for artifact: FlowRunReviewArtifact) -> String {
        if artifact.purpose == .designDiff || artifact.binding.kind == .designDiff {
            return "diff"
        }
        if artifact.binding.kind == .waveform || artifact.binding.availabilityDescription.contains("/waveform") {
            return "waveform"
        }
        if artifact.purpose == .approval || artifact.binding.availabilityDescription.contains("/approvals/") {
            return "approval"
        }
        let searchable = [
            artifact.purpose.rawValue,
            artifact.binding.logicalID,
            artifact.stageID ?? "",
            artifact.binding.availabilityDescription,
            artifact.binding.kind.rawValue,
            artifact.binding.format.rawValue,
        ]
        .joined(separator: " ")
        .lowercased()
        if searchable.contains("drc") {
            return "drc"
        }
        if searchable.contains("lvs") {
            return "lvs"
        }
        if searchable.contains("pex") || searchable.contains("spef") || searchable.contains("post-layout") {
            return "pex"
        }
        if searchable.contains("release-envelope") {
            return "release-gate"
        }
        if searchable.contains("retained")
            || searchable.contains("retention-index")
            || searchable.contains("history-dashboard")
            || searchable.contains("history.jsonl")
            || searchable.contains("workflow-run")
            || searchable.contains("workflow-report") {
            return "retained-history"
        }
        if searchable.contains("review") {
            return "review"
        }
        if searchable.contains("agent-loop") || searchable.contains("run-guard") {
            return "agent-loop"
        }
        if searchable.contains("cross-artifact-evaluation") {
            return "evaluation"
        }
        return "artifact"
    }

    private func coverageDomain(
        for decisionKind: FlowRunReviewDecisionKind
    ) -> String {
        switch decisionKind {
        case .approval:
            return "approval"
        case .waiver:
            return "waiver"
        case .resume:
            return "resume"
        }
    }

    private func appendRunManifestArtifacts(
        from ledger: FlowRunLedger,
        integrityByPath: [String: ArtifactIntegrity],
        into artifacts: inout [FlowRunReviewArtifact]
    ) {
        var seenPaths = Set(artifacts.map {
            FlowArtifactMaterializationIdentity($0.binding.availability)
        })
        for binding in ledger.runManifest.artifacts + ledger.artifacts
            where seenPaths.insert(FlowArtifactMaterializationIdentity(binding.availability)).inserted {
            artifacts.append(
                FlowRunReviewArtifact(
                    binding: binding,
                    purpose: runReviewRole(for: binding),
                    integrity: artifactIntegrity(
                        for: binding,
                        integrity: integrityByPath[binding.availabilityDescription]
                    )
                )
            )
        }
    }

    private func runReviewRole(for binding: FlowArtifactBinding) -> FlowRunReviewArtifactPurpose {
        if let role = retainedHistoryReviewRole(for: binding) {
            return role
        }
        if binding.logicalID.hasSuffix("-attempts") {
            return .stageAttempts
        }
        switch binding.logicalID {
        case "post-layout-comparison":
            return .postLayoutComparison
        case "flow-toolchain-profile":
            return .toolchainProfile
        case "review-stage-artifact-ladder":
            return .stageArtifactLadder
        default:
            return .runArtifact
        }
    }

    private func reviewItems(
        from ledger: FlowRunLedger,
        summary: FlowRunLedgerSummary,
        artifacts: [FlowRunReviewArtifact],
        contentsByPath: [String: Data],
        agentLoopSnapshot: FlowAgentLoopSnapshot?,
        runGuardVerdict: FlowRunGuardVerdict?,
        crossArtifactEvaluation: FlowCrossArtifactEvaluation?
    ) -> [FlowRunReviewItem] {
        var items: [FlowRunReviewItem] = []
        let artifactPathsByStage = Dictionary(grouping: artifacts.filter { $0.stageID != nil }) { $0.stageID ?? "" }
            .mapValues { $0.map { $0.binding.availabilityDescription }.sorted() }
        let artifactIntegrityIssuesByStage = Dictionary(
            grouping: artifacts.filter {
                $0.stageID != nil && isArtifactIntegrityIssue($0.integrity?.status)
            }
        ) { $0.stageID ?? "" }
        let runArtifactPaths = artifacts
            .filter { $0.stageID == nil }
            .map { $0.binding.availabilityDescription }
            .sorted()
        let approvalsByStage = ledger.approvals.reduce(into: [String: FlowApprovalRecord]()) {
            approvals, approval in
            if let current = approvals[approval.stageID], current.createdAt > approval.createdAt {
                return
            }
            approvals[approval.stageID] = approval
        }

        if let diff = ledger.designDiff, diff.reviewState == .proposed {
            items.append(
                FlowRunReviewItem(
                    itemID: "design-diff-proposed",
                    kind: .designDiff,
                    status: .needsReview,
                    severity: .warning,
                    title: "Design diff proposed",
                    reason: "A proposed design diff is waiting for human or policy review.",
                    artifactPaths: runArtifactPaths.filter { $0.hasSuffix("design-diff.json") }
                )
            )
        }

        if let cancellation = ledger.cancellationRequest {
            items.append(
                FlowRunReviewItem(
                    itemID: "cancellation-requested",
                    kind: .cancellation,
                    status: summary.status == .cancelled ? .informational : .needsReview,
                    severity: summary.status == .cancelled ? .info : .warning,
                    title: "Cancellation requested",
                    reason: "Cancellation requested by \(cancellation.requestedBy): \(cancellation.reason)",
                    artifactPaths: runArtifactPaths.filter { $0.hasSuffix(FlowRunProgressStore.cancellationRelativePath) }
                )
            )
        }

        for stage in ledger.stages {
            let stageArtifactPaths = artifactPathsByStage[stage.stageID, default: []]
            let artifactIntegrityIssues = artifactIntegrityIssuesByStage[stage.stageID, default: []]
            if !artifactIntegrityIssues.isEmpty {
                let hasError = artifactIntegrityIssues.contains {
                    isArtifactIntegrityError($0.integrity?.status)
                }
                items.append(
                    FlowRunReviewItem(
                        itemID: stageScopedID(stage.stageID, "artifact-integrity"),
                        kind: .artifactIntegrity,
                        status: .failed,
                        stageID: stage.stageID,
                        severity: hasError ? .error : .warning,
                        title: "Artifact integrity not verified",
                        reason: "One or more stage artifacts could not be verified against the recorded run ledger.",
                        artifactPaths: artifactIntegrityIssues.map { $0.binding.availabilityDescription }.sorted()
                    )
                )
            }

            for gate in stage.gates where isArtifactCoverageGate(gate) {
                items.append(
                    FlowRunReviewItem(
                        itemID: stageScopedID(stage.stageID, "artifact-coverage-\(gate.gateID)"),
                        kind: .artifactCoverage,
                        status: .failed,
                        stageID: stage.stageID,
                        severity: severity(for: gate),
                        title: "Artifact coverage inconsistent",
                        reason: "The \(gate.gateID) gate reported that domain artifact manifests and flow ledger artifacts do not agree.",
                        diagnosticCodes: gate.diagnostics.map(\.code),
                        artifactPaths: stageArtifactPaths
                    )
                )
            }

            for gate in stage.gates where gate.gateID == "approval" && gate.status == .incomplete {
                let approval = approvalsByStage[stage.stageID]
                items.append(
                    FlowRunReviewItem(
                        itemID: approval == nil
                            ? stageScopedID(stage.stageID, "approval-pending")
                            : stageScopedID(stage.stageID, "approval-recorded"),
                        kind: .approvalGate,
                        status: approval == nil ? .needsReview : .readyToResume,
                        stageID: stage.stageID,
                        severity: approval == nil ? .warning : .info,
                        title: approval == nil ? "Approval pending" : "Approval decision recorded",
                        reason: approval == nil
                            ? "The stage is waiting for a review decision."
                            : "A review decision is recorded and the approval gate has not been evaluated with it.",
                        diagnosticCodes: gate.diagnostics.map(\.code),
                        artifactPaths: stageArtifactPaths + approvalArtifactPaths(
                            runID: ledger.runID,
                            approval: approval
                        )
                    )
                )
            }

            if stage.gates.contains(where: { $0.gateID == "tool-trust" && $0.status == .failed }) {
                items.append(
                    FlowRunReviewItem(
                        itemID: stageScopedID(stage.stageID, "tool-trust-failed"),
                        kind: .toolTrust,
                        status: .failed,
                        stageID: stage.stageID,
                        severity: .error,
                        title: "Tool trust gate failed",
                        reason: "The selected tool did not satisfy the trust gate.",
                        diagnosticCodes: diagnosticCodes(from: stage),
                        artifactPaths: stageArtifactPaths
                    )
                )
            }

            switch stage.status {
            case .failed:
                items.append(
                    FlowRunReviewItem(
                        itemID: stageScopedID(stage.stageID, "stage-failed"),
                        kind: .stageFailure,
                        status: .failed,
                        stageID: stage.stageID,
                        severity: .error,
                        title: "Stage failed",
                        reason: "The stage failed.",
                        diagnosticCodes: diagnosticCodes(from: stage),
                        artifactPaths: stageArtifactPaths
                    )
                )
            case .blocked:
                if !items.contains(where: { $0.stageID == stage.stageID }) {
                    items.append(
                        FlowRunReviewItem(
                            itemID: stageScopedID(stage.stageID, "stage-blocked"),
                            kind: .stageBlocker,
                            status: .needsReview,
                            stageID: stage.stageID,
                            severity: .warning,
                            title: "Stage blocked",
                            reason: "The stage is blocked.",
                            diagnosticCodes: diagnosticCodes(from: stage),
                            artifactPaths: stageArtifactPaths
                        )
                    )
                }
            case .succeeded:
                let warningCodes = warningDiagnosticCodes(from: stage)
                if !warningCodes.isEmpty {
                    items.append(
                        FlowRunReviewItem(
                            itemID: stageScopedID(stage.stageID, "stage-warnings"),
                            kind: .diagnosticReview,
                            status: .informational,
                            stageID: stage.stageID,
                            severity: .warning,
                            title: "Stage warnings",
                            reason: "The stage succeeded with warnings.",
                            diagnosticCodes: warningCodes,
                            artifactPaths: stageArtifactPaths
                        )
                    )
                }
            case .pending, .running, .skipped:
                break
            }
        }
        items.append(contentsOf: retainedHistoryReviewItems(
            from: artifacts,
            contentsByPath: contentsByPath
        ))
        items.append(contentsOf: loopAndEvaluationReviewItems(
            from: artifacts,
            agentLoopSnapshot: agentLoopSnapshot,
            runGuardVerdict: runGuardVerdict,
            crossArtifactEvaluation: crossArtifactEvaluation
        ))

        return items.sorted { left, right in
            if left.severity != right.severity {
                return severityRank(left.severity) > severityRank(right.severity)
            }
            return left.itemID < right.itemID
        }
    }

    private func retainedHistoryReviewRole(
        for binding: FlowArtifactBinding
    ) -> FlowRunReviewArtifactPurpose? {
        let searchable = [
            binding.logicalID,
            binding.availabilityDescription,
            binding.kind.rawValue,
            binding.format.rawValue,
        ]
        .joined(separator: " ")
        .lowercased()
        if searchable.contains("release-retention-index") {
            return .releaseRetentionIndex
        }
        if searchable.contains("qualification-release-envelope")
            || searchable.contains("release-envelope") {
            return .releaseEnvelope
        }
        if searchable.contains("retained-ci-regression-budget") {
            return .retainedCIRegressionBudget
        }
        if searchable.contains("retention-index-review") {
            return .retentionIndexReview
        }
        if searchable.contains("retention-index") {
            return .retentionIndex
        }
        if searchable.contains("history-dashboard") {
            return .retainedHistoryDashboard
        }
        if searchable.contains("history.jsonl") {
            return .retainedHistory
        }
        if searchable.contains("workflow-run") || searchable.contains("workflow-report") {
            return .retainedWorkflowReport
        }
        return nil
    }

    private func loopAndEvaluationReviewItems(
        from artifacts: [FlowRunReviewArtifact],
        agentLoopSnapshot: FlowAgentLoopSnapshot?,
        runGuardVerdict: FlowRunGuardVerdict?,
        crossArtifactEvaluation: FlowCrossArtifactEvaluation?
    ) -> [FlowRunReviewItem] {
        var items: [FlowRunReviewItem] = []
        let loopArtifactPaths = artifacts
            .filter { artifact in
                artifact.purpose == .agentLoopSnapshot
                    || artifact.purpose == .runGuardVerdict
            }
            .map { $0.binding.availabilityDescription }
            .sorted()
        let crossArtifactPaths = artifacts
            .filter { $0.purpose == .crossArtifactEvaluation }
            .map { $0.binding.availabilityDescription }
            .sorted()

        if let runGuardVerdict {
            let severity = severity(for: runGuardVerdict.status)
            let status = reviewStatus(for: runGuardVerdict.status)
            items.append(
                FlowRunReviewItem(
                    itemID: "run-guard",
                    kind: .runGuard,
                    status: status,
                    severity: severity,
                    title: "Run guard verdict",
                    reason: runGuardReason(runGuardVerdict),
                    diagnosticCodes: runGuardVerdict.triggeredDetectors.flatMap(\.diagnosticCodes).sorted(),
                    artifactPaths: loopArtifactPaths
                )
            )
        } else if let agentLoopSnapshot {
            let status = agentLoopSnapshot.resumeReadiness.status == .ready
                ? FlowRunReviewItemStatus.informational
                : .needsReview
            let severity = agentLoopSnapshot.resumeReadiness.status == .blocked
                ? FlowDiagnosticSeverity.error
                : agentLoopSnapshot.resumeReadiness.status == .ready ? .info : .warning
            items.append(
                FlowRunReviewItem(
                    itemID: "agent-loop-snapshot",
                    kind: .runGuard,
                    status: status,
                    severity: severity,
                    title: "Loop snapshot",
                    reason: agentLoopSnapshot.resumeReadiness.reasons.isEmpty
                        ? "Loop snapshot is available for resume and evidence coverage review."
                        : agentLoopSnapshot.resumeReadiness.reasons.joined(separator: " "),
                    artifactPaths: loopArtifactPaths
                )
            )
        }

        if let crossArtifactEvaluation {
            let severity = severity(for: crossArtifactEvaluation.status)
            let status = reviewStatus(for: crossArtifactEvaluation.status)
            items.append(
                FlowRunReviewItem(
                    itemID: "cross-artifact-evaluation",
                    kind: .crossArtifactEvaluation,
                    status: status,
                    severity: severity,
                    title: "Cross-artifact evaluation",
                    reason: crossArtifactEvaluation.summary.isEmpty
                        ? "Cross-artifact evaluation is available for review."
                        : crossArtifactEvaluation.summary,
                    diagnosticCodes: crossArtifactEvaluation.diagnostics.map(\.code).sorted(),
                    artifactPaths: crossArtifactPaths
                )
            )
        }

        return items
    }

    private func runGuardReason(_ verdict: FlowRunGuardVerdict) -> String {
        if verdict.triggeredDetectors.isEmpty {
            return "Run guard status is \(verdict.status.rawValue)."
        }
        let reasons = verdict.triggeredDetectors.map(\.reason)
        return reasons.joined(separator: " ")
    }

    private func reviewStatus(
        for status: FlowRunGuardVerdict.Status
    ) -> FlowRunReviewItemStatus {
        switch status {
        case .continue:
            .informational
        case .needsHumanReview:
            .needsReview
        case .blocked, .cancelled:
            .failed
        }
    }

    private func severity(
        for status: FlowRunGuardVerdict.Status
    ) -> FlowDiagnosticSeverity {
        switch status {
        case .continue:
            .info
        case .needsHumanReview:
            .warning
        case .blocked, .cancelled:
            .error
        }
    }

    private func reviewStatus(
        for status: FlowEvaluationStatus
    ) -> FlowRunReviewItemStatus {
        switch status {
        case .accepted:
            .informational
        case .needsHumanReview, .inconclusive:
            .needsReview
        case .rejected, .blocked:
            .failed
        }
    }

    private func severity(
        for status: FlowEvaluationStatus
    ) -> FlowDiagnosticSeverity {
        switch status {
        case .accepted:
            .info
        case .needsHumanReview, .inconclusive:
            .warning
        case .rejected, .blocked:
            .error
        }
    }

    private func retainedHistoryReviewItems(
        from artifacts: [FlowRunReviewArtifact],
        contentsByPath: [String: Data]
    ) -> [FlowRunReviewItem] {
        let retainedArtifacts = artifacts
            .filter(isRetainedHistoryReviewArtifact)
            .sorted { left, right in
                left.binding.availabilityDescription < right.binding.availabilityDescription
            }
        guard !retainedArtifacts.isEmpty else {
            return []
        }
        var signal = RetainedHistoryReviewSignal()
        for artifact in retainedArtifacts {
            let path = artifact.binding.availabilityDescription
            signal.artifactPaths.insert(path)
            guard artifact.binding.format == .json else {
                continue
            }
            do {
                guard let data = contentsByPath[path] else {
                    throw FlowExecutionError.missingArtifact(path)
                }
                let document = try JSONSerialization.jsonObject(with: data)
                collectRetainedHistoryReviewSignal(from: document, into: &signal)
            } catch {
                signal.needsReview = true
                signal.diagnosticCodes.insert("retained-history-artifact-unreadable")
            }
        }
        let status: FlowRunReviewItemStatus
        let severity: FlowDiagnosticSeverity
        if signal.hasFailure {
            status = .failed
            severity = .error
        } else if signal.needsReview {
            status = .needsReview
            severity = .warning
        } else {
            status = .informational
            severity = .info
        }
        return [
            FlowRunReviewItem(
                itemID: "retained-history",
                kind: .retainedHistory,
                status: status,
                severity: severity,
                title: "Retained CI history",
                reason: "Retained CI dashboard, history, retention index, workflow report, and release-gate artifacts are available for human and Agent review.",
                diagnosticCodes: signal.diagnosticCodes.sorted(),
                artifactPaths: retainedArtifacts.map { $0.binding.availabilityDescription }
            ),
        ]
    }

    private func isRetainedHistoryReviewArtifact(_ artifact: FlowRunReviewArtifact) -> Bool {
        switch artifact.purpose.rawValue {
        case "retained-history",
             "retained-history-dashboard",
             "retention-index",
             "retention-index-review",
             "retained-ci-regression-budget",
             "retained-workflow-report",
             "release-envelope",
             "release-retention-index":
            return true
        default:
            return false
        }
    }

    private func collectRetainedHistoryReviewSignal(
        from value: Any,
        into signal: inout RetainedHistoryReviewSignal
    ) {
        if let object = value as? [String: Any] {
            collectRetainedHistoryObjectSignal(from: object, into: &signal)
            for child in object.values {
                collectRetainedHistoryReviewSignal(from: child, into: &signal)
            }
        } else if let array = value as? [Any] {
            for child in array {
                collectRetainedHistoryReviewSignal(from: child, into: &signal)
            }
        }
    }

    private func collectRetainedHistoryObjectSignal(
        from object: [String: Any],
        into signal: inout RetainedHistoryReviewSignal
    ) {
        if let status = object["status"] as? String {
            if retainedHistoryStatusIsFailure(status) {
                signal.hasFailure = true
            } else if retainedHistoryStatusNeedsReview(status) {
                signal.needsReview = true
            }
        }
        if let code = object["code"] as? String {
            recordRetainedHistoryDiagnosticCode(code, into: &signal)
        }
        if let diagnosticCodes = object["diagnosticCodes"] as? [String] {
            for code in diagnosticCodes {
                recordRetainedHistoryDiagnosticCode(code, into: &signal)
            }
        }
        if let actionItems = object["actionItems"] as? [Any], !actionItems.isEmpty {
            signal.needsReview = true
        }
        if let failures = object["failures"] as? [Any], !failures.isEmpty {
            signal.hasFailure = true
        }
        if let requirements = object["requirements"] as? [[String: Any]] {
            collectRetainedHistoryRequirementSignals(from: requirements, into: &signal)
        }
    }

    private func collectRetainedHistoryRequirementSignals(
        from requirements: [[String: Any]],
        into signal: inout RetainedHistoryReviewSignal
    ) {
        for requirement in requirements {
            let required = requirement["required"] as? Bool ?? true
            if required, let status = requirement["status"] as? String, status != "passed" {
                signal.hasFailure = true
                if let requirementID = requirement["requirementID"] as? String {
                    signal.diagnosticCodes.insert("release-gate-requirement-blocked:\(requirementID)")
                }
            }
            if let diagnosticCodes = requirement["diagnosticCodes"] as? [String] {
                for code in diagnosticCodes {
                    recordRetainedHistoryDiagnosticCode(code, into: &signal)
                }
            }
        }
    }

    private func recordRetainedHistoryDiagnosticCode(
        _ code: String,
        into signal: inout RetainedHistoryReviewSignal
    ) {
        signal.diagnosticCodes.insert(code)
        if retainedHistoryCodeIsFailure(code) {
            signal.hasFailure = true
        } else {
            signal.needsReview = true
        }
    }

    private func retainedHistoryStatusIsFailure(_ status: String) -> Bool {
        let normalized = status.lowercased()
        return normalized == "failed"
            || normalized == "blocked"
            || normalized == "error"
            || normalized.contains("failed")
            || normalized.contains("blocked")
            || normalized.contains("regressed")
    }

    private func retainedHistoryStatusNeedsReview(_ status: String) -> Bool {
        let normalized = status.lowercased()
        return normalized == "needsreview"
            || normalized == "needs-review"
            || normalized == "needs_review"
            || normalized == "warning"
            || normalized == "incomplete"
    }

    private func retainedHistoryCodeIsFailure(_ code: String) -> Bool {
        let normalized = code.lowercased()
        return normalized.contains("stale")
            || normalized.contains("missing")
            || normalized.contains("mismatch")
            || normalized.contains("failed")
            || normalized.contains("failure")
            || normalized.contains("blocked")
            || normalized.contains("regressed")
            || normalized.contains("not-passed")
            || normalized.contains("too-low")
            || normalized.contains("exceeded")
    }

    private func approvalArtifactPaths(
        runID: String,
        approval: FlowApprovalRecord?
    ) -> [String] {
        guard let approval else {
            return []
        }
        guard let path = identifierPolicy.approvalArtifactPath(
            runID: runID,
            stageID: approval.stageID
        ) else {
            return []
        }
        return [path]
    }

    private func decodeOptionalRunJSON<T: Decodable>(
        _ type: T.Type,
        artifactID: String,
        ledger: FlowRunLedger,
        contentsByPath: [String: Data]
    ) throws -> T? {
        let binding = (ledger.artifacts + ledger.runManifest.artifacts + ledger.stages.flatMap(\.artifacts)).last {
            $0.logicalID == artifactID
        }
        guard let binding else {
            return nil
        }
        guard let content = artifactPathAliases(for: binding, runID: ledger.runID)
            .compactMap({ contentsByPath[$0] })
            .first else {
            return nil
        }
        return try JSONDecoder().decode(type, from: content)
    }

    private func loadArtifactContents(
        from ledger: FlowRunLedger
    ) async throws -> [String: Data] {
        var contents: [String: Data] = [:]
        let bindings = Set(recordedReferencesByPath(from: ledger).values)
        for binding in bindings {
            do {
                let content = try await persistence.loadArtifactContent(for: binding)
                for path in artifactPathAliases(for: binding, runID: ledger.runID) {
                    contents[path] = content
                }
            } catch {
                continue
            }
        }
        return contents
    }

    private func appendRunArtifact(
        purpose: FlowRunReviewArtifactPurpose,
        runID: String,
        relativePath: String,
        recordedReferencesByPath: [String: FlowArtifactBinding],
        integrityByPath: [String: ArtifactIntegrity],
        stageID: String? = nil,
        into artifacts: inout [FlowRunReviewArtifact]
    ) {
        let projectRelativePath = "runs/\(runID)/\(relativePath)"
        if let stageID, !identifierPolicy.isValidStageID(stageID) {
            return
        }
        if let binding = recordedReferencesByPath[projectRelativePath] {
            let materialization = FlowArtifactMaterializationIdentity(binding.availability)
            guard !artifacts.contains(where: {
                FlowArtifactMaterializationIdentity($0.binding.availability) == materialization
            }) else {
                return
            }
            artifacts.append(FlowRunReviewArtifact(
                binding: binding,
                purpose: purpose,
                stageID: stageID,
                integrity: artifactIntegrity(
                    for: binding,
                    stageID: stageID,
                    integrity: integrityByPath[binding.availabilityDescription]
                )
            ))
        }
    }

    private func artifactIntegrity(
        for binding: FlowArtifactBinding,
        stageID: String? = nil,
        integrity: ArtifactIntegrity?
    ) -> FlowRunReviewArtifactIntegrity {
        if let stageID, !identifierPolicy.isValidStageID(stageID) {
            return identifierPolicy.invalidStageIdentifierIntegrity(stageID)
        }
        if !identifierPolicy.isValidArtifactID(binding.logicalID) {
            return identifierPolicy.invalidArtifactIdentifierIntegrity(binding.logicalID)
        }
        let reference = binding.reference
        guard let integrity else {
            return FlowRunReviewArtifactIntegrity(
                status: .unreadableArtifact,
                expectedSHA256: reference.digest.hexadecimalValue,
                expectedByteCount: reference.byteCount,
                message: "Artifact verification did not produce a result."
            )
        }
        if let issue = integrity.issues.first(where: { $0.code == .missingFile }) {
            return FlowRunReviewArtifactIntegrity(
                status: .missingArtifact,
                expectedSHA256: reference.digest.hexadecimalValue,
                expectedByteCount: reference.byteCount,
                message: issue.location.map { "Artifact is missing at \($0)." }
                    ?? "Artifact is missing."
            )
        }
        if let issue = integrity.issues.first(where: { $0.code == .byteCountMismatch }) {
            return FlowRunReviewArtifactIntegrity(
                status: .byteCountMismatch,
                expectedSHA256: reference.digest.hexadecimalValue,
                expectedByteCount: issue.expectedByteCount ?? reference.byteCount,
                actualByteCount: issue.actualByteCount,
                message: "Artifact byte count does not match the recorded reference."
            )
        }
        if let issue = integrity.issues.first(where: { $0.code == .digestMismatch }) {
            return FlowRunReviewArtifactIntegrity(
                status: .sha256Mismatch,
                expectedSHA256: issue.expectedDigest?.hexadecimalValue
                    ?? reference.digest.hexadecimalValue,
                actualSHA256: issue.actualDigest?.hexadecimalValue,
                expectedByteCount: reference.byteCount,
                actualByteCount: reference.byteCount,
                message: "Artifact digest does not match the recorded reference."
            )
        }
        if let issue = integrity.issues.first {
            return FlowRunReviewArtifactIntegrity(
                status: issue.code == .invalidLocation ? .invalidPath : .unreadableArtifact,
                expectedSHA256: reference.digest.hexadecimalValue,
                expectedByteCount: reference.byteCount,
                message: issue.detail ?? "Artifact could not be verified."
            )
        }
        return FlowRunReviewArtifactIntegrity(
            status: .verified,
            expectedSHA256: reference.digest.hexadecimalValue,
            actualSHA256: reference.digest.hexadecimalValue,
            expectedByteCount: reference.byteCount,
            actualByteCount: reference.byteCount,
            message: "Artifact content was verified by the injected persistence boundary."
        )
    }

    private func artifactIntegrityByPath(
        from ledger: FlowRunLedger
    ) async -> [String: ArtifactIntegrity] {
        let recordedReferences = recordedReferencesByPath(from: ledger)
        var result: [String: ArtifactIntegrity] = [:]
        for path in recordedReferences.keys.sorted() {
            guard let binding = recordedReferences[path] else {
                continue
            }
            result[path] = await persistence.verifyArtifact(binding)
        }

        // Stage results are the canonical source for stage artifact references.
        // Apply them after run-level aliases so integrity never depends on
        // Dictionary iteration order when both keys resolve to the same path.
        for stage in ledger.stages {
            for binding in stage.artifacts {
                let integrity = await persistence.verifyArtifact(binding)
                for path in artifactPathAliases(for: binding, runID: ledger.runID) {
                    result[path] = integrity
                }
            }
        }
        return result
    }

    private func stageScopedID(_ stageID: String, _ suffix: String) -> String {
        identifierPolicy.safeStageScopedID(stageID: stageID, suffix: suffix)
    }

    private func isArtifactIntegrityIssue(_ status: FlowRunReviewArtifactIntegrityStatus?) -> Bool {
        guard let status else {
            return false
        }
        return status != .verified
    }

    private func isArtifactCoverageGate(_ gate: FlowGateResult) -> Bool {
        guard gate.status == .failed || gate.status == .incomplete || gate.status == .blocked else {
            return false
        }
        return gate.gateID.hasSuffix("-artifacts")
    }

    private func severity(for gate: FlowGateResult) -> FlowDiagnosticSeverity {
        gate.status == .failed ? .error : .warning
    }

    private func isArtifactIntegrityError(_ status: FlowRunReviewArtifactIntegrityStatus?) -> Bool {
        switch status {
        case .missingArtifact, .invalidDigest, .invalidByteCount, .byteCountMismatch, .sha256Mismatch,
             .invalidIdentifier, .noRecordedReference, .invalidPath, .unreadableArtifact:
            true
        case .missingDigest, .missingByteCount, .verified, nil:
            false
        }
    }

    private func diagnosticCodes(from stage: FlowStageResult) -> [String] {
        stage.diagnostics.map(\.code) + stage.gates.flatMap { $0.diagnostics.map(\.code) }
    }

    private func warningDiagnosticCodes(from stage: FlowStageResult) -> [String] {
        let stageWarnings = stage.diagnostics
            .filter { $0.severity == .warning }
            .map(\.code)
        let gateWarnings = stage.gates.flatMap { gate in
            gate.diagnostics
                .filter { $0.severity == .warning }
                .map(\.code)
        }
        return stageWarnings + gateWarnings
    }

    private func severityRank(_ severity: FlowDiagnosticSeverity) -> Int {
        switch severity {
        case .error:
            3
        case .warning:
            2
        case .info:
            1
        }
    }
}
