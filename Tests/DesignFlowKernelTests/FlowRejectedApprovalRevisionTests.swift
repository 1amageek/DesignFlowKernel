import CircuiteFoundation
import CircuiteFoundationCrypto
import Foundation
import Testing
import ToolQualification
@testable import DesignFlowKernel

@Suite("Rejected approval revision", .timeLimit(.minutes(1)))
struct FlowRejectedApprovalRevisionTests {
    @Test(arguments: [FlowGateApprovalVerdict.approved, .waived])
    func rejectedDecisionCanBeRevisedForSameReviewedCandidate(verdict: FlowGateApprovalVerdict) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ApprovalRevision-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: root) } catch { Issue.record("Cleanup failed: \(error)") } }
        let store = await TestFlowInfrastructure.bound(to: root)
        let executor = ReviewedArtifactExecutor()
        let workspace = try testWorkspaceID(for: root)
        let request = FlowOperationRequest(workspaceID: workspace, runID: "same-candidate",
            intent: "Review immutable native packet",
            stages: [.init(stageID: "review", displayName: "Review", requiresApproval: true)])
        let first = try await makeTestOrchestrator(projectRoot: root).run(request: request,
            toolRegistry: ToolRegistry(), healthResults: [:], executors: [executor])
        #expect(first.status == .blocked)
        let original = try #require(first.stages.first)
        let recorder = await makeTestApprovalRecorder(projectRoot: root)
        let rejection = try await recorder.recordApproval(FlowGateApprovalRequest(workspaceID: workspace,
            runID: request.runID, stageID: "review", verdict: .rejected, reviewer: "reviewer", reviewerKind: .human, note: "Needs another review."))
        let rejectedLedger = try await store.loadRunLedger(runID: request.runID)
        let oldAction = try #require(rejectedLedger.actions.last { $0.actionKind == FlowRunReviewDecisionKind.approval.rawValue })
        let oldBinding = try #require(rejectedLedger.artifacts.first { oldAction.outputs.contains($0.reference) })
        let oldBytes = try await store.loadArtifactContent(for: oldBinding)
        let reviewedBytes = try await store.loadArtifactContent(for: rejection.approval.evidence.stageResult)
        let refused = try await makeTestRunResumer(projectRoot: root).resumeRun(
            request: FlowRunResumeRequest(workspaceID: workspace, runID: request.runID),
            toolRegistry: ToolRegistry(), healthResults: [:], executors: [executor])
        #expect(refused.result.status == .failed)
        #expect(refused.result.stages.first?.artifacts == original.artifacts)
        #expect(await executor.executions == 1)
        let afterRefusal = try await store.loadRunLedger(runID: request.runID)
        #expect(afterRefusal.actions.contains(oldAction))
        #expect(afterRefusal.artifacts.contains(oldBinding))
        #expect(try await store.loadArtifactContent(for: oldBinding) == oldBytes)
        let revised = try await recorder.recordApproval(FlowGateApprovalRequest(workspaceID: workspace,
            runID: request.runID, stageID: "review", verdict: verdict, reviewer: "reviewer", reviewerKind: .human,
            note: "Same immutable candidate reviewed again."))
        #expect(revised.approval.evidence == rejection.approval.evidence)
        let result = try await makeTestRunResumer(projectRoot: root).resumeRun(
            request: FlowRunResumeRequest(workspaceID: workspace, runID: request.runID),
            toolRegistry: ToolRegistry(), healthResults: [:], executors: [executor])
        #expect(result.result.status == .succeeded)
        #expect(result.result.stages.first?.artifacts == original.artifacts)
        #expect(await executor.executions == 1)
        let retained = try await store.loadRunLedger(runID: request.runID)
        #expect(retained.approvals == [revised.approval])
        #expect(retained.actions.contains(oldAction))
        let historical = try #require(retained.artifacts.first { $0.reference == oldBinding.reference })
        #expect(try historical.requireLocalRelativePath().stringValue.contains("approvals/history/"))
        #expect(try await store.loadArtifactContent(for: historical) == oldBytes)
        #expect(try await store.loadArtifactContent(for: rejection.approval.evidence.stageResult) == reviewedBytes)
    }

    @Test(arguments: ["revision", "previous", "verdict", "evidence", "projection", "old-bytes", "review-bytes"])
    func revisionRefusalPreservesActiveDecisionAndHistory(condition: String) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ApprovalRefusal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: root) } catch { Issue.record("Cleanup failed: \(error)") } }
        let store = await TestFlowInfrastructure.bound(to: root)
        let workspace = try testWorkspaceID(for: root)
        let executor = ReviewedArtifactExecutor()
        _ = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(workspaceID: workspace, runID: "revision-refusal", intent: "Review",
                stages: [.init(stageID: "review", displayName: "Review", requiresApproval: true)]),
            toolRegistry: ToolRegistry(), healthResults: [:], executors: [executor])
        let result = try await makeTestApprovalRecorder(projectRoot: root).recordApproval(
            FlowGateApprovalRequest(workspaceID: workspace, runID: "revision-refusal", stageID: "review",
                verdict: .rejected, reviewer: "reviewer", reviewerKind: .human))
        var previous = result.approval
        var approval = previous
        approval.verdict = .approved
        approval.note = "Same candidate reviewed."
        if condition == "previous" { previous.note = "Stale decision" }
        if condition == "verdict" { approval.verdict = .rejected }
        if condition == "evidence" { approval.evidence.designDiff = approval.evidence.stageResult }
        if condition == "projection" {
            var modified = try await store.loadRunLedger(runID: "revision-refusal")
            modified.stages[0].artifacts = []
            modified.runManifest.revision += 1
            _ = try await store.saveRunLedger(modified)
        }
        let current = try await store.loadRunLedger(runID: "revision-refusal")
        if condition == "old-bytes" || condition == "review-bytes" {
            let target = condition == "review-bytes" ? previous.evidence.stageResult
                : try #require(current.artifacts.first { $0.logicalID == "approval-review" })
            let path = try target.requireLocalRelativePath().stringValue
            try Data("corrupted".utf8).write(to: root.appending(path: ".xcircuite/\(path)"))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let content = try encoder.encode(approval)
        let reference = try ArtifactReference(digest: SHA256ContentDigester().digest(data: content),
            byteCount: UInt64(content.count), descriptor: ArtifactDescriptor(role: .output, kind: .report, format: .json))
        let path = "runs/revision-refusal/approvals/history/review-\(reference.digest.hexadecimalValue).json"
        let identifier = "approval-review-\(reference.digest.hexadecimalValue)"
        let action = FlowRunActionRecord(actionID: identifier, runID: approval.runID, stageID: approval.stageID,
            actor: .init(kind: .human, identifier: "reviewer"), actionKind: FlowRunReviewDecisionKind.approval.rawValue,
            status: .succeeded, inputs: [approval.evidence.plan.reference, approval.evidence.stageResult.reference],
            outputs: [reference], context: FlowRunActionContext(reviewDecision: .init(kind: .approval,
                decision: approval.verdict.rawValue, targetID: approval.stageID, targetPath: path, reason: approval.note)))
        await #expect(throws: FlowRunLedgerPersistenceError.self) {
            try await store.reviseRejectedApprovalArtifact(content: content, logicalID: identifier,
                relativePath: FlowArtifactPath.relative(path), descriptor: reference.descriptor,
                producer: nil, approval: approval, action: action,
                expectedRevision: current.runManifest.revision + (condition == "revision" ? 1 : 0), previousApproval: previous)
        }
        #expect(try await store.loadRunLedger(runID: approval.runID) == current)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: ".xcircuite/\(path)").path))
        #expect(await executor.executions == 1)
    }

    @Test func competingReviewersPublishOneDecisionRevision() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ApprovalRace-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: root) } catch { Issue.record("Cleanup failed: \(error)") } }
        let store = await TestFlowInfrastructure.bound(to: root)
        let workspace = try testWorkspaceID(for: root)
        let executor = ReviewedArtifactExecutor()
        _ = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(workspaceID: workspace, runID: "review-race", intent: "Review",
                stages: [.init(stageID: "review", displayName: "Review", requiresApproval: true)]),
            toolRegistry: ToolRegistry(), healthResults: [:], executors: [executor])
        let recorder = await makeTestApprovalRecorder(projectRoot: root)
        _ = try await recorder.recordApproval(FlowGateApprovalRequest(workspaceID: workspace,
            runID: "review-race", stageID: "review", verdict: .rejected, reviewer: "first-reviewer", reviewerKind: .human))
        let original = try await store.loadRunLedger(runID: "review-race")
        let outcomes = await withTaskGroup(of: Result<FlowGateApprovalResult, any Error>.self) { group in
            for index in 0..<2 {
                group.addTask {
                    do {
                        return .success(try await recorder.recordApproval(FlowGateApprovalRequest(
                            workspaceID: workspace, runID: "review-race", stageID: "review",
                            verdict: .approved, reviewer: "reviewer-\(index)", reviewerKind: .human)))
                    } catch { return .failure(error) }
                }
            }
            var results: [Result<FlowGateApprovalResult, any Error>] = []
            for await result in group { results.append(result) }
            return results
        }
        #expect(outcomes.filter { if case .success = $0 { return true }; return false }.count == 1)
        #expect(outcomes.filter {
            guard case .failure(let error) = $0, let typed = error as? FlowRunLedgerPersistenceError else { return false }
            switch typed { case .concurrentUpdate, .duplicateApprovalID: return true; default: return false }
        }.count == 1)
        let current = try await store.loadRunLedger(runID: "review-race")
        #expect(current.approvals.count == 1)
        #expect(current.approvals.first?.verdict == .approved)
        #expect(current.actions.starts(with: original.actions))
        #expect(current.actions.count == original.actions.count + 1)
        #expect(current.stages == original.stages)
        #expect(await executor.executions == 1)
    }
}
