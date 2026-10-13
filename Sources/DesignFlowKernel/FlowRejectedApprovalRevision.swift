import Foundation

/// Pure policy for revising a rejected decision on unchanged reviewed evidence.
public enum FlowRejectedApprovalRevision {
    public static func validate(approval: FlowApprovalRecord,
        previousApproval: FlowApprovalRecord, current: FlowRunLedger,
        expectedRevision: Int, reviewedResult: FlowStageResult) throws {
        guard current.runManifest.revision == expectedRevision else {
            throw FlowRunLedgerPersistenceError.concurrentUpdate(runID: current.runID,
                expectedRevision: expectedRevision, actualRevision: current.runManifest.revision)
        }
        guard !expectedRevision.addingReportingOverflow(1).overflow else {
            throw FlowRunLedgerPersistenceError.storageFailed("Run revision exhausted.")
        }
        let active = current.approvals.filter { $0.stageID == previousApproval.stageID }
        guard active == [previousApproval], previousApproval.verdict == .rejected,
              approval.verdict == .approved || approval.verdict == .waived,
              approval.runID == current.runID, previousApproval.runID == current.runID,
              approval.stageID == previousApproval.stageID,
              approval.evidence == previousApproval.evidence,
              current.runManifest.status == .blocked || current.runManifest.status == .failed,
              let plan = current.plan, plan.runID == current.runID,
              plan.stages.contains(where: { $0.stageID == approval.stageID && $0.requiresApproval }),
              current.artifacts.filter({ $0.logicalID == "run-plan" }) == [approval.evidence.plan],
              current.artifacts.contains(approval.evidence.stageResult),
              reviewedResult.stageID == approval.stageID, reviewedResult.status == .blocked,
              reviewedResult.gates.contains(where: { $0.gateID == "approval" && $0.status == .incomplete }),
              let stage = current.stages.first(where: { $0.stageID == approval.stageID }),
              stage == reviewedResult || stage == rejectedResult(from: reviewedResult, approval: previousApproval),
              approval.verdict != .waived || !approval.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw FlowRunLedgerPersistenceError.protectedProjectionMutation(runID: current.runID,
                field: "rejected-approval-revision")
        }
    }

    public static func rejectedResult(from result: FlowStageResult,
        approval: FlowApprovalRecord) -> FlowStageResult {
        var projected = result
        let diagnostic = FlowDiagnostic(severity: .error, code: "STAGE_REJECTED",
            message: "Rejected by \(approval.reviewer)\(approval.note.isEmpty ? "" : ": \(approval.note)").")
        projected.status = .failed
        projected.gates.removeAll { $0.gateID == "approval" }
        projected.diagnostics.removeAll { ["APPROVAL_PENDING", "APPROVAL_BINDING_MISSING",
            "APPROVAL_BINDING_MISMATCH", "STAGE_APPROVED", "STAGE_WAIVED", "STAGE_REJECTED"].contains($0.code) }
        projected.gates.append(FlowGateResult(gateID: "approval", status: .failed, diagnostics: [diagnostic]))
        projected.diagnostics.append(diagnostic)
        return projected
    }
}
