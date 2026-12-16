import Foundation
import Testing

@testable import MosaicKit

/// The sweep of abandoned `.mosaickit-*` staging files (2.5.0, I-79).
struct OutputMaintenanceTests {
  private func scratch() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("OutputMaintenanceTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  /// A file of `bytes` bytes last modified `age` seconds ago.
  @discardableResult
  private func file(_ name: String, in directory: URL, age: TimeInterval, bytes: Int = 10) throws
    -> URL
  {
    let url = directory.appendingPathComponent(name)
    try Data(repeating: 1, count: bytes).write(to: url)
    try FileManager.default.setAttributes(
      [.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
    return url
  }

  private func names(in directory: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
  }

  private let day: TimeInterval = 86_400

  @Test("Old staging files go, recent ones, outputs and sidecars stay; the result counts them")
  func removesOnlyOldStagingFiles() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    try file(".mosaickit-old1.heic", in: directory, age: 2 * day, bytes: 100)
    try file(".mosaickit-old2.mov", in: directory, age: 3 * day, bytes: 50)
    try file(".mosaickit-new.mov", in: directory, age: 3_600)
    try file("clip_mosaic_2026-01-01_10-00-00.heic", in: directory, age: 5 * day)
    try file("clip.heic.mosaickit.json", in: directory, age: 5 * day)
    try file("clip.heic.scenes.json", in: directory, age: 5 * day)

    let result = OutputMaintenance.removeStaleStaging(in: directory)

    #expect(result.removedCount == 2)
    #expect(result.removedBytes == 150)
    #expect(result.skippedRecent == 1)
    #expect(
      names(in: directory) == [
        ".mosaickit-new.mov", "clip.heic.mosaickit.json", "clip.heic.scenes.json",
        "clip_mosaic_2026-01-01_10-00-00.heic",
      ])
  }

  @Test("The threshold is the caller's, but a file touched in the last minutes is never removed")
  func thresholdAndFloor() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    try file(".mosaickit-hour.mov", in: directory, age: 3_600)
    try file(".mosaickit-fresh.mov", in: directory, age: 5)

    // Asking for 0 seconds still spares the file a live encoder of another process may be writing.
    let result = OutputMaintenance.removeStaleStaging(in: directory, olderThan: 0)
    #expect(result.removedCount == 1)
    #expect(result.skippedRecent == 1)
    #expect(names(in: directory) == [".mosaickit-fresh.mov"])

    try file(".mosaickit-hour2.mov", in: directory, age: 3_600)
    #expect(
      OutputMaintenance.removeStaleStaging(in: directory, olderThan: 2 * 3_600).removedCount == 0)
  }

  @Test("A staging file of a running transaction is never swept, however old it looks")
  func liveStagingIsKept() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let transaction = try OutputTransaction(
      finalURL: directory.appendingPathComponent("out.mov"), overwrite: true)
    try Data("encoding".utf8).write(to: transaction.stagingURL)
    try FileManager.default.setAttributes(
      [.modificationDate: Date().addingTimeInterval(-3 * day)],
      ofItemAtPath: transaction.stagingURL.path)

    let during = OutputMaintenance.removeStaleStaging(in: directory)
    #expect(during.removedCount == 0)
    #expect(during.skippedInUse == 1)
    #expect(FileManager.default.fileExists(atPath: transaction.stagingURL.path))

    transaction.discard()  // the run ends: nothing is registered any more
    try file(".mosaickit-abandoned.mov", in: directory, age: 3 * day)
    #expect(OutputMaintenance.removeStaleStaging(in: directory).removedCount == 1)
  }

  #if os(macOS)
    @Test("macOS: a file another handle holds open is left alone")
    func openFileIsKept() throws {
      let directory = try scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let url = try file(".mosaickit-open.mov", in: directory, age: 3 * day)
      let handle = try FileHandle(forReadingFrom: url)
      defer { try? handle.close() }
      let held = OutputMaintenance.removeStaleStaging(in: directory)
      #expect(held.removedCount == 0)
      #expect(held.skippedInUse == 1)
      try handle.close()
      #expect(OutputMaintenance.removeStaleStaging(in: directory).removedCount == 1)
    }
  #endif

  @Test("Sub-folders are looked into only on request; a missing folder is fine")
  func recursionAndMissingFolder() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let inner = directory.appendingPathComponent("inner", isDirectory: true)
    try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
    try file(".mosaickit-a.mov", in: directory, age: 2 * day)
    try file(".mosaickit-b.mov", in: inner, age: 2 * day)

    #expect(OutputMaintenance.removeStaleStaging(in: directory).removedCount == 1)
    #expect(names(in: inner) == [".mosaickit-b.mov"])
    #expect(OutputMaintenance.removeStaleStaging(in: directory, recursive: true).removedCount == 1)
    #expect(names(in: inner).isEmpty)

    let missing = directory.appendingPathComponent("nope")
    #expect(OutputMaintenance.removeStaleStaging(in: missing).removedCount == 0)
  }

  @Test("The local staging folder is swept with the batch folders")
  func localStagingFolder() throws {
    let local = OutputMaintenance.localStagingDirectory
    try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
    let stale = try file(".mosaickit-\(UUID().uuidString).mov", in: local, age: 2 * day)
    let result = OutputMaintenance.removeStaleStaging(inAll: [], olderThan: day)
    #expect(result.removed.contains { $0.lastPathComponent == stale.lastPathComponent })
    #expect(!FileManager.default.fileExists(atPath: stale.path))
  }

  // MARK: Configuration

  @Test("The sweep age defaults to 24 hours, nil turns it off, and old payloads get the default")
  func configurationKey() throws {
    #expect(MosaicConfiguration().staleStagingMaxAge == 86_400)
    #expect(PreviewConfiguration().staleStagingMaxAge == 86_400)

    var off = MosaicConfiguration()
    off.staleStagingMaxAge = nil
    #expect(
      try JSONDecoder().decode(MosaicConfiguration.self, from: JSONEncoder().encode(off))
        .staleStagingMaxAge == nil)
    var offPreview = PreviewConfiguration()
    offPreview.staleStagingMaxAge = nil
    #expect(
      try JSONDecoder().decode(PreviewConfiguration.self, from: JSONEncoder().encode(offPreview))
        .staleStagingMaxAge == nil)

    var json = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(MosaicConfiguration()))
        as? [String: Any])
    json.removeValue(forKey: "staleStagingMaxAge")
    #expect(
      try JSONDecoder().decode(
        MosaicConfiguration.self, from: JSONSerialization.data(withJSONObject: json)
      )
      .staleStagingMaxAge == 86_400)
    var previewJSON = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(PreviewConfiguration()))
        as? [String: Any])
    previewJSON.removeValue(forKey: "staleStagingMaxAge")
    #expect(
      try JSONDecoder().decode(
        PreviewConfiguration.self, from: JSONSerialization.data(withJSONObject: previewJSON)
      )
      .staleStagingMaxAge == 86_400)
  }

  @Test("A batch sweeps the folders it writes to before it starts, unless switched off")
  func batchSweeps() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let stale = try file(".mosaickit-abandoned.heic", in: directory, age: 2 * day)
    var config = MosaicConfiguration()
    config.outputdirectory = directory
    config.createOutputSubdirectory = false
    let video = VideoInput(canonicalID: UUID(), url: URL(fileURLWithPath: "/nonexistent/clip.mp4"))

    var disabled = config
    disabled.staleStagingMaxAge = nil
    await disabled.sweepStaleStaging(
      directories: disabled.planOutputs(for: [video], runDate: nil, inspectDisk: false).entries.map(
        \.directory))
    #expect(FileManager.default.fileExists(atPath: stale.path))

    await config.sweepStaleStaging(
      directories: config.planOutputs(for: [video], runDate: nil, inspectDisk: false).entries.map(
        \.directory))
    #expect(!FileManager.default.fileExists(atPath: stale.path))

    // The coordinators call it first thing; an empty batch is enough to see it run.
    let again = try file(".mosaickit-abandoned2.heic", in: directory, age: 2 * day)
    let coordinator = try createDefaultMosaicCoordinator(concurrencyLimit: 1)
    _ = try await coordinator.generateMosaicsForFiles(
      [URL(fileURLWithPath: "/nonexistent/clip.mp4")], config: config, progressHandler: { _ in })
    #expect(!FileManager.default.fileExists(atPath: again.path))
  }
}
