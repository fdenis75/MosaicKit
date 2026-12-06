import Foundation
import Testing
@testable import MosaicKit

@Suite("Scene errors and statuses")
struct SceneStatusTests {
    @Test func sceneErrorIsLocalized() {
        for scene in [SceneDetectionError.noDetectorAvailable, .modelUnavailable, .unsupportedSource, .decodingFailed, .invalidAnalysis] {
            let mosaic = MosaicError.sceneDetectionFailed(scene).errorDescription
            let preview = PreviewError.sceneDetectionFailed(scene)
            #expect(mosaic?.hasPrefix("Scene detection failed: ") == true)
            #expect(preview.errorDescription?.hasPrefix("Scene detection failed: ") == true)
            #expect(preview.failureReason?.isEmpty == false)
            #expect(preview.recoverySuggestion?.isEmpty == false)
            #expect(mosaic?.contains("SceneDetectionError") == false)
        }
    }

    @Test func statusRawValuesOfExistingCasesUnchanged() throws {
        let expected: [(PreviewGenerationStatus, String)] = [
            (.queued, "queued"), (.analyzing, "analyzing"), (.extracting, "extracting"),
            (.composing, "composing"), (.encoding, "encoding"), (.saving, "saving"),
            (.completed, "completed"), (.failed, "failed"), (.cancelled, "cancelled"),
        ]
        for (status, raw) in expected {
            #expect(status.rawValue == raw)
            let data = try JSONEncoder().encode(status)
            #expect(String(decoding: data, as: UTF8.self) == "\"\(raw)\"")
        }
        #expect(PreviewGenerationStatus.detectingScenes.rawValue == "detectingScenes")
        #expect(PreviewGenerationStatus.detectingScenes.isActive)
        #expect(PreviewGenerationStatus.detectingScenes.displayLabel == "Detecting scenes...")
        let mosaic = [MosaicGenerationStatus.queued, .inProgress, .countingThumbnails, .computingLayout,
                      .extractingThumbnails, .creatingMosaic, .savingMosaic, .completed, .failed, .cancelled]
        #expect(mosaic.map { "\($0)" } == ["queued", "inProgress", "countingThumbnails", "computingLayout",
                                             "extractingThumbnails", "creatingMosaic", "savingMosaic",
                                             "completed", "failed", "cancelled"])
        #expect("\(MosaicGenerationStatus.detectingScenes)" == "detectingScenes")
    }

    @Test func cancelledMapsFromCancellationError() {
        if case .cancelled = SceneErrorMapping.mosaic(CancellationError()) {} else { Issue.record("mosaic") }
        if case .cancelled = SceneErrorMapping.preview(CancellationError()) {} else { Issue.record("preview") }
        if case .cancelled = SceneErrorMapping.preview(PreviewError.cancelled) {} else { Issue.record("preview error") }

        if case .failed(let e) = SceneErrorMapping.mosaic(SceneDetectionError.decodingFailed),
           case .sceneDetectionFailed(.decodingFailed) = e {} else { Issue.record("mosaic scene") }
        if case .failed(let e) = SceneErrorMapping.preview(SceneDetectionError.noDetectorAvailable),
           case .sceneDetectionFailed(.noDetectorAvailable) = e {} else { Issue.record("preview scene") }
        if case .failed(let e) = SceneErrorMapping.mosaic(URLError(.badURL)),
           case .generationFailed = e {} else { Issue.record("mosaic other") }
    }
}
