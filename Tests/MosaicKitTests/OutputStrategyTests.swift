import CoreGraphics
import Foundation
import Testing

@testable import MosaicKit

/// Destination-aware publication (2.5.0, D6, I-4): the decision table, and each strategy driven on
/// a local folder through the task-local overrides (no SMB or iCloud volume is needed, and none is
/// measured here; see the manual protocol in the knowledge base).
struct OutputStrategyTests {
  private func scratch() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("OutputStrategyTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  /// The names in a folder, hidden ones included.
  private func names(in directory: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
  }

  // MARK: Decision table

  @Test("The strategy follows what the volume reports")
  func decisionTable() {
    #expect(OutputStrategy.choose(VolumeCapabilities()) == .localAtomic)
    #expect(OutputStrategy.choose(VolumeCapabilities(isLocal: nil)) == .localAtomic)
    #expect(
      OutputStrategy.choose(VolumeCapabilities(isLocal: false, supportsHardLinks: false))
        == .remoteStaged)
    // iCloud and File Provider folders are coordinated only on request (Q14: not measured);
    // otherwise they are published as in 2.4.
    let iCloud = VolumeCapabilities(isUbiquitous: true)
    let provider = VolumeCapabilities(isInCloudStorage: true)
    let remoteICloud = VolumeCapabilities(isLocal: false, isUbiquitous: true)
    #expect(OutputStrategy.choose(iCloud) == .localAtomic)
    #expect(OutputStrategy.choose(provider) == .localAtomic)
    #expect(OutputStrategy.choose(remoteICloud) == .localAtomic)
    #expect(OutputStrategy.choose(iCloud, allowCoordinated: true) == .coordinated)
    #expect(OutputStrategy.choose(provider, allowCoordinated: true) == .coordinated)
    // With the option, iCloud wins over "remote"; the option changes nothing elsewhere.
    #expect(OutputStrategy.choose(remoteICloud, allowCoordinated: true) == .coordinated)
    #expect(OutputStrategy.choose(VolumeCapabilities(), allowCoordinated: true) == .localAtomic)
    #expect(OutputStrategy.localAtomic.stagesLocally == false)
    #expect(OutputStrategy.remoteStaged.stagesLocally)
    #expect(OutputStrategy.coordinated.stagesLocally)
  }

  @Test("An iCloud folder is published locally unless coordinatedPublication is on")
  func coordinatedIsOptIn() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    OutputStrategy.$forcedCapabilities.withValue(VolumeCapabilities(isUbiquitous: true)) {
      #expect(
        (try? OutputTransaction(finalURL: directory.appendingPathComponent("a.txt")))?.strategy
          == .localAtomic)
      let transaction = try? OutputTransaction(
        finalURL: directory.appendingPathComponent("b.txt"), allowCoordinated: true)
      #expect(transaction?.strategy == .coordinated)
      transaction?.discard()
    }
    #expect(MosaicConfiguration().coordinatedPublication == false)
    #expect(PreviewConfiguration().coordinatedPublication == false)
  }

  @Test("The no-clobber method falls back from exclusive rename to hard link to a claim")
  func noClobberTable() {
    #expect(NoClobberMethod.choose(VolumeCapabilities()) == .exclusiveRename)
    let unknown = VolumeCapabilities(supportsExclusiveRenaming: nil)
    #expect(NoClobberMethod.choose(unknown) == .exclusiveRename)
    #expect(
      NoClobberMethod.choose(
        VolumeCapabilities(supportsExclusiveRenaming: false, supportsHardLinks: true)) == .hardLink)
    #expect(
      NoClobberMethod.choose(
        VolumeCapabilities(supportsExclusiveRenaming: false, supportsHardLinks: false))
        == .placeholderClaim)
    #expect(
      NoClobberMethod.choose(
        VolumeCapabilities(supportsExclusiveRenaming: false, supportsHardLinks: nil))
        == .placeholderClaim)
  }

  @Test("A real local folder is probed as local and publishes in place")
  func realFolderIsLocalAtomic() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let transaction = try OutputTransaction(
      finalURL: directory.appendingPathComponent("out.txt"), overwrite: false)
    defer { transaction.discard() }
    #expect(transaction.strategy == .localAtomic)
    let stagingFolder = transaction.stagingURL.deletingLastPathComponent()
    #expect(stagingFolder.standardizedFileURL.path == directory.standardizedFileURL.path)
  }

  // MARK: Local atomic

  @Test("Exclusive rename: a free name is taken with no empty file, a taken name is fileExists")
  func localExclusiveRename() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let finalURL = directory.appendingPathComponent("out.txt")

    let first = try OutputTransaction(finalURL: finalURL, overwrite: false)
    defer { first.discard() }
    try Data("one".utf8).write(to: first.stagingURL)
    try first.commit()
    #expect(try String(contentsOf: finalURL, encoding: .utf8) == "one")
    #expect(names(in: directory) == ["out.txt"])

    let second = try OutputTransaction(finalURL: finalURL, overwrite: false)
    defer { second.discard() }
    try Data("two".utf8).write(to: second.stagingURL)
    #expect(throws: MosaicError.self) { try second.commit() }
    // The first output is untouched and the lost race left no empty claim behind.
    #expect(try String(contentsOf: finalURL, encoding: .utf8) == "one")
  }

  @Test("Without exclusive rename, hard links publish atomically; without both, a claim does")
  func localFallbacks() throws {
    for capabilities in [
      VolumeCapabilities(supportsExclusiveRenaming: false, supportsHardLinks: true),
      VolumeCapabilities(supportsExclusiveRenaming: false, supportsHardLinks: false),
    ] {
      let directory = try scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let finalURL = directory.appendingPathComponent("out.txt")
      try OutputStrategy.$forcedCapabilities.withValue(capabilities) {
        let transaction = try OutputTransaction(finalURL: finalURL, overwrite: false)
        defer { transaction.discard() }
        try Data("payload".utf8).write(to: transaction.stagingURL)
        try transaction.commit()
        #expect(try String(contentsOf: finalURL, encoding: .utf8) == "payload")

        let taken = try OutputTransaction(finalURL: finalURL, overwrite: false)
        defer { taken.discard() }
        try Data("other".utf8).write(to: taken.stagingURL)
        #expect(throws: MosaicError.self) { try taken.commit() }
        #expect(try String(contentsOf: finalURL, encoding: .utf8) == "payload")
      }
      #expect(names(in: directory) == ["out.txt"])
    }
  }

  @Test("A claim whose rename fails is removed, so no empty file stays")
  func failedRenameRemovesClaim() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let finalURL = directory.appendingPathComponent("out.txt")
    try OutputStrategy.$forcedCapabilities.withValue(
      VolumeCapabilities(supportsExclusiveRenaming: false, supportsHardLinks: false)
    ) {
      let transaction = try OutputTransaction(finalURL: finalURL, overwrite: false)
      defer { transaction.discard() }
      try Data("payload".utf8).write(to: transaction.stagingURL)
      try FileManager.default.removeItem(at: transaction.stagingURL)  // the rename now fails
      #expect(throws: (any Error).self) { try transaction.commit() }
    }
    #expect(!FileManager.default.fileExists(atPath: finalURL.path))
  }

  // MARK: Remote staged

  @Test("Remote staging: encoded locally, copied under a hidden name, then renamed")
  func remoteStaged() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let finalURL = directory.appendingPathComponent("out.bin")
    // More than one copy chunk, so the loop runs more than once.
    let payload = Data((0..<(OutputTransaction.copyChunkSize * 2 + 123)).map { UInt8($0 % 251) })

    try OutputStrategy.$forced.withValue(.remoteStaged) {
      let transaction = try OutputTransaction(finalURL: finalURL, overwrite: false)
      defer { transaction.discard() }
      #expect(transaction.strategy == .remoteStaged)
      #expect(
        transaction.stagingURL.deletingLastPathComponent().standardizedFileURL.path
          != directory.standardizedFileURL.path)
      try payload.write(to: transaction.stagingURL)
      let published = try transaction.commit()
      #expect(published == finalURL)
    }
    #expect(try Data(contentsOf: finalURL) == payload)
    // Nothing hidden is left in the destination.
    #expect(names(in: directory) == ["out.bin"])
  }

  @Test("Remote staging keeps the policies: skip over a file is fileExists, leaving no hidden copy")
  func remoteStagedPolicies() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let finalURL = directory.appendingPathComponent("out.txt")
    try Data("old".utf8).write(to: finalURL)

    try OutputStrategy.$forced.withValue(.remoteStaged) {
      let skip = try OutputTransaction(finalURL: finalURL, policy: .skip)
      try Data("new".utf8).write(to: skip.stagingURL)
      #expect(throws: MosaicError.self) { try skip.commit() }
      skip.discard()
      #expect(names(in: directory) == ["out.txt"])
      #expect(try String(contentsOf: finalURL, encoding: .utf8) == "old")

      let suffix = try OutputTransaction(finalURL: finalURL, policy: .uniqueSuffix)
      try Data("new".utf8).write(to: suffix.stagingURL)
      let published = try suffix.commit()
      suffix.discard()
      #expect(published.lastPathComponent == "out_2.txt")

      let overwrite = try OutputTransaction(finalURL: finalURL, policy: .overwrite)
      try Data("replaced".utf8).write(to: overwrite.stagingURL)
      try overwrite.commit()
      overwrite.discard()
    }
    #expect(try String(contentsOf: finalURL, encoding: .utf8) == "replaced")
    #expect(names(in: directory) == ["out.txt", "out_2.txt"])
  }

  @Test("A cancelled publication to a share removes the partial copy")
  func remoteStagedCancellation() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let finalURL = directory.appendingPathComponent("out.bin")
    try await OutputStrategy.$forced.withValue(.remoteStaged) {
      let transaction = try OutputTransaction(finalURL: finalURL, overwrite: false)
      defer { transaction.discard() }
      try Data(repeating: 7, count: 1024).write(to: transaction.stagingURL)
      let task = Task { try await transaction.commitAsync() }
      task.cancel()
      await #expect(throws: CancellationError.self) { try await task.value }
    }
    #expect(names(in: directory).isEmpty)
  }

  @Test("A cancellation token (the preview generator's) stops a copy to a share too")
  func remoteStagedTokenCancellation() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let finalURL = directory.appendingPathComponent("out.bin")
    try await OutputStrategy.$forced.withValue(.remoteStaged) {
      let transaction = try OutputTransaction(finalURL: finalURL, overwrite: false)
      defer { transaction.discard() }
      try Data(repeating: 7, count: 1024).write(to: transaction.stagingURL)
      await #expect(throws: CancellationError.self) {
        try await transaction.commitAsync(isCancelled: { true })
      }
    }
    #expect(names(in: directory).isEmpty)
  }

  // MARK: Coordinated

  @Test("Coordinated: staged outside the folder, published under a file coordinator, per policy")
  func coordinated() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let finalURL = directory.appendingPathComponent("out.txt")

    try await OutputStrategy.$forced.withValue(.coordinated) {
      let first = try OutputTransaction(finalURL: finalURL, policy: .skip)
      defer { first.discard() }
      #expect(first.strategy == .coordinated)
      #expect(
        first.stagingURL.deletingLastPathComponent().standardizedFileURL.path
          != directory.standardizedFileURL.path)
      try Data("one".utf8).write(to: first.stagingURL)
      #expect(try await first.commitAsync() == finalURL)

      let taken = try OutputTransaction(finalURL: finalURL, policy: .skip)
      defer { taken.discard() }
      try Data("two".utf8).write(to: taken.stagingURL)
      await #expect(throws: MosaicError.self) { try await taken.commitAsync() }
      #expect(try String(contentsOf: finalURL, encoding: .utf8) == "one")

      let renamed = try OutputTransaction(finalURL: finalURL, policy: .uniqueSuffix)
      defer { renamed.discard() }
      try Data("three".utf8).write(to: renamed.stagingURL)
      #expect(try await renamed.commitAsync().lastPathComponent == "out_2.txt")

      let replaced = try OutputTransaction(finalURL: finalURL, policy: .overwrite)
      defer { replaced.discard() }
      try Data("four".utf8).write(to: replaced.stagingURL)
      try await replaced.commitAsync()
    }
    #expect(try String(contentsOf: finalURL, encoding: .utf8) == "four")
    #expect(names(in: directory) == ["out.txt", "out_2.txt"])
  }

  // MARK: Producers

  @Test("An animation is published through every strategy")
  func animationThroughEachStrategy() async throws {
    let frames = (0..<3).map { index -> CGImage in
      let context = CGContext(
        data: nil, width: 32, height: 18, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      context.setFillColor(red: CGFloat(index) / 3, green: 0.5, blue: 0.2, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: 32, height: 18))
      return context.makeImage()!
    }
    for strategy in OutputStrategy.allCases {
      let directory = try scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let url = directory.appendingPathComponent("anim.gif")
      let published = try await OutputStrategy.$forced.withValue(strategy) {
        try await AnimatedGifGenerator.saveAsync(
          frames: frames, to: url, format: .gif, frameDelay: 0.1, policy: .skip)
      }
      #expect(published == url)
      #expect(try Data(contentsOf: url).count > 0)
      #expect(names(in: directory) == ["anim.gif"], "strategy \(strategy)")
    }
  }
}
