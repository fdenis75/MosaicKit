import Foundation
import Darwin

/// An attempt-owned staging file. Publish only after the encoder has finalized it.
///
/// Since 2.5.0 (decision D6, I-4) the transaction picks an ``OutputStrategy`` for the
/// destination folder when it is created, before the encoder starts, because the strategy decides
/// where ``stagingURL`` is: in the destination folder on a local volume, in a local temporary
/// folder for a network share or an iCloud folder. Every producer writes to ``stagingURL`` and calls
/// ``commit()`` (or ``commitAsync()``), whatever the strategy.
internal struct OutputTransaction: Sendable {
  /// How the staging file takes its final name.
  internal enum Publication: Sendable {
    /// `rename(2)` over whatever is there: atomic replacement.
    case replace
    /// Claim the name exclusively; a file that appeared meanwhile is ``MosaicError/fileExists(_:)``.
    case exclusive
    /// Claim the name exclusively, and on a clash try `name_2`, `name_3`, … (``ExistingOutputPolicy/uniqueSuffix``).
    case uniqueSuffix
  }

  /// The most names ``Publication/uniqueSuffix`` tries before giving up.
  internal static let maximumSuffixAttempts = 10_000
  /// The copy to a network share goes in chunks of this size, checking for cancellation between them.
  internal static let copyChunkSize = 4 * 1_048_576

  /// Where the output goes. With ``Publication/uniqueSuffix`` it is the first name tried; the
  /// URL that ``commit()`` returns is the one that was published.
  internal let finalURL: URL
  /// Where the encoder writes. In the destination folder for ``OutputStrategy/localAtomic``,
  /// else in ``OutputStaging/localDirectory``.
  internal let stagingURL: URL
  /// How this destination is published to.
  internal let strategy: OutputStrategy
  private let publication: Publication
  private let noClobber: NoClobberMethod
  /// The hidden name a ``OutputStrategy/remoteStaged`` copy takes in the destination folder before
  /// the rename; `nil` for the other strategies.
  private let hiddenURL: URL?
  /// Security-scoped grant for the output location, held from creation until `discard()`/`commit()`
  /// so the directory creation, the encoder's writes and the publish all run inside it.
  private let access: SecurityScopedAccess

  internal init(finalURL: URL, overwrite: Bool = true, allowCoordinated: Bool = false) throws {
    try self.init(
      finalURL: finalURL, publication: overwrite ? .replace : .exclusive,
      allowCoordinated: allowCoordinated)
  }

  /// `.skip` and `.fail` publish exclusively: the early check already looked, and a file that
  /// appeared since is a lost race, which stays ``MosaicError/fileExists(_:)``.
  internal init(
    finalURL: URL, policy: ExistingOutputPolicy, allowCoordinated: Bool = false
  ) throws {
    let publication: Publication
    switch policy {
    // `skipIfUnchanged` decided before decoding: a changed output is replaced where it is.
    case .overwrite, .skipIfUnchanged: publication = .replace
    case .skip, .fail: publication = .exclusive
    case .uniqueSuffix: publication = .uniqueSuffix
    }
    try self.init(
      finalURL: finalURL, publication: publication, allowCoordinated: allowCoordinated)
  }

  private init(finalURL: URL, publication: Publication, allowCoordinated: Bool) throws {
    self.finalURL = finalURL
    self.publication = publication
    let directory = finalURL.deletingLastPathComponent()
    // The directory usually doesn't exist yet, so the grant comes from its nearest existing ancestor.
    let access = SecurityScopedAccess.begin(for: directory)
    self.access = access
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    } catch {
      access.stop()
      throw error
    }
    // Chosen once for the folder, after it exists (an unmade folder has no volume to ask).
    let capabilities = OutputStrategy.capabilities(of: directory)
    let strategy =
      OutputStrategy.forced
      ?? OutputStrategy.choose(capabilities, allowCoordinated: allowCoordinated)
    self.strategy = strategy
    self.noClobber = NoClobberMethod.choose(capabilities)
    let name = "\(OutputStaging.prefix)\(UUID().uuidString).\(finalURL.pathExtension)"
    if strategy.stagesLocally {
      do {
        try FileManager.default.createDirectory(
          at: OutputStaging.localDirectory, withIntermediateDirectories: true)
      } catch {
        access.stop()
        throw error
      }
      self.stagingURL = OutputStaging.localDirectory.appendingPathComponent(name)
      self.hiddenURL =
        strategy == .remoteStaged
        ? directory.appendingPathComponent(
          "\(OutputStaging.prefix)\(UUID().uuidString).\(finalURL.pathExtension)")
        : nil
    } else {
      self.stagingURL = directory.appendingPathComponent(name)
      self.hiddenURL = nil
    }
    OutputStaging.register(stagingURL)
    if let hiddenURL { OutputStaging.register(hiddenURL) }
  }

  internal func discard() {
    try? FileManager.default.removeItem(at: stagingURL)
    OutputStaging.unregister(stagingURL)
    if let hiddenURL {
      try? FileManager.default.removeItem(at: hiddenURL)
      OutputStaging.unregister(hiddenURL)
    }
    access.stop()
  }

  /// ``commit()`` for async code: a network or iCloud publication copies or coordinates for as
  /// long as the volume takes, so it runs off the caller's actor (the main actor for a preview
  /// export, the generator actor for a mosaic). A local publication is one `rename(2)` and stays
  /// where it is.
  @discardableResult
  ///
  /// - Parameter isCancelled: polled between the chunks of a copy, for a caller whose cancellation
  ///   is a token and not the task's (the preview generator's `cancel(for:)`). A stop throws
  ///   `CancellationError` and removes the partial copy.
  internal func commitAsync(isCancelled: (@Sendable () -> Bool)? = nil) async throws -> URL {
    if strategy == .localAtomic { return try commit() }
    return try await commitOffActor(isCancelled: isCancelled)
  }

  @concurrent
  private func commitOffActor(isCancelled: (@Sendable () -> Bool)?) async throws -> URL {
    try commit(isCancelled: isCancelled)
  }

  /// Publishes the staging file and returns the URL it now has: ``finalURL``, or with
  /// ``Publication/uniqueSuffix`` the first free suffixed name.
  ///
  /// Synchronous: for ``OutputStrategy/remoteStaged`` and ``OutputStrategy/coordinated`` it can
  /// block while a file is copied to a share or the file coordinator answers. Async callers use
  /// ``commitAsync()``.
  @discardableResult
  internal func commit(isCancelled: (@Sendable () -> Bool)? = nil) throws -> URL {
    // Publication happens inside the grant; `discard()` (always deferred by callers) releases it.
    try Task.checkCancellation()
    let attributes = try FileManager.default.attributesOfItem(atPath: stagingURL.path)
    guard let size = attributes[.size] as? NSNumber, size.int64Value > 0 else {
      throw MosaicError.processingFailed("Encoder produced an empty output")
    }
    switch strategy {
    case .localAtomic:
      return try publishLocally(from: stagingURL)
    case .remoteStaged:
      guard let hiddenURL else { throw MosaicError.processingFailed("No staging copy path") }
      do {
        try copyInChunks(from: stagingURL, to: hiddenURL, isCancelled: isCancelled)
        return try publishLocally(from: hiddenURL)
      } catch {
        try? FileManager.default.removeItem(at: hiddenURL)
        throw error
      }
    case .coordinated:
      return try publishCoordinated()
    }
  }

  // MARK: - Local and remote publication (rename-based)

  /// Moves `source` (a file in the destination folder's volume) to its final name by `rename(2)`
  /// family calls.
  private func publishLocally(from source: URL) throws -> URL {
    switch publication {
    case .replace:
      guard rename(source, to: finalURL) == 0 else {
        throw MosaicError.processingFailed("Atomic output publication failed (errno \(errno))")
      }
      return finalURL
    case .exclusive:
      guard try publishWithoutClobbering(source, at: finalURL) else {
        throw MosaicError.fileExists(finalURL)
      }
      return finalURL
    case .uniqueSuffix:
      // `finalURL` may already carry the plan's suffix (`name_2`): a lost race goes on to
      // `name_3`, not `name_2_2`.
      let (base, first) = ExistingOutputResolver.splitSuffix(finalURL)
      if try publishWithoutClobbering(source, at: finalURL) { return finalURL }
      for attempt in first..<(first + Self.maximumSuffixAttempts) {
        let candidate = ExistingOutputResolver.suffixed(base, attempt)
        if try publishWithoutClobbering(source, at: candidate) { return candidate }
      }
      throw MosaicError.fileExists(finalURL)
    }
  }

  /// Gives `source` the name `destination` unless that name is taken (`false`).
  ///
  /// `renamex_np(RENAME_EXCL)` is atomic and leaves no empty file. A volume that refuses it
  /// (`ENOTSUP`, `EINVAL`) moves on to `link(2)` where hard links work, then to the claim an SMB
  /// share accepts: create the name empty with `O_EXCL`, rename over it, remove it if the rename
  /// fails. That claim leaves an empty file visible for an instant, which
  /// ``ExistingOutputResolver`` counts as absent (I-4).
  private func publishWithoutClobbering(_ source: URL, at destination: URL) throws -> Bool {
    var method = noClobber
    while true {
      switch method {
      case .exclusiveRename:
        let result = source.withUnsafeFileSystemRepresentation { from in
          destination.withUnsafeFileSystemRepresentation { to in
            renamex_np(from, to, UInt32(RENAME_EXCL))
          }
        }
        if result == 0 { return true }
        let code = errno
        if code == EEXIST { return false }
        if code == ENOTSUP || code == EINVAL {
          method = .hardLink
          continue
        }
        throw MosaicError.processingFailed("Output publication failed (errno \(code))")
      case .hardLink:
        let result = source.withUnsafeFileSystemRepresentation { from in
          destination.withUnsafeFileSystemRepresentation { to in link(from, to) }
        }
        if result == 0 {
          // Both names point at the file now: drop the staging one.
          source.withUnsafeFileSystemRepresentation { if let path = $0 { _ = unlink(path) } }
          return true
        }
        let code = errno
        if code == EEXIST { return false }
        if code == ENOTSUP || code == EPERM || code == EINVAL || code == EXDEV {
          method = .placeholderClaim
          continue
        }
        throw MosaicError.processingFailed("Output publication failed (errno \(code))")
      case .placeholderClaim:
        return try publishByClaiming(source, at: destination)
      }
    }
  }

  /// O_CREAT | O_EXCL atomically claims the final path and fails if another attempt has already
  /// published it. Unlike link(2), this is supported by network filesystems such as SMB (link(2)
  /// returns ENOTSUP there). fopen's C11 "x" mode maps to O_EXCL; Darwin.open is unavailable to
  /// Swift (its variadic mode parameter can't be called), so this is the accessible equivalent for
  /// an exclusive create. The claim is an empty file until the rename replaces it; it is removed
  /// again if the rename fails.
  private func publishByClaiming(_ source: URL, at destination: URL) throws -> Bool {
    let file = destination.withUnsafeFileSystemRepresentation { path in
      Darwin.fopen(path, "wx")
    }
    guard let file else {
      if errno == EEXIST { return false }
      throw MosaicError.processingFailed("Output publication failed (errno \(errno))")
    }
    Darwin.fclose(file)
    guard rename(source, to: destination) == 0 else {
      let code = errno
      destination.withUnsafeFileSystemRepresentation { path in
        if let path { Darwin.unlink(path) }
      }
      throw MosaicError.processingFailed("Atomic output publication failed (errno \(code))")
    }
    return true
  }

  private func rename(_ source: URL, to destination: URL) -> Int32 {
    source.withUnsafeFileSystemRepresentation { from in
      destination.withUnsafeFileSystemRepresentation { to in
        Darwin.rename(from, to)
      }
    }
  }

  // MARK: - Sequential copy to a share

  /// Copies `source` to `destination` sequentially, checking for cancellation between chunks, and
  /// removes the partial copy if it stops. The data is flushed before the rename that publishes it.
  private func copyInChunks(
    from source: URL, to destination: URL, isCancelled: (@Sendable () -> Bool)?
  ) throws {
    let fileManager = FileManager.default
    guard fileManager.createFile(atPath: destination.path, contents: nil) else {
      throw MosaicError.processingFailed(
        "Could not create \(destination.lastPathComponent) in the output folder")
    }
    do {
      let reader = try FileHandle(forReadingFrom: source)
      defer { try? reader.close() }
      let writer = try FileHandle(forWritingTo: destination)
      defer { try? writer.close() }
      while true {
        try Task.checkCancellation()
        if isCancelled?() == true { throw CancellationError() }
        guard let chunk = try reader.read(upToCount: Self.copyChunkSize), !chunk.isEmpty else {
          break
        }
        try writer.write(contentsOf: chunk)
      }
      try writer.synchronize()
    } catch {
      try? fileManager.removeItem(at: destination)
      throw error
    }
  }

  // MARK: - iCloud and File Provider publication

  /// Publishes inside a write coordination of the destination (`.forReplacing`), so the sync
  /// daemon and other coordinated writers do not see the file half there. **Not measured on a
  /// real iCloud Drive (Q14).**
  private func publishCoordinated() throws -> URL {
    switch publication {
    case .replace:
      try coordinateWrite(at: finalURL) { target in try replaceItem(at: target) }
      return finalURL
    case .exclusive:
      var published = false
      try coordinateWrite(at: finalURL) { target in published = try moveItem(to: target) }
      guard published else { throw MosaicError.fileExists(finalURL) }
      return finalURL
    case .uniqueSuffix:
      let (base, first) = ExistingOutputResolver.splitSuffix(finalURL)
      var published = false
      try coordinateWrite(at: finalURL) { target in published = try moveItem(to: target) }
      if published { return finalURL }
      for attempt in first..<(first + Self.maximumSuffixAttempts) {
        let candidate = ExistingOutputResolver.suffixed(base, attempt)
        try coordinateWrite(at: candidate) { target in published = try moveItem(to: target) }
        if published { return candidate }
      }
      throw MosaicError.fileExists(finalURL)
    }
  }

  private func coordinateWrite(at url: URL, _ body: (URL) throws -> Void) throws {
    var coordinationError: NSError?
    var failure: Error?
    NSFileCoordinator(filePresenter: nil).coordinate(
      writingItemAt: url, options: .forReplacing, error: &coordinationError
    ) { target in
      do { try body(target) } catch { failure = error }
    }
    if let coordinationError {
      throw MosaicError.processingFailed(
        "Coordinated output publication failed: \(coordinationError.localizedDescription)")
    }
    if let failure { throw failure }
  }

  private func replaceItem(at target: URL) throws {
    let fileManager = FileManager.default
    if fileManager.fileExists(atPath: target.path) {
      _ = try fileManager.replaceItemAt(target, withItemAt: stagingURL)
    } else {
      try fileManager.moveItem(at: stagingURL, to: target)
    }
  }

  /// `false` when something is at `target`.
  private func moveItem(to target: URL) throws -> Bool {
    let fileManager = FileManager.default
    if fileManager.fileExists(atPath: target.path) { return false }
    do {
      try fileManager.moveItem(at: stagingURL, to: target)
      return true
    } catch let error as CocoaError where error.code == .fileWriteFileExists {
      return false
    }
  }
}
