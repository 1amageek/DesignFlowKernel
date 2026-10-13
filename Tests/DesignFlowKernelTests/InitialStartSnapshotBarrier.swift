import Foundation
@testable import DesignFlowKernel

/// Gives two public callers the same created snapshot before either admission.
actor InitialStartSnapshotBarrier: FlowRunLedgerPersisting {
    private let store: TestFlowInfrastructure
    private var arrivals = 0
    private var waiting: CheckedContinuation<Void, Never>?

    init(store: TestFlowInfrastructure) { self.store = store }

    func loadRunLedger(runID: String) async throws -> FlowRunLedger {
        let snapshot = try await store.loadRunLedger(runID: runID)
        arrivals += 1
        if arrivals == 1 {
            await withCheckedContinuation { waiting = $0 }
        } else {
            waiting?.resume()
            waiting = nil
        }
        return snapshot
    }

    func createRunLedger(_ ledger: FlowRunLedger) async throws -> FlowRunLedger {
        try await store.createRunLedger(ledger)
    }

    func saveRunLedger(_ ledger: FlowRunLedger) async throws -> FlowRunLedger {
        try await store.saveRunLedger(ledger)
    }

    func admitRunInitialStart(_ ledger: FlowRunLedger, expectedRevision: Int) async throws -> FlowRunLedger {
        try await store.admitRunInitialStart(ledger, expectedRevision: expectedRevision)
    }

    func admitRunResume(_ ledger: FlowRunLedger, expectedRevision: Int,
        expectedStatus: FlowRunStatus, expectedPlan: FlowArtifactBinding) async throws -> FlowRunLedger {
        try await store.admitRunResume(ledger, expectedRevision: expectedRevision,
            expectedStatus: expectedStatus, expectedPlan: expectedPlan)
    }
}
