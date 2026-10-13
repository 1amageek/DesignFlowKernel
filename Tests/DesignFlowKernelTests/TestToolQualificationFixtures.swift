import CircuiteFoundation
import CircuiteFoundationCrypto
import Foundation
import ToolQualification
@testable import DesignFlowKernel

enum TestToolQualificationFixtures {
    private struct EvidenceFixture: Sendable {
        let evidence: ToolEvidence
        let binding: FlowArtifactBinding
        let data: Data
    }

    private static let checkedAt = Date(timeIntervalSince1970: 1_784_000_000)

    static func qualificationRecord(
        for descriptor: ToolDescriptor,
        projectRoot: URL,
        corpusEvidenceID: String = "corpus-1"
    ) async throws -> ToolQualificationRecord {
        let issuer = try qualificationIssuer(toolID: descriptor.toolID)
        let smoke = try smokeFixture(toolID: descriptor.toolID, issuer: issuer)
        let corpus = try corpusFixture(
            toolID: descriptor.toolID,
            evidenceID: corpusEvidenceID,
            issuer: issuer
        )
        let health = try healthFixture(toolID: descriptor.toolID, issuer: issuer)
        let fixtures = [smoke, corpus, health]

        let infrastructure = await TestFlowInfrastructure.bound(to: projectRoot)
        for fixture in fixtures {
            let url = projectRoot
                .appending(path: ".xcircuite", directoryHint: .isDirectory)
                .appending(path: try fixture.binding.requireLocalRelativePath().stringValue)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try fixture.data.write(to: url, options: .atomic)
            await infrastructure.registerArtifactBinding(fixture.binding)
        }
        for name in ["input", "output", "health-output", "tool-executable", "metric-domain", "metric-definition", "metric-requirement", "metric-criterion", "metric-policy", "primary-original"] {
            let binding = try supportingArtifact(
                toolID: descriptor.toolID,
                name: name,
                producer: issuer
            )
            let url = projectRoot
                .appending(path: ".xcircuite", directoryHint: .isDirectory)
                .appending(path: try binding.requireLocalRelativePath().stringValue)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try supportingData(toolID: descriptor.toolID, name: name, producer: issuer).write(to: url, options: .atomic)
            await infrastructure.registerArtifactBinding(binding)
        }

        var qualifiedDescriptor = descriptor
        qualifiedDescriptor.trustProfile.level = .smokeChecked
        qualifiedDescriptor.trustProfile.evidence = [smoke.evidence]
        let healthResult = ToolHealthCheckResult(
            toolID: descriptor.toolID,
            status: .passed,
            evidence: [health.evidence, corpus.evidence]
        )
        let record = try await DefaultToolQualificationRecordIssuer().issue(
            recordID: "\(descriptor.toolID)-test-qualification-record",
            descriptor: qualifiedDescriptor,
            health: healthResult,
            issuer: try ProducerIdentity(
                kind: .engine,
                identifier: "design-flow-kernel-test-qualification",
                version: "1"
            ),
            reading: infrastructure,
            issuedAt: checkedAt
        )
        let recordURL = projectRoot.appending(
            path: ".xcircuite/qualification/test-fixtures/\(descriptor.toolID)-record.json"
        )
        try FileManager.default.createDirectory(
            at: recordURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try record.canonicalData().write(to: recordURL, options: .atomic)
        return record
    }

    private static func smokeFixture(
        toolID: String,
        issuer: ProducerIdentity
    ) throws -> EvidenceFixture {
        let result = ToolSmokeQualificationResult(
            resultID: "\(toolID)-smoke",
            qualificationID: "\(toolID)-qualification",
            toolID: toolID,
            issuer: issuer,
            inputArtifacts: [try supportingArtifact(
                toolID: toolID,
                name: "input",
                producer: issuer
            ).reference],
            outputArtifacts: [try supportingArtifact(
                toolID: toolID,
                name: "output",
                producer: issuer
            ).reference],
            checkedAt: checkedAt
        )
        return try evidenceFixture(
            evidenceID: result.resultID,
            toolID: toolID,
            kind: .smoke,
            data: result.canonicalData(),
            producer: issuer
        )
    }

    private static func corpusFixture(
        toolID: String,
        evidenceID: String,
        issuer: ProducerIdentity
    ) throws -> EvidenceFixture {
        let original = try supportingArtifact(toolID: toolID, name: "primary-original", producer: issuer).reference
        let result = ToolCorpusQualificationResult(
            resultID: evidenceID,
            qualificationID: "\(toolID)-qualification",
            toolID: toolID,
            scope: try qualificationScope(toolID: toolID),
            issuer: issuer,
            inputArtifacts: try ["input", "metric-domain", "metric-definition", "metric-requirement", "metric-criterion", "metric-policy"].map {
                try supportingArtifact(toolID: toolID, name: $0, producer: issuer).reference
            },
            outputArtifacts: [try supportingArtifact(
                toolID: toolID,
                name: "output",
                producer: issuer
            ).reference, original],
            cases: [ToolQualificationCaseOutcome(
                caseID: "fixture-case",
                originalExecutionArtifact: original,
                coverageTags: ["fixture"],
                comparisons: [ToolQualificationMetricComparison(
                    metricID: "pass",
                    observed: 1,
                    expected: 1,
                    criterionArtifact: try supportingArtifact(toolID: toolID, name: "metric-criterion", producer: issuer).reference
                )]
            )],
            checkedAt: checkedAt
        )
        return try evidenceFixture(
            evidenceID: evidenceID,
            toolID: toolID,
            kind: .corpus,
            data: result.canonicalData(),
            producer: issuer
        )
    }

    private static func healthFixture(
        toolID: String,
        issuer: ProducerIdentity
    ) throws -> EvidenceFixture {
        let result = ToolHealthQualificationResult(
            resultID: "\(toolID)-health-check",
            qualificationID: "\(toolID)-qualification",
            toolID: toolID,
            scope: try qualificationScope(toolID: toolID),
            issuer: issuer,
            inputArtifacts: [try supportingArtifact(
                toolID: toolID,
                name: "input",
                producer: issuer
            ).reference],
            outputArtifacts: [try supportingArtifact(
                toolID: toolID,
                name: "health-output",
                producer: issuer
            ).reference],
            checkedAt: checkedAt
        )
        return try evidenceFixture(
            evidenceID: result.resultID,
            toolID: toolID,
            kind: .healthCheck,
            data: result.canonicalData(),
            producer: issuer
        )
    }

    private static func evidenceFixture(
        evidenceID: String,
        toolID: String,
        kind: ToolEvidenceKind,
        data: Data,
        producer: ProducerIdentity
    ) throws -> EvidenceFixture {
        let reference = try ArtifactReference(
            digest: SHA256ContentDigester().digest(data: data),
            byteCount: UInt64(data.count),
            descriptor: ArtifactDescriptor(
                role: .output,
                kind: .evidence,
                format: .json
            )
        )
        let binding = try FlowArtifactBinding(
            logicalID: "\(toolID)-\(kind.rawValue)-evidence",
            reference: reference,
            availability: .local(
                artifactID: reference.id,
                rootID: ArtifactRootID(rawValue: "test-workspace"),
                relativePath: FlowArtifactPath.relative(
                    "qualification/test-fixtures/\(toolID)-\(kind.rawValue).json"
                )
            ),
            producer: producer
        )
        return EvidenceFixture(
            evidence: ToolEvidence(
                evidenceID: evidenceID,
                kind: kind,
                artifact: reference,
                checkedAt: checkedAt
            ),
            binding: binding,
            data: data
        )
    }

    private static func supportingArtifact(
        toolID: String,
        name: String,
        producer: ProducerIdentity
    ) throws -> FlowArtifactBinding {
        let data = try supportingData(toolID: toolID, name: name, producer: producer)
        let reference = try ArtifactReference(
            digest: SHA256ContentDigester().digest(data: data),
            byteCount: UInt64(data.count),
            descriptor: ArtifactDescriptor(
                role: .output,
                kind: .evidence,
                format: .json
            )
        )
        return try FlowArtifactBinding(
            logicalID: "\(toolID)-\(name)",
            reference: reference,
            availability: .local(
                artifactID: reference.id,
                rootID: ArtifactRootID(rawValue: "test-workspace"),
                relativePath: FlowArtifactPath.relative(
                    "qualification/test-fixtures/\(toolID)-\(name).json"
                )
            ),
            producer: name == "primary-original"
                ? ProducerIdentity(kind: .engine, identifier: toolID, version: "1.0.0")
                : producer
        )
    }

    private static func supportingData(toolID: String, name: String, producer: ProducerIdentity) throws -> Data {
        if name == "metric-definition" {
            return try ToolQualificationMetricDefinition(metricID: "pass", unitID: "dimensionless",
                extractionID: "fixture-completion", domainArtifact: supportingArtifact(
                    toolID: toolID, name: "metric-domain", producer: producer).reference).canonicalData()
        }
        if name == "metric-criterion" {
            return try ToolQualificationMetricCriterion(purpose: .circuitRequirement,
                metricDefinitionArtifact: supportingArtifact(toolID: toolID, name: "metric-definition", producer: producer).reference,
                requirementArtifact: supportingArtifact(toolID: toolID, name: "metric-requirement", producer: producer).reference,
                referenceValue: 1, comparisonRule: .absolute(maximumError: 0)).canonicalData()
        }
        if name == "metric-policy" {
            return try ToolQualificationAssessmentPolicy(policyID: "independent-fixture-policy",
                requirements: [ToolQualificationMetricRequirement(caseID: "fixture-case", metricID: "pass",
                    inputArtifacts: [supportingArtifact(toolID: toolID, name: "input", producer: producer).reference],
                    phaseIDs: ["fixture"],
                    metricDefinitionArtifact: supportingArtifact(toolID: toolID, name: "metric-definition", producer: producer).reference,
                    applicability: .primaryOnly,
                    primaryCriterionArtifact: supportingArtifact(toolID: toolID, name: "metric-criterion", producer: producer).reference)]).canonicalData()
        }
        guard name == "primary-original" else { return Data("\(toolID):\(name)".utf8) }
        // This model-free protocol fixture supplies no device-model coverage.
        return try ToolQualificationCaseExecution(caseID: "fixture-case", executionID: "\(toolID)-primary",
            producer: ProducerIdentity(kind: .engine, identifier: toolID, version: "1.0.0"),
            executableArtifact: supportingArtifact(toolID: toolID, name: "tool-executable", producer: producer).reference,
            inputArtifacts: [supportingArtifact(toolID: toolID, name: "input", producer: producer).reference],
            phaseIDs: ["fixture"], metricPhaseIDs: ["pass": ["fixture"]],
            metricDefinitionArtifacts: ["pass": supportingArtifact(toolID: toolID, name: "metric-definition", producer: producer).reference],
            modelReceiptArtifacts: [], observedMetrics: ["pass": 1]).canonicalData()
    }

    private static func qualificationIssuer(toolID: String) throws -> ProducerIdentity {
        try ProducerIdentity(
            kind: .engine,
            identifier: "\(toolID)-qualification-fixture",
            version: "1"
        )
    }

    private static func qualificationScope(toolID: String) throws -> ToolQualificationScope {
        ToolQualificationScope(
            implementationID: toolID,
            toolVersion: "1.0.0",
            binaryDigest: try supportingArtifact(toolID: toolID, name: "tool-executable",
                producer: qualificationIssuer(toolID: toolID)).reference.digest.hexadecimalValue,
            algorithmVersion: "fixture-v1",
            processProfileID: "fixture-process",
            processProfileDigest: String(repeating: "2", count: 64),
            deckDigest: String(repeating: "3", count: 64),
            pdkID: "fixture-pdk",
            pdkDigest: String(repeating: "4", count: 64),
            oracle: ToolOracleQualificationScope(
                implementationID: "\(toolID)-oracle-tool",
                version: "1",
                binaryDigest: String(repeating: "5", count: 64)
            ),
            assessmentPolicyArtifact: try supportingArtifact(toolID: toolID, name: "metric-policy",
                producer: qualificationIssuer(toolID: toolID)).reference
        )
    }
}
