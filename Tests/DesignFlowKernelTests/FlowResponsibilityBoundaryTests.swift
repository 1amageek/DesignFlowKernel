import CircuiteFoundation
import Foundation
import Testing
@testable import DesignFlowKernel

/// Verifies that persisted review documents state conditions and evidence only.
@Suite("Flow responsibility boundary", .timeLimit(.minutes(1)))
struct FlowResponsibilityBoundaryTests {
    @Test("review documents contain no action, command or planning key")
    func documentsContainOnlyFacts() async throws {
        for document in try await makeDocuments() {
            let object = try JSONSerialization.jsonObject(with: document.data)
            let keys = Self.keys(in: object)
            #expect(keys.contains(document.expectedKey), "\(document.name) lacks its evidence")
            let forbidden = keys.filter(Self.isForbidden)
            #expect(forbidden.isEmpty, "\(document.name) contains \(forbidden.sorted())")
        }
    }

    @Test("documents of the previous schema version are rejected")
    func previousVersionsAreRejected() async throws {
        for document in try await makeDocuments() {
            try document.decode(document.data)
            var object = try #require(
                JSONSerialization.jsonObject(with: document.data) as? [String: Any]
            )
            let version = try #require(object["schemaVersion"] as? Int)
            #expect(version == document.version, "\(document.name) has version \(version)")
            object["schemaVersion"] = version - 1
            let previous = try JSONSerialization.data(withJSONObject: object)
            #expect(throws: DecodingError.self, "\(document.name) accepted version \(version - 1)") {
                try document.decode(previous)
            }
        }
    }

    @Test("a pending approval names its stage in the guard verdict")
    func approvalDetectorNamesStages() async throws {
        let root = try FlowRunLedgerSummaryTests().makeTemporaryRoot("boundary-guard")
        defer { FlowRunLedgerSummaryTests().removeTemporaryRoot(root) }
        try await FlowRunLedgerSummaryTests().createBlockedApprovalRun(root: root, runID: "run-1")

        let verdict = try await makeVerdict(root: root)

        let detector = try #require(verdict.triggeredDetectors.first {
            $0.detectorID == "approvalRequired"
        })
        #expect(detector.stageIDs == ["001-drc"])
        #expect(detector.severity == .warning)
        #expect(detector.diagnosticCodes.isEmpty)
        #expect(verdict.status == .needsHumanReview)
    }

    @Test("an approval without a reviewer kind is rejected")
    func reviewerKindIsMandatory() throws {
        let request = FlowGateApprovalRequest(
            workspaceID: try FlowWorkspaceID(rawValue: "workspace"),
            runID: "run-1",
            stageID: "review",
            verdict: .approved,
            reviewer: "reviewer",
            reviewerKind: .agent
        )
        let encoded = try JSONEncoder().encode(request)
        #expect(try JSONDecoder().decode(FlowGateApprovalRequest.self, from: encoded) == request)
        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "reviewerKind")
        let incomplete = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(FlowGateApprovalRequest.self, from: incomplete)
        }
    }

    private struct Document {
        let name: String
        let version: Int
        let expectedKey: String
        let data: Data
        let decode: (Data) throws -> Void

        init<Value: Codable>(_ value: Value, version: Int, expectedKey: String) throws {
            name = String(describing: Value.self)
            self.version = version
            self.expectedKey = expectedKey
            data = try JSONEncoder().encode(value)
            decode = { _ = try JSONDecoder().decode(Value.self, from: $0) }
        }
    }

    private func makeDocuments() async throws -> [Document] {
        let root = try FlowRunLedgerSummaryTests().makeTemporaryRoot("boundary-documents")
        defer { FlowRunLedgerSummaryTests().removeTemporaryRoot(root) }
        try await FlowRunLedgerSummaryTests().createBlockedApprovalRun(root: root, runID: "run-1")
        let workspaceID = try testWorkspaceID(for: root)
        let store = await TestFlowInfrastructure.bound(to: root)
        let ledger = try await store.loadRunLedger(runID: "run-1")
        let verdict = try await makeVerdict(root: root)
        let bundle = try await makeTestReviewBundler(projectRoot: root)
            .makeReviewBundle(runID: "run-1", workspaceID: workspaceID)
        let packet = try await makeTestDecisionPacketBuilder(projectRoot: root)
            .buildDecisionPacket(runID: "run-1", workspaceID: workspaceID).packet
        let ladder = try await makeTestStageArtifactLadderBuilder(projectRoot: root)
            .buildStageArtifactLadder(runID: "run-1", workspaceID: workspaceID).ladder
        let envelope = try await makeTestReleaseEnvelopeBuilder(projectRoot: root)
            .buildReleaseEnvelope(runID: "run-1", workspaceID: workspaceID).envelope
        return [
            try Document(ledger, version: 5, expectedKey: "stages"),
            try Document(bundle.summary, version: 4, expectedKey: "gates"),
            try Document(bundle, version: 4, expectedKey: "itemID"),
            try Document(verdict, version: 3, expectedKey: "detectorID"),
            try Document(packet, version: 4, expectedKey: "completionIssues"),
            try Document(envelope.decisionPacketValidation, version: 3, expectedKey: "completionIssueCount"),
            try Document(ladder, version: 3, expectedKey: "itemID"),
            try Document(envelope, version: 3, expectedKey: "requirementID"),
            try Document(
                FlowEvaluationResult(
                    evaluationID: "evaluation",
                    specID: "spec",
                    status: .rejected,
                    channelResults: [
                        FlowEvaluationChannelResult(channelID: "gain", status: .rejected)
                    ],
                    summary: "Gain is below the supplied criterion."
                ),
                version: 2,
                expectedKey: "channelID"
            ),
            try Document(
                FlowCrossArtifactEvaluation(
                    evaluationID: "cross-artifact",
                    runID: "run-1",
                    status: .rejected,
                    channelResults: [
                        FlowEvaluationChannelResult(channelID: "gain", status: .rejected)
                    ]
                ),
                version: 2,
                expectedKey: "channelID"
            ),
        ]
    }

    private func makeVerdict(root: URL) async throws -> FlowRunGuardVerdict {
        let store = await TestFlowInfrastructure.bound(to: root)
        return try await DefaultFlowRunGuardEvaluator(
            snapshotBuilder: DefaultFlowRunLoopSnapshotBuilder(
                loader: store,
                evidencePersistence: store
            ),
            persistence: store
        ).evaluateRunGuard(
            runID: "run-1",
            workspaceID: try testWorkspaceID(for: root),
            generatedAt: Date(timeIntervalSince1970: 200)
        ).verdict
    }

    private static func isForbidden(_ key: String) -> Bool {
        let name = key.lowercased()
        return [
            "nextaction", "suggested", "requiredaction", "replayaction",
            "command", "planning", "recommend", "repair",
        ].contains { name.contains($0) }
    }

    private static func keys(in value: Any) -> Set<String> {
        if let object = value as? [String: Any] {
            return object.reduce(into: Set(object.keys)) { $0.formUnion(keys(in: $1.value)) }
        }
        if let array = value as? [Any] {
            return array.reduce(into: []) { $0.formUnion(keys(in: $1)) }
        }
        return []
    }
}
