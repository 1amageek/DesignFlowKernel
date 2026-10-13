import CircuiteFoundation
import CircuiteFoundationCrypto
import Foundation

public struct DefaultFlowGateApprovalRecorder: FlowGateApprovalRecording {
    private let loader: FlowRunLedgerLoading
    private let inspector: FlowRunLedgerInspecting
    private let approvalPersistence: any FlowRunApprovalArtifactPersisting
    private let artifactLocationValidator: any FlowRunArtifactLocationValidator

    public init(
        loader: FlowRunLedgerLoading,
        inspector: FlowRunLedgerInspecting,
        approvalPersistence: any FlowRunApprovalArtifactPersisting,
        artifactLocationValidator: any FlowRunArtifactLocationValidator = DefaultFlowRunArtifactLocationValidator()
    ) {
        self.loader = loader
        self.inspector = inspector
        self.approvalPersistence = approvalPersistence
        self.artifactLocationValidator = artifactLocationValidator
    }

    public func recordApproval(_ request: FlowGateApprovalRequest) async throws -> FlowGateApprovalResult {
        if request.verdict == .waived,
           request.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw FlowGateApprovalError.waiverReasonRequired
        }
        let ledger = try await loader.loadRunLedger(runID: request.runID)
        guard let stage = ledger.stages.first(where: { $0.stageID == request.stageID }) else {
            throw FlowGateApprovalError.stageNotFound(request.stageID)
        }
        guard stage.gates.contains(where: { $0.gateID == "approval" }) else {
            throw FlowGateApprovalError.approvalGateNotFound(request.stageID)
        }
        if let previous = ledger.approvals.first(where: { $0.stageID == request.stageID }) {
            guard previous.verdict == .rejected, request.verdict != .rejected else {
                throw FlowRunLedgerPersistenceError.duplicateApprovalID(runID: request.runID,
                    approvalID: request.stageID)
            }
            return try await reviseRejectedApproval(request, previous: previous, ledger: ledger)
        }
        let planPath = "runs/\(request.runID)/plan.json"
        let resultPath = "runs/\(request.runID)/stages/\(request.stageID)/result.json"
        let planCandidates = ledger.artifacts.filter { $0.logicalID == "run-plan" }
        let planBindings = planCandidates.filter {
            artifactLocationValidator.isBinding(
                $0,
                boundTo: planPath,
                allowingContentAddressedVariant: false
            )
                && $0.role == .input
                && $0.kind == .other
                && $0.format == .json
        }
        guard planCandidates.count == 1,
              planBindings.count == 1,
              let planBinding = planBindings.first else {
            throw FlowGateApprovalError.evidenceArtifactNotFound(planPath)
        }
        let resultCandidates = ledger.artifacts.filter {
            $0.logicalID == "\(request.stageID)-result"
        }
        let resultBindings = resultCandidates.filter {
            artifactLocationValidator.isBinding(
                $0,
                boundTo: resultPath,
                allowingContentAddressedVariant: false
            )
                && $0.role == .output
                && $0.kind == .other
                && $0.format == .json
        }
        guard resultCandidates.count == 1,
              resultBindings.count == 1,
              let resultBinding = resultBindings.first else {
            throw FlowGateApprovalError.evidenceArtifactNotFound(resultPath)
        }
        let reviewedResultContent = try await approvalPersistence.loadArtifactContent(
            for: resultBinding
        )
        let reviewedResultDigest = try SHA256ContentDigester().digest(data: reviewedResultContent)
        let reviewedResultPath = "runs/\(request.runID)/review/approval-inputs/"
            + "\(request.stageID)-\(reviewedResultDigest.hexadecimalValue).json"
        let reviewedResultLogicalID = "approval-review-\(request.stageID.replacingOccurrences(of: ".", with: "-"))"
        let reviewedResultDescriptor = ArtifactDescriptor(
            role: .output,
            kind: .report,
            format: .json
        )
        let reviewedResultReference = try ArtifactReference(
            digest: reviewedResultDigest,
            byteCount: UInt64(reviewedResultContent.count),
            descriptor: reviewedResultDescriptor
        )
        let retentionAction = FlowRunActionRecord(
            actionID: "approval-review-\(request.stageID)-\(reviewedResultDigest.hexadecimalValue)",
            runID: request.runID,
            stageID: request.stageID,
            actor: FlowRunActor(kind: .system, identifier: "design-flow-kernel"),
            actionKind: "approval.review.retain",
            status: .succeeded,
            inputs: [planBinding.reference],
            outputs: [reviewedResultReference],
            createdAt: ledger.runManifest.finishedAt ?? ledger.runManifest.createdAt
        )
        let retentionLedger: FlowRunLedger
        if let existingAction = ledger.actions.first(where: {
            $0.actionID == retentionAction.actionID
        }) {
            guard existingAction == retentionAction else {
                throw FlowRunLedgerPersistenceError.duplicateActionID(
                    runID: request.runID,
                    actionID: retentionAction.actionID
                )
            }
            retentionLedger = ledger
        } else {
            retentionLedger = try await approvalPersistence.appendActionArtifact(
                content: reviewedResultContent,
                logicalID: reviewedResultLogicalID,
                relativePath: artifactLocationValidator.relativePath(boundTo: reviewedResultPath),
                descriptor: reviewedResultDescriptor,
                producer: nil,
                action: retentionAction
            )
        }
        guard let reviewedResultBinding = retentionLedger.artifacts.first(where: {
            $0.logicalID == reviewedResultLogicalID
                && $0.reference == reviewedResultReference
        }) else {
            throw FlowRunLedgerPersistenceError.actionArtifactBindingMismatch(
                runID: request.runID,
                path: reviewedResultPath
            )
        }

        let approval = FlowApprovalRecord(
            runID: request.runID,
            stageID: request.stageID,
            verdict: request.verdict.approvalRecordVerdict,
            reviewer: request.reviewer,
            reviewerKind: request.reviewerKind,
            note: request.note,
            createdAt: request.decidedAt,
            evidence: FlowApprovalEvidenceBinding(
                plan: planBinding,
                stageResult: reviewedResultBinding
            )
        )
        let approvalPath = "runs/\(request.runID)/approvals/\(request.stageID).json"
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let content = try encoder.encode(approval)
        let approvalDescriptor = ArtifactDescriptor(
            role: .output,
            kind: .report,
            format: .json
        )
        let reference = try ArtifactReference(
            digest: try SHA256ContentDigester().digest(data: content),
            byteCount: UInt64(content.count),
            descriptor: approvalDescriptor
        )
        let decisionKind: FlowRunReviewDecisionKind = request.verdict == .waived
            ? .waiver
            : .approval
        let action = FlowRunActionRecord(
            actionID: "approval-\(request.stageID)-\(reference.digest.hexadecimalValue)",
            runID: request.runID,
            stageID: request.stageID,
            actor: FlowRunActor(kind: request.reviewerKind, identifier: request.reviewer),
            actionKind: decisionKind.rawValue,
            status: .succeeded,
            inputs: [planBinding.reference, reviewedResultReference],
            outputs: [reference],
            context: FlowRunActionContext(
                reviewDecision: FlowRunActionContext.ReviewDecision(
                    kind: decisionKind,
                    decision: request.verdict.rawValue,
                    targetID: request.stageID,
                    targetPath: approvalPath,
                    reason: request.note
                )
            ),
            createdAt: request.decidedAt
        )
        let persisted = try await approvalPersistence.appendApprovalArtifact(
            content: content,
            logicalID: "approval-\(request.stageID)",
            relativePath: artifactLocationValidator.relativePath(boundTo: approvalPath),
            descriptor: approvalDescriptor,
            producer: nil,
            approval: approval,
            action: action
        )
        guard let persistedApproval = persisted.approvals.first(where: { $0.stageID == request.stageID }) else {
            throw FlowGateApprovalError.approvalRecordNotPersisted(runID: request.runID, stageID: request.stageID)
        }

        let summary = try await inspector.inspectRun(
            runID: request.runID,
            workspaceID: request.workspaceID
        )
        return FlowGateApprovalResult(approval: persistedApproval, summary: summary)
    }

    private func reviseRejectedApproval(_ request: FlowGateApprovalRequest,
        previous: FlowApprovalRecord, ledger: FlowRunLedger) async throws -> FlowGateApprovalResult {
        let reviewedContent = try await approvalPersistence.loadArtifactContent(for: previous.evidence.stageResult)
        guard UInt64(reviewedContent.count) == previous.evidence.stageResult.reference.byteCount,
              try SHA256ContentDigester().digest(data: reviewedContent) == previous.evidence.stageResult.reference.digest else {
            throw FlowRunLedgerPersistenceError.artifactIntegrityFailure(
                path: previous.evidence.stageResult.availabilityDescription, reason: "reviewed-result-mismatch")
        }
        let original = try JSONDecoder().decode(FlowStageResult.self, from: reviewedContent)
        let approval = FlowApprovalRecord(runID: request.runID, stageID: request.stageID,
            verdict: request.verdict.approvalRecordVerdict, reviewer: request.reviewer,
            reviewerKind: request.reviewerKind, note: request.note, createdAt: request.decidedAt,
            evidence: previous.evidence)
        try FlowRejectedApprovalRevision.validate(approval: approval, previousApproval: previous,
            current: ledger, expectedRevision: ledger.runManifest.revision, reviewedResult: original)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let content = try encoder.encode(approval)
        let descriptor = ArtifactDescriptor(role: .output, kind: .report, format: .json)
        let reference = try ArtifactReference(digest: SHA256ContentDigester().digest(data: content),
            byteCount: UInt64(content.count), descriptor: descriptor)
        let digest = reference.digest.hexadecimalValue
        let path = "runs/\(request.runID)/approvals/history/\(request.stageID)-\(digest).json"
        let decisionKind: FlowRunReviewDecisionKind = request.verdict == .waived ? .waiver : .approval
        let action = FlowRunActionRecord(actionID: "approval-\(request.stageID)-\(digest)",
            runID: request.runID, stageID: request.stageID,
            actor: FlowRunActor(kind: request.reviewerKind, identifier: request.reviewer),
            actionKind: decisionKind.rawValue, status: .succeeded,
            inputs: [previous.evidence.plan.reference, previous.evidence.stageResult.reference],
            outputs: [reference], context: FlowRunActionContext(reviewDecision: .init(kind: decisionKind,
                decision: request.verdict.rawValue, targetID: request.stageID, targetPath: path, reason: request.note)),
            createdAt: request.decidedAt)
        let persisted = try await approvalPersistence.reviseRejectedApprovalArtifact(content: content,
            logicalID: "approval-\(request.stageID)-\(digest)",
            relativePath: artifactLocationValidator.relativePath(boundTo: path), descriptor: descriptor,
            producer: nil, approval: approval, action: action,
            expectedRevision: ledger.runManifest.revision, previousApproval: previous)
        guard persisted.approvals.filter({ $0.stageID == request.stageID }) == [approval] else {
            throw FlowGateApprovalError.approvalRecordNotPersisted(runID: request.runID, stageID: request.stageID)
        }
        return FlowGateApprovalResult(approval: approval,
            summary: try await inspector.inspectRun(runID: request.runID, workspaceID: request.workspaceID))
    }
}
