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
