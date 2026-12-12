import AVFoundation
import Foundation
import Testing

@testable import MosaicKit

struct SourceTrimTests {
  @Test func retainedWindowRejectsEmptyOrInvalidRanges() {
    #expect(SourceTrim(first: 10, last: 20).window(in: 90) == 10..<70)
    #expect(SourceTrim(first: 10, last: 20).window(in: 30) == nil)
    #expect(SourceTrim(first: 0, last: 31).window(in: 30) == nil)
    #expect(SourceTrim(first: -1, last: 0).window(in: 90) == nil)
    #expect(SourceTrim(first: 0, last: 0).window(in: .infinity) == nil)
  }

  @Test func configurationsPersistExclusionsAndDecodeLegacyDefaults() throws {
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    func roundTrip<T: Codable>(_ config: T) throws -> T {
      try decoder.decode(T.self, from: encoder.encode(config))
    }

    let mosaic = try roundTrip(MosaicConfiguration(ignoreFirstSeconds: 10, ignoreLastSeconds: 20))
    let preview = try roundTrip(PreviewConfiguration(ignoreFirstSeconds: 10, ignoreLastSeconds: 20))
    #expect(mosaic.ignoreFirstSeconds == 10)
    #expect(mosaic.ignoreLastSeconds == 20)
    #expect(preview.ignoreFirstSeconds == 10)
    #expect(preview.ignoreLastSeconds == 20)

    let oldMosaic = try roundTrip(MosaicConfiguration())
    let oldPreview = try roundTrip(PreviewConfiguration())
    #expect(oldMosaic.ignoreFirstSeconds == 0 && oldMosaic.ignoreLastSeconds == 0)
    #expect(oldPreview.ignoreFirstSeconds == 0 && oldPreview.ignoreLastSeconds == 0)
    #expect(mosaic.configurationHash == oldMosaic.configurationHash + "_trim-10-20")

    #expect(throws: MosaicError.self) {
      try MosaicConfiguration(ignoreFirstSeconds: -1).validate()
    }
    #expect(throws: PreviewError.self) {
      try PreviewConfiguration(ignoreLastSeconds: -1).validate()
    }
  }

  @Test func filenameTemplatesDistinguishTrimmedArtifacts() {
    let source = VideoInput(canonicalID: UUID(), url: URL(fileURLWithPath: "/test.mp4"))
    var mosaic = MosaicConfiguration(ignoreFirstSeconds: 10, ignoreLastSeconds: 20)
    var preview = PreviewConfiguration(ignoreFirstSeconds: 10, ignoreLastSeconds: 20)
    mosaic.filenameTemplate = "{name}.png"
    preview.filenameTemplate = "{name}_{trim}.mp4"
    let mosaicName = mosaic.generateFilename(originalFilename: "test", videoInput: source)
    #expect(mosaicName == "test_trim-10-20.png")
    #expect(preview.generateFilename(for: source) == "test_trim-10-20.mp4")
  }

  @Test func scenePlanningKeepsOnlyTheOverlappingPartsOfShots() {
    let shots = [0.0, 10.0, 20.0, 30.0].map {
      SceneSegment(kind: .shot, start: $0, duration: 10, boundaryBefore: .hardCut)
    }
    let analysis = SceneAnalysis(
      fingerprint: "test", detector: FixedShotsProvider.identity, capabilities: SceneCapabilities(),
      duration: 40, segments: shots, createdAt: Date(timeIntervalSince1970: 0),
      detectionSeconds: 0)
    let restricted = analysis.restricted(to: 12..<34)
    #expect(restricted.duration == 22)
    #expect(restricted.segments.map(\.start) == [0, 8, 18])
    #expect(restricted.segments.map(\.duration) == [8, 10, 4])
    #expect(analysis.segments == shots)
  }

  @Test func mosaicAndAnimationSamplingStayOnTheSourceTimeline() {
    let processor = ThumbnailProcessor(config: .default)
    let window = 10.0..<70.0
    for policy in [ThumbnailProcessor.FrameSamplingPolicy.weighted, .uniform] {
      let baseline = processor.calculateExtractionTimes(duration: 60, count: 10, policy: policy)
      let trimmed = processor.calculateExtractionTimes(
        duration: 90, count: 10, policy: policy, window: window)
      let offset = CMTime(seconds: 10, preferredTimescale: 600)
      #expect(trimmed == baseline.map { CMTimeAdd(offset, $0) })
      #expect(trimmed.allSatisfy { window.contains($0.seconds) })
    }
  }

  @MainActor
  @Test func composedPreviewOnlyReferencesTheRetainedSource() async throws {
    let url = try #require(Bundle.module.url(forResource: "test_video", withExtension: "mp4"))
    let video = try await VideoInput(from: url)
    let duration = try #require(video.duration)
    let config = PreviewConfiguration(
      targetDuration: 10, ignoreFirstSeconds: 30, ignoreLastSeconds: 30)
    let item = try await PreviewVideoGenerator().generateComposition(for: video, config: config)
    let composition = try #require(item.asset as? AVComposition)
    let ranges = composition.tracks.filter { $0.mediaType == .video }
      .flatMap(\.segments).filter { !$0.isEmpty }.map(\.timeMapping.source)
    #expect(!ranges.isEmpty)
    #expect(
      ranges.allSatisfy {
        $0.start.seconds >= 30 && $0.end.seconds <= duration - 30 + 0.002
      })
  }

  @Test func everyPreviewExtractFitsInTheRetainedWindow() {
    let window = 10.0..<34.003
    let clips = PreviewGenerationLogic.extractTimestamps(
      totalDuration: window.upperBound - window.lowerBound, extractCount: 6,
      extractDuration: 4.002, window: window)
    #expect(!clips.isEmpty)
    #expect(
      clips.allSatisfy {
        window.contains($0.start.seconds)
          && CMTimeAdd($0.start, $0.duration).seconds <= window.upperBound
      })
  }
}
