import CircuiteFoundation
import Foundation

public struct FlowRunGuardVerdict: Sendable, Hashable, Codable {
    public enum Status: String, Sendable, Hashable, Codable {
        case `continue`
        case needsHumanReview
        case blocked
        case cancelled
    }

    public struct DetectorResult: Sendable, Hashable, Codable {
        public var detectorID: String
        public var severity: FlowRunGuardSeverity
        public var reason: String
        public var actionIDs: [String]
        /// The stages that triggered the detector.
        public var stageIDs: [String]
        public var artifactIDs: [String]
        public var diagnosticCodes: [String]

        public init(
            detectorID: String,
            severity: FlowRunGuardSeverity,
            reason: String,
            actionIDs: [String] = [],
            stageIDs: [String] = [],
            artifactIDs: [String] = [],
            diagnosticCodes: [String] = []
        ) {
            self.detectorID = detectorID
            self.severity = severity
            self.reason = reason
            self.actionIDs = actionIDs
            self.stageIDs = stageIDs
            self.artifactIDs = artifactIDs
            self.diagnosticCodes = diagnosticCodes
        }
    }

    @FlowSchemaVersion3 public var schemaVersion: Int
    public var verdictID: String
    public var runID: String
    public var profileID: String
    public var snapshotID: String
    public var status: Status
    public var generatedAt: Date
    public var triggeredDetectors: [DetectorResult]
    /// Canonical artifacts used as evidence for this verdict.
    public var artifactReferences: [ArtifactReference]

    public init(
        schemaVersion: Int = 3,
        verdictID: String,
        runID: String,
        profileID: String,
        snapshotID: String,
        status: Status,
        generatedAt: Date = Date(),
        triggeredDetectors: [DetectorResult] = [],
        artifactReferences: [ArtifactReference] = []
    ) {
        self.schemaVersion = schemaVersion
        self.verdictID = verdictID
        self.runID = runID
        self.profileID = profileID
        self.snapshotID = snapshotID
        self.status = status
        self.generatedAt = generatedAt
        self.triggeredDetectors = triggeredDetectors
        self.artifactReferences = artifactReferences
    }
}
