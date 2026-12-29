# Tool selection evidence on resume

The lifecycle contract in [DESIGN.md](DESIGN.md) owns execution ordering.
Tool selection belongs to the invocation that produced the result. Reusing
a successful stage or applying a retained approval, waiver, rejection or
blocked review must keep the complete original stage record. A replacement
executor and newly supplied health data cannot take credit for earlier work.
An actual retry records its own selection. Cancellation before execution
still records the configured stage without claiming a selection.

| Source | Projection | Acceptance |
|---|---|---|
| Admitted ledger and persisted result | One matching toolchain record by run and stage, including executor, requirement, decisions, evaluations and health | Reload after approval and compare the full record |
| Succeeded prefix and failed suffix | Reused prefix retains original producer, retried suffix uses current producer | Change both executor IDs and load the terminal ledger |
| Missing or ambiguous selection record for reused work | Typed projection failure | Never invent a successful tool evaluation |

[ResumeSelection](docs/formal/ResumeSelection.tla) checks provenance routing
for two stages and two resume attempts. It assumes the existing plan and
ledger admission contracts. It does not prove persistent storage integrity.

## Schema 3 lifecycle timestamps

FlowRunManifest owns the ISO 8601 UTC millisecond projection of createdAt,
updatedAt, startedAt and finishedAt. Once a timestamp has been persisted at
millisecond precision, reading and rewriting it any number of times must
preserve its instant. Keep the existing truncation of finer input and the
absence of optional fields. Reject invalid timestamps and lifecycle order.

The codec is a pure value transformation. It introduces no lifecycle state or
transition. For canonical millisecond values the required law is
`decode(encode(t)) == t`. Verify all millisecond positions of the two observed
failures, second and day boundaries, submillisecond inputs and invalid data in
[FlowRunManifestTimestampTests](Tests/DesignFlowKernelTests/FlowRunManifestTimestampTests.swift).
The independent-store rejection revision test in Xcircuite must retain the
terminal time across both a contested write and a fresh ledger read.

## Release requirement selection

The run ledger owns action append order. An artifact inventory represents
retained locations and can be path sorted. Preserve existing single-binding
lookups. Where a logical requirement has multiple retained versions, the
most recent action emitting a matching exact reference must belong to this
run, be successful and identify exactly one binding. Fail closed if no action
selects a version, if it is ambiguous, or if the selected evidence fails
validation. Preserve all earlier records. Selection reads the admitted
snapshot and introduces no new state, ordering or storage protocol.

An absent artifact keeps its requirement-specific missing diagnostic.
A retained role without an admissible selection reports
release-envelope-evidence-selection-unresolved.

## Responsibility boundary

The kernel orders stages, evaluates declared gates and records what happened.
An agent or a person decides what to do next. The governing rule is the workspace
[responsibility separation](../../AGENTS.md).

```mermaid
flowchart LR
  Caller["Agent or person"] -->|"plan, policy, decisions"| Kernel["DesignFlowKernel"]
  Kernel -->|"stage results, gates, conditions, evidence"| Caller
```

| Concern | Kernel returns | Kernel must not return |
|---|---|---|
| Run state | Stage and gate status, recorded decisions, diagnostics | A next action, command or operation to run |
| Review item | Condition, status, stage, severity, reason and artifacts | A repair instruction |
| Run guard | Verdict and triggered detectors with their stages and artifacts | A required or suggested action |
| Decision packet, artifact ladder, release envelope | Requirements, issues and evidence | Replay instructions |
| Evaluation feedback | Channel, measured residual, severity and affected artifacts | An edit proposal |

The kernel does not interpret planning, candidate ranking or repair artifacts. A caller
may retain such a file; the kernel treats it as an ordinary artifact.

Review item status is one of `needsReview`, `readyToResume`, `failed`,
`informational` and `closed`. A successful run without an open condition has no
review item.

Every approval states the reviewer kind. No initializer or decoder supplies one.

| Acceptance | Evidence |
|---|---|
| Encoded summary, review bundle, guard verdict, packet, ladder and envelope contain no action, command or planning key | [FlowResponsibilityBoundaryTests](Tests/DesignFlowKernelTests/FlowResponsibilityBoundaryTests.swift) |
| Each failed, blocked, untrusted, unverified and approval-pending stage keeps one identifiable condition | [FlowRunReviewBundleTests](Tests/DesignFlowKernelTests/FlowRunReviewBundleTests.swift) |
| A pending approval names its stage in the guard detector, separate from diagnostic codes | FlowResponsibilityBoundaryTests |
| A persisted document of an earlier schema version is rejected | FlowResponsibilityBoundaryTests |

Schema versions: run ledger 5, ledger summary 4, review bundle 4, decision packet 4,
packet validation 3, artifact ladder 3, guard verdict 3, release envelope 3,
evaluation result 2, cross-artifact evaluation 2. Earlier versions are not migrated.
