import Foundation
import ToolQualification

public struct DefaultFlowRunLedgerSummarizer: FlowRunLedgerSummarizing {
    public init() {}

    public func summarize(_ ledger: FlowRunLedger) -> FlowRunLedgerSummary {
        FlowRunLedgerSummary(
            runID: ledger.runID,
            status: ledger.runManifest.status,
            stages: ledger.stages.map(stageSummary),
            toolchain: toolchainSummary(from: ledger.toolchain),
            designDiff: designDiffSummary(from: ledger.designDiff),
            progressEventCount: ledger.progressEvents.count,
            latestProgressEvent: ledger.progressEvents.last,
            cancellationRequest: ledger.cancellationRequest,
            actionCount: ledger.actions.count,
            approvalCount: ledger.approvals.count,
            diagnostics: ledger.stages.flatMap { $0.diagnostics + $0.gates.flatMap(\.diagnostics) }
        )
    }

    private func stageSummary(_ stage: FlowStageResult) -> FlowRunStageSummary {
        FlowRunStageSummary(
            stageID: stage.stageID,
            status: stage.status,
            gates: stage.gates.map {
                FlowRunGateSummary(
                    gateID: $0.gateID,
                    status: $0.status,
                    diagnosticCodes: $0.diagnostics.map(\.code)
                )
            },
            diagnosticCodes: stage.diagnostics.map(\.code),
            artifactCount: stage.artifacts.count,
            attemptCount: stage.attempts.count,
            retryCount: max(0, stage.attempts.count - 1)
        )
    }

    private func toolchainSummary(from manifest: FlowToolchainManifest?) -> FlowRunToolchainSummary? {
        guard let manifest else {
            return nil
        }
        return FlowRunToolchainSummary(
            stageCount: manifest.stages.count,
            selectedToolIDs: Set(manifest.stages.compactMap(\.selectedToolID)).sorted(),
            rejectedEvaluationCount: manifest.stages.reduce(0) { count, stage in
                count + stage.evaluations.filter { $0.decision.status == .rejected }.count
            },
            missingSelectionStageIDs: manifest.stages
                .filter { $0.requiredTool != nil && $0.selectedToolID == nil }
                .map(\.stageID)
                .sorted(),
            profileID: manifest.profile?.profileID,
            pdkID: manifest.profile?.pdkID,
            technologyCatalogID: manifest.profile?.technologyCatalogID,
            technologyCatalogPath: manifest.profile?.technologyCatalogPath,
            profileArtifactPath: manifest.profile?.profileArtifactPath
        )
    }

    private func designDiffSummary(from diff: DesignDiff?) -> FlowRunDesignDiffSummary? {
        guard let diff else {
            return nil
        }
        return FlowRunDesignDiffSummary(
            title: diff.title,
            actor: diff.actor,
            reviewState: diff.reviewState,
            changeCount: diff.changes.count,
            domains: Array(Set(diff.changes.map(\.domain))).sorted { $0.rawValue < $1.rawValue }
        )
    }
}
