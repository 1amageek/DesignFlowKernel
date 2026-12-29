# DesignFlowKernel

DesignFlowKernel defines tool-neutral flow execution, review, approval, waiver,
resume, and candidate-promotion policy contracts.

## Responsibility

| DesignFlowKernel owns | DesignFlowKernel does not own |
|---|---|
| Flow requests, stage plans, run lifecycle, progress, and retry policy | `.xcircuite` filesystem layout or workspace mounts |
| Canonical stage results and artifact bindings | Domain tool execution or verdict algorithms |
| Review bundles, approval gates, waivers, and resume decisions | UI presentation or user identity authentication |
| Candidate evidence policy and promotion authorization | DesignDatabase reference CAS execution |
| Release envelope and retention evidence contracts | Final release authorization or tapeout packaging |

Xcircuite supplies persistence and executor composition. Domain engines supply typed
stage implementations. ReleaseEngine independently authorizes release.

## Public product

| Product | Role |
|---|---|
| `DesignFlowKernel` | Protocol-first flow, review, approval, resume, and policy values |

## Start here

```bash
swift build
```

## Documentation

- [Detailed flow and policy reference](docs/reference.md)
- [Design](DESIGN.md)
- [Requirements](REQUIREMENTS.md)
- [Current work](REMAINING_TASKS.md)
