# DesignFlowKernel design

## Stage III Lifecycle Contract

Parent: [LSI system design](../../DESIGN.md). This package owns lifecycle policy;
Xcircuite owns durable storage and CLI composition. The supported target remains
macOS 14+ native SwiftPM. No new facade, executable, or persisted schema is added.

```text
Exact attested snapshot and plan
  -> kernel running proposal
  -> atomic storage admission
       -> winner: cancellation checkpoint -> preparation -> progress -> stages
       -> loser: typed refusal, without finalizing or modifying the winner
```

`FlowRunLedgerPersisting.admitRunInitialStart(_:expectedRevision:)` is a required
atomic operation with no default. It admits only an exact created snapshot whose
plan is nil and whose retained artifacts contain no `run-plan` binding. The kernel
binds the requested first typed plan and prepares running/next-revision lifecycle
fields. Storage compares current revision and created/no-plan state, validates the
complete proposed projection and attests all retained candidate evidence in the
same durable transaction that commits the proposal. Candidate actions, artifacts,
design diff, progress and all other non-lifecycle fields remain unchanged. The
public pure `FlowRunLedgerCoordinator.validateInitialStartAdmission` owns that
projection check; storage owns bytes and commit atomicity. Revision overflow and
stale/status/plan/projection/integrity conflicts fail without mutation.

The existing-run orchestrator distinguishes this first start from failed/blocked
resume before any workspace/artifact preparation, plan persistence, progress or
stage dispatch. A losing caller never terminalizes the winner. A retained stop is
observed after admission and suppresses preparation and execution. Setup failure
after ownership uses the existing explicit failure terminalization; it never
fabricates a retained plan or weakens later resume's exact-plan requirement. New
run creation retains its existing atomic-create path. There is no crash takeover,
schema change or load/save fallback. Host owns separate-store/process races and
actual same-candidate verification; kernel lifecycle tests own the first-start,
competing caller and pure admission refusal boundary.

`FlowRunLedgerPersisting.admitRunResume(_:expectedRevision:expectedStatus:expectedPlan:)`
is a required atomic operation, without a read/save default. The kernel permits
only failed/blocked snapshots and prepares the running proposal. Storage compares
the current revision, status, exact canonical plan binding and decoded plan with
the proposal under its cross-process transaction boundary. It verifies retained
evidence and commits the running ledger before returning it. Only lifecycle fields
change; plan, stage history, approvals and artifact identities remain intact.
The pure `FlowRunLedgerCoordinator.validateResumeAdmission` owns shared lifecycle
projection validation inside that storage boundary; it performs no I/O or mutation.
The expected revision belongs to the snapshot actually validated by the resumer.
Admission precedes preparation, plan persistence, progress and executor dispatch.
Concurrent losers receive typed revision/status/plan/integrity failures and never
terminalize the winning execution. Cancellation that changes the snapshot causes
refusal; an already retained cancellation is observed before preparation.

Execution ownership lasts from admission through terminal publication. Subsequent
failed/blocked retries obtain a new admission for the same plan. Running,
succeeded, cancelled and partial runs cannot be admitted; crash takeover is not
introduced. The coordinator actor orders kernel calls, while storage atomicity
protects separate coordinators/processes. No callback or executor runs under the
storage critical section. Revision overflow fails before publication.

Every retry attempt checks cancellation before execution and after the executor
returns, including the final successful attempt. A retained stop suppresses retry
and downstream execution and produces a cancelled terminal run. Long operations
retain the executor's cooperative checkpoint responsibility.

Approval reuse validates exact plan/result identity and domain validation on both
the first application and later reuse. Host executor composition must forward
`FlowStageApprovalValidating`; raw completion and actor labels establish neither
independent tool qualification nor genuine human release authorization.

### Rejected Decision Revision

The only supported decision revision is the current rejected decision to approved
or waived for the same run, stage, plan and immutable original reviewed-result
bytes. `FlowRejectedApprovalRevision` owns the pure validator and legal rejected
stage projection. That projection preserves the original artifacts and attempt
history; its negative status never grants proof. The recorder uses the previous
approval's retained review binding as authority, and accepts the current stage
only when it equals that original result or its exact legal rejected projection.
An approved or waived decision cannot be reversed through this operation.

```text
Original immutable review -> rejected active decision -> rejected stage projection
                            -> exact revision + previous-decision CAS
                            -> approved/waived active decision -> normal resume
Old decision bytes/actions ---------------------------------> retained history
```

`FlowRunApprovalArtifactPersisting.reviseRejectedApprovalArtifact` is required
without a default. Storage compares exact revision and active previous approval,
invokes the pure validator, attests old/new/reference bytes and current decision
projections, then commits all changes atomically. One active approval per stage
remains in `ledger.approvals`. Old actions and reviewed snapshots remain intact;
a new decision action and immutable history artifact are appended. The existing
first-decision append operation remains unchanged.

The active `runs/<run>/approvals/<stage>.json` is a derived current projection.
History bytes use `runs/<run>/approvals/history/<stage>-<SHA256>.json`. Within this
operation alone, the prior canonical decision binding moves to history with its
same content reference, and the new history binding/action uses logical/action
ID `approval-<stage>-<newDigest>`. The action target is the new history path. Storage
regenerates the active projection and updates ledger/manifest in the same commit;
it does not normalize or replace the stage result during decision recording.
General save and first append cannot perform this migration. Missing, corrupt,
stale, racing or changed-candidate evidence refuses before partial publication.
Decision revision changes no ledger or approval record field.

[Decision revision tests](Tests/DesignFlowKernelTests/FlowRejectedApprovalRevisionTests.swift)
own reject/resume/revise/resume behavior, original artifact retention and validator
refusal. Host owns durable history migration, separate-store races,
byte attestation, and actual same-candidate CLI adoption. Host, Release and Studio
must adopt the final public protocol after both lifecycle sprints are committed.

Progress terminal status is derived from the latest run lifecycle epoch: a later
runStarted supersedes an earlier runFinished for the same resumed run.

Verification owner: [lifecycle regression tests](Tests/DesignFlowKernelTests/FlowLifecycleBoundaryTests.swift)
exercise cancellation, domain approval revalidation, progress epochs and competing
resume dispatch. Existing approval/rejection/waiver, retry and ledger suites remain
regression evidence. Host owns separate-store/process admission, actual
`xcircuite-flow` execution and physical-review consumer proof after exact adoption.
ToolQualification remains the independent trust authority; its public contract
is consumed through the pinned dependency, without duplicating qualification policy.

Use CircuiteFoundation and ToolQualification 26.1021.1 to compose with the
published logic and physical products. ToolQualification retains its source
implementation. Kernel persistence uses the existing decoding path without
supplying a custom digest control. Verify retention of original evidence,
refusal of missing and altered bytes, selection on resume, cancellation,
ledger reconciliation, timestamp projection and approval boundaries on macOS.
Historical results for the previous dependency versions remain scoped to those
versions. Host execution and release authorization require separate evidence.

## Responsibility boundary

DesignFlowKernel coordinates a semiconductor design flow. It does not
implement domain algorithms and it does not become a project model. Domain
engines remain independently executable and are supplied through
`FlowStageExecutor`.

Plans, repairs and the choice of the next operation belong to the caller. Review,
guard, ladder, packet and release documents state conditions and evidence only, as
required by the [responsibility boundary](SPEC.md#responsibility-boundary).

```mermaid
flowchart TD
    Foundation["CircuiteFoundation\nEngine / Artifact / Evidence / Diagnostic"]
    Kernel["DesignFlowKernel\nordering / gates / retry / resume"]
    Store["Injected ledger persistence\n(concrete storage outside kernel)"]
    Engines["Domain engines\nSPICE / DRC / LVS / PEX / timing"]
    Foundation --> Kernel
    Kernel --> Store
    Kernel --> Engines
    Engines --> Kernel
```

## Shared contract integration

- `FlowEngine` is the typed `CircuiteFoundation.Engine` boundary.
- `DefaultFlowEngine` invokes the orchestrator without a bridge or result
  projection layer.
- `FlowRunResult` directly provides `EvidenceManifest`, canonical artifact
  references, `DesignDiagnostic` values, and mandatory `ExecutionProvenance`.
- `FlowRunLedgerPersisting` is the asynchronous storage seam for run recovery.
  Implementations own durable writes and integrity checks; the kernel does not
  choose a filesystem layout.
- `FlowRunReviewLedgerLoading` loads structurally validated ledger metadata for
  review. Review then verifies every artifact independently, while resume,
  approval, and release continue to use an attested `FlowRunLedgerLoading`
  implementation.
- `FlowArtifactPersisting` is the canonical artifact seam. It persists, loads,
  and verifies `CircuiteFoundation.ArtifactReference` values while leaving the
  concrete namespace and filesystem boundary to the injected implementation.
- `FlowRunInfrastructure` composes artifact, run-control, ledger-loading,
  workspace-preparation, progress, evidence, and ToolQualification
  artifact-reading capabilities for orchestration without introducing a
  storage facade. Stage executors consume this protocol rather than opening a
  concrete ledger file.
- `FlowOperationRequest`, stage results, and the run ledger remain domain and
  persistence models owned by this package.

## Runtime flow

1. A caller creates a `FlowEngineRequest` with a `FlowOperationRequest`, tool
   registry, health results, and stage executors.
2. `DefaultFlowEngine.execute` delegates to `DefaultFlowOrchestrator`.
3. The orchestrator validates the plan, selects trusted tools, executes stages,
   records diagnostics and artifacts, and applies approval gates.
4. A `FlowRunLedgerPersisting` implementation persists the run so a later
   invocation can resume the same run. The composing application supplies the
   concrete storage implementation bound to a validated `FlowWorkspaceID`.
   If resume setup fails after the run returns to `running`, failure
   finalization appends the `flow-setup` result and tool record without
   discarding already retained stage or toolchain history.
5. The orchestrator emits a `FlowRunResult` whose evidence and diagnostics are
   immediately consumable through CircuiteFoundation protocols.
6. Review artifacts embed `ArtifactReference` as the single source of artifact
   identity, location, role, kind, format, digest, and byte count. DesignFlowKernel
   stores only review-domain metadata such as the validated open-token
   `FlowRunReviewArtifactPurpose`, `stageID`, and the verification result beside
   that reference.

## Deliberate non-goals

- No universal result envelope is introduced.
- No project lifecycle or UI state is moved into Foundation.
- No domain-specific artifact formats are interpreted by the kernel.
- No next, suggested, required or replay action is derived from a run.
- No planning, candidate-ranking or repair artifact has a kernel-defined role.
- Concrete Xcircuite workspace storage is not part of the kernel contract.

## Artifact materialization aliases

`FlowArtifactBinding` separates a stage-local logical ID, the typed content
reference, and physical availability. Stage logical IDs are unique. A physical
materialization may retain multiple semantic bindings when every binding has the
same exact `ArtifactID` and producer, including an identical absent producer.
Different descriptors are retained as declared semantics rather than interpreted
by the kernel. Conflicting digests, byte counts, or producers at one materialization
are rejected before stage publication and terminal ledger finalization.

```text
Physical availability -> one exact content ID and producer
                      -> multiple immutable logical IDs and descriptors
```

`mergedArtifactBindings` owns shared materialization admission for stage and ledger
composition. Run manifests and terminal projections preserve the same admission
invariant. Evidence retains every typed reference, including repeated references
associated with distinct logical aliases. Review preserves stage bindings; explicit
stage selectors remain the composing application's responsibility. No domain role,
storage copy, or descriptor transformation is introduced here.

`FlowRunLedgerCoordinatorTests` verifies actual stage validation, alias-preserving
terminal finalization and reload, unique logical IDs, and rejection of conflicting
content/producer across stage, merger, and run-manifest boundaries. This contract
affects composing applications' stage artifact coverage, exact-reference availability
resolution, and immutable retained-ledger comparisons.

## Qualification Fixture Retention

[QualificationOriginalRetentionTests](Tests/DesignFlowKernelTests/QualificationOriginalRetentionTests.swift)
verifies the model-free corpus fixture's exact original output, completed phase
and metric binding through record issuance and validation. Its independent
primary-only test policy retains the criterion, metric definition, source meaning
and exact executable digest; a passing pre-tamper assessment precedes refusal tests.
Explicit corpus-required trust evaluation
refuses missing or same-size altered originals. The fixture has no oracle case or
process qualification and establishes no model coverage. The canonical execution
schema remains owned by [ToolQualification](../../Foundation/ToolQualification/DESIGN.md).

### Selection evidence across attempts

[Resume evidence](SPEC.md) belongs to the orchestrator. The admitted ledger
snapshot remains immutable for one attempt. Before reusing a result or
projecting a persisted decision, select its record by stage ID from that
snapshot. Only a new execution enters tool evaluation. Reject missing or
ambiguous retained records with a typed ledger projection error. An index
local to the invocation takes linear time and space in prior stages and
requires no new storage, locks, I/O or change to the persisted schema.

### Release evidence lookup

| Input from the admitted snapshot | Envelope requirement |
|---|---|
| One retained binding | Apply the existing integrity, age and content checks. |
| Several retained bindings | Match the logical ID and exact output against actions in reverse append order. A path, digest sort order or timestamp cannot establish recency. |
| No selection or conflicting selection | Block the requirement before reading evidence. A malformed newly selected artifact cannot fall back to a previous version. |

The envelope builder uses one ledger snapshot throughout lookup.
FlowRunReleaseEnvelopeTests checks reordered bindings, a later invalid
selection and missing or ambiguous output ownership. Host CLI tests exercise
repeated retention index builds and terminal evidence retention.
