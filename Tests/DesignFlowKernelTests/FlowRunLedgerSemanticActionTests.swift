import Foundation
import Testing
import ToolQualification
import DesignFlowKernel

extension FlowRunLedgerSummaryTests {
@Test func inspectorEmitsSummary() async throws {
    let root = try makeTemporaryRoot("agent-summary-cli")
    defer { removeTemporaryRoot(root) }

    _ = try await makeTestOrchestrator(projectRoot: root).run(
        request: FlowOperationRequest(
            workspaceID: try testWorkspaceID(for: root),
            runID: "run-1",
            intent: "Run preflight",
            stages: [
                FlowStageDefinition(stageID: "001-preflight", displayName: "Preflight"),
            ]
        ),
        toolRegistry: ToolRegistry(),
        healthResults: [:],
        executors: [
            SummaryStageExecutor(stageID: "001-preflight", toolID: "preflight-tool", status: .succeeded),
        ]
    )

    let summary = try await makeTestLedgerInspector(projectRoot: root).inspectRun(
        runID: "run-1",
        workspaceID: try testWorkspaceID(for: root)
    )

    #expect(summary.runID == "run-1")
    #expect(summary.status == .succeeded)
    #expect(summary.stages.map(\.stageID) == ["001-preflight"])
    #expect(summary.stages.map(\.status) == [.succeeded])

    let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
        runID: "run-1",
        workspaceID: try testWorkspaceID(for: root)
    )
    #expect(bundle.reviewItems.isEmpty)
}

@Test func flowRunLedgerSummaryRejectsIncompleteCurrentSchema() throws {
    let payload = Data("""
    {"schemaVersion":1,"runID":"run-1","status":"succeeded","runDirectoryPath":"/tmp/run-1","stages":[],"actionCount":0,"approvalCount":0,"diagnostics":[],"nextActions":[]}
    """.utf8)

    #expect(throws: DecodingError.self) {
        _ = try JSONDecoder().decode(FlowRunLedgerSummary.self, from: payload)
    }
}

@Test func reviewBundlerEmitsReviewBundle() async throws {
    let root = try makeTemporaryRoot("agent-review-cli")
    defer { removeTemporaryRoot(root) }
    try await createBlockedApprovalRun(root: root, runID: "run-1")

    let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
        runID: "run-1",
        workspaceID: try testWorkspaceID(for: root)
    )

    #expect(bundle.runID == "run-1")
    #expect(bundle.reviewItems.contains {
        $0.kind == .approvalGate && $0.status == .needsReview
    })
    #expect(bundle.artifacts.contains {
        $0.purpose == .runManifest
    })
}

}
