import CircuiteFoundation
import Foundation

/// Retains reviewed evidence and atomically appends an immutable approval
/// artifact, approval record, and action bound to that evidence.
public protocol FlowRunApprovalArtifactPersisting: FlowRunActionArtifactPersisting {
    func loadArtifactContent(for artifact: FlowArtifactBinding) async throws -> Data

    @discardableResult
    func appendApprovalArtifact(
        content: Data,
        logicalID: String,
        relativePath: ArtifactRelativePath,
        descriptor: ArtifactDescriptor,
        producer: ProducerIdentity?,
        approval: FlowApprovalRecord,
        action: FlowRunActionRecord
    ) async throws -> FlowRunLedger

    /// Atomically revises only the exact active rejected decision for unchanged
    /// reviewed evidence. Preserve old immutable decision bytes and actions in
    /// history, replace the active record, and publish the new history artifact,
    /// action and derived active projection in one durable transaction.
    /// Compare revision and previous approval and attest all retained/new bytes.
    /// A load followed by save does not satisfy this contract.
    @discardableResult
    func reviseRejectedApprovalArtifact(
        content: Data,
        logicalID: String,
        relativePath: ArtifactRelativePath,
        descriptor: ArtifactDescriptor,
        producer: ProducerIdentity?,
        approval: FlowApprovalRecord,
        action: FlowRunActionRecord,
        expectedRevision: Int,
        previousApproval: FlowApprovalRecord
    ) async throws -> FlowRunLedger
}
