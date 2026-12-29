import CircuiteFoundation
import DesignFlowKernel
import Foundation
import Testing
import ToolQualification

private func reviewAvailabilityPath(_ projectRelativePath: String) -> String {
    let normalizedPath = projectRelativePath.hasPrefix(".xcircuite/")
        ? String(projectRelativePath.dropFirst(".xcircuite/".count))
        : projectRelativePath
    return "local:test-workspace/\(normalizedPath)"
}

extension FlowRunLedgerSummaryTests {
@Test func reviewArtifactPurposeRejectsInvalidTokens() {
    #expect(FlowRunReviewArtifactPurpose(rawValue: "") == nil)
    #expect(FlowRunReviewArtifactPurpose(rawValue: " stage-summary") == nil)
    #expect(FlowRunReviewArtifactPurpose(rawValue: "stage/summary") == nil)
    #expect(throws: FlowIdentifierValidationError.self) {
        try FlowRunReviewArtifactPurpose(validatingRawValue: "stage\nsummary")
    }
}

@Test func reviewArtifactUsesCanonicalFoundationReferenceSchema() throws {
    let artifact = try makeTestReviewArtifact(
        purpose: .stageSummary,
        artifactID: "drc-summary",
        stageID: "001-drc",
        path: "runs/run-1/stages/001-drc/drc-summary.json",
        kind: .report,
        format: .json,
        sha256: String(repeating: "a", count: 64),
        byteCount: 42,
        integrity: FlowRunReviewArtifactIntegrity(
            status: .verified,
            expectedSHA256: String(repeating: "a", count: 64),
            actualSHA256: String(repeating: "a", count: 64),
            expectedByteCount: 42,
            actualByteCount: 42,
            message: "Verified test artifact."
        )
    )

    let encoded = try JSONEncoder().encode(artifact)
    let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    #expect(object["binding"] != nil)
    #expect(object["purpose"] as? String == "stage-summary")
    #expect(object["stageID"] as? String == "001-drc")
    #expect(object["integrity"] != nil)
    for removedKey in ["reference", "role", "artifactID", "path", "kind", "format", "sha256", "byteCount"] {
        #expect(object[removedKey] == nil)
    }

    let decoded = try JSONDecoder().decode(FlowRunReviewArtifact.self, from: encoded)
    #expect(decoded == artifact)

    let scalarProjection = Data(
        #"{"role":"stage-summary","artifactID":"drc-summary","stageID":"001-drc","path":"runs/run-1/drc-summary.json","kind":"report","format":"json","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","byteCount":42}"#.utf8
    )
    #expect(throws: DecodingError.self) {
        try JSONDecoder().decode(FlowRunReviewArtifact.self, from: scalarProjection)
    }
}

@Test func reviewBundlerCreatesHumanAndAgentReviewContract() async throws {
    let root = try makeTemporaryRoot("agent-review-bundle")
    defer { removeTemporaryRoot(root) }
    let summaryPath = ".xcircuite/runs/run-1/stages/001-drc/raw/drc-summary.json"
    let summaryPayload = Data(#"{"artifactID":"drc-summary"}"#.utf8)

    try await createBlockedApprovalRun(
        root: root,
        runID: "run-1",
        artifacts: [
            TestArtifactReference(
                artifactID: "drc-summary",
                path: summaryPath,
                kind: .report,
                format: .json
            ),
        ],
        artifactPayloads: [summaryPath: summaryPayload]
    )
    try await TestFlowInfrastructure.bound(to: root).writeDesignDiff(
        DesignDiff(
            runID: "run-1",
            title: "DRC repair proposal",
            actor: "agent-1",
            changes: [
                DesignDiffChange(
                    changeID: "change-1",
                    domain: .layout,
                    operation: .replace,
                    path: "/cells/INV/layout/shapes/met1/rail",
                    before: .object(["width": .number(0.14)]),
                    after: .object(["width": .number(0.20)]),
                    summary: "Widen the met1 rail before approval."
                ),
            ]
        ),
        inProjectAt: root
    )

    let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
        runID: "run-1",
        workspaceID: try testWorkspaceID(for: root)
    )

    #expect(bundle.schemaVersion == 4)
    #expect(bundle.runID == "run-1")
    #expect(bundle.status == .blocked)
    #expect(bundle.reviewItems.contains {
        $0.kind == .designDiff
            && $0.status == .needsReview
            && $0.artifactPaths == [reviewAvailabilityPath(".xcircuite/runs/run-1/design-diff.json")]
    })
    #expect(bundle.reviewItems.contains {
        $0.kind == .approvalGate
            && $0.status == .needsReview
            && $0.stageID == "001-drc"
            && $0.diagnosticCodes.contains("APPROVAL_PENDING")
            && $0.artifactPaths.contains(reviewAvailabilityPath(".xcircuite/runs/run-1/stages/001-drc/raw/drc-summary.json"))
    })
    #expect(bundle.artifacts.contains {
        $0.purpose == .toolchain
            && $0.binding.availabilityDescription == reviewAvailabilityPath(".xcircuite/runs/run-1/toolchain.json")
    })
    #expect(bundle.artifacts.contains {
        $0.purpose == .stageResult
            && $0.stageID == "001-drc"
            && $0.binding.availabilityDescription == reviewAvailabilityPath(".xcircuite/runs/run-1/stages/001-drc/result.json")
    })
    let summaryArtifact = try #require(bundle.artifacts.first {
        $0.purpose == .stageSummary
            && $0.binding.logicalID == "drc-summary"
            && $0.stageID == "001-drc"
            && $0.binding.availabilityDescription == reviewAvailabilityPath(summaryPath)
    })
    let expectedSummaryDigest = try TestContentDigester().sha256(data: summaryPayload)
    #expect(summaryArtifact.reference.digest.hexadecimalValue == expectedSummaryDigest)
    #expect(summaryArtifact.reference.byteCount == UInt64(summaryPayload.count))
    #expect(summaryArtifact.integrity?.status == .verified)
    #expect(summaryArtifact.integrity?.expectedSHA256 == expectedSummaryDigest)
    #expect(summaryArtifact.integrity?.actualSHA256 == expectedSummaryDigest)
    #expect(summaryArtifact.integrity?.expectedByteCount == UInt64(summaryPayload.count))
    #expect(summaryArtifact.integrity?.actualByteCount == UInt64(summaryPayload.count))
    #expect(bundle.coverageRefs?.contains {
        $0.domain == "diff"
            && $0.path == reviewAvailabilityPath(".xcircuite/runs/run-1/design-diff.json")
            && $0.reviewItemIDs == ["design-diff-proposed"]
    } == true)
    #expect(bundle.coverageRefs?.contains {
        $0.domain == "drc"
            && $0.path == reviewAvailabilityPath(summaryPath)
            && $0.reviewItemIDs.contains("001-drc-approval-pending")
    } == true)
    #expect(bundle.coverageRefs?.contains {
        $0.domain == "integrity"
            && $0.path == reviewAvailabilityPath(summaryPath)
            && $0.integrityStatus == .verified
    } == true)
}

@Test func reviewBundlerTreatsCallerPlanningFilesAsOrdinaryArtifacts() async throws {
    let root = try makeTemporaryRoot("agent-review-caller-file")
    defer { removeTemporaryRoot(root) }
    try await createBlockedApprovalRun(root: root, runID: "run-1")
    let bundler = await makeTestReviewBundler(projectRoot: root)
    let workspaceID = try testWorkspaceID(for: root)
    let before = try await bundler.makeReviewBundle(runID: "run-1", workspaceID: workspaceID)
    let payloads = [
        "planning-plan-verification": #"{"correctnessGateResults":[{"gateID":"g","status":"failed","summary":"s","diagnostics":[],"nextActions":["repair"]}]}"#,
        "planning-problem": #"{"problemID":"problem-1"}"#,
        "planning-rejected-plans": #"{"rejectionID":"rejection-1"}"#,
    ]
    for (artifactID, payload) in payloads {
        try await writeRunArtifact(
            Data(payload.utf8),
            path: ".xcircuite/runs/run-1/planning/\(artifactID).json",
            artifactID: artifactID,
            root: root,
            runID: "run-1"
        )
    }

    let after = try await bundler.makeReviewBundle(runID: "run-1", workspaceID: workspaceID)

    #expect(after.reviewItems.map(\.itemID) == before.reviewItems.map(\.itemID))
    for artifactID in payloads.keys {
        let artifact = try #require(after.artifacts.first { $0.binding.logicalID == artifactID })
        #expect(artifact.purpose == .runArtifact)
        #expect(artifact.integrity?.status == .verified)
        #expect(after.coverageRefs?.contains {
            $0.artifactID == artifactID && $0.domain == "artifact"
        } == true)
    }
}

@Test func reviewBundlerProjectsRetainedCIHistoryForHumanAndAgentReview() async throws {
    let root = try makeTemporaryRoot("agent-review-retained-history")
    defer { removeTemporaryRoot(root) }
    let runID = "run-1"
    let dashboardPath = ".xcircuite/runs/\(runID)/retention/signoff-history-dashboard.json"
    let historyPath = ".xcircuite/runs/\(runID)/retention/signoff-history.jsonl"
    let retentionIndexPath = ".xcircuite/runs/\(runID)/retention/signoff-retention-index.json"
    let indexReviewPath = ".xcircuite/runs/\(runID)/retention/retention-index-review.json"
    let budgetPath = ".xcircuite/runs/\(runID)/retention/retained-ci-regression-budget.json"
    let releaseEnvelopePath = ".xcircuite/runs/\(runID)/qualification/release-envelope.json"

    try await createBlockedApprovalRun(root: root, runID: runID)
    try await writeRunArtifact(
        Data(#"{"schemaVersion":1,"status":"passed","kind":"signoff-qualification-ci-history-dashboard","actionItems":[],"entries":[{"status":"passed"}]}"#.utf8),
        path: dashboardPath,
        artifactID: "signoff-qualification-ci-history-dashboard",
        root: root,
        runID: runID
    )
    try await writeRunArtifact(
        Data(#"{"schemaVersion":1,"status":"passed"}"#.utf8),
        path: historyPath,
        artifactID: "signoff-qualification-ci-history",
        root: root,
        runID: runID
    )
    try await writeRunArtifact(
        Data(#"{"schemaVersion":1,"status":"passed","artifactRefs":[]}"#.utf8),
        path: retentionIndexPath,
        artifactID: "signoff-qualification-ci-retention-index",
        root: root,
        runID: runID
    )
    try await writeRunArtifact(
        Data(#"{"schemaVersion":1,"status":"needsReview","actionItems":[{"code":"retention_index_review_dashboard_ref_byte_count_mismatch","nextAction":"refresh-retention-index"}]}"#.utf8),
        path: indexReviewPath,
        artifactID: "ci-retention-index-review",
        root: root,
        runID: runID
    )
    try await writeRunArtifact(
        Data(#"{"schemaVersion":1,"status":"failed","failures":[{"code":"retained_ci_regression_budget_evidence_stale"}],"actionItems":[{"code":"retained_ci_regression_budget_refresh_history"}]}"#.utf8),
        path: budgetPath,
        artifactID: "retained-ci-regression-budget",
        root: root,
        runID: runID
    )
    try await writeRunArtifact(
        Data(#"{"schemaVersion":1,"status":"blocked","requirements":[{"requirementID":"retained-corpus-history","required":true,"status":"blocked","diagnosticCodes":["release-envelope-corpus-history-stale"]}],"diagnostics":[{"code":"release-envelope-corpus-history-stale","severity":"error"}]}"#.utf8),
        path: releaseEnvelopePath,
        artifactID: "qualification-release-envelope",
        root: root,
        runID: runID
    )

    let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
        runID: runID,
        workspaceID: try testWorkspaceID(for: root)
    )

    #expect(bundle.artifacts.contains {
        $0.purpose == .retainedHistoryDashboard
            && $0.binding.logicalID == "signoff-qualification-ci-history-dashboard"
            && $0.integrity?.status == .verified
    })
    #expect(bundle.artifacts.contains { $0.purpose == .retainedHistory && $0.binding.availabilityDescription == reviewAvailabilityPath(historyPath) })
    #expect(bundle.artifacts.contains { $0.purpose == .retentionIndex && $0.binding.availabilityDescription == reviewAvailabilityPath(retentionIndexPath) })
    #expect(bundle.artifacts.contains { $0.purpose == .retentionIndexReview && $0.binding.availabilityDescription == reviewAvailabilityPath(indexReviewPath) })
    #expect(bundle.artifacts.contains { $0.purpose == .retainedCIRegressionBudget && $0.binding.availabilityDescription == reviewAvailabilityPath(budgetPath) })
    #expect(bundle.artifacts.contains { $0.purpose == .releaseEnvelope && $0.binding.availabilityDescription == reviewAvailabilityPath(releaseEnvelopePath) })
    let item = try #require(bundle.reviewItems.first {
        $0.kind == .retainedHistory && $0.itemID == "retained-history"
    })
    #expect(item.status == .failed)
    #expect(item.severity == .error)
    #expect(item.artifactPaths == [
        releaseEnvelopePath,
        budgetPath,
        historyPath,
        dashboardPath,
        retentionIndexPath,
        indexReviewPath,
    ].map(reviewAvailabilityPath).sorted())
    #expect(item.diagnosticCodes.contains("retention_index_review_dashboard_ref_byte_count_mismatch"))
    #expect(item.diagnosticCodes.contains("retained_ci_regression_budget_evidence_stale"))
    #expect(item.diagnosticCodes.contains("release-envelope-corpus-history-stale"))
    #expect(item.diagnosticCodes.contains("release-gate-requirement-blocked:retained-corpus-history"))
    #expect(bundle.coverageRefs?.contains {
        $0.domain == "retained-history"
            && $0.role == "retained-ci-regression-budget"
            && $0.path == reviewAvailabilityPath(budgetPath)
            && $0.reviewItemIDs == ["retained-history"]
    } == true)
    #expect(bundle.coverageRefs?.contains {
        $0.domain == "release-gate"
            && $0.role == "release-envelope"
            && $0.path == reviewAvailabilityPath(releaseEnvelopePath)
            && $0.reviewItemIDs == ["retained-history"]
    } == true)
}

@Test func reviewBundlerReportsMissingStageArtifactIntegrity() async throws {
    let root = try makeTemporaryRoot("agent-review-missing-artifact")
    defer { removeTemporaryRoot(root) }
    let summaryPath = ".xcircuite/runs/run-1/stages/001-drc/raw/drc-summary.json"

    try await createBlockedApprovalRun(
        root: root,
        runID: "run-1",
        artifacts: [
            TestArtifactReference(
                artifactID: "drc-summary",
                path: summaryPath,
                kind: .report,
                format: .json,
                sha256: String(repeating: "a", count: 64)
            ),
        ],
        artifactPayloads: [summaryPath: Data(#"{"status":"passed"}"#.utf8)]
    )
    try FileManager.default.removeItem(at: root.appending(path: summaryPath))

    let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
        runID: "run-1",
        workspaceID: try testWorkspaceID(for: root)
    )

    let summaryArtifact = try #require(bundle.artifacts.first {
        $0.purpose == .stageSummary
            && $0.binding.logicalID == "drc-summary"
            && $0.binding.availabilityDescription == reviewAvailabilityPath(summaryPath)
    })
    #expect(summaryArtifact.integrity?.status == .missingArtifact)
    #expect(bundle.reviewItems.contains {
        $0.kind == .artifactIntegrity
            && $0.status == .failed
            && $0.severity == .error
            && $0.stageID == "001-drc"
            && $0.artifactPaths == [reviewAvailabilityPath(summaryPath)]
    })
}

@Test func reviewBundlerReportsByteCountMismatchStageArtifactIntegrity() async throws {
    let root = try makeTemporaryRoot("agent-review-byte-mismatch")
    defer { removeTemporaryRoot(root) }
    let summaryPath = ".xcircuite/runs/run-1/stages/001-drc/raw/drc-summary.json"
    let summaryPayload = Data(#"{"artifactID":"drc-summary"}"#.utf8)

    try await createBlockedApprovalRun(
        root: root,
        runID: "run-1",
        artifacts: [
            TestArtifactReference(
                artifactID: "drc-summary",
                path: summaryPath,
                kind: .report,
                format: .json
            ),
        ],
        artifactPayloads: [summaryPath: summaryPayload]
    )
    var result = try await TestFlowInfrastructure.bound(to: root).readJSON(
        FlowStageResult.self,
        from: root.appending(path: ".xcircuite/runs/run-1/stages/001-drc/result.json")
    )
    let artifactIndex = try #require(result.artifacts.firstIndex {
        $0.logicalID == "drc-summary"
            && $0.availabilityDescription == reviewAvailabilityPath(summaryPath)
    })
    let originalArtifact = result.artifacts[artifactIndex]
    let mismatchedReference = try ArtifactReference(
        digest: originalArtifact.reference.digest,
        byteCount: 1,
        descriptor: originalArtifact.descriptor
    )
    result.artifacts[artifactIndex] = try FlowArtifactBinding(
        logicalID: originalArtifact.logicalID,
        reference: mismatchedReference,
        availability: .local(
            artifactID: mismatchedReference.id,
            rootID: originalArtifact.requireLocalRootID(),
            relativePath: originalArtifact.requireLocalRelativePath()
        ),
        producer: originalArtifact.producer
    )
    try await TestFlowInfrastructure.bound(to: root).writeJSON(
        result,
        to: root.appending(path: ".xcircuite/runs/run-1/stages/001-drc/result.json"),
        forProjectAt: root
    )

    let summaryData = try Data(contentsOf: root.appending(path: summaryPath))
    #expect(summaryData == summaryPayload)
    let reloadedLedger = try await TestFlowInfrastructure.bound(to: root).loadRunLedger(runID: "run-1")
    let reloadedMatches = reloadedLedger.stages.first?.artifacts.filter {
        $0.logicalID == "drc-summary"
            && $0.availabilityDescription == reviewAvailabilityPath(summaryPath)
    } ?? []
    #expect(reloadedMatches.count == 1)
    let reloadedReference = try #require(reloadedMatches.first)
    #expect(reloadedReference.reference.byteCount == 1)
    let directIntegrity = await TestFlowInfrastructure.bound(to: root).verifyArtifact(reloadedReference)
    #expect(directIntegrity.issues.first?.code == .byteCountMismatch)
    #expect(directIntegrity.issues.first?.actualByteCount == UInt64(summaryPayload.count))

    let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
        runID: "run-1",
        workspaceID: try testWorkspaceID(for: root)
    )

    let summaryArtifact = try #require(bundle.artifacts.first {
        $0.purpose == .stageSummary
            && $0.binding.logicalID == "drc-summary"
            && $0.binding.availabilityDescription == reviewAvailabilityPath(summaryPath)
    })
    #expect(summaryArtifact.integrity?.status == .byteCountMismatch)
    #expect(summaryArtifact.integrity?.expectedByteCount == 1)
    #expect(summaryArtifact.integrity?.actualByteCount == UInt64(summaryPayload.count))
    #expect(bundle.reviewItems.contains {
        $0.kind == .artifactIntegrity
            && $0.status == .failed
            && $0.severity == .error
            && $0.artifactPaths.contains(reviewAvailabilityPath(summaryPath))
    })
}

@Test func reviewBundlerReportsTamperedPlanIntegrity() async throws {
    let root = try makeTemporaryRoot("agent-review-tampered-plan")
    defer { removeTemporaryRoot(root) }
    try await createBlockedApprovalRun(root: root, runID: "run-1")

    try await TestFlowInfrastructure.bound(to: root).writeJSON(
        FlowRunPlan(
            runID: "run-1",
            intent: "Tampered intent",
            stages: [
                FlowStageDefinition(stageID: "001-drc", displayName: "DRC", requiresApproval: true),
            ]
        ),
        to: root.appending(path: ".xcircuite/runs/run-1/plan.json"),
        forProjectAt: root
    )

    let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
        runID: "run-1",
        workspaceID: try testWorkspaceID(for: root)
    )

    let artifact = try #require(bundle.artifacts.first {
        $0.purpose == .plan
            && $0.binding.availabilityDescription == reviewAvailabilityPath(".xcircuite/runs/run-1/plan.json")
    })
    #expect([
        FlowRunReviewArtifactIntegrityStatus.byteCountMismatch,
        .sha256Mismatch,
    ].contains(artifact.integrity?.status))
    #expect(bundle.coverageRefs?.contains {
        $0.domain == "integrity"
            && $0.path == reviewAvailabilityPath(".xcircuite/runs/run-1/plan.json")
            && $0.integrityStatus == artifact.integrity?.status
    } == true)
}

@Test func reviewBundlerReportsTamperedStageResultIntegrity() async throws {
    let root = try makeTemporaryRoot("agent-review-tampered-result")
    defer { removeTemporaryRoot(root) }
    try await createBlockedApprovalRun(root: root, runID: "run-1")

    let store = await TestFlowInfrastructure.bound(to: root)
    var changed = try #require(try await store.loadRunLedger(runID: "run-1").stages.first)
    changed.diagnostics.append(FlowDiagnostic(severity: .warning, code: "TAMPERED", message: "Changed result."))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(changed).write(to: root.appending(path: ".xcircuite/runs/run-1/stages/001-drc/result.json"), options: .atomic)

    let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
        runID: "run-1",
        workspaceID: try testWorkspaceID(for: root)
    )

    let artifact = try #require(bundle.artifacts.first {
        $0.purpose == .stageResult
            && $0.binding.availabilityDescription == reviewAvailabilityPath(".xcircuite/runs/run-1/stages/001-drc/result.json")
    })
    #expect([
        FlowRunReviewArtifactIntegrityStatus.byteCountMismatch,
        .sha256Mismatch,
    ].contains(artifact.integrity?.status))
    #expect(bundle.reviewItems.contains {
        $0.kind == .artifactIntegrity
            && $0.status == .failed
            && $0.stageID == "001-drc"
            && $0.artifactPaths.contains(reviewAvailabilityPath(".xcircuite/runs/run-1/stages/001-drc/result.json"))
    })
}

@Test func reviewBundlerReportsTamperedApprovalIntegrity() async throws {
    let root = try makeTemporaryRoot("agent-review-tampered-approval")
    defer { removeTemporaryRoot(root) }
    try await createBlockedApprovalRun(root: root, runID: "run-1")
    _ = try await makeTestApprovalRecorder(projectRoot: root).recordApproval(
        FlowGateApprovalRequest(
            workspaceID: try testWorkspaceID(for: root),
            runID: "run-1",
            stageID: "001-drc",
            verdict: .approved,
            reviewer: "reviewer-1",
            reviewerKind: .human
        )
    )
    var approval = try #require(
        try await TestFlowInfrastructure.bound(to: root).loadApproval(
            runID: "run-1",
            stageID: "001-drc",
            inProjectAt: root
        )
    )
    approval.reviewer = "intruder"
    try await TestFlowInfrastructure.bound(to: root).writeJSON(
        approval,
        to: root.appending(path: ".xcircuite/runs/run-1/approvals/001-drc.json"),
        forProjectAt: root
    )

    let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
        runID: "run-1",
        workspaceID: try testWorkspaceID(for: root)
    )

    let artifact = try #require(bundle.artifacts.first {
        $0.purpose == .approval
            && $0.binding.availabilityDescription == reviewAvailabilityPath(".xcircuite/runs/run-1/approvals/001-drc.json")
    })
    #expect([
        FlowRunReviewArtifactIntegrityStatus.byteCountMismatch,
        .sha256Mismatch,
    ].contains(artifact.integrity?.status))
}

@Test func reviewBundlerVerifiesCancellationAndProgressRecordedAfterRunPersistence() async throws {
    let root = try makeTemporaryRoot("agent-review-post-run-cancel-integrity")
    defer { removeTemporaryRoot(root) }
    try await createBlockedApprovalRun(root: root, runID: "run-1")

    _ = try await makeTestCancellationRecorder(projectRoot: root).requestCancellation(
        workspaceID: try testWorkspaceID(for: root),
        runID: "run-1",
        requestedBy: "reviewer-1",
        reason: "Stop before resume."
    )

    let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
        runID: "run-1",
        workspaceID: try testWorkspaceID(for: root)
    )

    let progress = try #require(bundle.artifacts.first {
        $0.purpose == .runProgress
            && $0.binding.availabilityDescription == reviewAvailabilityPath(".xcircuite/runs/run-1/progress.jsonl")
    })
    #expect(progress.integrity?.status == .verified)

    let cancellation = try #require(bundle.artifacts.first {
        $0.purpose == .runCancellationRequest
            && $0.binding.availabilityDescription == reviewAvailabilityPath(".xcircuite/runs/run-1/cancellation.json")
    })
    #expect(cancellation.integrity?.status == .verified)
}

@Test func reviewBundlerReportsUnsafePersistedStageIdentifierAsIntegrityIssue() async throws {
    let root = try makeTemporaryRoot("agent-review-unsafe-stage-id")
    defer { removeTemporaryRoot(root) }
    let summaryPath = ".xcircuite/runs/run-1/stages/001-drc/raw/drc-summary.json"
    let payload = Data(#"{"artifactID":"drc-summary"}"#.utf8)

    try await createBlockedApprovalRun(
        root: root,
        runID: "run-1",
        artifacts: [
            TestArtifactReference(
                artifactID: "drc-summary",
                path: summaryPath,
                kind: .report,
                format: .json
            ),
        ],
        artifactPayloads: [summaryPath: payload]
    )
    let resultPath = ".xcircuite/runs/run-1/stages/001-drc/result.json"
    var result = try await TestFlowInfrastructure.bound(to: root).readJSON(
        FlowStageResult.self,
        from: root.appending(path: resultPath)
    )
    result.stageID = "../escape"
    try await TestFlowInfrastructure.bound(to: root).writeJSON(
        result,
        to: root.appending(path: resultPath),
        forProjectAt: root
    )

    let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
        runID: "run-1",
        workspaceID: try testWorkspaceID(for: root)
    )

    let summaryArtifact = try #require(bundle.artifacts.first {
        $0.binding.logicalID == "drc-summary" && $0.stageID == "../escape"
    })
    #expect(summaryArtifact.integrity?.status == .invalidIdentifier)
    #expect(!bundle.artifacts.contains {
        $0.purpose == .stageResult && $0.stageID == "../escape"
    })
    let item = try #require(bundle.reviewItems.first {
        $0.kind == .artifactIntegrity && $0.stageID == "../escape"
    })
    #expect(item.severity == .error)
    #expect(item.itemID.hasPrefix("invalid-stage-"))
    #expect(!item.itemID.contains(".."))
}

@Test func reviewBundlerReportsRecordedApprovalAsResumeItem() async throws {
    let root = try makeTemporaryRoot("agent-review-approved")
    defer { removeTemporaryRoot(root) }
    try await createBlockedApprovalRun(root: root, runID: "run-1")
    let store = await TestFlowInfrastructure.bound(to: root)
    _ = try await makeTestApprovalRecorder(projectRoot: root).recordApproval(
        FlowGateApprovalRequest(
            workspaceID: try testWorkspaceID(for: root),
            runID: "run-1",
            stageID: "001-drc",
            verdict: .approved,
            reviewer: "reviewer-1",
            reviewerKind: .human,
            note: "DRC report reviewed."
        )
    )
    try await store.appendReviewDecisionAction(
        FlowRunReviewDecisionRequest(
            actionID: "waive-drc-width",
            runID: "run-1",
            stageID: "001-drc",
            actor: FlowRunActor(kind: .human, identifier: "reviewer-1"),
            decisionKind: .waiver,
            decision: "waived",
            targetID: "drc-width-1",
            targetPath: ".xcircuite/runs/run-1/stages/001-drc/raw/drc-summary.json",
            reason: "Waive known false positive for this retained fixture."
        ),
        inProjectAt: root
    )
    try await store.appendReviewDecisionAction(
        FlowRunReviewDecisionRequest(
            actionID: "resume-after-approval",
            runID: "run-1",
            stageID: "001-drc",
            actor: FlowRunActor(kind: .human, identifier: "reviewer-1"),
            decisionKind: .resume,
            decision: "resume",
            targetID: "001-drc",
            targetPath: ".xcircuite/runs/run-1/approvals/001-drc.json",
            reason: "Resume after approval and waiver review."
        ),
        inProjectAt: root
    )

    let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
        runID: "run-1",
        workspaceID: try testWorkspaceID(for: root)
    )

    #expect(bundle.approvals.count == 1)
    #expect(bundle.reviewItems.contains {
        $0.kind == .approvalGate
            && $0.status == .readyToResume
            && $0.itemID == "001-drc-approval-recorded"
            && $0.artifactPaths.contains(reviewAvailabilityPath(".xcircuite/runs/run-1/approvals/001-drc.json"))
    })
    #expect(bundle.decisionActions?.map(\.decisionKind).contains(.waiver) == true)
    #expect(bundle.decisionActions?.map(\.decisionKind).contains(.resume) == true)
    #expect(bundle.coverageRefs?.contains {
        $0.domain == "approval"
            && $0.stageID == "001-drc"
            && $0.path == reviewAvailabilityPath(".xcircuite/runs/run-1/approvals/001-drc.json")
    } == true)
    #expect(bundle.coverageRefs?.contains {
        $0.domain == "waiver"
            && $0.decisionActionIDs == ["waive-drc-width"]
    } == true)
    #expect(bundle.coverageRefs?.contains {
        $0.domain == "resume"
            && $0.decisionActionIDs == ["resume-after-approval"]
    } == true)
}

@Test func summarizerReportsArtifactCoverageFailure() async throws {
    let root = try makeTemporaryRoot("agent-summary-artifact-coverage")
    defer { removeTemporaryRoot(root) }
    try await createArtifactCoverageFailureRun(root: root, runID: "run-1")

    let summary = try await makeTestLedgerInspector(projectRoot: root).inspectRun(
        runID: "run-1",
        workspaceID: try testWorkspaceID(for: root)
    )

    #expect(summary.status == .failed)
    let stage = try #require(summary.stages.first { $0.stageID == "001-drc" })
    #expect(stage.status == .failed)
    #expect(stage.gates.contains {
        $0.gateID == "drc-artifacts"
            && $0.status == .failed
            && $0.diagnosticCodes == ["ARTIFACT_MANIFEST_OUTPUT_NOT_INDEXED"]
    })
}

@Test func reviewBundlerReportsArtifactCoverageItem() async throws {
    let root = try makeTemporaryRoot("agent-review-artifact-coverage")
    defer { removeTemporaryRoot(root) }
    let summaryPath = ".xcircuite/runs/run-1/stages/001-drc/raw/drc-summary.json"
    try await createArtifactCoverageFailureRun(root: root, runID: "run-1")

    let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
        runID: "run-1",
        workspaceID: try testWorkspaceID(for: root)
    )

    #expect(bundle.reviewItems.contains {
        $0.kind == .artifactCoverage
            && $0.status == .failed
            && $0.itemID == "001-drc-artifact-coverage-drc-artifacts"
            && $0.stageID == "001-drc"
            && $0.severity == .error
            && $0.diagnosticCodes == ["ARTIFACT_MANIFEST_OUTPUT_NOT_INDEXED"]
            && $0.artifactPaths.contains(reviewAvailabilityPath(summaryPath))
    })
    let failure = try #require(bundle.reviewItems.first { $0.kind == .stageFailure })
    #expect(failure.itemID == "001-drc-stage-failed")
    #expect(failure.status == .failed)
    #expect(failure.stageID == "001-drc")
}

@Test func reviewBundlerReportsBlockedStage() async throws {
    let root = try makeTemporaryRoot("agent-review-blocked-stage")
    defer { removeTemporaryRoot(root) }
    _ = try await makeTestOrchestrator(projectRoot: root).run(
        request: FlowOperationRequest(
            workspaceID: try testWorkspaceID(for: root),
            runID: "run-1",
            intent: "Report a blocked stage",
            stages: [FlowStageDefinition(stageID: "001-drc", displayName: "DRC")]
        ),
        toolRegistry: ToolRegistry(),
        healthResults: [:],
        executors: [
            SummaryStageExecutor(
                stageID: "001-drc",
                toolID: "native-drc",
                status: .blocked,
                gates: [FlowGateResult(gateID: "input-ready", status: .blocked)]
            ),
        ]
    )

    let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
        runID: "run-1",
        workspaceID: try testWorkspaceID(for: root)
    )

    let item = try #require(bundle.reviewItems.first { $0.kind == .stageBlocker })
    #expect(item.itemID == "001-drc-stage-blocked")
    #expect(item.status == .needsReview)
    #expect(item.stageID == "001-drc")
}

@Test func summaryAndReviewReportToolTrustFailure() async throws {
    let root = try makeTemporaryRoot("agent-summary-toolchain")
    defer { removeTemporaryRoot(root) }

    let qualification = try await TestToolQualificationFixtures.qualificationRecord(
        for: drcDescriptor(),
        projectRoot: root
    )
    let descriptor = qualification.descriptor
    let health = ToolHealthCheckResult(
        toolID: descriptor.toolID,
        status: .passed,
        evidence: qualification.health.evidence.filter { $0.kind != .corpus }
    )
    _ = try await makeTestOrchestrator(projectRoot: root).run(
        request: FlowOperationRequest(
            workspaceID: try testWorkspaceID(for: root),
            runID: "run-1",
            intent: "Run DRC with required corpus evidence",
            stages: [
                FlowStageDefinition(
                    stageID: "001-drc",
                    displayName: "DRC",
                    requiredTool: drcRequirement(requiredEvidenceKinds: [.corpus])
                ),
            ]
        ),
        toolRegistry: try ToolRegistry(descriptors: [descriptor]),
        healthResults: [descriptor.toolID: health],
        executors: [
            SummaryStageExecutor(stageID: "001-drc", toolID: "native-drc", status: .succeeded),
        ]
    )

    let summary = try await makeTestLedgerInspector(projectRoot: root).inspectRun(
        runID: "run-1",
        workspaceID: try testWorkspaceID(for: root)
    )

    #expect(summary.status == .blocked)
    #expect(summary.toolchain?.selectedToolIDs == [])
    #expect(summary.toolchain?.missingSelectionStageIDs == ["001-drc"])
    #expect(summary.toolchain?.rejectedEvaluationCount == 1)
    let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
        runID: "run-1",
        workspaceID: try testWorkspaceID(for: root)
    )
    let item = try #require(bundle.reviewItems.first { $0.kind == .toolTrust })
    #expect(item.itemID == "001-drc-tool-trust-failed")
    #expect(item.stageID == "001-drc")
    #expect(item.status == .failed)
    #expect(item.severity == .error)
    #expect(item.diagnosticCodes.contains("MISSING_REQUIRED_EVIDENCE"))
}

}
