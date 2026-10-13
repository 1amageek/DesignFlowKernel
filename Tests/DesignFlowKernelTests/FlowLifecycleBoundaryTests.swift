import CircuiteFoundation
import Foundation
import Testing
import ToolQualification
@testable import DesignFlowKernel

@Suite("Flow lifecycle boundaries", .timeLimit(.minutes(1)))
struct FlowLifecycleBoundaryTests {
    @Test(arguments: ["success", "failure", "throw"])
    func cancellationReturnedWithResultStopsFinalStageAndRetry(outcome: String) async throws {
        let root = try temporaryRoot()
        defer { removeRoot(root) }
        let counter = LifecycleCounter()
        let stage = FlowStageDefinition(
            stageID: "verify", displayName: "Verify",
            retryPolicy: FlowStageRetryPolicy(maxAttempts: 3, retryableDiagnosticCodes: ["RETRY", "STAGE_EXECUTOR_FAILED"])
        )
        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(workspaceID: try testWorkspaceID(for: root),
                runID: "run-stop", intent: "Stop at the executor boundary", stages: [stage]),
            toolRegistry: ToolRegistry(), healthResults: [:],
            executors: [LifecycleExecutor(stageID: "verify", status: outcome == "success" ? .succeeded : .failed,
                counter: counter, recordCancellation: true, throwsAfterCancellation: outcome == "throw")]
        )
        #expect(result.status == .cancelled)
        #expect(await counter.executions == 1)
        #expect(result.stages.first?.attempts.last?.retryDecision.reason == .cancellationObserved)
        let ledger = try await TestFlowInfrastructure.bound(to: root).loadRunLedger(runID: "run-stop")
        #expect(ledger.runManifest.status == .cancelled)
        #expect(ledger.cancellationRequest != nil)
    }

    @Test func appliedApprovalRevalidatesDomainOnSecondResume() async throws {
        let root = try temporaryRoot()
        defer { removeRoot(root) }
        let validation = LifecycleCounter()
        let stages = [FlowStageDefinition(stageID: "review", displayName: "Review", requiresApproval: true),
            FlowStageDefinition(stageID: "verify", displayName: "Verify")]
        let executors: [any FlowStageExecutor] = [LifecycleExecutor(stageID: "review", status: .succeeded,
            counter: validation), LifecycleExecutor(stageID: "verify", status: .failed, counter: LifecycleCounter())]
        _ = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(workspaceID: try testWorkspaceID(for: root), runID: "run-review",
                intent: "Review exact evidence", stages: stages), toolRegistry: ToolRegistry(),
            healthResults: [:], executors: executors)
        _ = try await makeTestApprovalRecorder(projectRoot: root).recordApproval(
            FlowGateApprovalRequest(workspaceID: try testWorkspaceID(for: root), runID: "run-review",
                stageID: "review", verdict: .approved, reviewer: "reviewer"))
        let request = FlowRunResumeRequest(workspaceID: try testWorkspaceID(for: root), runID: "run-review")
        let first = try await makeTestRunResumer(projectRoot: root).resumeRun(request: request,
            toolRegistry: ToolRegistry(), healthResults: [:], executors: executors)
        #expect(first.result.status == .failed)
        await validation.invalidate()
        let second = try await makeTestRunResumer(projectRoot: root).resumeRun(request: request,
            toolRegistry: ToolRegistry(), healthResults: [:], executors: executors)
        #expect(second.result.status == .blocked)
        #expect(second.result.stages.first?.diagnostics.contains { $0.code == "DOMAIN_CHANGED" } == true)
        #expect(await validation.validations == 2)
        #expect(await validation.executions == 1)
    }

    @Test func approvalWithForeignRunIdentityBlocksWithoutDispatch() async throws {
        let root = try temporaryRoot()
        defer { removeRoot(root) }
        let counter = LifecycleCounter()
        let executor = LifecycleExecutor(stageID: "review", status: .succeeded, counter: counter)
        _ = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(workspaceID: try testWorkspaceID(for: root), runID: "run-scope",
                intent: "Validate approval scope", stages: [FlowStageDefinition(stageID: "review", displayName: "Review", requiresApproval: true)]),
            toolRegistry: ToolRegistry(), healthResults: [:], executors: [executor])
        _ = try await makeTestApprovalRecorder(projectRoot: root).recordApproval(
            FlowGateApprovalRequest(workspaceID: try testWorkspaceID(for: root), runID: "run-scope",
                stageID: "review", verdict: .approved, reviewer: "reviewer"))
        let store = await TestFlowInfrastructure.bound(to: root)
        var ledger = try await store.loadRunLedger(runID: "run-scope")
        ledger.approvals[0].runID = "foreign-run"
        ledger.runManifest.revision += 1
        _ = try await store.saveRunLedger(ledger)
        let result = try await makeTestRunResumer(projectRoot: root).resumeRun(
            request: FlowRunResumeRequest(workspaceID: try testWorkspaceID(for: root), runID: "run-scope"),
            toolRegistry: ToolRegistry(), healthResults: [:], executors: [executor])
        #expect(result.result.status == .blocked)
        #expect(result.result.stages.first?.diagnostics.contains { $0.code == "APPROVAL_BINDING_MISMATCH" } == true)
        #expect(await counter.executions == 1)
        #expect(await counter.validations == 0)
    }

    @Test func progressUsesLatestResumeEpoch() async throws {
        let root = try temporaryRoot()
        defer { removeRoot(root) }
        let store = await TestFlowInfrastructure.bound(to: root)
        _ = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(workspaceID: try testWorkspaceID(for: root), runID: "run-progress",
                intent: "Follow same-run retry", stages: [FlowStageDefinition(stageID: "verify", displayName: "Verify")]),
            toolRegistry: ToolRegistry(), healthResults: [:],
            executors: [LifecycleExecutor(stageID: "verify", status: .failed, counter: LifecycleCounter())])
        _ = try await FlowRunProgressStore(persistence: store).appendEvent(runID: "run-progress",
            kind: .runStarted, runStatus: .running, message: "Resumed run is running.")
        let request = FlowRunProgressSubscriptionRequest(workspaceID: try testWorkspaceID(for: root),
            runID: "run-progress")
        let snapshot = try await makeTestProgressSubscriber(projectRoot: root).snapshot(request: request)
        #expect(!snapshot.isTerminal)
        _ = try await FlowRunProgressStore(persistence: store).appendEvent(runID: "run-progress",
            kind: .runFinished, runStatus: .succeeded, message: "Resumed run finished.")
        let finished = try await makeTestProgressSubscriber(projectRoot: root).snapshot(request: request)
        #expect(finished.terminalStatus == .succeeded)
    }

    @Test func competingResumersAdmitOneBeforePreparation() async throws {
        let root = try temporaryRoot()
        defer { removeRoot(root) }
        let store = await TestFlowInfrastructure.bound(to: root)
        let counter = LifecycleCounter()
        _ = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(workspaceID: try testWorkspaceID(for: root), runID: "run-race",
                intent: "Retry one exact plan", stages: [FlowStageDefinition(stageID: "verify", displayName: "Verify")]),
            toolRegistry: ToolRegistry(), healthResults: [:],
            executors: [LifecycleExecutor(stageID: "verify", status: .failed, counter: LifecycleCounter())])
        let original = try await store.loadRunLedger(runID: "run-race")
        let loader = ResumeSnapshotBarrier(loader: store)
        let hold = ResumePreparationBarrier()
        let resumer = DefaultFlowRunResumer(loader: loader,
            orchestrator: try await makeTestOrchestrator(projectRoot: root),
            inspector: await makeTestLedgerInspector(projectRoot: root), artifactPersistence: store)
        let request = FlowRunResumeRequest(workspaceID: try testWorkspaceID(for: root), runID: "run-race")
        let outcomes = await withTaskGroup(of: Result<FlowRunResumeResult, any Error>.self) { group in
            for _ in 0..<2 {
                group.addTask {
                    do {
                        return .success(try await resumer.resumeRun(request: request,
                            toolRegistry: ToolRegistry(), healthResults: [:],
                            executors: [LifecycleExecutor(stageID: "verify", status: .succeeded, counter: counter)],
                            toolchainProfile: nil, artifactPreparer: hold))
                    } catch { return .failure(error) }
                }
            }
            let loser = await group.next()
            let admitted = await hold.waitUntilPrepared()
            let current: FlowRunLedger?
            do { current = try await store.loadRunLedger(runID: "run-race") }
            catch { current = nil; Issue.record("Cannot load admitted run: \(error)") }
            #expect(current?.runManifest.status == .running)
            #expect(current?.stages == original.stages)
            #expect(admitted == 1)
            #expect(await counter.executions == 0)
            await hold.release()
            return [loser, await group.next()]
        }
        let errors = outcomes.compactMap { outcome -> FlowRunLedgerPersistenceError? in
            guard case .failure(let error) = outcome else { return nil }
            return error as? FlowRunLedgerPersistenceError
        }
        #expect(errors.count == 1)
        #expect(errors.contains {
            if case .concurrentUpdate = $0 { return true }; return false
        })
        #expect(outcomes.contains { if case .success(let result) = $0 { return result.result.status == .succeeded }; return false })
        #expect(await counter.executions == 1)
        #expect(try await store.loadRunLedger(runID: "run-race").runManifest.status == .succeeded)
    }

    @Test(arguments: ["revision", "status", "plan", "projection"])
    func admissionMismatchPreservesFailedRun(mismatch: String) async throws {
        let root = try temporaryRoot()
        defer { removeRoot(root) }
        let store = await TestFlowInfrastructure.bound(to: root)
        _ = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(workspaceID: try testWorkspaceID(for: root), runID: "run-admission",
                intent: "Reject stale admission", stages: [FlowStageDefinition(stageID: "verify", displayName: "Verify")]),
            toolRegistry: ToolRegistry(), healthResults: [:],
            executors: [LifecycleExecutor(stageID: "verify", status: .failed, counter: LifecycleCounter())])
        let original = try await store.loadRunLedger(runID: "run-admission")
        var proposal = original
        proposal.runManifest.status = .running
        proposal.runManifest.revision += 1
        proposal.runManifest.finishedAt = nil
        var planBinding = try #require(original.artifacts.first { $0.logicalID == "run-plan" })
        if mismatch == "plan" {
            planBinding = try FlowArtifactBinding(logicalID: "other-plan", reference: planBinding.reference,
                availability: planBinding.availability, producer: planBinding.producer)
        }
        if mismatch == "projection" { proposal.stages = [] }
        await #expect(throws: FlowRunLedgerPersistenceError.self) {
            try await store.admitRunResume(proposal,
                expectedRevision: original.runManifest.revision + (mismatch == "revision" ? 1 : 0),
                expectedStatus: mismatch == "status" ? .blocked : .failed, expectedPlan: planBinding)
        }
        #expect(try await store.loadRunLedger(runID: "run-admission") == original)
    }

    @Test func retainedCancellationSuppressesResumePreparation() async throws {
        let root = try temporaryRoot()
        defer { removeRoot(root) }
        let counter = LifecycleCounter()
        _ = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(workspaceID: try testWorkspaceID(for: root), runID: "run-cancel-resume",
                intent: "Stop a pending retry", stages: [FlowStageDefinition(stageID: "verify", displayName: "Verify")]),
            toolRegistry: ToolRegistry(), healthResults: [:],
            executors: [LifecycleExecutor(stageID: "verify", status: .failed, counter: LifecycleCounter())])
        _ = try await makeTestCancellationRecorder(projectRoot: root).requestCancellation(
            workspaceID: try testWorkspaceID(for: root), runID: "run-cancel-resume",
            requestedBy: "reviewer", reason: "Stop this retry.")
        let result = try await makeTestRunResumer(projectRoot: root).resumeRun(
            request: FlowRunResumeRequest(workspaceID: try testWorkspaceID(for: root), runID: "run-cancel-resume"),
            toolRegistry: ToolRegistry(), healthResults: [:],
            executors: [LifecycleExecutor(stageID: "verify", status: .succeeded, counter: counter)],
            toolchainProfile: nil, artifactPreparer: RefusingResumePreparer())
        #expect(result.result.status == .cancelled)
        #expect(await counter.executions == 0)
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "FlowLifecycle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func removeRoot(_ root: URL) {
        do { try FileManager.default.removeItem(at: root) }
        catch { Issue.record("Failed to remove fixture: \(error)") }
    }
}

private struct RefusingResumePreparer: FlowRunArtifactPreparing {
    func prepareArtifacts(runID: String, workspaceID: FlowWorkspaceID) async throws -> [FlowArtifactBinding] {
        Issue.record("Cancelled resume must not prepare artifacts.")
        throw FlowRunLedgerPersistenceError.storageFailed("Unexpected preparation.")
    }
}

private actor ResumeSnapshotBarrier: FlowRunLedgerLoading {
    let loader: any FlowRunLedgerLoading
    private var arrivals = 0
    private var waiting: CheckedContinuation<Void, Never>?
    init(loader: any FlowRunLedgerLoading) { self.loader = loader }
    func loadRunLedger(runID: String) async throws -> FlowRunLedger {
        let snapshot = try await loader.loadRunLedger(runID: runID)
        arrivals += 1
        if arrivals == 1 {
            await withCheckedContinuation { waiting = $0 }
        } else {
            waiting?.resume(); waiting = nil
        }
        return snapshot
    }
}

private actor ResumePreparationBarrier: FlowRunArtifactPreparing {
    private var calls = 0
    private var waiting: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Int, Never>?
    func prepareArtifacts(runID: String, workspaceID: FlowWorkspaceID) async throws -> [FlowArtifactBinding] {
        calls += 1
        observer?.resume(returning: calls); observer = nil
        await withCheckedContinuation { waiting = $0 }
        return []
    }
    func waitUntilPrepared() async -> Int {
        if calls > 0 { return calls }
        return await withCheckedContinuation { observer = $0 }
    }
    func release() { waiting?.resume(); waiting = nil }
}

private actor LifecycleCounter {
    private(set) var executions = 0
    private(set) var validations = 0
    private var valid = true
    func executed() { executions += 1 }
    func invalidate() { valid = false }
    func validate() -> Bool { validations += 1; return valid }
}

private struct LifecycleExecutor: FlowStageExecutor, FlowStageApprovalValidating {
    let stageID: String
    let toolID = "lifecycle-tool"
    let status: FlowStageStatus
    let counter: LifecycleCounter
    var recordCancellation = false
    var throwsAfterCancellation = false

    func execute(stage: FlowStageDefinition, context: FlowExecutionContext) async throws -> FlowStageResult {
        await counter.executed()
        if recordCancellation {
            _ = try await DefaultFlowRunCancellationRecorder(
                progressStore: FlowRunProgressStore(persistence: context.infrastructure)
            ).requestCancellation(workspaceID: context.workspaceID, runID: context.runID,
                requestedBy: toolID, reason: "Stop before publication.")
        }
        if throwsAfterCancellation { throw FlowRunLedgerPersistenceError.storageFailed("Executor failed after stop.") }
        return FlowStageResult(stageID: stageID, status: status, diagnostics: status == .failed
            ? [FlowDiagnostic(severity: .error, code: "RETRY", message: "Retryable failure.")] : [])
    }

    func validateApproval(_ approval: FlowApprovalRecord, reviewedResult: FlowStageResult,
        context: FlowExecutionContext) async throws -> [FlowDiagnostic] {
        await counter.validate() ? [] : [FlowDiagnostic(severity: .error,
            code: "DOMAIN_CHANGED", message: "Reviewed domain inputs changed.")]
    }
}
