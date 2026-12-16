import AVFoundation
import Foundation
import ImageIO
import Testing

@testable import MosaicKit

/// Dates, source info and Finder tags on the files a run writes (2.5.0, I-81). All off by default.
struct OutputFileMetadataTests {
  private func scratch() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("OutputFileMetadataTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func fixtureClip() async throws -> (URL, VideoInput) {
    let source = try #require(Bundle.module.url(forResource: "test_video", withExtension: "mp4"))
    return (source, try await VideoInput(from: source))
  }

  /// A source in a scratch folder with known dates, so the test can compare.
  private func datedCopy(of source: URL, in directory: URL) throws -> URL {
    let copy = directory.appendingPathComponent("dated-source.mp4")
    try FileManager.default.copyItem(at: source, to: copy)
    let created = Date(timeIntervalSince1970: 1_600_000_000)
    let modified = Date(timeIntervalSince1970: 1_650_000_000)
    try FileManager.default.setAttributes(
      [.creationDate: created, .modificationDate: modified], ofItemAtPath: copy.path)
    return copy
  }

  private func stillConfig(
    in directory: URL, format: OutputFormat, metadata: OutputFileMetadata
  ) -> MosaicConfiguration {
    var config = MosaicConfiguration(
      width: 600, density: .xxl, format: format, layout: LayoutConfiguration(layoutType: .classic))
    config.outputdirectory = directory
    config.createOutputSubdirectory = false
    config.filenameTemplate = "{name}"
    config.writeManifest = true
    config.fileMetadata = metadata
    return config
  }

  private func xmpTags(of url: URL) -> (creator: String?, source: String?) {
    guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil),
      let metadata = CGImageSourceCopyMetadataAtIndex(imageSource, 0, nil)
    else { return (nil, nil) }
    func value(_ prefix: String, _ name: String) -> String? {
      CGImageMetadataCopyStringValueWithPath(metadata, nil, "\(prefix):\(name)" as CFString)
        as String?
    }
    return (value("xmp", "CreatorTool"), value("dc", "source"))
  }

  private static func isSourceInfoWarning(_ warning: OutputWarning) -> Bool {
    if case .sourceInfoNotEmbedded = warning { return true }
    return false
  }

  // MARK: Defaults and Codable

  @Test("Everything is off by default and a saved config without the key decodes to none")
  func defaults() throws {
    #expect(OutputFileMetadata.none.isEmpty)
    #expect(MosaicConfiguration().fileMetadata.isEmpty)
    #expect(PreviewConfiguration().fileMetadata.isEmpty)
    let decoded = try JSONDecoder().decode(OutputFileMetadata.self, from: Data("{}".utf8))
    #expect(decoded == .none)
    let partial = try JSONDecoder().decode(
      OutputFileMetadata.self, from: Data(#"{"copySourceDates":true}"#.utf8))
    #expect(partial.copySourceDates && !partial.embedSourceInfo && partial.finderTags.isEmpty)

    var config = MosaicConfiguration()
    config.fileMetadata = OutputFileMetadata(copySourceDates: true, finderTags: ["MosaicKit"])
    let roundTrip = try JSONDecoder().decode(
      MosaicConfiguration.self, from: JSONEncoder().encode(config))
    #expect(roundTrip.fileMetadata == config.fileMetadata)
  }

  @Test("The metadata does not change the pixels: configId and the hash stay put")
  func identityUnchanged() {
    let base = MosaicConfiguration()
    var asked = base
    asked.fileMetadata = OutputFileMetadata(
      copySourceDates: true, embedSourceInfo: true, finderTags: ["x"])
    #expect(asked.configId == base.configId)
    #expect(asked.configurationHash == base.configurationHash)
  }

  // MARK: Plan

  @Test("The plan lists what will be applied, per output")
  func planListsKinds() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let clip = VideoInput(canonicalID: UUID(), url: URL(fileURLWithPath: "/tmp/clip.mp4"))
    var config = stillConfig(
      in: directory, format: .heif,
      metadata: OutputFileMetadata(copySourceDates: true, embedSourceInfo: true))
    var entry = try #require(config.planOutputs(for: [clip]).entries.first)
    #expect(entry.primary.metadata == [.sourceDates, .sourceInfo])
    #expect(!entry.warnings.contains(.sourceInfoNotEmbedded(format: "webp")))

    config.fileMetadata = .none
    entry = try #require(config.planOutputs(for: [clip]).entries.first)
    #expect(entry.primary.metadata.isEmpty)
  }

  @Test("A remote source has no dates to copy: the plan warns and the kind is not listed")
  func remoteSourceWarns() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let remote = VideoInput(
      canonicalID: UUID(), url: try #require(URL(string: "https://example.com/a.mp4")))
    let config = stillConfig(
      in: directory, format: .jpeg, metadata: OutputFileMetadata(copySourceDates: true))
    let entry = try #require(config.planOutputs(for: [remote]).entries.first)
    #expect(entry.warnings.contains(.sourceDatesUnavailable))
    #expect(!entry.primary.metadata.contains(.sourceDates))
  }

  @Test("WebP and animated HEICS/WebP have nowhere to put the source info: the plan warns")
  func unsupportedFormatsWarn() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let clip = VideoInput(canonicalID: UUID(), url: URL(fileURLWithPath: "/tmp/clip.mp4"))
    let ask = OutputFileMetadata(embedSourceInfo: true)

    let webp = stillConfig(in: directory, format: .webp, metadata: ask)
    let webpEntry = try #require(webp.planOutputs(for: [clip]).entries.first)
    #expect(webpEntry.warnings.contains(where: Self.isSourceInfoWarning))
    #expect(!webpEntry.primary.metadata.contains(.sourceInfo))

    for format in [AnimatedFormat.heic, .webp] {
      var animated = stillConfig(in: directory, format: .jpeg, metadata: ask)
      animated.gifMode = .gifOnly
      animated.animatedFormat = format
      let entry = try #require(animated.planOutputs(for: [clip]).entries.first)
      #expect(
        entry.warnings.contains(where: Self.isSourceInfoWarning),
        "\(format)")
    }
  }

  // MARK: Execution

  @Test("The mosaic carries the source's name and the tool in XMP (HEIC, JPEG, PNG), no full path")
  func stillsCarrySourceInfo() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (_, clip) = try await fixtureClip()
    let generator = try MetalMosaicGenerator()

    for format in [OutputFormat.heif, .jpeg, .png] {
      let folder = directory.appendingPathComponent(format.rawValue)
      let config = stillConfig(
        in: folder, format: format, metadata: OutputFileMetadata(embedSourceInfo: true))
      let outcome = try await generator.generateReportingOutcome(for: clip, config: config)
      let tags = xmpTags(of: outcome.url)
      #expect(tags.creator == "MosaicKit \(MosaicKitInfo.version)", "\(format)")
      #expect(tags.source == clip.url.lastPathComponent, "\(format)")
      #expect(tags.source?.contains("/") == false, "\(format)")
      let manifest = try #require(try OutputManifestStore.read(forOutput: outcome.url))
      #expect(
        manifest.outputs.first { $0.role == "mosaic" }?.metadata == ["sourceInfo"], "\(format)")
    }
  }

  @Test("includeSourcePath writes the full path")
  func fullPathOnRequest() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (_, clip) = try await fixtureClip()
    let config = stillConfig(
      in: directory, format: .jpeg,
      metadata: OutputFileMetadata(embedSourceInfo: true, includeSourcePath: true))
    let outcome = try await MetalMosaicGenerator().generateReportingOutcome(
      for: clip, config: config)
    #expect(xmpTags(of: outcome.url).source == clip.url.path)
  }

  @Test("The mosaic gets the source's creation and modification dates")
  func datesAreCopied() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (source, _) = try await fixtureClip()
    let dated = try datedCopy(of: source, in: directory)
    let clip = try await VideoInput(from: dated)
    let config = stillConfig(
      in: directory.appendingPathComponent("out"), format: .jpeg,
      metadata: OutputFileMetadata(copySourceDates: true))
    let outcome = try await MetalMosaicGenerator().generateReportingOutcome(
      for: clip, config: config)
    let attributes = try FileManager.default.attributesOfItem(atPath: outcome.url.path)
    #expect((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 == 1_650_000_000)
    #expect((attributes[.creationDate] as? Date)?.timeIntervalSince1970 == 1_600_000_000)
    let manifest = try #require(try OutputManifestStore.read(forOutput: outcome.url))
    #expect(manifest.outputs.first { $0.role == "mosaic" }?.metadata == ["sourceDates"])
  }

  @Test("Nothing asked, nothing written: no XMP, no manifest metadata")
  func offByDefault() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (_, clip) = try await fixtureClip()
    let config = stillConfig(in: directory, format: .jpeg, metadata: .none)
    let outcome = try await MetalMosaicGenerator().generateReportingOutcome(
      for: clip, config: config)
    #expect(xmpTags(of: outcome.url).creator == nil)
    let manifest = try #require(try OutputManifestStore.read(forOutput: outcome.url))
    #expect(manifest.outputs.allSatisfy { $0.metadata.isEmpty })
  }

  @Test("A skipped output is left as it is")
  func skippedOutputUntouched() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (source, _) = try await fixtureClip()
    let dated = try datedCopy(of: source, in: directory)
    let clip = try await VideoInput(from: dated)
    var config = stillConfig(
      in: directory.appendingPathComponent("out"), format: .jpeg, metadata: .none)
    let generator = try MetalMosaicGenerator()
    let first = try await generator.generateReportingOutcome(for: clip, config: config)
    let before =
      try FileManager.default.attributesOfItem(atPath: first.url.path)[.modificationDate] as? Date

    config.existingOutputPolicy = .skip
    config.fileMetadata = OutputFileMetadata(copySourceDates: true, finderTags: ["x"])
    let second = try await generator.generateReportingOutcome(for: clip, config: config)
    #expect(second.disposition == .skipped)
    let after =
      try FileManager.default.attributesOfItem(atPath: second.url.path)[.modificationDate] as? Date
    #expect(before == after)
  }

  #if os(macOS)
    @Test("Finder tags are set on the published mosaic")
    func finderTags() async throws {
      let directory = try scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let (_, clip) = try await fixtureClip()
      let config = stillConfig(
        in: directory, format: .jpeg,
        metadata: OutputFileMetadata(finderTags: ["MosaicKit", "Test"]))
      let outcome = try await MetalMosaicGenerator().generateReportingOutcome(
        for: clip, config: config)
      let tags = try outcome.url.resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
      #expect(Set(tags) == ["MosaicKit", "Test"])
      let manifest = try #require(try OutputManifestStore.read(forOutput: outcome.url))
      #expect(manifest.outputs.first { $0.role == "mosaic" }?.metadata == ["finderTags"])
    }
  #endif

  @Test("A GIF animation carries the source info in its first frame")
  func gifCarriesSourceInfo() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (_, clip) = try await fixtureClip()
    var config = stillConfig(
      in: directory, format: .jpeg, metadata: OutputFileMetadata(embedSourceInfo: true))
    config.gifMode = .gifOnly
    config.animatedFormat = .gif
    config.gifSize = .small
    let outcome = try await MetalMosaicGenerator().generateReportingOutcome(
      for: clip, config: config)
    #expect(outcome.url.pathExtension == "gif")
    #expect(xmpTags(of: outcome.url).creator == "MosaicKit \(MosaicKitInfo.version)")
  }

  // One preview export covers the movie metadata, the manifest and a bookmarked output folder:
  // exports running in parallel with the rest of the suite stall easily (I-26), so there is one.
  @Test("A preview movie carries the software and source items")
  func previewMovieMetadata() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (_, clip) = try await fixtureClip()
    var config = PreviewConfiguration(
      targetDuration: 5, density: .xxl, format: .mp4, includeAudio: false,
      enableAppLifecycleMonitor: false, enableExportRetry: false)
    config.outputLocation = try OutputLocation.bookmarking(directory)
    config.fileMetadata = OutputFileMetadata(copySourceDates: true, embedSourceInfo: true)
    config.writeManifest = true
    ProcessScheduling.leaveBackground()
    let url = try await PreviewVideoGenerator().generate(for: clip, config: config)
    #expect(
      url.deletingLastPathComponent().resolvingSymlinksInPath().path
        == directory.resolvingSymlinksInPath().path)
    let items = try await AVURLAsset(url: url).load(.metadata)
    var values: [String] = []
    for item in items { if let v = try await item.load(.stringValue) { values.append(v) } }
    #expect(values.contains("MosaicKit \(MosaicKitInfo.version)"))
    #expect(values.contains { $0.contains(clip.url.lastPathComponent) }, "\(values)")
    let manifest = try #require(try OutputManifestStore.read(forOutput: url))
    let entry = manifest.outputs.first { $0.role == "preview" }
    #expect(entry?.metadata.contains("sourceInfo") == true)
  }
}
