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
