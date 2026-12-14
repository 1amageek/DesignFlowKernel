import DesignFlowKernel
import Foundation
import Testing

@Suite("Run manifest timestamp persistence")
struct FlowRunManifestTimestampTests {
    @Test(arguments: ["2026-12-13T17:38:40", "2026-12-13T17:41:01",
                      "1999-12-31T23:59:59", "2000-12-31T23:59:59",
                      "2001-01-01T00:00:00", "2024-02-29T23:59:59", "2024-03-01T00:00:00"])
    func persistedMillisecondsAreFixedPoints(second: String) throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        for milliseconds in 0..<1000 {
            let stamp = second + String(format: ".%03dZ", milliseconds)
            let original = try decoder.decode(FlowRunManifest.self, from: payload(stamp))
            let encoded = try encoder.encode(original)
            let timestamps = try decoder.decode(Timestamps.self, from: encoded)
            try #require(timestamps.createdAt == stamp && timestamps.updatedAt == stamp
                && timestamps.startedAt == stamp && timestamps.finishedAt == stamp, "Changed \(stamp)")
            let restored = try decoder.decode(FlowRunManifest.self, from: encoded)
            try #require(restored == original)
            let rewritten = try encoder.encode(restored)
            try #require(try decoder.decode(FlowRunManifest.self, from: rewritten) == original)
        }
    }

    @Test
    func finerInstantsStayWithinTheirMillisecondAndMissingTimesStayAbsent() throws {
        let time = Date(timeIntervalSinceReferenceDate: 818876320.9999)
        let manifest = try FlowRunManifest(runID: "clock", status: .created,
            actor: .init(kind: .system, identifier: "test"), createdAt: time, updatedAt: time)
        let encoded = try JSONEncoder().encode(manifest)
        let timestamps = try JSONDecoder().decode(Timestamps.self, from: encoded)
        #expect(timestamps.createdAt == "2026-12-13T17:38:40.999Z")
        #expect(timestamps.updatedAt == timestamps.createdAt)
        #expect(timestamps.startedAt == nil)
        #expect(timestamps.finishedAt == nil)
    }

    @Test
    func invalidClockAndOutOfOrderFinishAreRejected() {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(FlowRunManifest.self, from: payload("invalid"))
        }
        let early = payload("2026-12-14T00:00:00.000Z", finish: "2026-12-13T23:59:59.999Z")
        #expect(throws: FlowRunManifestError.self) {
            try JSONDecoder().decode(FlowRunManifest.self, from: early)
        }
    }

    private struct Timestamps: Decodable {
        let createdAt: String
        let updatedAt: String
        let startedAt: String?
        let finishedAt: String?
    }

    private func payload(_ stamp: String, finish: String? = nil) -> Data {
        Data("""
        {"schemaVersion":3,"runID":"clock","status":"failed","revision":1,
         "actor":{"kind":"system","identifier":"test"},"artifacts":[],
         "createdAt":"\(stamp)","updatedAt":"\(stamp)",
         "startedAt":"\(stamp)","finishedAt":"\(finish ?? stamp)"}
        """.utf8)
    }
}
