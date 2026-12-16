import Foundation
import Testing

@testable import MosaicKit

/// Bookmarked output folders (2.5.0, I-82). The sandbox itself cannot be exercised from a test
/// (the test process is not sandboxed, so `startAccessingSecurityScopedResource()` answers
/// `false`): these tests cover what is observable without it, i.e. that the bookmark is followed
/// when the folder moves, that every consumer reads the one resolved folder, and that nothing
/// private is persisted. The grant itself is in the manual protocol of the knowledge base (Q14).
struct OutputLocationTests {
  private func scratch() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("OutputLocationTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.resolvingSymlinksInPath()
  }

  private func samePath(_ a: URL, _ b: URL) -> Bool {
    a.resolvingSymlinksInPath().standardizedFileURL.path
      == b.resolvingSymlinksInPath().standardizedFileURL.path
  }

  // MARK: Codable

  @Test("A saved configuration without the keys decodes to no location; the keys round-trip")
  func codable() throws {
    let mosaic = try JSONDecoder().decode(MosaicConfiguration.self, from: JSONEncoder().encode(MosaicConfiguration()))
    #expect(mosaic.outputLocation == nil)
    let preview = try JSONDecoder().decode(PreviewConfiguration.self, from: JSONEncoder().encode(PreviewConfiguration()))
    #expect(preview.outputLocation == nil && preview.ffmpegTempLocation == nil)

    var config = MosaicConfiguration()
    config.outputLocation = OutputLocation(
      url: URL(fileURLWithPath: "/tmp/out"), bookmarkData: Data([1, 2, 3]))
    let back = try JSONDecoder().decode(
      MosaicConfiguration.self, from: JSONEncoder().encode(config))
    #expect(back.outputLocation == config.outputLocation)

    var previewConfig = PreviewConfiguration()
    previewConfig.outputLocation = OutputLocation(url: URL(fileURLWithPath: "/tmp/p"))
    previewConfig.ffmpegTempLocation = OutputLocation(url: URL(fileURLWithPath: "/tmp/t"))
    let previewBack = try JSONDecoder().decode(
      PreviewConfiguration.self, from: JSONEncoder().encode(previewConfig))
    #expect(previewBack == previewConfig)
  }

  @Test("The location does not change the pixels: configId and the hash stay put")
  func identityUnchanged() throws {
    let base = MosaicConfiguration()
    var located = base
    located.outputLocation = OutputLocation(url: try scratch(), bookmarkData: Data([9]))
    #expect(located.configId == base.configId)
    #expect(located.configurationHash == base.configurationHash)
  }

  // MARK: Resolution

  @Test("The location wins over the plain folder, in the plan too")
  func precedence() throws {
    let plain = try scratch()
    let located = try scratch()
    defer { [plain, located].forEach { try? FileManager.default.removeItem(at: $0) } }
    var config = MosaicConfiguration()
    config.outputdirectory = plain
    config.createOutputSubdirectory = false
    config.filenameTemplate = "{name}"
    let clip = VideoInput(canonicalID: UUID(), url: URL(fileURLWithPath: "/tmp/clip.mp4"))
    #expect(samePath(try #require(config.planOutputs(for: [clip]).entries.first).directory, plain))
    config.outputLocation = OutputLocation(url: located)
    #expect(samePath(try #require(config.planOutputs(for: [clip]).entries.first).directory, located))

    var preview = PreviewConfiguration()
    preview.outputDirectory = plain
    preview.outputLocation = OutputLocation(url: located)
    preview.ffmpegTempLocation = OutputLocation(url: located)
    preview.ffmpegTempFolder = plain
    #expect(preview.effectiveOutputDirectory == located)
    #expect(preview.effectiveFFmpegTempFolder == located)
  }

  @Test("The bookmark follows the folder when it is renamed")
  func followsRename() throws {
    let parent = try scratch()
    defer { try? FileManager.default.removeItem(at: parent) }
    let original = parent.appendingPathComponent("Mosaics", isDirectory: true)
    try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
    let location = try OutputLocation.bookmarking(original)
    #expect(location.bookmarkData?.isEmpty == false)

    let moved = parent.appendingPathComponent("Renamed", isDirectory: true)
    try FileManager.default.moveItem(at: original, to: moved)
    #expect(samePath(location.refreshed().url, moved))

    // A configuration that still says the old path writes in the new one.
    var config = MosaicConfiguration()
    config.outputLocation = location
    config.createOutputSubdirectory = false
    config.filenameTemplate = "{name}"
    let clip = VideoInput(canonicalID: UUID(), url: URL(fileURLWithPath: "/tmp/clip.mp4"))
    let (resolved, grants) = config.resolvingOutputLocation()
    defer { grants.stop() }
    #expect(samePath(try #require(resolved.effectiveOutputDirectory), moved))
    #expect(samePath(try #require(resolved.planOutputs(for: [clip]).entries.first).directory, moved))
  }

  @Test("A bookmark that does not resolve falls back to the url; no data holds nothing")
  func unresolvable() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let broken = OutputLocation(url: directory, bookmarkData: Data([0, 1, 2, 3]))
    #expect(broken.refreshed() == broken)
    let plain = OutputLocation(url: directory)
    #expect(plain.refreshed() == plain)
    var config = MosaicConfiguration()
    config.outputLocation = broken
    let (resolved, grants) = config.resolvingOutputLocation()
    grants.stop()
    grants.stop()  // balanced and idempotent
    #expect(resolved.outputLocation == broken)
  }

  @Test("No location: the configuration is returned as it is, with no grant")
  func noLocation() {
    let config = MosaicConfiguration()
    let (resolved, grants) = config.resolvingOutputLocation()
    grants.stop()
    #expect(resolved.outputLocation == nil)
  }

  // MARK: Generation

  @Test("A run writes in the resolved folder, and the manifest keeps no bookmark")
  func generationAndManifest() async throws {
    let parent = try scratch()
    defer { try? FileManager.default.removeItem(at: parent) }
    let original = parent.appendingPathComponent("Mosaics", isDirectory: true)
    try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
    let location = try OutputLocation.bookmarking(original)
    let moved = parent.appendingPathComponent("Moved", isDirectory: true)
    try FileManager.default.moveItem(at: original, to: moved)

    let source = try #require(Bundle.module.url(forResource: "test_video", withExtension: "mp4"))
    let clip = try await VideoInput(from: source)
    var config = MosaicConfiguration(
      width: 600, density: .xxl, format: .jpeg, layout: LayoutConfiguration(layoutType: .classic))
    config.outputLocation = location
    config.createOutputSubdirectory = false
    config.filenameTemplate = "{name}"
    config.writeManifest = true
    let outcome = try await MetalMosaicGenerator().generateReportingOutcome(for: clip, config: config)
    #expect(samePath(outcome.url.deletingLastPathComponent(), moved))
    let manifest = try #require(try OutputManifestStore.read(forOutput: outcome.url))
    let stored = try #require(manifest.mosaicConfiguration?.outputLocation)
    #expect(stored.bookmarkData == nil)
  }

  @Test("A preview run writes in the located folder")
  func previewGeneration() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try #require(Bundle.module.url(forResource: "test_video", withExtension: "mp4"))
    let clip = try await VideoInput(from: source)
    var config = PreviewConfiguration(
      targetDuration: 5, density: .xxl, format: .mp4, includeAudio: false,
      enableAppLifecycleMonitor: false, enableExportRetry: false)
    config.outputLocation = try OutputLocation.bookmarking(directory)
    ProcessScheduling.leaveBackground()
    let url = try await PreviewVideoGenerator().generate(for: clip, config: config)
    #expect(samePath(url.deletingLastPathComponent(), directory))
  }
}
