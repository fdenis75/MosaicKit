import AVFoundation
import Foundation
import Testing
@testable import MosaicKit

struct ResumableExportTests {
    private func config(_ change: (inout PreviewConfiguration) -> Void = { _ in }) -> PreviewConfiguration {
        var config = PreviewConfiguration()
        config.enableResumableExport = true
        change(&config)
        return config
    }

    @Test func onlyNormalSpeedNativeNonPassthroughExportsAreEligible() {
        #expect(ResumablePreviewExports.isEligible(config: config(), playbackSpeed: 1))
        #expect(!ResumablePreviewExports.isEligible(config: config(), playbackSpeed: 1.25))
        #expect(!ResumablePreviewExports.isEligible(config: config { $0.enableResumableExport = false }, playbackSpeed: 1))
        #expect(!ResumablePreviewExports.isEligible(config: config { $0.exportMode = .sjs }, playbackSpeed: 1))
        #expect(!ResumablePreviewExports.isEligible(
            config: config { $0.exportPresetName = .AVAssetExportPresetPassthrough }, playbackSpeed: 1))
    }

    @Test func resumptionIsOffByDefaultAndSurvivesCoding() throws {
        #expect(!PreviewConfiguration().enableResumableExport)
        let decoded = try JSONDecoder().decode(PreviewConfiguration.self, from: JSONEncoder().encode(config()))
        #expect(decoded.enableResumableExport)
    }

    @Test func checkpointsSurviveInterruptionsButNotHangsOrOtherErrors() {
        let interrupted = NSError(domain: AVFoundationErrorDomain, code: -11847)
        let other = NSError(domain: AVFoundationErrorDomain, code: -11800)
        #expect(ResumablePreviewExports.keepsCheckpoint(after: .cancelled, progress: 0))
        #expect(ResumablePreviewExports.keepsCheckpoint(after: .encodingFailed("x", interrupted), progress: 0.3))
        #expect(ResumablePreviewExports.keepsCheckpoint(after: .exportStalled(elapsedSeconds: 60), progress: 0.3))
        #expect(!ResumablePreviewExports.keepsCheckpoint(after: .exportStalled(elapsedSeconds: 60), progress: 0))
        #expect(!ResumablePreviewExports.keepsCheckpoint(after: .encodingFailed("x", other), progress: 0.3))
    }

    @Test func theKeyChangesWithTheSettingsAndTheTimeline() async throws {
        let source = try #require(Bundle.module.url(forResource: "test_video", withExtension: "mp4"))
        let composition = AVMutableComposition()
        let track = try #require(composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
        track.insertEmptyTimeRange(CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)))
        func key(_ settings: PreviewConfiguration, width: Double = 100) -> String? {
            ResumablePreviewExports.key(source: source, composition: composition,
                                        renderSize: CGSize(width: width, height: 100), config: settings)
        }
        let first = try #require(key(config()))
        #expect(key(config()) == first)
        #expect(key(config { $0.includeAudio = false }) != first)
        #expect(key(config { $0.exportPresetName = .AVAssetExportPresetMediumQuality }) != first)
        #expect(key(config(), width: 200) != first)
        track.insertEmptyTimeRange(CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)))
        let other = AVMutableComposition()
        #expect(ResumablePreviewExports.key(source: source, composition: other,
                                            renderSize: CGSize(width: 100, height: 100), config: config()) != first)
    }

    @Test func aKeyIsHeldOnceAndSweepingSparesWhatIsInUseOrNotACheckpoint() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "resume-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let key = String(repeating: "a", count: 64)
        let held = try #require(ResumablePreviewExports.claim(key: key, in: root))
        #expect(ResumablePreviewExports.claim(key: key, in: root) == nil)
        try held.prepare()
        let foreign = root.appending(path: "keep-me")
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: true)

        ResumablePreviewExports.removeAll(in: root)
        #expect(FileManager.default.fileExists(atPath: held.folder.path))
        held.release()
        ResumablePreviewExports.removeAll(in: root)
        #expect(!FileManager.default.fileExists(atPath: held.folder.path))
        #expect(FileManager.default.fileExists(atPath: foreign.path))
    }

    @Test("A resumable export produces the movie and leaves no checkpoint")
    func resumableExportLeavesNoCheckpoint() async throws {
        _ = ProcessScheduling.leaveBackground()
        let videoURL = try #require(Bundle.module.url(forResource: "test_video", withExtension: "mp4"))
        let video = try await VideoInput(from: videoURL)
        let root = FileManager.default.temporaryDirectory.appending(path: "resume-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        var config = PreviewConfiguration(
            targetDuration: 10, density: .xxl, includeAudio: true,
            outputDirectory: root.appending(path: "out"),
            exportPresetName: .AVAssetExportPresetMediumQuality,
            enableAppLifecycleMonitor: false, enableExportRetry: false
        )
        config.overwrite = true
        // The overlay's Core Animation render crashes the iOS Simulator's test host, resumable or not.
        #if os(macOS)
        config.showTimestampOverlay = true
        #endif
        config.enableResumableExport = true
        config.resumableExportDirectory = root.appending(path: "checkpoints")

        let output = try await PreviewVideoGenerator().generate(for: video, config: config)

        #expect(try await AVURLAsset(url: output).load(.duration).seconds > 1)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: "checkpoints").path)) ?? []
        // Only the zero-byte lock file stays.
        #expect(left.allSatisfy { $0.hasSuffix(".lock") })
    }
}
