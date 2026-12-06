import Foundation
import Testing
@testable import MosaicKit

struct SceneTypesTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    @Test func sceneOptionsDecodeFromEmptyObject() throws {
        let options = try decode(SceneOptions.self, "{}")
        #expect(options.mode == .off)
        #expect(options.minimumShotDuration == nil)
        #expect(options.writeSidecar == true)
    }

    @Test func sceneMarkingEncodesAsNames() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(SceneMarking([.divider, .badge]))
        #expect(String(decoding: data, as: UTF8.self) == "[\"divider\",\"badge\"]")
        #expect(try decode(SceneMarking.self, "[\"border\",\"divider\"]") == [.border, .divider])
        #expect(SceneMarking.default == [.divider, .badge])
    }

    @Test func segmentTimesRoundTripAtOneMillisecond() throws {
        let segment = SceneSegment(kind: .shot, start: 1.23456, duration: 2.0004,
                                   boundaryBefore: .hardCut, confidence: 0.9)
        #expect(segment.start == 1.235)
        #expect(segment.duration == 2.0)
        let data = try JSONEncoder().encode(segment)
        #expect(try JSONDecoder().decode(SceneSegment.self, from: data) == segment)
        let raw = try decode(SceneSegment.self, #"{"kind":"shot","start":0.0004,"duration":1.2346,"boundaryBefore":"start"}"#)
        #expect(raw.start == 0 && raw.duration == 1.235 && raw.confidence == nil)
    }

    @Test func unknownKindDecodesAsUnknown() throws {
        let segment = try decode(SceneSegment.self, #"{"kind":"spin","start":0,"duration":1,"boundaryBefore":"warp"}"#)
        #expect(segment.kind == .unknown)
        #expect(segment.boundaryBefore == .jump)
    }

    @Test func analysisAndMarkerRoundTrip() throws {
        let analysis = SceneAnalysis(
            fingerprint: "abc", detector: SceneDetectorIdentity(id: "d", version: "1", algorithmVersion: 2),
            capabilities: SceneCapabilities(), duration: 10,
            segments: [SceneSegment(kind: .shot, start: 0, duration: 10, boundaryBefore: .start)],
            createdAt: Date(timeIntervalSince1970: 1000), detectionSeconds: 1.5)
        #expect(analysis.schemaVersion == SceneAnalysis.currentSchemaVersion)
        let data = try JSONEncoder().encode(analysis)
        #expect(try JSONDecoder().decode(SceneAnalysis.self, from: data) == analysis)
        let marker = PreviewSceneMarker(shotIndex: 1, outputStart: 0, outputDuration: 1, sourceStart: 5, sourceDuration: 2)
        #expect(try JSONDecoder().decode(PreviewSceneMarker.self, from: JSONEncoder().encode(marker)) == marker)
        let report = SceneReport(outcome: .noCuts, detector: analysis.detector, shotsTotal: 1, shotsShown: 1, cacheHit: true)
        #expect(try JSONDecoder().decode(SceneReport.self, from: JSONEncoder().encode(report)) == report)
    }
}
