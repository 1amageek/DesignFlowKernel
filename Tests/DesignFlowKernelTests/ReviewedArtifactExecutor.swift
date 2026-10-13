import CircuiteFoundation
import Foundation
import DesignFlowKernel

actor ReviewedArtifactExecutor: FlowStageExecutor {
    nonisolated let stageID = "review"
    nonisolated let toolID = "reviewed-artifact-tool"
    private(set) var executions = 0

    func execute(stage: FlowStageDefinition, context: FlowExecutionContext) async throws -> FlowStageResult {
        executions += 1
        let binding = try await context.infrastructure.persistArtifact(
            content: Data("{\"measuredValue\":3.25}".utf8), logicalID: "native-review-packet",
            relativePath: ArtifactRelativePath(segments: ["runs", context.runID, "review-packet.json"]),
            descriptor: ArtifactDescriptor(role: .output, kind: .report, format: .json),
            runID: context.runID, mode: .immutable)
        return FlowStageResult(stageID: stageID, status: .succeeded, artifacts: [binding])
    }
}
