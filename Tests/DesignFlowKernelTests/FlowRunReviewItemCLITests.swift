import Foundation
import Testing
import ToolQualification
import DesignFlowKernel

extension FlowRunLedgerSummaryTests {
@Test func reviewBundlerIdentifiesArtifactCoverageCondition() async throws {
    let root = try makeTemporaryRoot("agent-review-artifact-coverage-cli")
    defer { removeTemporaryRoot(root) }
    try await createArtifactCoverageFailureRun(root: root, runID: "run-1")

    let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
        runID: "run-1",
        workspaceID: try testWorkspaceID(for: root)
    )

    #expect(bundle.reviewItems.contains {
        $0.kind == .artifactCoverage
            && $0.itemID == "001-drc-artifact-coverage-drc-artifacts"
    })
}

}
