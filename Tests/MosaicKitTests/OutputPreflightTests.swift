import Foundation
import Testing

@testable import MosaicKit

/// Checks that run before a long generation (2.5.0, I-80): a folder that can't be written to, a
/// volume without the free space asked for.
struct OutputPreflightTests {
  private func scratch() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("OutputPreflightTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func readOnly(_ directory: URL) throws {
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
  }

  private func restore(_ directory: URL) {
    try? FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: directory.path)
    try? FileManager.default.removeItem(at: directory)
  }

  private var isRoot: Bool { getuid() == 0 }
  private let clip = VideoInput(
    canonicalID: UUID(), url: URL(fileURLWithPath: "/nonexistent/clip.mp4"))

  private func mosaicConfig(in directory: URL) -> MosaicConfiguration {
    var config = MosaicConfiguration()
    config.outputdirectory = directory
    config.createOutputSubdirectory = false
    return config
  }

  private func previewConfig(in directory: URL) -> PreviewConfiguration {
    PreviewConfiguration(
      targetDuration: 10, density: .xxl, format: .mp4, includeAudio: false,
      outputDirectory: directory, enableAppLifecycleMonitor: false, enableExportRetry: false)
  }

  // MARK: Writable

  @Test("A read-only folder is rejected before any work, with the folder in the error")
  func readOnlyFolder() throws {
    try #require(!isRoot, "root can write anywhere")
    let directory = try scratch()
    try readOnly(directory)
    defer { restore(directory) }

    let mosaic = mosaicConfig(in: directory)
    let error = #expect(throws: MosaicError.self) { try mosaic.validateOutputLocation(for: clip) }
    guard case .outputNotWritable(let url)? = error else {
      Issue.record("expected outputNotWritable, got \(String(describing: error))")
      return
    }
    #expect(url.standardizedFileURL.path == directory.standardizedFileURL.path)
    #expect(error?.errorDescription?.contains(directory.lastPathComponent) == true)

    // A folder that does not exist yet is judged by the ancestor that would hold it.
    var below = mosaicConfig(in: directory.appendingPathComponent("a/b"))
    below.createOutputSubdirectory = false
    #expect(throws: MosaicError.self) { try below.validateOutputLocation(for: clip) }

    let preview = previewConfig(in: directory)
    #expect(throws: PreviewError.self) { try preview.validateOutputLocation(for: clip) }
  }

  @Test("A writable folder passes, and the plan has no warning")
  func writableFolder() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let mosaic = mosaicConfig(in: directory)
    try mosaic.validateOutputLocation(for: clip)
    #expect(mosaic.planOutputs(for: [clip]).warnings.isEmpty)
    let preview = previewConfig(in: directory)
    try preview.validateOutputLocation(for: clip)
    #expect(preview.planOutputs(for: [clip]).warnings.isEmpty)
  }

  @Test("The plan warns about a read-only folder, and only for outputs it will write")
  func planWarnings() throws {
    try #require(!isRoot, "root can write anywhere")
    let directory = try scratch()
    let existing = directory.appendingPathComponent("clip.heic")
    try Data("done".utf8).write(to: existing)
    try readOnly(directory)
    defer { restore(directory) }

    var config = mosaicConfig(in: directory)
    config.filenameTemplate = "{name}"
    // The output exists and is skipped: nothing is written, so nothing to warn about.
    #expect(config.planOutputs(for: [clip]).warnings.isEmpty)
    // Another name would be written: the folder can't take it.
    config.filenameTemplate = "other"
    let warnings = config.planOutputs(for: [clip]).warnings
    #expect(warnings.contains { if case .folderNotWritable = $0 { true } else { false } })
  }

  @Test("A generation fails on a read-only folder before it decodes, but still skips what exists")
  func generatorOrdering() async throws {
    try #require(!isRoot, "root can write anywhere")
    let directory = try scratch()
    let existing = directory.appendingPathComponent("clip.heic")
    try Data("done".utf8).write(to: existing)
    try readOnly(directory)
    defer { restore(directory) }

    var config = mosaicConfig(in: directory)
    config.filenameTemplate = "{name}"
    let generator = try MetalMosaicGenerator()
    // The source does not exist: reaching the decoder would be a different error.
    let skipped = try await generator.generateReportingOutcome(for: clip, config: config)
    #expect(skipped.disposition == .skipped)

    config.filenameTemplate = "other"
    await #expect(throws: MosaicError.self) {
      try await generator.generateReportingOutcome(for: clip, config: config)
    }
    do {
      _ = try await generator.generateReportingOutcome(for: clip, config: config)
    } catch let MosaicError.outputNotWritable(url) {
      #expect(url.standardizedFileURL.path == directory.standardizedFileURL.path)
    } catch {
      Issue.record("expected outputNotWritable, got \(error)")
    }
  }

  // MARK: Free space

  @Test("minimumFreeSpace: nil checks nothing, a figure the volume lacks fails with both numbers")
  func mosaicFreeSpace() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    var config = mosaicConfig(in: directory)
    #expect(config.minimumFreeSpace == nil)
    try config.validateOutputLocation(for: clip)

    config.minimumFreeSpace = Int64.max
    let error = #expect(throws: MosaicError.self) { try config.validateOutputLocation(for: clip) }
    guard case .insufficientDiskSpace(_, let available, let required)? = error else {
      Issue.record("expected insufficientDiskSpace, got \(String(describing: error))")
      return
    }
    #expect(required == Int64.max)
    #expect(available > 0 && available < required)
    #expect(error?.errorDescription?.contains("MB") == true)

    let warnings = config.planOutputs(for: [clip]).warnings
    #expect(warnings.contains { if case .lowFreeSpace = $0 { true } else { false } })

    config.minimumFreeSpace = 1
    try config.validateOutputLocation(for: clip)
  }

  @Test("A preview needs 500 MB by default, a figure of its own, or nothing with 0")
  func previewFreeSpace() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    var config = previewConfig(in: directory)
    #expect(config.minimumFreeSpace == nil)
    #expect(config.effectiveMinimumFreeSpace == Int64(500 * 1_048_576))

    config.minimumFreeSpace = Int64.max
    let error = #expect(throws: PreviewError.self) { try config.validateOutputLocation(for: clip) }
    guard case .insufficientDiskSpace(_, _, let required)? = error else {
      Issue.record("expected insufficientDiskSpace, got \(String(describing: error))")
      return
    }
    #expect(required == Int64.max)

    config.minimumFreeSpace = 0
    try config.validateOutputLocation(for: clip)
  }

  @Test("The ffmpeg temporary-folder check is the same check, with the typed error")
  func ffmpegTempCheck() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    try FFmpegEncoder.checkTempDiskSpace(at: directory, minimumMB: 1)
    try FFmpegEncoder.checkFreeSpace(at: directory, minimumBytes: 0)
    #expect(throws: PreviewError.self) {
      try FFmpegEncoder.checkFreeSpace(at: directory, minimumBytes: Int64.max)
    }
  }

  @Test("A destination that stages locally is also checked on the local temporary volume")
  func stagingVolumeChecked() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let findings = OutputStrategy.$forced.withValue(.remoteStaged) {
      OutputPreflight.inspect(directory: directory, minimumFreeSpace: Int64.max)
    }
    // The destination and the temporary folder both come up short.
    #expect(findings.count >= 1)
    #expect(
      findings.contains {
        if case .lowFreeSpace(let url, _, _) = $0 {
          return url.standardizedFileURL.path
            == FileManager.default.temporaryDirectory.standardizedFileURL.path
        }
        return false
      } || findings.count == 2)
  }

  // MARK: Configuration

  @Test("The new keys validate, decode when missing and round-trip")
  func configuration() throws {
    var mosaic = MosaicConfiguration()
    mosaic.minimumFreeSpace = -1
    #expect(throws: MosaicError.self) { try mosaic.validate() }
    mosaic.minimumFreeSpace = 1_000
    try mosaic.validate()
    #expect(
      try JSONDecoder().decode(MosaicConfiguration.self, from: JSONEncoder().encode(mosaic))
        .minimumFreeSpace == 1_000)

    var preview = PreviewConfiguration()
    preview.minimumFreeSpace = -5
    #expect(throws: PreviewError.self) { try preview.validate() }

    var json = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(MosaicConfiguration()))
        as? [String: Any])
    json.removeValue(forKey: "minimumFreeSpace")
    #expect(
      try JSONDecoder().decode(
        MosaicConfiguration.self, from: JSONSerialization.data(withJSONObject: json)
      )
      .minimumFreeSpace == nil)
  }
}
