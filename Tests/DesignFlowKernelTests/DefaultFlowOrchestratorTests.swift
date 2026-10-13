import CircuiteFoundation
import Foundation
import DesignFlowKernel
import Testing
import ToolQualification
import DesignFlowKernel

@Suite("Default flow orchestrator")
struct DefaultFlowOrchestratorTests {
    @Test func successfulFlowPersistsStageResultsAndRunManifest() async throws {
        let root = try makeTemporaryRoot("success")
        defer { removeTemporaryRoot(root) }

        let request = FlowOperationRequest(
            workspaceID: try testWorkspaceID(for: root),
            runID: "run-1",
            intent: "Run basic flow",
            stages: [
                FlowStageDefinition(stageID: "001-preflight", displayName: "Preflight"),
                FlowStageDefinition(stageID: "002-drc", displayName: "DRC"),
            ]
        )

        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: request,
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: [
                StubStageExecutor(stageID: "001-preflight", toolID: "preflight-tool", status: .succeeded),
                StubStageExecutor(stageID: "002-drc", toolID: "drc-tool", status: .succeeded),
            ]
        )

        #expect(result.status == .succeeded)
        #expect(result.stages.map(\.stageID) == ["001-preflight", "002-drc"])
        #expect(fileExists(".xcircuite/runs/run-1/stages/001-preflight/result.json", in: root))
        #expect(fileExists(".xcircuite/runs/run-1/stages/002-drc/result.json", in: root))

        let runManifest = try await TestFlowInfrastructure.bound(to: root).readJSON(
            FlowRunManifest.self,
            from: root.appending(path: ".xcircuite/runs/run-1/manifest.json")
        )
        #expect(runManifest.runID == "run-1")
        #expect(runManifest.status == .succeeded)
        #expect(runManifest.intent == "Run basic flow")
        #expect(runManifest.actor.identifier == "design-flow-kernel")
        #expect(runManifest.startedAt != nil)
        #expect(runManifest.finishedAt != nil)
        #expect(runManifest.revision >= 2)

        let toolchain = try await readToolchainManifest(in: root, runID: "run-1")
        #expect(toolchain.runID == "run-1")
        #expect(toolchain.stages.map(\.stageID) == ["001-preflight", "002-drc"])
        #expect(toolchain.stages.allSatisfy { $0.requiredTool == nil })
        #expect(toolchain.stages.allSatisfy { $0.selectedToolID == nil })
        _ = try await assertToolchainArtifact(in: root, runID: "run-1")

        let ledger = try await TestFlowInfrastructure.bound(to: root).loadRunLedger(runID: "run-1")
        let evidence = try #require(ledger.evidence)
        #expect(evidence.provenance == result.evidence.provenance)
        #expect(Set(evidence.artifacts).isSubset(of: Set(ledger.artifacts.map(\.reference))))
        #expect(ledger.artifacts.filter { $0.logicalID == "run-manifest" }.count == 1)
    }

    @Test func stageInputsArePersistedAndScopedToTheirExecutor() async throws {
        let root = try makeTemporaryRoot("stage-input-scope")
        defer { removeTemporaryRoot(root) }
        let inputURL = root.appending(path: "candidate-context.json")
        try Data(#"{"candidate":"exact"}"#.utf8).write(to: inputURL)
        let input = try await makeTestInputArtifactReference(
            at: inputURL,
            artifactID: "candidate-context",
            projectRoot: root
        )
        let recorder = StageInputRecorder()
        let request = FlowOperationRequest(
            workspaceID: try testWorkspaceID(for: root),
            runID: "run-stage-input-scope",
            intent: "Pass exact stage inputs",
            stages: [
                FlowStageDefinition(stageID: "001-verify", displayName: "Verify"),
            ],
            stageInputs: [
                FlowStageInputBinding(
                    stageID: "001-verify",
                    artifacts: [input]
                ),
            ]
        )

        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: request,
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: [
                StageInputRecordingExecutor(
                    stageID: "001-verify",
                    toolID: "verify-tool",
                    recorder: recorder
                ),
            ]
        )

        #expect(result.status == .succeeded)
        #expect(await recorder.artifacts() == [input])
        let ledger = try await TestFlowInfrastructure.bound(to: root).loadRunLedger(
            runID: request.runID
        )
        let retainedPlan = try #require(ledger.plan)
        #expect(retainedPlan.stageInputs == request.stageInputs)
    }

    @Test func retainsStageLocalArtifactsThatShareSemanticIdentifiers() async throws {
        let root = try makeTemporaryRoot("stage-local-artifact-identifiers")
        defer { removeTemporaryRoot(root) }
        let runID = "run-stage-local-artifacts"
        let firstPath = ".xcircuite/runs/\(runID)/stages/001-drc/raw/summary.json"
        let secondPath = ".xcircuite/runs/\(runID)/stages/002-lvs/raw/summary.json"
        let firstArtifact = TestArtifactReference(
            artifactID: "stage-summary",
            path: firstPath,
            kind: .report,
            format: .json
        )
        let secondArtifact = TestArtifactReference(
            artifactID: "stage-summary",
            path: secondPath,
            kind: .report,
            format: .json
        )

        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: runID,
                intent: "Retain stage-local artifacts",
                stages: [
                    FlowStageDefinition(stageID: "001-drc", displayName: "DRC"),
                    FlowStageDefinition(stageID: "002-lvs", displayName: "LVS"),
                ]
            ),
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: [
                SummaryStageExecutor(
                    stageID: "001-drc",
                    toolID: "drc-tool",
                    status: .succeeded,
                    artifacts: [firstArtifact],
                    artifactPayloads: [firstPath: Data(#"{"stage":"drc"}"#.utf8)]
                ),
                SummaryStageExecutor(
                    stageID: "002-lvs",
                    toolID: "lvs-tool",
                    status: .succeeded,
                    artifacts: [secondArtifact],
                    artifactPayloads: [secondPath: Data(#"{"stage":"lvs"}"#.utf8)]
                ),
            ]
        )

        #expect(result.status == .succeeded)
        let ledger = try await TestFlowInfrastructure.bound(to: root).loadRunLedger(runID: runID)
        let sharedIdentifierArtifacts = ledger.artifacts.filter {
            $0.logicalID == "stage-summary"
        }
        #expect(sharedIdentifierArtifacts.count == 2)
        #expect(Set(sharedIdentifierArtifacts.compactMap {
            try? $0.requireLocalRelativePath().stringValue
        }) == Set([
            String(firstPath.dropFirst(".xcircuite/".count)),
            String(secondPath.dropFirst(".xcircuite/".count)),
        ]))
        #expect(result.stages.allSatisfy { stage in
            Set(stage.artifacts).isSubset(of: Set(ledger.artifacts))
        })
        #expect(ledger.evidence?.artifacts == ledger.artifacts.map(\.reference))
    }

    @Test func executorStageIdentifierMismatchFailsClosedBeforePersistingResult() async throws {
        let root = try makeTemporaryRoot("stage-id-mismatch")
        defer { removeTemporaryRoot(root) }
        let script = StageResultScript(results: [
            FlowStageResult(stageID: "wrong-stage", status: .succeeded),
        ])

        await #expect(throws: FlowExecutionError.self) {
            try await makeTestOrchestrator(projectRoot: root).run(
                request: FlowOperationRequest(
                    workspaceID: try testWorkspaceID(for: root),
                    runID: "run-stage-id-mismatch",
                    intent: "Reject mismatched executor output",
                    stages: [FlowStageDefinition(stageID: "001-drc", displayName: "DRC")]
                ),
                toolRegistry: ToolRegistry(),
                healthResults: [:],
                executors: [
                    ScriptedStageExecutor(stageID: "001-drc", toolID: "drc-tool", script: script),
                ]
            )
        }
        #expect(fileExists(
            ".xcircuite/runs/run-stage-id-mismatch/stages/001-drc/result.json",
            in: root
        ))
        let ledger = try await TestFlowInfrastructure.bound(to: root).loadRunLedger(
            runID: "run-stage-id-mismatch"
        )
        #expect(ledger.runManifest.status == .failed)
    }

    @Test func preparedRunArtifactIsVerifiedAndRetainedInTerminalEvidence() async throws {
        let root = try makeTemporaryRoot("prepared-run-artifact")
        defer { removeTemporaryRoot(root) }
        let infrastructure = await TestFlowInfrastructure.bound(to: root)
        let path = ".xcircuite/runs/run-prepared-artifact/toolchain-profile.json"

        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-prepared-artifact",
                intent: "Retain a prepared run artifact",
                stages: [FlowStageDefinition(stageID: "001-drc", displayName: "DRC")]
            ),
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: [
                StubStageExecutor(stageID: "001-drc", toolID: "drc-tool", status: .succeeded),
            ],
            artifactPreparer: TestRunArtifactPreparer(
                infrastructure: infrastructure,
                path: path,
                payload: Data(#"{"profile":"local"}"#.utf8)
            )
        )

        #expect(result.status == .succeeded)
        let ledger = try await infrastructure.loadRunLedger(runID: "run-prepared-artifact")
        let preparedBinding = ledger.artifacts.first {
            (try? $0.requireLocalRelativePath().stringValue) == path
        }
        let prepared = try #require(preparedBinding)
        #expect(ledger.evidence?.artifacts.contains(prepared.reference) == true)
    }

    @Test func artifactPreparationFailureFinalizesCreatedRunAsFailed() async throws {
        let root = try makeTemporaryRoot("setup-failure")
        defer { removeTemporaryRoot(root) }
        let runID = "run-setup-failure"

        await #expect(throws: StubStageError.self) {
            try await makeTestOrchestrator(projectRoot: root).run(
                request: FlowOperationRequest(
                    workspaceID: try testWorkspaceID(for: root),
                    runID: runID,
                    intent: "Retain setup failure evidence",
                    stages: [FlowStageDefinition(stageID: "001-drc", displayName: "DRC")]
                ),
                toolRegistry: ToolRegistry(),
                healthResults: [:],
                executors: [
                    StubStageExecutor(
                        stageID: "001-drc",
                        toolID: "drc-tool",
                        status: .succeeded
                    ),
                ],
                artifactPreparer: ThrowingRunArtifactPreparer()
            )
        }

        let ledger = try await TestFlowInfrastructure.bound(to: root).loadRunLedger(runID: runID)
        #expect(ledger.runManifest.status == .failed)
        #expect(ledger.runManifest.finishedAt != nil)
        #expect(ledger.stages.map(\.stageID) == ["flow-setup"])
        #expect(ledger.stages.first?.status == .failed)
        #expect(ledger.stages.first?.diagnostics.first?.code == "FLOW_RUN_SETUP_FAILED")
        #expect(ledger.toolchain?.stages.map(\.stageID) == ["flow-setup"])
        #expect(ledger.evidence?.artifacts == ledger.artifacts.map(\.reference))
    }

    @Test func progressSetupFailureFinalizesRunningRunAsFailed() async throws {
        let root = try makeTemporaryRoot("progress-setup-failure")
        defer { removeTemporaryRoot(root) }
        let runID = "run-progress-setup-failure"
        let infrastructure = await TestFlowInfrastructure.bound(to: root)
        let orchestrator = DefaultFlowOrchestrator(
            infrastructure: infrastructure,
            ledgerPersistence: infrastructure,
            producer: try testProducer(),
            progressStore: FlowRunProgressStore(
                persistence: FailingProgressPersistence(underlying: infrastructure)
            )
        )

        await #expect(throws: SetupFault.self) {
            try await orchestrator.run(
                request: FlowOperationRequest(
                    workspaceID: try testWorkspaceID(for: root),
                    runID: runID,
                    intent: "Record progress setup failure",
                    stages: [FlowStageDefinition(stageID: "001-drc", displayName: "DRC")]
                ),
                toolRegistry: ToolRegistry(),
                healthResults: [:],
                executors: [
                    StubStageExecutor(
                        stageID: "001-drc",
                        toolID: "drc-tool",
                        status: .succeeded
                    ),
                ]
            )
        }

        let ledger = try await infrastructure.loadRunLedger(runID: runID)
        #expect(ledger.runManifest.status == .failed)
        #expect(ledger.runManifest.startedAt != nil)
        #expect(ledger.runManifest.finishedAt != nil)
        #expect(ledger.stages.map(\.stageID) == ["flow-setup"])
        #expect(ledger.toolchain?.stages.map(\.stageID) == ["flow-setup"])
    }

    @Test func resumeSetupFailureRestoresTerminalFailureInsteadOfLeavingRunningRun() async throws {
        let root = try makeTemporaryRoot("resume-progress-setup-failure")
        defer { removeTemporaryRoot(root) }
        let runID = "run-resume-progress-setup-failure"
        let infrastructure = await TestFlowInfrastructure.bound(to: root)
        let request = FlowOperationRequest(
            workspaceID: try testWorkspaceID(for: root),
            runID: runID,
            intent: "Retry a failed run",
            stages: [FlowStageDefinition(stageID: "001-drc", displayName: "DRC")]
        )
        let executors: [any FlowStageExecutor] = [
            SummaryStageExecutor(
                stageID: "001-drc",
                toolID: "drc-tool",
                status: .failed
            ),
        ]
        let initial = try await makeTestOrchestrator(projectRoot: root).run(
            request: request,
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: executors
        )
        #expect(initial.status == .failed)

        var resumeRequest = request
        resumeRequest.allowExistingRun = true
        let progressPersistence = FailingNthProgressPersistence(
            underlying: infrastructure,
            failingAppendIndex: 1
        )
        let orchestrator = DefaultFlowOrchestrator(
            infrastructure: infrastructure,
            ledgerPersistence: infrastructure,
            producer: try testProducer(),
            progressStore: FlowRunProgressStore(persistence: progressPersistence)
        )

        await #expect(throws: SetupFault.progressWriteFailed) {
            try await orchestrator.run(
                request: resumeRequest,
                toolRegistry: ToolRegistry(),
                healthResults: [:],
                executors: executors
            )
        }

        let ledger = try await infrastructure.loadRunLedger(runID: runID)
        #expect(ledger.runManifest.status == .failed)
        #expect(ledger.runManifest.finishedAt != nil)
        #expect(ledger.stages.map(\.stageID) == ["001-drc", "flow-setup"])
        #expect(ledger.stages.first?.status == .failed)
        #expect(ledger.toolchain?.stages.map(\.stageID) == ["001-drc", "flow-setup"])
    }

    @Test func setupAndTerminalizationFailuresAreBothReported() async throws {
        let root = try makeTemporaryRoot("setup-terminalization-failure")
        defer { removeTemporaryRoot(root) }
        let infrastructure = await TestFlowInfrastructure.bound(to: root)
        let ledgerPersistence = FailAfterInitialLedgerSave(underlying: infrastructure)
        let orchestrator = DefaultFlowOrchestrator(
            infrastructure: infrastructure,
            ledgerPersistence: ledgerPersistence,
            producer: try testProducer(),
            progressStore: FlowRunProgressStore(persistence: infrastructure)
        )

        do {
            _ = try await orchestrator.run(
                request: FlowOperationRequest(
                    workspaceID: try testWorkspaceID(for: root),
                    runID: "run-dual-failure",
                    intent: "Report both failures",
                    stages: [FlowStageDefinition(stageID: "001-drc", displayName: "DRC")]
                ),
                toolRegistry: ToolRegistry(),
                healthResults: [:],
                executors: [
                    StubStageExecutor(
                        stageID: "001-drc",
                        toolID: "drc-tool",
                        status: .succeeded
                    ),
                ],
                artifactPreparer: ThrowingRunArtifactPreparer()
            )
            Issue.record("Expected setup terminalization to fail.")
        } catch let error as FlowExecutionError {
            guard case .setupFailureTerminalizationFailed(
                let setup,
                let terminalization
            ) = error else {
                Issue.record("Unexpected flow error: \(error)")
                return
            }
            #expect(setup.message.contains("executionFailed"))
            #expect(terminalization.message.contains("injectedLedgerSaveFailure"))
        }
    }

    @Test func postStartPersistenceFailureFinalizesRunAsFailed() async throws {
        let root = try makeTemporaryRoot("execution-terminalization")
        defer { removeTemporaryRoot(root) }
        let infrastructure = await TestFlowInfrastructure.bound(to: root)
        let progressPersistence = FailingNthProgressPersistence(
            underlying: infrastructure,
            failingAppendIndex: 3
        )
        let orchestrator = DefaultFlowOrchestrator(
            infrastructure: infrastructure,
            ledgerPersistence: infrastructure,
            producer: try testProducer(),
            progressStore: FlowRunProgressStore(persistence: progressPersistence)
        )

        await #expect(throws: SetupFault.progressWriteFailed) {
            try await orchestrator.run(
                request: FlowOperationRequest(
                    workspaceID: try testWorkspaceID(for: root),
                    runID: "run-execution-terminalization",
                    intent: "Terminalize a post-start persistence failure",
                    stages: [FlowStageDefinition(stageID: "001-drc", displayName: "DRC")]
                ),
                toolRegistry: ToolRegistry(),
                healthResults: [:],
                executors: [
                    StubStageExecutor(
                        stageID: "001-drc",
                        toolID: "drc-tool",
                        status: .succeeded
                    ),
                ]
            )
        }

        let ledger = try await infrastructure.loadRunLedger(
            runID: "run-execution-terminalization"
        )
        #expect(ledger.runManifest.status == .failed)
        #expect(ledger.runManifest.finishedAt != nil)
        #expect(ledger.stages.map(\.stageID) == ["001-drc", "flow-execution"])
        #expect(ledger.stages.map(\.status) == [.succeeded, .failed])
        #expect(ledger.toolchain?.stages.map(\.stageID) == ["001-drc", "flow-execution"])
        #expect(ledger.evidence?.artifacts == ledger.artifacts.map(\.reference))
    }

    @Test func succeededStageWithErrorDiagnosticFailsClosed() async throws {
        let root = try makeTemporaryRoot("contradictory-stage")
        defer { removeTemporaryRoot(root) }
        let script = StageResultScript(results: [
            FlowStageResult(
                stageID: "001-drc",
                status: .succeeded,
                diagnostics: [
                    FlowDiagnostic(
                        severity: .error,
                        code: "DRC_FAILED",
                        message: "DRC reported an error."
                    ),
                ]
            ),
        ])

        await #expect(throws: FlowExecutionError.self) {
            try await makeTestOrchestrator(projectRoot: root).run(
                request: FlowOperationRequest(
                    workspaceID: try testWorkspaceID(for: root),
                    runID: "run-contradictory-stage",
                    intent: "Reject contradictory executor output",
                    stages: [FlowStageDefinition(stageID: "001-drc", displayName: "DRC")]
                ),
                toolRegistry: ToolRegistry(),
                healthResults: [:],
                executors: [
                    ScriptedStageExecutor(stageID: "001-drc", toolID: "drc-tool", script: script),
                ]
            )
        }
    }

    @Test func missingReportedArtifactFailsClosed() async throws {
        let root = try makeTemporaryRoot("missing-stage-artifact")
        defer { removeTemporaryRoot(root) }
        let missingPath = ".xcircuite/runs/run-missing-stage-artifact/stages/001-drc/raw/report.json"

        await #expect(throws: FlowExecutionError.self) {
            try await makeTestOrchestrator(projectRoot: root).run(
                request: FlowOperationRequest(
                    workspaceID: try testWorkspaceID(for: root),
                    runID: "run-missing-stage-artifact",
                    intent: "Reject missing stage artifact",
                    stages: [FlowStageDefinition(stageID: "001-drc", displayName: "DRC")]
                ),
                toolRegistry: ToolRegistry(),
                healthResults: [:],
                executors: [
                    SummaryStageExecutor(
                        stageID: "001-drc",
                        toolID: "drc-tool",
                        status: .succeeded,
                        artifacts: [
                            TestArtifactReference(
                                artifactID: "missing-drc-report",
                                path: missingPath,
                                kind: .report,
                                format: .json
                            ),
                        ]
                    ),
                ]
            )
        }
        #expect(fileExists(
            ".xcircuite/runs/run-missing-stage-artifact/stages/001-drc/result.json",
            in: root
        ))
        let ledger = try await TestFlowInfrastructure.bound(to: root).loadRunLedger(
            runID: "run-missing-stage-artifact"
        )
        #expect(ledger.runManifest.status == .failed)
    }

    @Test func successfulFlowPersistsProgressEventsForReview() async throws {
        let root = try makeTemporaryRoot("progress")
        defer { removeTemporaryRoot(root) }

        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-progress",
                intent: "Run with progress ledger",
                stages: [
                    FlowStageDefinition(stageID: "001-preflight", displayName: "Preflight"),
                    FlowStageDefinition(stageID: "002-drc", displayName: "DRC"),
                ]
            ),
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: [
                StubStageExecutor(stageID: "001-preflight", toolID: "preflight-tool", status: .succeeded),
                StubStageExecutor(stageID: "002-drc", toolID: "drc-tool", status: .succeeded),
            ]
        )

        #expect(result.status == .succeeded)
        let ledger = try await TestFlowInfrastructure.bound(to: root).loadRunLedger(runID: "run-progress")
        #expect(ledger.progressEvents.map(\.kind) == [
            .runStarted,
            .stageStarted,
            .stageFinished,
            .stageStarted,
            .stageFinished,
            .runFinished,
        ])

        let summary = DefaultFlowRunLedgerSummarizer().summarize(ledger)
        #expect(summary.progressEventCount == 6)
        #expect(summary.latestProgressEvent?.kind == .runFinished)

        let manifest = try await TestFlowInfrastructure.bound(to: root).readJSON(
            FlowRunManifest.self,
            from: root.appending(path: ".xcircuite/runs/run-progress/manifest.json")
        )
        #expect(manifest.artifacts.contains {
            $0.logicalID == "run-progress"
                && (try? $0.requireLocalRelativePath().stringValue) == "runs/run-progress/progress.jsonl"
                && $0.format == .text
        })

        let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
            runID: "run-progress",
            workspaceID: try testWorkspaceID(for: root)
        )
        #expect(bundle.artifacts.contains {
            $0.purpose == .runProgress
                && (try? $0.binding.requireLocalRelativePath().stringValue) == "runs/run-progress/progress.jsonl"
        })
    }

    @Test func successfulFlowPersistsToolchainProfileInPlanManifestAndSummary() async throws {
        let root = try makeTemporaryRoot("toolchain-profile")
        defer { removeTemporaryRoot(root) }

        let profile = FlowToolchainProfileRecord(
            profileID: "local-signoff",
            pdkID: "test-pdk",
            technologyCatalogID: "test-catalog",
            technologyCatalogPath: "tech/catalog.json",
            profileArtifactPath: ".xcircuite/runs/run-profile/toolchain-profile.json",
            drcTechnologyInput: .path("tech/drc.json"),
            lvsTechnologyInput: .path("tech/lvs.json"),
            pexTechnology: .jsonFile(path: "tech/pex.json"),
            metadata: ["source": "unit-test"]
        )
        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-profile",
                intent: "Run with toolchain profile",
                toolchainProfile: profile,
                stages: [
                    FlowStageDefinition(stageID: "001-preflight", displayName: "Preflight"),
                ]
            ),
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: [
                StubStageExecutor(stageID: "001-preflight", toolID: "preflight-tool", status: .succeeded),
            ]
        )

        #expect(result.status == .succeeded)
        let plan = try await TestFlowInfrastructure.bound(to: root).readJSON(
            FlowRunPlan.self,
            from: root.appending(path: ".xcircuite/runs/run-profile/plan.json")
        )
        #expect(plan.toolchainProfile == profile)

        let toolchain = try await readToolchainManifest(in: root, runID: "run-profile")
        #expect(toolchain.profile == profile)

        let summary = try await makeTestLedgerInspector(projectRoot: root).inspectRun(
            runID: "run-profile",
            workspaceID: try testWorkspaceID(for: root)
        )
        #expect(summary.toolchain?.profileID == "local-signoff")
        #expect(summary.toolchain?.pdkID == "test-pdk")
        #expect(summary.toolchain?.technologyCatalogID == "test-catalog")
        #expect(summary.toolchain?.technologyCatalogPath == "tech/catalog.json")
        #expect(summary.toolchain?.profileArtifactPath == ".xcircuite/runs/run-profile/toolchain-profile.json")
    }

    @Test func progressSubscriberReturnsSnapshotAfterCursor() async throws {
        let root = try makeTemporaryRoot("progress-snapshot")
        defer { removeTemporaryRoot(root) }

        _ = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-progress-snapshot",
                intent: "Run with progress snapshot",
                stages: [
                    FlowStageDefinition(stageID: "001-preflight", displayName: "Preflight"),
                    FlowStageDefinition(stageID: "002-drc", displayName: "DRC"),
                ]
            ),
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: [
                StubStageExecutor(stageID: "001-preflight", toolID: "preflight-tool", status: .succeeded),
                StubStageExecutor(stageID: "002-drc", toolID: "drc-tool", status: .succeeded),
            ]
        )

        let snapshot = try await makeTestProgressSubscriber(projectRoot: root).snapshot(
            request: FlowRunProgressSubscriptionRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-progress-snapshot",
                afterSequence: 1
            )
        )

        #expect(snapshot.afterSequence == 1)
        #expect(snapshot.latestSequence == 6)
        #expect(snapshot.events.map(\.sequence) == [2, 3, 4, 5, 6])
        #expect(snapshot.terminalStatus == .succeeded)
        #expect(snapshot.isTerminal)
    }

    @Test func progressStoreAppendsLongDurationStressLedgerWithoutReplayingHistory() async throws {
        let root = try makeTemporaryRoot("progress-stress")
        defer { removeTemporaryRoot(root) }

        let runID = "run-progress-stress"
        let infrastructure = await TestFlowInfrastructure.bound(to: root)
        let store = FlowRunProgressStore(persistence: infrastructure)
        let stressEventCount = 640
        try await store.appendEvent(
            runID: runID,
            kind: .runStarted,
            runStatus: .running,
            message: "Run started."
        )
        for index in 1...stressEventCount {
            let kind: FlowRunProgressEventKind = index.isMultiple(of: 2) ? .stageFinished : .stageStarted
            let status: FlowStageStatus = index.isMultiple(of: 2) ? .succeeded : .running
            try await store.appendEvent(
                runID: runID,
                kind: kind,
                stageID: "stress-stage-\(index)",
                stageStatus: status,
                runStatus: .running,
                message: "Stress progress event \(index)."
            )
        }
        try await store.appendEvent(
            runID: runID,
            kind: .runFinished,
            runStatus: .succeeded,
            message: "Run succeeded."
        )

        let fullSnapshot = try await makeTestProgressSubscriber(projectRoot: root).snapshot(
            request: FlowRunProgressSubscriptionRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: runID
            )
        )
        let expectedSequenceCount = stressEventCount + 2
        #expect(fullSnapshot.events.count == expectedSequenceCount)
        #expect(fullSnapshot.events.map(\.sequence) == Array(1...expectedSequenceCount))
        #expect(fullSnapshot.latestSequence == expectedSequenceCount)
        #expect(fullSnapshot.terminalStatus == .succeeded)
        #expect(fullSnapshot.isTerminal)

        let tailSnapshot = try await makeTestProgressSubscriber(projectRoot: root).snapshot(
            request: FlowRunProgressSubscriptionRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: runID,
                afterSequence: stressEventCount
            )
        )
        #expect(tailSnapshot.events.map(\.sequence) == [stressEventCount + 1, stressEventCount + 2])
        #expect(tailSnapshot.events.last?.kind == .runFinished)
        #expect(tailSnapshot.terminalStatus == .succeeded)

        let artifacts = try await store.runLevelArtifacts(runID: runID)
        let expectedProgressPath = "runs/\(runID)/progress.jsonl"
        let hasProgressArtifact = artifacts.contains { artifact in
            artifact.logicalID == "run-progress"
                && (try? artifact.requireLocalRelativePath().stringValue) == expectedProgressPath
                && artifact.reference.byteCount > 0
        }
        #expect(hasProgressArtifact)
        try copyProgressStressArtifactIfRequested(root: root, runID: runID)
    }

    @Test func concurrentProgressAppendsReceiveUniqueOrderedSequences() async throws {
        let root = try makeTemporaryRoot("progress-concurrent")
        defer { removeTemporaryRoot(root) }

        let runID = "run-progress-concurrent"
        let store = FlowRunProgressStore(
            persistence: await TestFlowInfrastructure.bound(to: root)
        )
        let eventCount = 64
        let appended = try await withThrowingTaskGroup(
            of: FlowRunProgressEvent.self,
            returning: [FlowRunProgressEvent].self
        ) { group in
            for index in 0..<eventCount {
                group.addTask {
                    try await store.appendEvent(
                        runID: runID,
                        kind: .stageStarted,
                        stageID: "stage-\(index)",
                        stageStatus: .running,
                        runStatus: .running,
                        message: "Concurrent progress event \(index)."
                    )
                }
            }
            var events: [FlowRunProgressEvent] = []
            for try await event in group {
                events.append(event)
            }
            return events
        }

        let retained = try await store.loadProgressEvents(runID: runID)
        #expect(appended.count == eventCount)
        #expect(Set(appended.map(\.sequence)).count == eventCount)
        #expect(retained.count == eventCount)
        #expect(retained.map(\.sequence) == Array(1...eventCount))
        #expect(Set(retained.compactMap(\.stageID)).count == eventCount)
    }

    @Test func progressSubscriberEmitsSnapshot() async throws {
        let root = try makeTemporaryRoot("progress-cli-snapshot")
        defer { removeTemporaryRoot(root) }

        _ = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-progress-cli",
                intent: "Run with CLI progress snapshot",
                stages: [
                    FlowStageDefinition(stageID: "001-preflight", displayName: "Preflight"),
                ]
            ),
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: [
                StubStageExecutor(stageID: "001-preflight", toolID: "preflight-tool", status: .succeeded),
            ]
        )

        let snapshot = try await makeTestProgressSubscriber(projectRoot: root).snapshot(
            request: FlowRunProgressSubscriptionRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-progress-cli",
                afterSequence: 2
            )
        )

        #expect(snapshot.events.map(\.kind) == [.stageFinished, .runFinished])
        #expect(snapshot.terminalStatus == .succeeded)
    }

    @Test func progressSubscriberFollowsNewEvents() async throws {
        let root = try makeTemporaryRoot("progress-cli-follow")
        defer { removeTemporaryRoot(root) }

        let sink = ProgressLineSink()

        async let followResult = makeTestProgressSubscriber(projectRoot: root).followProgress(
            request: FlowRunProgressSubscriptionRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-progress-follow",
                waitForNewEvents: true,
                timeoutMilliseconds: 1_000,
                pollIntervalMilliseconds: 10
            )
        ) { event in
            await sink.append(event)
        }

        let progressStore = FlowRunProgressStore(persistence: await TestFlowInfrastructure.bound(to: root))
        try await progressStore.appendEvent(
            runID: "run-progress-follow",
            kind: .runStarted,
            runStatus: .running,
            message: "Run started."
        )
        try await progressStore.appendEvent(
            runID: "run-progress-follow",
            kind: .runFinished,
            runStatus: .succeeded,
            message: "Run succeeded."
        )

        let result = try await followResult
        #expect(result.isTerminal)

        let events = await sink.events()

        #expect(events.map(\.kind) == [.runStarted, .runFinished])
        #expect(events.last?.runStatus == .succeeded)
    }

    @Test func progressFollowRecoversRetryEventsAfterCursor() async throws {
        let root = try makeTemporaryRoot("progress-retry-follow")
        defer { removeTemporaryRoot(root) }

        let sink = ProgressLineSink()
        async let followResult = makeTestProgressSubscriber(projectRoot: root).followProgress(
            request: FlowRunProgressSubscriptionRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-progress-retry",
                waitForNewEvents: true,
                timeoutMilliseconds: 2_000,
                pollIntervalMilliseconds: 10
            )
        ) { event in
            await sink.append(event)
        }

        let script = StageResultScript(results: [
            FlowStageResult(
                stageID: "001-drc",
                status: .failed,
                diagnostics: [
                    FlowDiagnostic(
                        severity: .error,
                        code: "TRANSIENT_TOOL_FAILURE",
                        message: "Temporary tool failure."
                    ),
                ]
            ),
            FlowStageResult(stageID: "001-drc", status: .succeeded),
        ])

        let runResult = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-progress-retry",
                intent: "Run progress follow over retry",
                stages: [
                    FlowStageDefinition(
                        stageID: "001-drc",
                        displayName: "DRC",
                        retryPolicy: FlowStageRetryPolicy(
                            maxAttempts: 2,
                            retryableDiagnosticCodes: ["TRANSIENT_TOOL_FAILURE"]
                        )
                    ),
                ]
            ),
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: [
                DelayedScriptedStageExecutor(
                    stageID: "001-drc",
                    toolID: "drc-tool",
                    script: script,
                    delayNanoseconds: 25_000_000
                ),
            ]
        )

        #expect(runResult.status == .succeeded)
        #expect(await script.executionCount() == 2)

        let result = try await followResult
        #expect(result.isTerminal)
        let events = await sink.events()

        #expect(events.map(\.kind) == [
            .runStarted,
            .stageStarted,
            .stageRetryScheduled,
            .stageStarted,
            .stageFinished,
            .runFinished,
        ])
        #expect(events.map(\.sequence) == [1, 2, 3, 4, 5, 6])
        #expect(events[2].stageID == "001-drc")
        #expect(events[2].stageStatus == .failed)
        #expect(events.last?.runStatus == .succeeded)

        let recovered = try await makeTestProgressSubscriber(projectRoot: root).snapshot(
            request: FlowRunProgressSubscriptionRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-progress-retry",
                afterSequence: 2
            )
        )
        #expect(recovered.events.map(\.kind) == [
            .stageRetryScheduled,
            .stageStarted,
            .stageFinished,
            .runFinished,
        ])
        #expect(recovered.latestSequence == 6)
        #expect(recovered.terminalStatus == .succeeded)
        #expect(recovered.isTerminal)
    }

    @Test func cancellationRecorderStopsRunBeforeNextStageAndIsReviewable() async throws {
        let root = try makeTemporaryRoot("cancel")
        defer { removeTemporaryRoot(root) }

        var request = FlowOperationRequest(workspaceID: try testWorkspaceID(for: root),
            runID: "run-cancel", intent: "Run cancelled by reviewer",
            stages: [FlowStageDefinition(stageID: "001-drc", displayName: "DRC")])
        let initial = try await makeTestOrchestrator(projectRoot: root).run(request: request,
            toolRegistry: ToolRegistry(), healthResults: [:],
            executors: [ThrowingStageExecutor(stageID: "001-drc", toolID: "drc-tool")])
        #expect(initial.status == .failed)
        request.allowExistingRun = true

        let cancellation = try await makeTestCancellationRecorder(projectRoot: root).requestCancellation(
            workspaceID: try testWorkspaceID(for: root),
            runID: "run-cancel",
            requestedBy: "reviewer-1",
            reason: "stop before signoff"
        )
        #expect(cancellation.status == "recorded")

        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: request,
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: [
                ThrowingStageExecutor(stageID: "001-drc", toolID: "drc-tool"),
            ]
        )

        #expect(result.status == .cancelled)
        let stage = try #require(result.stages.first)
        #expect(stage.status == .blocked)
        #expect(stage.gates.contains { $0.gateID == "cancellation" && $0.status == .failed })
        #expect(stage.diagnostics.contains { $0.code == "RUN_CANCELLATION_REQUESTED" })

        let summary = try await makeTestLedgerInspector(projectRoot: root).inspectRun(
            runID: "run-cancel",
            workspaceID: try testWorkspaceID(for: root)
        )
        #expect(summary.status == .cancelled)
        #expect(summary.cancellationRequest?.requestedBy == "reviewer-1")
        #expect(summary.nextActions.contains { $0.kind == "reviewCancellation" })

        let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
            runID: "run-cancel",
            workspaceID: try testWorkspaceID(for: root)
        )
        #expect(bundle.reviewItems.contains {
            $0.kind == .cancellation && $0.status == .informational
        })
        #expect(bundle.artifacts.contains {
            $0.purpose == .runCancellationRequest
                && (try? $0.binding.requireLocalRelativePath().stringValue) == "runs/run-cancel/cancellation.json"
        })
    }

    @Test func executorCooperativeCancellationStopsRunDuringStage() async throws {
        let root = try makeTemporaryRoot("cooperative-cancel")
        defer { removeTemporaryRoot(root) }

        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-cooperative-cancel",
                intent: "Run cancelled during long stage",
                stages: [
                    FlowStageDefinition(stageID: "001-long-drc", displayName: "Long DRC"),
                ]
            ),
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: [
                CooperativeCancellationStageExecutor(
                    stageID: "001-long-drc",
                    toolID: "long-drc-tool",
                    cancellationRecorder: await makeTestCancellationRecorder(projectRoot: root)
                ),
            ]
        )

        #expect(result.status == .cancelled)
        let stage = try #require(result.stages.first)
        #expect(stage.status == .blocked)
        #expect(stage.gates.contains { $0.gateID == "cancellation" && $0.status == .failed })
        #expect(stage.diagnostics.contains { $0.code == "RUN_CANCELLATION_REQUESTED" })

        let ledger = try await TestFlowInfrastructure.bound(to: root).loadRunLedger(
            runID: "run-cooperative-cancel"
        )
        #expect(ledger.cancellationRequest?.requestedBy == "long-drc-tool")
        #expect(ledger.progressEvents.map(\.kind) == [
            .runStarted,
            .stageStarted,
            .cancellationRequested,
            .cancellationObserved,
            .runFinished,
        ])

        let summary = DefaultFlowRunLedgerSummarizer().summarize(ledger)
        #expect(summary.status == .cancelled)
        #expect(summary.nextActions.contains { $0.kind == "reviewCancellation" })
        #expect(summary.latestProgressEvent?.kind == .runFinished)

        let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
            runID: "run-cooperative-cancel",
            workspaceID: try testWorkspaceID(for: root)
        )
        #expect(bundle.artifacts.contains { $0.purpose == .runCancellationRequest })
        #expect(bundle.reviewItems.contains { $0.kind == .cancellation })
    }

    @Test func stageBlocksWhenNoEligibleToolExists() async throws {
        let root = try makeTemporaryRoot("blocked")
        defer { removeTemporaryRoot(root) }

        let request = FlowOperationRequest(
            workspaceID: try testWorkspaceID(for: root),
            runID: "run-1",
            intent: "Run DRC",
            stages: [
                FlowStageDefinition(
                    stageID: "001-drc",
                    displayName: "DRC",
                    requiredTool: drcRequirement()
                ),
            ]
        )

        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: request,
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: [
                StubStageExecutor(stageID: "001-drc", toolID: "native-drc", status: .succeeded),
            ]
        )

        #expect(result.status == .blocked)
        #expect(result.stages.count == 1)
        #expect(result.stages[0].diagnostics.contains { $0.code == "NO_ELIGIBLE_TOOL" })
        #expect(fileExists(".xcircuite/runs/run-1/stages/001-drc/result.json", in: root))
    }

    @Test func eligibleToolAllowsStageExecution() async throws {
        let root = try makeTemporaryRoot("tool")
        defer { removeTemporaryRoot(root) }

        let qualification = try await TestToolQualificationFixtures.qualificationRecord(
            for: drcDescriptor(),
            projectRoot: root
        )
        let descriptor = qualification.descriptor
        let request = FlowOperationRequest(
            workspaceID: try testWorkspaceID(for: root),
            runID: "run-1",
            intent: "Run DRC",
            stages: [
                FlowStageDefinition(
                    stageID: "001-drc",
                    displayName: "DRC",
                    requiredTool: drcRequirement()
                ),
            ]
        )

        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: request,
            toolRegistry: try ToolRegistry(descriptors: [descriptor]),
            healthResults: [descriptor.toolID: qualification.health],
            executors: [
                StubStageExecutor(stageID: "001-drc", toolID: "native-drc", status: .succeeded),
            ]
        )

        #expect(result.status == .succeeded)
        #expect(result.stages[0].status == .succeeded)
    }

    @Test func toolTrustGateIsPersistedWithSelectedTool() async throws {
        let root = try makeTemporaryRoot("tool-gate")
        defer { removeTemporaryRoot(root) }

        let qualification = try await TestToolQualificationFixtures.qualificationRecord(
            for: drcDescriptor(),
            projectRoot: root
        )
        let descriptor = qualification.descriptor
        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-1",
                intent: "Run DRC with evidence gate",
                stages: [
                    FlowStageDefinition(
                        stageID: "001-drc",
                        displayName: "DRC",
                        requiredTool: drcRequirement(requiredEvidenceKinds: [.corpus])
                    ),
                ]
            ),
            toolRegistry: try ToolRegistry(descriptors: [descriptor]),
            healthResults: [descriptor.toolID: qualification.health],
            executors: [
                StubStageExecutor(stageID: "001-drc", toolID: "native-drc", status: .succeeded),
            ]
        )

        let persisted = try await TestFlowInfrastructure.bound(to: root).readJSON(
            FlowStageResult.self,
            from: root.appending(path: ".xcircuite/runs/run-1/stages/001-drc/result.json")
        )
        #expect(result.status == .succeeded)
        #expect(result.stages[0].gates.contains {
            $0.gateID == "tool-trust" && $0.status == .passed
        })
        #expect(result.stages[0].diagnostics.contains { $0.code == "TOOL_SELECTED" })
        #expect(persisted.gates.contains { $0.gateID == "tool-trust" && $0.status == .passed })
        #expect(persisted.diagnostics.contains { $0.code == "TOOL_SELECTED" })

        let toolchain = try await readToolchainManifest(in: root, runID: "run-1")
        #expect(toolchain.schemaVersion == 1)
        #expect(toolchain.runID == "run-1")
        let record = try #require(toolchain.stages.first)
        #expect(record.stageID == "001-drc")
        #expect(record.executorToolID == "native-drc")
        #expect(record.requiredTool?.requiredEvidenceKinds == [.corpus])
        #expect(record.selectedToolID == "native-drc")
        #expect(record.selectedDescriptor?.toolID == "native-drc")
        #expect(record.selectedDecision?.status == .eligible)
        #expect(record.selectedHealth?.evidence.contains {
            $0.evidenceID == "corpus-1" && $0.kind == .corpus
        } == true)
        let evaluation = try #require(record.evaluations.first)
        #expect(evaluation.descriptor.toolID == "native-drc")
        #expect(evaluation.decision.status == .eligible)
        #expect(evaluation.health?.evidence.contains { $0.kind == .corpus } == true)
        _ = try await assertToolchainArtifact(in: root, runID: "run-1")
    }

    @Test func stageBlocksWhenRequiredEvidenceIsMissing() async throws {
        let root = try makeTemporaryRoot("tool-evidence-missing")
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
        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-1",
                intent: "Run DRC with missing evidence",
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
                StubStageExecutor(stageID: "001-drc", toolID: "native-drc", status: .succeeded),
            ]
        )

        let stage = try #require(result.stages.first)
        #expect(result.status == .blocked)
        #expect(stage.diagnostics.contains { $0.code == "NO_ELIGIBLE_TOOL" })
        #expect(stage.diagnostics.contains { $0.code == "MISSING_REQUIRED_EVIDENCE" })
        #expect(stage.gates.contains { $0.gateID == "tool-trust" && $0.status == .failed })

        let toolchain = try await readToolchainManifest(in: root, runID: "run-1")
        let record = try #require(toolchain.stages.first)
        #expect(record.stageID == "001-drc")
        #expect(record.executorToolID == "native-drc")
        #expect(record.selectedToolID == nil)
        #expect(record.selectedDescriptor == nil)
        #expect(record.selectedDecision == nil)
        let evaluation = try #require(record.evaluations.first)
        #expect(evaluation.descriptor.toolID == "native-drc")
        #expect(evaluation.decision.status == .rejected)
        #expect(evaluation.decision.diagnostics.contains { $0.code == "MISSING_REQUIRED_EVIDENCE" })
        #expect(evaluation.health?.evidence.contains { $0.kind == .healthCheck } == true)
        _ = try await assertToolchainArtifact(in: root, runID: "run-1")
    }

    @Test func stageBlocksWhenRequiredQualifiedEvidenceFails() async throws {
        let root = try makeTemporaryRoot("tool-qualified-evidence-failed")
        defer { removeTemporaryRoot(root) }

        let qualification = try await TestToolQualificationFixtures.qualificationRecord(
            for: drcDescriptor(),
            projectRoot: root
        )
        let descriptor = qualification.descriptor
        let healthEvidence = qualification.health.evidence.filter { $0.kind != .corpus }
        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-1",
                intent: "Run DRC with qualified corpus evidence",
                stages: [
                    FlowStageDefinition(
                        stageID: "001-drc",
                        displayName: "DRC",
                        requiredTool: drcRequirement(requiredQualifiedEvidenceKinds: [.corpus])
                    ),
                ]
            ),
            toolRegistry: try ToolRegistry(descriptors: [descriptor]),
            healthResults: [
                descriptor.toolID: ToolHealthCheckResult(
                    toolID: descriptor.toolID,
                    status: .passed,
                    evidence: healthEvidence + [
                        ToolEvidence(
                            evidenceID: "corpus-1",
                            kind: .corpus
                        ),
                    ]
                ),
            ],
            executors: [
                StubStageExecutor(stageID: "001-drc", toolID: "native-drc", status: .succeeded),
            ]
        )

        let stage = try #require(result.stages.first)
        #expect(result.status == .blocked)
        #expect(stage.diagnostics.contains { $0.code == "NO_ELIGIBLE_TOOL" })
        #expect(stage.diagnostics.contains { $0.code == "UNQUALIFIED_REQUIRED_EVIDENCE" })
        #expect(stage.gates.contains { $0.gateID == "tool-trust" && $0.status == .failed })

        let toolchain = try await readToolchainManifest(in: root, runID: "run-1")
        let record = try #require(toolchain.stages.first)
        #expect(record.requiredTool?.requiredQualifiedEvidenceKinds == [.corpus])
        #expect(record.selectedToolID == nil)
        let evaluation = try #require(record.evaluations.first)
        #expect(evaluation.decision.status == .rejected)
        #expect(evaluation.decision.diagnostics.contains {
            $0.code == "UNQUALIFIED_REQUIRED_EVIDENCE"
        })
        #expect(evaluation.decision.diagnostics.contains {
            $0.code == "QUALIFICATION_EVIDENCE_ARTIFACT_MISSING"
        })
    }

    @Test func stageBlocksWhenRequiredEvidenceIsStale() async throws {
        let root = try makeTemporaryRoot("tool-evidence-stale")
        defer { removeTemporaryRoot(root) }

        let qualification = try await TestToolQualificationFixtures.qualificationRecord(
            for: drcDescriptor(),
            projectRoot: root
        )
        let descriptor = qualification.descriptor
        let healthEvidence = qualification.health.evidence.filter { $0.kind != .corpus }
        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-1",
                intent: "Run DRC with stale corpus evidence",
                stages: [
                    FlowStageDefinition(
                        stageID: "001-drc",
                        displayName: "DRC",
                        requiredTool: drcRequirement(
                            requiredQualifiedEvidenceKinds: [.corpus],
                            maximumEvidenceAgeSeconds: 1
                        )
                    ),
                ]
            ),
            toolRegistry: try ToolRegistry(descriptors: [descriptor]),
            healthResults: [
                descriptor.toolID: ToolHealthCheckResult(
                    toolID: descriptor.toolID,
                    status: .passed,
                    evidence: healthEvidence + [
                        ToolEvidence(
                            evidenceID: "corpus-1",
                            kind: .corpus,
                            checkedAt: Date(timeIntervalSince1970: 0)
                        ),
                    ]
                ),
            ],
            executors: [
                StubStageExecutor(stageID: "001-drc", toolID: "native-drc", status: .succeeded),
            ]
        )

        let stage = try #require(result.stages.first)
        #expect(result.status == .blocked)
        #expect(stage.diagnostics.contains { $0.code == "NO_ELIGIBLE_TOOL" })
        #expect(stage.diagnostics.contains { $0.code == "STALE_REQUIRED_EVIDENCE" })
        #expect(stage.gates.contains { $0.gateID == "tool-trust" && $0.status == .failed })

        let toolchain = try await readToolchainManifest(in: root, runID: "run-1")
        let record = try #require(toolchain.stages.first)
        #expect(record.requiredTool?.maximumEvidenceAgeSeconds == 1)
        #expect(record.selectedToolID == nil)
        let evaluation = try #require(record.evaluations.first)
        #expect(evaluation.decision.status == .rejected)
        #expect(evaluation.decision.diagnostics.contains {
            $0.code == "STALE_REQUIRED_EVIDENCE"
        })
    }

    @Test func runLedgerLoaderReadsStageToolchainAndApprovals() async throws {
        let root = try makeTemporaryRoot("run-ledger-loader")
        defer { removeTemporaryRoot(root) }

        let qualification = try await TestToolQualificationFixtures.qualificationRecord(
            for: drcDescriptor(),
            projectRoot: root
        )
        let descriptor = qualification.descriptor
        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-1",
                intent: "Run DRC with human review",
                stages: [
                    FlowStageDefinition(
                        stageID: "001-drc",
                        displayName: "DRC",
                        requiredTool: drcRequirement(requiredEvidenceKinds: [.corpus]),
                        requiresApproval: true
                    ),
                ]
            ),
            toolRegistry: try ToolRegistry(descriptors: [descriptor]),
            healthResults: [descriptor.toolID: qualification.health],
            executors: [
                StubStageExecutor(stageID: "001-drc", toolID: "native-drc", status: .succeeded),
            ]
        )
        #expect(result.status == .blocked)

        _ = try await makeTestApprovalRecorder(projectRoot: root).recordApproval(
            FlowGateApprovalRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-1",
                stageID: "001-drc",
                verdict: .approved,
                reviewer: "reviewer-1",
                note: "approved after reviewing DRC"
            )
        )
        try await TestFlowInfrastructure.bound(to: root).writeDesignDiff(
            DesignDiff(
                runID: "run-1",
                title: "DRC review proposal",
                actor: "agent-1",
                changes: [
                    DesignDiffChange(
                        changeID: "change-1",
                        domain: .layout,
                        operation: .replace,
                        path: "/cells/INV/layout/shapes/met1/rail",
                        before: .object(["width": .number(0.14)]),
                        after: .object(["width": .number(0.20)]),
                        summary: "Widen the met1 rail for DRC review."
                    ),
                ]
            ),
            inProjectAt: root
        )
        try await TestFlowInfrastructure.bound(to: root).appendRunAction(
            FlowRunActionRecord(
                actionID: "action-1",
                runID: "run-1",
                stageID: "001-drc",
                actor: FlowRunActor(kind: .agent, identifier: "agent-1"),
                actionKind: "loadRunReview",
                status: .blocked,
                diagnostics: [
                    FlowRunDiagnostic(
                        severity: .warning,
                        code: "APPROVAL_PENDING",
                        message: "Stage awaits approval."
                    ),
                ]
            ),
            inProjectAt: root
        )

        let ledger = try await TestFlowInfrastructure.bound(to: root).loadRunLedger(runID: "run-1")
        #expect(ledger.runID == "run-1")
        #expect(ledger.runManifest.status == .blocked)
        #expect(ledger.runManifest.status == .blocked)
        #expect(ledger.stages.count == 1)
        #expect(ledger.stages[0].stageID == "001-drc")
        #expect(ledger.stages[0].gates.contains {
            $0.gateID == "tool-trust" && $0.status == .passed
        })
        #expect(ledger.stages[0].gates.contains {
            $0.gateID == "approval" && $0.status == .incomplete
        })

        let toolchain = try #require(ledger.toolchain)
        let record = try #require(toolchain.stages.first)
        #expect(record.stageID == "001-drc")
        #expect(record.selectedToolID == "native-drc")
        #expect(record.selectedDecision?.status == .eligible)
        #expect(record.selectedHealth?.evidence.contains { $0.kind == .corpus } == true)
        let designDiff = try #require(ledger.designDiff)
        #expect(designDiff.runID == "run-1")
        #expect(designDiff.reviewState == .proposed)
        #expect(designDiff.changes.first?.path == "/cells/INV/layout/shapes/met1/rail")
        let action = try #require(ledger.actions.first { $0.actionID == "action-1" })
        #expect(action.actionID == "action-1")
        #expect(action.actor.kind == .agent)
        #expect(action.diagnostics.first?.code == "APPROVAL_PENDING")
        #expect(ledger.actions.contains {
            $0.actionKind == FlowRunReviewDecisionKind.approval.rawValue
                && $0.actor.kind == .human
        })

        let approval = try #require(ledger.approvals.first)
        #expect(approval.runID == "run-1")
        #expect(approval.stageID == "001-drc")
        #expect(approval.verdict == .approved)
    }

    @Test func runLedgerLoaderRejectsTerminalRunMissingPlannedStageResult() async throws {
        let root = try makeTemporaryRoot("run-ledger-missing-stage-result")
        defer { removeTemporaryRoot(root) }

        _ = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-1",
                intent: "Run DRC",
                stages: [
                    FlowStageDefinition(stageID: "001-drc", displayName: "DRC"),
                ]
            ),
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: [
                StubStageExecutor(stageID: "001-drc", toolID: "native-drc", status: .succeeded),
            ]
        )
        try FileManager.default.removeItem(
            at: root.appending(path: ".xcircuite/runs/run-1/stages/001-drc/result.json")
        )

        do {
            _ = try await TestFlowInfrastructure.bound(to: root).loadRunLedger(runID: "run-1")
            Issue.record("Expected missing stage result to fail closed")
        } catch {
            #expect(FileManager.default.fileExists(
                atPath: root.appending(path: ".xcircuite/runs/run-1/stages/001-drc/result.json").path()
            ) == false)
        }
    }

    @Test func runLedgerLoaderRejectsUnsafeRunID() async throws {
        let root = try makeTemporaryRoot("run-ledger-unsafe")
        defer { removeTemporaryRoot(root) }

        await #expect(throws: FlowIdentifierValidationError.self) {
            try await TestFlowInfrastructure.bound(to: root).loadRunLedger(runID: "../escape")
        }
    }

    @Test func stageBlocksWhenSelectedToolDoesNotMatchExecutorTool() async throws {
        let root = try makeTemporaryRoot("tool-mismatch")
        defer { removeTemporaryRoot(root) }

        let qualification = try await TestToolQualificationFixtures.qualificationRecord(
            for: drcDescriptor(),
            projectRoot: root
        )
        let descriptor = qualification.descriptor
        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-1",
                intent: "Run DRC",
                stages: [
                    FlowStageDefinition(
                        stageID: "001-drc",
                        displayName: "DRC",
                        requiredTool: drcRequirement()
                    ),
                ]
            ),
            toolRegistry: try ToolRegistry(descriptors: [descriptor]),
            healthResults: [descriptor.toolID: qualification.health],
            executors: [
                StubStageExecutor(stageID: "001-drc", toolID: "other-drc", status: .succeeded),
            ]
        )

        #expect(result.status == .blocked)
        #expect(result.stages[0].diagnostics.contains { $0.code == "EXECUTOR_TOOL_MISMATCH" })
        #expect(fileExists(".xcircuite/runs/run-1/stages/001-drc/result.json", in: root))
    }

    @Test func toolSelectionPrefersExecutorToolAmongEligibleCandidates() async throws {
        let root = try makeTemporaryRoot("tool-selection-prefers-executor")
        defer { removeTemporaryRoot(root) }

        // Two registered tools are eligible for the same operation; the
        // alphabetically-first one is NOT the stage executor's tool. The
        // orchestrator must select the executor's own tool instead of
        // blocking the stage with EXECUTOR_TOOL_MISMATCH.
        let competing = drcDescriptor()
        var executorOwned = drcDescriptor()
        executorOwned.toolID = "zeta-drc"
        executorOwned.displayName = "Zeta DRC"
        let competingQualification = try await TestToolQualificationFixtures.qualificationRecord(
            for: competing,
            projectRoot: root
        )
        let executorQualification = try await TestToolQualificationFixtures.qualificationRecord(
            for: executorOwned,
            projectRoot: root,
            corpusEvidenceID: "corpus-2"
        )

        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-1",
                intent: "Run DRC",
                stages: [
                    FlowStageDefinition(
                        stageID: "001-drc",
                        displayName: "DRC",
                        requiredTool: drcRequirement()
                    ),
                ]
            ),
            toolRegistry: try ToolRegistry(descriptors: [
                competingQualification.descriptor,
                executorQualification.descriptor,
            ]),
            healthResults: [
                competing.toolID: competingQualification.health,
                executorOwned.toolID: executorQualification.health,
            ],
            executors: [
                StubStageExecutor(stageID: "001-drc", toolID: executorOwned.toolID, status: .succeeded),
            ]
        )

        #expect(result.status == .succeeded)
        #expect(result.stages[0].status == .succeeded)
        #expect(!result.stages[0].diagnostics.contains { $0.code == "EXECUTOR_TOOL_MISMATCH" })
        let toolchain = try await readToolchainManifest(in: root, runID: "run-1")
        #expect(toolchain.stages.first { $0.stageID == "001-drc" }?.selectedToolID == executorOwned.toolID)
    }

    @Test func executorFailurePersistsFailedStageAndRunManifest() async throws {
        let root = try makeTemporaryRoot("executor-failure")
        defer { removeTemporaryRoot(root) }

        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-1",
                intent: "Run DRC",
                stages: [
                    FlowStageDefinition(stageID: "001-drc", displayName: "DRC"),
                    FlowStageDefinition(stageID: "002-lvs", displayName: "LVS"),
                ]
            ),
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: [
                ThrowingStageExecutor(stageID: "001-drc", toolID: "drc-tool"),
                StubStageExecutor(stageID: "002-lvs", toolID: "lvs-tool", status: .succeeded),
            ]
        )

        #expect(result.status == .failed)
        #expect(result.stages.count == 1)
        #expect(result.stages[0].status == .failed)
        #expect(result.stages[0].diagnostics.contains { $0.code == "STAGE_EXECUTOR_FAILED" })
        #expect(fileExists(".xcircuite/runs/run-1/stages/001-drc/result.json", in: root))
        #expect(!fileExists(".xcircuite/runs/run-1/stages/002-lvs/result.json", in: root))

        let runManifest = try await TestFlowInfrastructure.bound(to: root).readJSON(
            FlowRunManifest.self,
            from: root.appending(path: ".xcircuite/runs/run-1/manifest.json")
        )
        #expect(runManifest.status == .failed)
    }

    @Test func retryPolicyRetriesRetryableFailedStageAndPersistsAttempts() async throws {
        let root = try makeTemporaryRoot("retry-success")
        defer { removeTemporaryRoot(root) }

        let script = StageResultScript(results: [
            FlowStageResult(
                stageID: "001-drc",
                status: .failed,
                diagnostics: [
                    FlowDiagnostic(
                        severity: .error,
                        code: "TRANSIENT_TOOL_FAILURE",
                        message: "Temporary tool failure."
                    ),
                ]
            ),
            FlowStageResult(stageID: "001-drc", status: .succeeded),
        ])

        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-retry-success",
                intent: "Retry transient DRC failure",
                stages: [
                    FlowStageDefinition(
                        stageID: "001-drc",
                        displayName: "DRC",
                        retryPolicy: FlowStageRetryPolicy(
                            maxAttempts: 2,
                            retryableDiagnosticCodes: ["TRANSIENT_TOOL_FAILURE"]
                        )
                    ),
                ]
            ),
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: [
                ScriptedStageExecutor(stageID: "001-drc", toolID: "drc-tool", script: script),
            ]
        )

        #expect(result.status == .succeeded)
        #expect(await script.executionCount() == 2)
        let executionAttemptIDs = await script.executionAttemptIDs()
        #expect(executionAttemptIDs.count == 2)
        #expect(executionAttemptIDs.allSatisfy { $0 != nil })
        #expect(Set(executionAttemptIDs.compactMap { $0 }).count == 2)
        let stage = try #require(result.stages.first)
        #expect(stage.attempts.count == 2)
        #expect(stage.attempts[0].retryDecision.shouldRetry)
        #expect(stage.attempts[0].retryDecision.reason == .retryableDiagnosticMatched)
        #expect(stage.attempts[1].retryDecision.shouldRetry == false)
        #expect(stage.attempts[1].retryDecision.reason == .stageDidNotFail)

        let attempts = try await TestFlowInfrastructure.bound(to: root).readJSON(
            [FlowStageAttemptRecord].self,
            from: root.appending(path: ".xcircuite/runs/run-retry-success/stages/001-drc/attempts.json")
        )
        #expect(attempts.map(\.attemptIndex) == [1, 2])

        let ledger = try await TestFlowInfrastructure.bound(to: root).loadRunLedger(runID: "run-retry-success")
        #expect(ledger.progressEvents.map(\.kind).contains(.stageRetryScheduled))
        let summary = DefaultFlowRunLedgerSummarizer().summarize(ledger)
        #expect(summary.stages.first?.attemptCount == 2)
        #expect(summary.stages.first?.retryCount == 1)
        #expect(summary.nextActions.contains { $0.kind == "reviewRetryAttempts" })

        let manifest = try await TestFlowInfrastructure.bound(to: root).readJSON(
            FlowRunManifest.self,
            from: root.appending(path: ".xcircuite/runs/run-retry-success/manifest.json")
        )
        #expect(manifest.artifacts.contains {
            $0.logicalID == "001-drc-attempts"
                && (try? $0.requireLocalRelativePath().stringValue) == "runs/run-retry-success/stages/001-drc/attempts.json"
        })

        let bundle = try await makeTestReviewBundler(projectRoot: root).makeReviewBundle(
            runID: "run-retry-success",
            workspaceID: try testWorkspaceID(for: root)
        )
        #expect(bundle.artifacts.contains { $0.purpose == .stageAttempts })
    }

    @Test func retryPolicyDoesNotRetryNonRetryableFailure() async throws {
        let root = try makeTemporaryRoot("retry-nonretryable")
        defer { removeTemporaryRoot(root) }

        let script = StageResultScript(results: [
            FlowStageResult(
                stageID: "001-drc",
                status: .failed,
                diagnostics: [
                    FlowDiagnostic(
                        severity: .error,
                        code: "PERMANENT_RULE_ERROR",
                        message: "The rule deck is invalid."
                    ),
                ]
            ),
        ])

        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-retry-nonretryable",
                intent: "Do not retry permanent DRC failure",
                stages: [
                    FlowStageDefinition(
                        stageID: "001-drc",
                        displayName: "DRC",
                        retryPolicy: FlowStageRetryPolicy(
                            maxAttempts: 3,
                            retryableDiagnosticCodes: ["TRANSIENT_TOOL_FAILURE"]
                        )
                    ),
                ]
            ),
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: [
                ScriptedStageExecutor(stageID: "001-drc", toolID: "drc-tool", script: script),
            ]
        )

        #expect(result.status == .failed)
        #expect(await script.executionCount() == 1)
        let stage = try #require(result.stages.first)
        #expect(stage.attempts.count == 1)
        #expect(stage.attempts[0].retryDecision.shouldRetry == false)
        #expect(stage.attempts[0].retryDecision.reason == .notRetryable)

        let ledger = try await TestFlowInfrastructure.bound(to: root).loadRunLedger(runID: "run-retry-nonretryable")
        #expect(!ledger.progressEvents.map(\.kind).contains(.stageRetryScheduled))
    }

    @Test func retryPolicyDoesNotRetryCancellation() async throws {
        let root = try makeTemporaryRoot("retry-cancellation")
        defer { removeTemporaryRoot(root) }

        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: FlowOperationRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-retry-cancellation",
                intent: "Do not retry cancelled DRC",
                stages: [
                    FlowStageDefinition(
                        stageID: "001-drc",
                        displayName: "DRC",
                        retryPolicy: FlowStageRetryPolicy(
                            maxAttempts: 3,
                            retryableDiagnosticCodes: [
                                "RUN_CANCELLATION_REQUESTED",
                                "STAGE_EXECUTOR_FAILED",
                            ]
                        )
                    ),
                ]
            ),
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: [
                CooperativeCancellationStageExecutor(
                    stageID: "001-drc",
                    toolID: "drc-tool",
                    cancellationRecorder: await makeTestCancellationRecorder(projectRoot: root)
                ),
            ]
        )

        #expect(result.status == .cancelled)
        let stage = try #require(result.stages.first)
        #expect(stage.attempts.count == 1)
        #expect(stage.attempts[0].retryDecision.shouldRetry == false)
        #expect(stage.attempts[0].retryDecision.reason == .cancellationObserved)

        let ledger = try await TestFlowInfrastructure.bound(to: root).loadRunLedger(runID: "run-retry-cancellation")
        #expect(!ledger.progressEvents.map(\.kind).contains(.stageRetryScheduled))
    }

    @Test func invalidRetryPolicyThrowsBeforeWritingRunArtifacts() async throws {
        let root = try makeTemporaryRoot("invalid-retry-policy")
        defer { removeTemporaryRoot(root) }

        await #expect(throws: FlowExecutionError.self) {
            try await makeTestOrchestrator(projectRoot: root).run(
                request: FlowOperationRequest(
                    workspaceID: try testWorkspaceID(for: root),
                    runID: "run-invalid-retry-policy",
                    intent: "Reject invalid retry policy",
                    stages: [
                        FlowStageDefinition(
                            stageID: "001-drc",
                            displayName: "DRC",
                            retryPolicy: FlowStageRetryPolicy(
                                maxAttempts: 0,
                                retryableDiagnosticCodes: ["TRANSIENT_TOOL_FAILURE"]
                            )
                        ),
                    ]
                ),
                toolRegistry: ToolRegistry(),
                healthResults: [:],
                executors: [
                    StubStageExecutor(stageID: "001-drc", toolID: "drc-tool", status: .succeeded),
                ]
            )
        }
        #expect(!fileExists(".xcircuite/runs/run-invalid-retry-policy", in: root, isDirectory: true))
    }

    @Test func missingExecutorThrowsBeforeWritingRunArtifacts() async throws {
        let root = try makeTemporaryRoot("missing-executor")
        defer { removeTemporaryRoot(root) }

        await #expect(throws: FlowExecutionError.self) {
            try await makeTestOrchestrator(projectRoot: root).run(
                request: FlowOperationRequest(
                    workspaceID: try testWorkspaceID(for: root),
                    runID: "run-1",
                    intent: "Run DRC and LVS",
                    stages: [
                        FlowStageDefinition(stageID: "001-drc", displayName: "DRC"),
                        FlowStageDefinition(stageID: "002-lvs", displayName: "LVS"),
                    ]
                ),
                toolRegistry: ToolRegistry(),
                healthResults: [:],
                executors: [
                    StubStageExecutor(stageID: "001-drc", toolID: "drc-tool", status: .succeeded),
                ]
            )
        }
        #expect(!fileExists(".xcircuite/runs/run-1", in: root, isDirectory: true))
    }

    @Test func duplicateStageIDsThrowTypedErrorBeforeWritingRunArtifacts() async throws {
        let root = try makeTemporaryRoot("duplicate-stage")
        defer { removeTemporaryRoot(root) }

        let request = FlowOperationRequest(
            workspaceID: try testWorkspaceID(for: root),
            runID: "run-1",
            intent: "Run DRC",
            stages: [
                FlowStageDefinition(stageID: "001-drc", displayName: "DRC"),
                FlowStageDefinition(stageID: "001-drc", displayName: "DRC duplicate"),
            ]
        )

        await #expect(throws: FlowExecutionError.self) {
            try await makeTestOrchestrator(projectRoot: root).run(
                request: request,
                toolRegistry: ToolRegistry(),
                healthResults: [:],
                executors: [
                    StubStageExecutor(stageID: "001-drc", toolID: "drc-tool", status: .succeeded),
                ]
            )
        }
        #expect(!fileExists(".xcircuite/runs/run-1", in: root, isDirectory: true))
    }

    @Test func pathUnsafeRunIDThrowsBeforeWritingRunArtifacts() async throws {
        let root = try makeTemporaryRoot("unsafe-run-id")
        defer { removeTemporaryRoot(root) }

        await #expect(throws: FlowIdentifierValidationError.self) {
            try await makeTestOrchestrator(projectRoot: root).run(
                request: FlowOperationRequest(
                    workspaceID: try testWorkspaceID(for: root),
                    runID: "../escape",
                    intent: "Run DRC",
                    stages: [
                        FlowStageDefinition(stageID: "001-drc", displayName: "DRC"),
                    ]
                ),
                toolRegistry: ToolRegistry(),
                healthResults: [:],
                executors: [
                    StubStageExecutor(stageID: "001-drc", toolID: "drc-tool", status: .succeeded),
                ]
            )
        }
        #expect(!fileExists("escape", in: root))
    }

    private func drcRequirement(
        requiredEvidenceKinds: [ToolEvidenceKind] = [],
        requiredQualifiedEvidenceKinds: [ToolEvidenceKind] = [],
        maximumEvidenceAgeSeconds: TimeInterval? = nil
    ) -> ToolTrustRequirement {
        ToolTrustRequirement(
            kind: .drc,
            operationID: "run-drc",
            minimumLevel: .smokeChecked,
            requiredInputFormats: [.oasis],
            requiredOutputFormats: [.json],
            requiredEvidenceKinds: requiredEvidenceKinds,
            requiredQualifiedEvidenceKinds: requiredQualifiedEvidenceKinds,
            maximumEvidenceAgeSeconds: maximumEvidenceAgeSeconds
        )
    }

    private func drcDescriptor() -> ToolDescriptor {
        ToolDescriptor(
            toolID: "native-drc",
            displayName: "Native DRC",
            kind: .drc,
            version: "1.0.0",
            capabilities: [
                ToolCapability(
                    operationID: "run-drc",
                    inputFormats: [.oasis],
                    outputFormats: [.json]
                ),
            ],
            trustProfile: ToolTrustProfile(level: .smokeChecked),
            environment: ToolEnvironment(platform: "macOS")
        )
    }

    private func makeTemporaryRoot(_ name: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "DefaultFlowOrchestratorTests-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func removeTemporaryRoot(_ root: URL) {
        let path = root.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else {
            return
        }

        do {
            try FileManager.default.removeItem(at: root)
        } catch {
            Issue.record("Failed to remove temporary root: \(error)")
        }
    }

    private func fileExists(_ relativePath: String, in root: URL, isDirectory expectedDirectory: Bool? = nil) -> Bool {
        var isDirectory: ObjCBool = false
        let path = root.appending(path: relativePath).path(percentEncoded: false)
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        if let expectedDirectory {
            return exists && isDirectory.boolValue == expectedDirectory
        }
        return exists
    }

    private func copyProgressStressArtifactIfRequested(root: URL, runID: String) throws {
        guard let outputPath = ProcessInfo.processInfo.environment["LSI_PROGRESS_STRESS_ARTIFACT_OUT"],
              !outputPath.isEmpty else {
            return
        }
        let source = root.appending(path: ".xcircuite/runs/\(runID)/progress.jsonl")
        let destination = URL(filePath: outputPath)
        let destinationPath = destination.path(percentEncoded: false)
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if FileManager.default.fileExists(atPath: destinationPath) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: source, to: destination)
    }

    private func readToolchainManifest(in root: URL, runID: String) async throws -> FlowToolchainManifest {
        try await TestFlowInfrastructure.bound(to: root).readJSON(
            FlowToolchainManifest.self,
            from: root.appending(path: ".xcircuite/runs/\(runID)/toolchain.json")
        )
    }

    private func assertToolchainArtifact(in root: URL, runID: String) async throws -> FlowArtifactBinding {
        let runManifest = try await TestFlowInfrastructure.bound(to: root).readJSON(
            FlowRunManifest.self,
            from: root.appending(path: ".xcircuite/runs/\(runID)/manifest.json")
        )
        let path = "runs/\(runID)/toolchain.json"
        let binding = try #require(runManifest.artifacts.first {
            (try? $0.requireLocalRelativePath().stringValue) == path
        })
        #expect(binding.kind == .other)
        #expect(binding.format == .json)
        let sha256 = binding.reference.digest.hexadecimalValue
        #expect(!sha256.isEmpty)
        #expect(binding.producer?.identifier == runID)
        return binding
    }
}

private struct StubStageExecutor: FlowStageExecutor {
    let stageID: String
    let toolID: String
    let status: FlowStageStatus

    func execute(
        stage: FlowStageDefinition,
        context: FlowExecutionContext
    ) async throws -> FlowStageResult {
        FlowStageResult(stageID: stage.stageID, status: status)
    }
}

private actor StageInputRecorder {
    private var recorded: [FlowArtifactBinding] = []

    func record(_ artifacts: [FlowArtifactBinding]) {
        recorded = artifacts
    }

    func artifacts() -> [FlowArtifactBinding] {
        recorded
    }
}

private struct StageInputRecordingExecutor: FlowStageExecutor {
    let stageID: String
    let toolID: String
    let recorder: StageInputRecorder

    func execute(
        stage: FlowStageDefinition,
        context: FlowExecutionContext
    ) async throws -> FlowStageResult {
        await recorder.record(context.stageInputArtifacts)
        return FlowStageResult(stageID: stage.stageID, status: .succeeded)
    }
}

private struct TestRunArtifactPreparer: FlowRunArtifactPreparing {
    let infrastructure: TestFlowInfrastructure
    let path: String
    let payload: Data

    func prepareArtifacts(
        runID: String,
        workspaceID: FlowWorkspaceID
    ) async throws -> [FlowArtifactBinding] {
        let binding = try await infrastructure.persistArtifact(
            content: payload,
            logicalID: "toolchain-profile",
            relativePath: try FlowArtifactPath.relative(path),
            descriptor: ArtifactDescriptor(role: .input, kind: .other, format: .json),
            runID: runID,
            producer: nil,
            mode: .immutable
        )
        return [binding]
    }
}

private struct ThrowingRunArtifactPreparer: FlowRunArtifactPreparing {
    func prepareArtifacts(
        runID: String,
        workspaceID: FlowWorkspaceID
    ) async throws -> [FlowArtifactBinding] {
        throw StubStageError.executionFailed
    }
}

private enum SetupFault: Error {
    case progressWriteFailed
    case injectedLedgerSaveFailure
}

private struct FailingProgressPersistence: FlowRunProgressPersisting {
    let underlying: any FlowRunProgressPersisting

    func appendProgressEvent(
        runID: String,
        kind: FlowRunProgressEventKind,
        stageID: String?,
        stageStatus: FlowStageStatus?,
        runStatus: FlowRunStatus?,
        message: String,
        createdAt: Date
    ) async throws -> FlowRunProgressEvent {
        throw SetupFault.progressWriteFailed
    }

    func loadProgressEvents(runID: String) async throws -> [FlowRunProgressEvent] {
        try await underlying.loadProgressEvents(runID: runID)
    }

    func persistCancellationRequest(
        _ request: FlowRunCancellationRequest
    ) async throws -> FlowArtifactBinding {
        try await underlying.persistCancellationRequest(request)
    }

    func loadCancellationRequest(runID: String) async throws -> FlowRunCancellationRequest? {
        try await underlying.loadCancellationRequest(runID: runID)
    }

    func runControlArtifacts(runID: String) async throws -> [FlowArtifactBinding] {
        try await underlying.runControlArtifacts(runID: runID)
    }
}

private actor FailingNthProgressPersistence: FlowRunProgressPersisting {
    let underlying: any FlowRunProgressPersisting
    let failingAppendIndex: Int
    private var appendCount = 0

    init(
        underlying: any FlowRunProgressPersisting,
        failingAppendIndex: Int
    ) {
        self.underlying = underlying
        self.failingAppendIndex = failingAppendIndex
    }

    func appendProgressEvent(
        runID: String,
        kind: FlowRunProgressEventKind,
        stageID: String?,
        stageStatus: FlowStageStatus?,
        runStatus: FlowRunStatus?,
        message: String,
        createdAt: Date
    ) async throws -> FlowRunProgressEvent {
        appendCount += 1
        guard appendCount != failingAppendIndex else {
            throw SetupFault.progressWriteFailed
        }
        return try await underlying.appendProgressEvent(
            runID: runID,
            kind: kind,
            stageID: stageID,
            stageStatus: stageStatus,
            runStatus: runStatus,
            message: message,
            createdAt: createdAt
        )
    }

    func loadProgressEvents(runID: String) async throws -> [FlowRunProgressEvent] {
        try await underlying.loadProgressEvents(runID: runID)
    }

    func persistCancellationRequest(
        _ request: FlowRunCancellationRequest
    ) async throws -> FlowArtifactBinding {
        try await underlying.persistCancellationRequest(request)
    }

    func loadCancellationRequest(runID: String) async throws -> FlowRunCancellationRequest? {
        try await underlying.loadCancellationRequest(runID: runID)
    }

    func runControlArtifacts(runID: String) async throws -> [FlowArtifactBinding] {
        try await underlying.runControlArtifacts(runID: runID)
    }
}

private actor FailAfterInitialLedgerSave: FlowRunLedgerPersisting {
    let underlying: any FlowRunLedgerPersisting
    private var saveCount = 0

    init(underlying: any FlowRunLedgerPersisting) {
        self.underlying = underlying
    }

    func admitRunInitialStart(_ proposal: FlowRunLedger, expectedRevision: Int) async throws -> FlowRunLedger {
        try await underlying.admitRunInitialStart(proposal, expectedRevision: expectedRevision)
    }

    func admitRunResume(_ proposal: FlowRunLedger, expectedRevision: Int,
        expectedStatus: FlowRunStatus, expectedPlan: FlowArtifactBinding) async throws -> FlowRunLedger {
        try await underlying.admitRunResume(proposal, expectedRevision: expectedRevision,
            expectedStatus: expectedStatus, expectedPlan: expectedPlan)
    }

    func loadRunLedger(runID: String) async throws -> FlowRunLedger {
        try await underlying.loadRunLedger(runID: runID)
    }

    func createRunLedger(_ ledger: FlowRunLedger) async throws -> FlowRunLedger {
        let created = try await underlying.createRunLedger(ledger)
        saveCount += 1
        return created
    }

    func saveRunLedger(_ ledger: FlowRunLedger) async throws -> FlowRunLedger {
        defer { saveCount += 1 }
        guard saveCount == 0 else {
            throw SetupFault.injectedLedgerSaveFailure
        }
        return try await underlying.saveRunLedger(ledger)
    }
}

private func testProducer() throws -> ProducerIdentity {
    try ProducerIdentity(
        kind: .library,
        identifier: "design-flow-kernel-tests",
        version: "1"
    )
}

private struct ThrowingStageExecutor: FlowStageExecutor {
    let stageID: String
    let toolID: String

    func execute(
        stage: FlowStageDefinition,
        context: FlowExecutionContext
    ) async throws -> FlowStageResult {
        throw StubStageError.executionFailed
    }
}

private actor StageResultScript {
    private var results: [FlowStageResult]
    private var count: Int = 0
    private var attemptIDs: [FlowStageExecutionAttemptID?] = []

    init(results: [FlowStageResult]) {
        self.results = results
    }

    func nextResult(
        attemptID: FlowStageExecutionAttemptID?
    ) throws -> FlowStageResult {
        count += 1
        attemptIDs.append(attemptID)
        guard !results.isEmpty else {
            throw StubStageError.executionFailed
        }
        return results.removeFirst()
    }

    func executionCount() -> Int {
        count
    }

    func executionAttemptIDs() -> [FlowStageExecutionAttemptID?] {
        attemptIDs
    }
}

private actor ProgressLineSink {
    private var state: [FlowRunProgressEvent] = []

    func append(_ event: FlowRunProgressEvent) {
        state.append(event)
    }

    func events() -> [FlowRunProgressEvent] {
        state
    }
}

private struct ScriptedStageExecutor: FlowStageExecutor {
    let stageID: String
    let toolID: String
    let script: StageResultScript

    func execute(
        stage: FlowStageDefinition,
        context: FlowExecutionContext
    ) async throws -> FlowStageResult {
        try await script.nextResult(attemptID: context.stageExecutionAttemptID)
    }
}

private struct DelayedScriptedStageExecutor: FlowStageExecutor {
    let stageID: String
    let toolID: String
    let script: StageResultScript
    let delayNanoseconds: UInt64

    func execute(
        stage: FlowStageDefinition,
        context: FlowExecutionContext
    ) async throws -> FlowStageResult {
        try await Task.sleep(nanoseconds: delayNanoseconds)
        return try await script.nextResult(
            attemptID: context.stageExecutionAttemptID
        )
    }
}

private struct CooperativeCancellationStageExecutor: FlowStageExecutor {
    let stageID: String
    let toolID: String
    let cancellationRecorder: any FlowRunCancellationRecording

    func execute(
        stage: FlowStageDefinition,
        context: FlowExecutionContext
    ) async throws -> FlowStageResult {
        _ = try await cancellationRecorder.requestCancellation(
            workspaceID: context.workspaceID,
            runID: context.runID,
            requestedBy: toolID,
            reason: "cooperative cancellation checkpoint"
        )
        try await context.checkCancellation()
        return FlowStageResult(stageID: stage.stageID, status: .succeeded)
    }
}

private enum StubStageError: Error {
    case executionFailed
}

// MARK: - Approval gate (P4)

@Suite("Approval gate")
struct ApprovalGateTests {
    @Test func approvalAbsentBlocksTheRunUntilDecided() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "dfk-approval-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { removeTemporaryItem(root) }

        var request = FlowOperationRequest(
            workspaceID: try testWorkspaceID(for: root),
            runID: "run-approve",
            intent: "Approval flow",
            stages: [
                FlowStageDefinition(stageID: "001-drc", displayName: "DRC", requiresApproval: true),
                FlowStageDefinition(stageID: "002-ship", displayName: "Ship"),
            ]
        )
        let executors: [any FlowStageExecutor] = [
            StubStageExecutor(stageID: "001-drc", toolID: "drc-tool", status: .succeeded),
            StubStageExecutor(stageID: "002-ship", toolID: "ship-tool", status: .succeeded),
        ]

        // 1. No decision recorded: the run blocks at the gate; the
        //    second stage never runs.
        let blocked = try await makeTestOrchestrator(projectRoot: root).run(
            request: request,
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: executors
        )
        #expect(blocked.status == .blocked)
        #expect(blocked.stages.count == 1)
        #expect(blocked.stages[0].gates.contains {
            $0.gateID == "approval" && $0.status == .incomplete
        })

        // 2. The cockpit records the decision; re-running the same runID
        //    resumes past the gate.
        _ = try await makeTestApprovalRecorder(projectRoot: root).recordApproval(
            FlowGateApprovalRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-approve",
                stageID: "001-drc",
                verdict: .approved,
                reviewer: "reviewer-1",
                note: "looks clean"
            )
        )
        request.allowExistingRun = true
        let resumed = try await makeTestOrchestrator(projectRoot: root).run(
            request: request,
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: executors
        )
        #expect(resumed.status == .succeeded)
        #expect(resumed.stages.count == 2)
        #expect(resumed.stages[0].gates.contains {
            $0.gateID == "approval" && $0.status == .passed
        })
    }

    @Test func rejectionFailsTheStage() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "dfk-reject-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { removeTemporaryItem(root) }

        var request = FlowOperationRequest(
            workspaceID: try testWorkspaceID(for: root),
            runID: "run-reject",
            intent: "Approval flow",
            stages: [
                FlowStageDefinition(stageID: "001-drc", displayName: "DRC", requiresApproval: true),
            ]
        )
        let initial = try await makeTestOrchestrator(projectRoot: root).run(
            request: request,
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: [
                StubStageExecutor(stageID: "001-drc", toolID: "drc-tool", status: .succeeded),
            ]
        )
        #expect(initial.status == .blocked)
        _ = try await makeTestApprovalRecorder(projectRoot: root).recordApproval(
            FlowGateApprovalRequest(
                workspaceID: try testWorkspaceID(for: root),
                runID: "run-reject",
                stageID: "001-drc",
                verdict: .rejected,
                reviewer: "reviewer-1",
                note: "needs a wider rail"
            )
        )

        request.allowExistingRun = true

        let result = try await makeTestOrchestrator(projectRoot: root).run(
            request: request,
            toolRegistry: ToolRegistry(),
            healthResults: [:],
            executors: [
                StubStageExecutor(stageID: "001-drc", toolID: "drc-tool", status: .succeeded),
            ]
        )
        #expect(result.status == .failed)
        #expect(result.stages[0].gates.contains {
            $0.gateID == "approval" && $0.status == .failed
        })
        #expect(result.stages[0].diagnostics.contains { $0.code == "STAGE_REJECTED" })
    }

    private func removeTemporaryItem(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            Issue.record("Failed to remove temporary item: \(error)")
        }
    }
}
