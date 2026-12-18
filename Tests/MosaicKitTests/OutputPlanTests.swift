import CoreGraphics
import Foundation
import Synchronization
import Testing

@testable import MosaicKit

/// `planOutputs(for:)` (I-68): the plan names the files, flags the collisions, and a generation
/// writes exactly where the plan said. Also the coordinators' batch collision handling and the
/// thumbnail export's policy (I-69).
struct OutputPlanTests {
  private static let runDate = OutputPathCharacterizationTests.runDate

  private func scratch() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("OutputPlanTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func video(_ path: String) -> VideoInput {
    VideoInput(canonicalID: UUID(), url: URL(fileURLWithPath: path))
  }

  private func mosaic(into directory: URL) -> MosaicConfiguration {
    var config = MosaicConfiguration(
      width: 600, density: .xxl, format: .jpeg, layout: LayoutConfiguration(layoutType: .classic))
    config.outputdirectory = directory
    return config
  }

  private func touch(_ url: URL, bytes: Int = 4) throws {
    try Data(repeating: 0x41, count: bytes).write(to: url)
  }

  // MARK: Mosaic plans

  @Test("A plan names the same file the public name APIs give")
  func planMatchesNameAPIs() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let config = mosaic(into: directory)
    let clip = video("/Movies/film.mp4")
    let entry = try #require(
      config.planOutputs(for: [clip], runDate: Self.runDate).entries.first)
    var dated = config
    dated.runDate = Self.runDate
    let folder = dated.generateOutputDirectory(rootDirectory: directory, videoInput: clip)
    let name = dated.generateFilename(originalFilename: clip.outputBaseName, videoInput: clip)
    #expect(entry.directory == folder)
    #expect(entry.primary.url == folder.appendingPathComponent(name))
    #expect(entry.primary.role == .mosaic && entry.primary.state == .willGenerate)
    #expect(entry.outputs.count == 1)
    #expect(entry.warnings.isEmpty)
  }

  @Test("skip finds an earlier run's mosaic; overwrite and uniqueSuffix plan their own action")
  func planStatesFollowThePolicy() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    var config = mosaic(into: directory)
    let clip = video("/Movies/film.mp4")
    let first = try #require(
      config.planOutputs(for: [clip], runDate: Self.runDate).entries.first
    ).primary
    try FileManager.default.createDirectory(
      at: first.url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let earlier = first.url.deletingLastPathComponent().appendingPathComponent(
      first.url.lastPathComponent.replacingOccurrences(of: "2026-12-16", with: "2026-11-02"))
    try touch(earlier)

    var later = try #require(
      config.planOutputs(for: [clip], runDate: Self.runDate).entries.first
    ).primary
    #expect(later.state == .willSkip && later.url == earlier)
    #expect(later.requestedURL == first.url && later.existingURL == earlier)

    config.existingOutputPolicy = .fail
    later = try #require(config.planOutputs(for: [clip], runDate: Self.runDate).entries.first)
      .primary
    #expect(later.state == .willFail)

    // At the planned name itself, overwrite replaces and uniqueSuffix takes "_2".
    try touch(first.url)
    config.existingOutputPolicy = .overwrite
    later = try #require(config.planOutputs(for: [clip], runDate: Self.runDate).entries.first)
      .primary
    #expect(later.state == .willOverwrite && later.url == first.url)
    config.existingOutputPolicy = .uniqueSuffix
    later = try #require(config.planOutputs(for: [clip], runDate: Self.runDate).entries.first)
      .primary
    #expect(later.state == .willRename)
    #expect(later.url.lastPathComponent.hasSuffix("_2.jpg") && later.requestedURL == first.url)
  }

  @Test("Videos asking for one file collide, unless uniqueSuffix gives each its own")
  func collisionsAndSuffixes() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    var config = mosaic(into: directory)
    config.createOutputSubdirectory = false
    let videos = [video("/a/film.mp4"), video("/b/film.mp4"), video("/b/other.mp4")]

    let plan = config.planOutputs(for: videos, runDate: Self.runDate)
    #expect(plan.collisions.count == 1)
    #expect(plan.collisions.first?.entryIndexes == [0, 1])
    #expect(plan.collisions.first?.url == plan.entries[0].primary.url)
    let blocked = plan.blockedVideos()
    #expect(blocked.keys.contains(videos[1].id) && blocked.count == 1)
    if case .outputCollision(_, let source)? = blocked[videos[1].id] {
      #expect(source == videos[0].url)
    } else {
      Issue.record("Expected outputCollision")
    }

    config.existingOutputPolicy = .uniqueSuffix
    let renamed = config.planOutputs(for: videos, runDate: Self.runDate)
    #expect(renamed.collisions.isEmpty)
    #expect(renamed.entries[0].primary.state == .willGenerate)
    #expect(renamed.entries[1].primary.state == .willRename)
    #expect(renamed.entries[1].primary.url.lastPathComponent.hasSuffix("_2.jpg"))
    #expect(Set(renamed.entries.map(\.primary.url)).count == 3)
  }

  @Test("The same input twice is not a collision with itself")
  func repeatedInputIsNotBlocked() {
    let clip = video("/a/film.mp4")
    var config = MosaicConfiguration()
    config.outputdirectory = URL(fileURLWithPath: "/tmp/out")
    let plan = config.planOutputs(for: [clip, clip], runDate: Self.runDate, inspectDisk: false)
    #expect(plan.collisions.count == 1)
    #expect(plan.blockedVideos().isEmpty)
  }

  @Test("withMosaic adds the animation next to the mosaic; gifOnly makes it the primary output")
  func animationAndSidecarEntries() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    var config = mosaic(into: directory)
    config.gifMode = .withMosaic
    config.animatedFormat = .gif
    config.scenes.mode = .on
    config.scenes.writeSidecar = true
    let clip = video("/Movies/film.mp4")

    let withMosaic = try #require(
      config.planOutputs(for: [clip], runDate: Self.runDate).entries.first)
    #expect(withMosaic.outputs.map(\.role) == [.mosaic, .animation, .sceneSidecar])
    let animation = try #require(withMosaic.output(.animation))
    #expect(
      animation.url.deletingLastPathComponent()
        == withMosaic.primary.url.deletingLastPathComponent())
    // It carries the mosaic's name and timestamp: <name>_<gifSize>_<fps>fps_<timestamp>.gif.
    #expect(animation.url.lastPathComponent.hasPrefix("film_small_10fps_"))
    #expect(animation.url.pathExtension == "gif")
    #expect(
      animation.url.lastPathComponent.contains(
        withMosaic.primary.url.lastPathComponent
          .components(separatedBy: "_mosaic_")[1].replacingOccurrences(of: ".jpg", with: "")))
    let sidecar = try #require(withMosaic.output(.sceneSidecar))
    #expect(sidecar.url == SceneSidecarStore.url(forOutput: withMosaic.primary.url))

    config.gifMode = .gifOnly
    let only = try #require(config.planOutputs(for: [clip], runDate: Self.runDate).entries.first)
    #expect(only.primary.role == .animation && only.output(.mosaic) == nil)
  }

  @Test("A skipped mosaic skips its sidecar too")
  func sidecarFollowsItsOutput() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    var config = mosaic(into: directory)
    config.scenes.mode = .on
    config.scenes.writeSidecar = true
    let clip = video("/Movies/film.mp4")
    let entry = try #require(config.planOutputs(for: [clip], runDate: Self.runDate).entries.first)
    try FileManager.default.createDirectory(at: entry.directory, withIntermediateDirectories: true)
    try touch(entry.primary.url)
    let again = try #require(config.planOutputs(for: [clip], runDate: Self.runDate).entries.first)
    #expect(again.primary.state == .willSkip)
    #expect(again.output(.sceneSidecar)?.state == .willSkip)
  }

  // MARK: Preview plans

  @Test("A preview plan names the preview file and honors the policy")
  func previewPlan() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    var config = PreviewConfiguration(format: .mp4, outputDirectory: directory)
    let clip = video("/Movies/film.mp4")
    let first = try #require(
      config.planOutputs(for: [clip], runDate: Self.runDate).entries.first)
    #expect(first.primary.role == .preview && first.primary.state == .willGenerate)
    #expect(first.primary.url.lastPathComponent == "film_preview_2026-12-16_01-10-36.mp4")

    try FileManager.default.createDirectory(at: first.directory, withIntermediateDirectories: true)
    try touch(first.directory.appendingPathComponent("film_preview_2026-01-01_00-00-00.mp4"))
    let skipped = try #require(
      config.planOutputs(for: [clip], runDate: Self.runDate).entries.first)
    #expect(skipped.primary.state == .willSkip)
    config.existingOutputPolicy = .overwrite
    let replaced = try #require(
      config.planOutputs(for: [clip], runDate: Self.runDate).entries.first)
    #expect(replaced.primary.state == .willGenerate, "The earlier run's name differs")
    #expect(config.planOutputs(for: [clip, clip], runDate: Self.runDate).collisions.count == 1)
  }

  // MARK: Plan equals written path

  @Test("A generation writes where the plan said, and reports what it did")
  func mosaicGenerationFollowsPlan() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try #require(Bundle.module.url(forResource: "test_video", withExtension: "mp4"))
    let clip = try await VideoInput(from: source)
    var config = mosaic(into: directory)
    config.runDate = Date()
    let generator = try MetalMosaicGenerator()

    // generated
    let plan = try #require(config.planOutputs(for: [clip]).entries.first)
    let first = try await generator.generateReportingOutcome(for: clip, config: config)
    #expect(first.disposition == .generated)
    #expect(first.url.standardizedFileURL == plan.primary.url.standardizedFileURL)
    #expect(FileManager.default.fileExists(atPath: first.url.path))

    // skipped: a later run (new timestamp) finds the file by pattern and decodes nothing
    config.runDate = Date().addingTimeInterval(120)
    let skipPlan = try #require(config.planOutputs(for: [clip]).entries.first)
    #expect(skipPlan.primary.state == .willSkip)
    let skipped = try await generator.generateReportingOutcome(for: clip, config: config)
    #expect(skipped.disposition == .skipped)
    #expect(skipped.url.standardizedFileURL == first.url.standardizedFileURL)
    #expect(skipPlan.primary.url.standardizedFileURL == skipped.url.standardizedFileURL)

    // fail
    var failing = config
    failing.existingOutputPolicy = .fail
    await #expect(throws: MosaicError.self) {
      try await generator.generateReportingOutcome(for: clip, config: failing)
    }

    // renamed: same name asked for, the file is in the way
    var unique = config
    unique.runDate = Self.fileDate(of: first.url)
    unique.existingOutputPolicy = .uniqueSuffix
    let renamePlan = try #require(unique.planOutputs(for: [clip]).entries.first)
    #expect(renamePlan.primary.state == .willRename)
    let renamed = try await generator.generateReportingOutcome(for: clip, config: unique)
    #expect(renamed.disposition == .renamed)
    #expect(renamed.url.standardizedFileURL == renamePlan.primary.url.standardizedFileURL)
    #expect(renamed.url != first.url && FileManager.default.fileExists(atPath: renamed.url.path))

    // overwritten
    var overwrite = unique
    overwrite.existingOutputPolicy = .overwrite
    let replaced = try await generator.generateReportingOutcome(for: clip, config: overwrite)
    #expect(replaced.disposition == .overwritten)
    #expect(replaced.url.standardizedFileURL == first.url.standardizedFileURL)

    // No staging files are left behind.
    let leftovers = FileManager.default.enumerator(atPath: directory.path)?.allObjects as? [String]
    #expect(
      (leftovers ?? []).allSatisfy { !($0 as NSString).lastPathComponent.hasPrefix(".mosaickit-") })
  }

  /// The run date encoded in a default file name.
  private static func fileDate(of url: URL) -> Date {
    let name = url.deletingPathExtension().lastPathComponent
    let stamp = String(name.suffix(19))
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
    return formatter.date(from: stamp) ?? Date()
  }

  // MARK: Coordinator

  @Test("A mosaic batch fails the video that would take another one's file")
  func coordinatorBlocksCollisions() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    var config = mosaic(into: directory)
    config.createOutputSubdirectory = false
    let videos = [video("/a/film.mp4"), video("/b/film.mp4"), video("/b/other.mp4")]
    let fake = CollisionFakeGenerator()
    let coordinator = MosaicGeneratorCoordinator(mosaicGenerator: fake, concurrencyLimit: 2)

    let results = try await coordinator.generateMosaicsforbatch(videos: videos, config: config) {
      _ in
    }
    let byID = Dictionary(uniqueKeysWithValues: results.map { ($0.video.id, $0) })
    #expect(byID[videos[0].id]?.isSuccess == true)
    #expect(byID[videos[2].id]?.isSuccess == true)
    let blocked = try #require(byID[videos[1].id])
    #expect(!blocked.isSuccess)
    if case MosaicError.outputCollision(_, let source)? = blocked.error {
      #expect(source == videos[0].url)
    } else {
      Issue.record("Expected outputCollision, got \(String(describing: blocked.error))")
    }
    #expect(await fake.started == 2, "The blocked video must not be generated")

    let files = try await MosaicGeneratorCoordinator(
      mosaicGenerator: CollisionFakeGenerator(), concurrencyLimit: 2
    ).generateMosaicsForFiles(videos.map(\.url), config: config) { _ in }
    #expect(files.filter(\.isSuccess).count == 2)
  }

  @Test("A preview batch fails the video that would take another one's file")
  func previewCoordinatorBlocksCollisions() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let config = PreviewConfiguration(format: .mp4, outputDirectory: directory)
    let a = VideoInput(
      canonicalID: UUID(), url: URL(fileURLWithPath: "/a/film.mp4"), duration: 60, width: 1920,
      height: 1080)
    let b = VideoInput(
      canonicalID: UUID(), url: URL(fileURLWithPath: "/b/film.mp4"), duration: 60, width: 1920,
      height: 1080)
    let results = try await PreviewGeneratorCoordinator().generatePreviewsForBatch(
      videos: [a, b], config: config)
    let second = try #require(results.first { $0.video.id == b.id })
    if case MosaicError.outputCollision? = second.error {
    } else {
      Issue.record("Expected outputCollision, got \(String(describing: second.error))")
    }
  }

  // MARK: Thumbnails

  @Test("Thumbnail export policy: skip keeps files, fail stops early, uniqueSuffix keeps both")
  func thumbnailPolicies() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try #require(Bundle.module.url(forResource: "test_video", withExtension: "mp4"))
    let clip = try await VideoInput(from: source)
    let generator = try MetalMosaicGenerator()
    let size = CGSize(width: 120, height: 120)

    let first = try await generator.exportThumbnails(
      for: clip, options: ThumbnailExtractionOptions(count: 2, maximumSize: size), to: directory)
    #expect(first.files.count == 2)
    let existing = first.files[0].url
    let before = try Data(contentsOf: existing)
    try Data("marker".utf8).write(to: existing)  // distinguishable from a rewrite

    let skipped = try await generator.exportThumbnails(
      for: clip,
      options: ThumbnailExtractionOptions(count: 2, maximumSize: size, existingOutputPolicy: .skip),
      to: directory)
    #expect(skipped.files.map(\.url) == first.files.map(\.url))
    #expect(try Data(contentsOf: existing) == Data("marker".utf8), "skip must not rewrite")

    await #expect(throws: MosaicError.self) {
      try await generator.exportThumbnails(
        for: clip,
        options: ThumbnailExtractionOptions(
          count: 2, maximumSize: size, existingOutputPolicy: .fail),
        to: directory)
    }
    #expect(try Data(contentsOf: existing) == Data("marker".utf8))

    let unique = try await generator.exportThumbnails(
      for: clip,
      options: ThumbnailExtractionOptions(
        count: 2, maximumSize: size, existingOutputPolicy: .uniqueSuffix),
      to: directory)
    #expect(
      unique.files.allSatisfy { $0.url.deletingPathExtension().lastPathComponent.hasSuffix("_2") })
    #expect(try Data(contentsOf: existing) == Data("marker".utf8))

    let replaced = try await generator.exportThumbnails(
      for: clip, options: ThumbnailExtractionOptions(count: 2, maximumSize: size), to: directory)
    #expect(replaced.files.map(\.url) == first.files.map(\.url))
    #expect(try Data(contentsOf: existing) != Data("marker".utf8))
    _ = before
  }
}

/// Counts what it is asked to generate; writes nothing.
private actor CollisionFakeGenerator: MosaicGeneratorProtocol {
  private(set) var started = 0

  func generate(for video: VideoInput, config: MosaicConfiguration, forIphone: Bool) async throws
    -> URL
  {
    started += 1
    return video.url
  }

  func generateMosaicImage(for video: VideoInput, config: MosaicConfiguration, forIphone: Bool)
    async throws -> CGImage
  {
    throw MosaicError.processingFailed("not rendered")
  }

  func generateallcombinations(for video: VideoInput, config: MosaicConfiguration) async throws
    -> [URL]
  { [] }
  func cancel(for video: VideoInput) {}
  func cancelAll() {}
  func setProgressHandler(
    for video: VideoInput, handler: @escaping @Sendable (MosaicGenerationProgress) -> Void
  ) {}
  func getPerformanceMetrics() -> [String: Any] { [:] }
}
