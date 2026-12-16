import Foundation
import Darwin

/// An attempt-owned staging file. Publish only after the encoder has finalized it.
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

  /// Where the output goes. With ``Publication/uniqueSuffix`` it is the first name tried; the
  /// URL that ``commit()`` returns is the one that was published.
  internal let finalURL: URL
  internal let stagingURL: URL
  private let publication: Publication
  /// Security-scoped grant for the output location, held from creation until `discard()`/`commit()`
  /// so the directory creation, the encoder's writes and the publish all run inside it.
  private let access: SecurityScopedAccess

  internal init(finalURL: URL, overwrite: Bool = true) throws {
    try self.init(finalURL: finalURL, publication: overwrite ? .replace : .exclusive)
  }

  /// `.skip` and `.fail` publish exclusively: the early check already looked, and a file that
  /// appeared since is a lost race, which stays ``MosaicError/fileExists(_:)``.
  internal init(finalURL: URL, policy: ExistingOutputPolicy) throws {
    switch policy {
    // `skipIfUnchanged` decided before decoding: a changed output is replaced where it is.
    case .overwrite, .skipIfUnchanged: try self.init(finalURL: finalURL, publication: .replace)
    case .skip, .fail: try self.init(finalURL: finalURL, publication: .exclusive)
    case .uniqueSuffix: try self.init(finalURL: finalURL, publication: .uniqueSuffix)
    }
  }

  private init(finalURL: URL, publication: Publication) throws {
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
    self.stagingURL = directory.appendingPathComponent(
      ".mosaickit-\(UUID().uuidString).\(finalURL.pathExtension)")
  }

  internal func discard() {
    try? FileManager.default.removeItem(at: stagingURL)
    access.stop()
  }

  /// Publishes the staging file and returns the URL it now has: ``finalURL``, or with
  /// ``Publication/uniqueSuffix`` the first free suffixed name.
  @discardableResult
  internal func commit() throws -> URL {
    // Publication happens inside the grant; `discard()` (always deferred by callers) releases it.
    try Task.checkCancellation()
    let attributes = try FileManager.default.attributesOfItem(atPath: stagingURL.path)
    guard let size = attributes[.size] as? NSNumber, size.int64Value > 0 else {
      throw MosaicError.processingFailed("Encoder produced an empty output")
    }
    switch publication {
    case .replace:
      guard rename(stagingURL, to: finalURL) == 0 else {
        throw MosaicError.processingFailed("Atomic output publication failed (errno \(errno))")
      }
      return finalURL
    case .exclusive:
      guard try publishExclusively(at: finalURL) else { throw MosaicError.fileExists(finalURL) }
      return finalURL
    case .uniqueSuffix:
      // `finalURL` may already carry the plan's suffix (`name_2`): a lost race goes on to
      // `name_3`, not `name_2_2`.
      let (base, first) = ExistingOutputResolver.splitSuffix(finalURL)
      if try publishExclusively(at: finalURL) { return finalURL }
      for attempt in first..<(first + Self.maximumSuffixAttempts) {
        let candidate = ExistingOutputResolver.suffixed(base, attempt)
        if try publishExclusively(at: candidate) { return candidate }
      }
      throw MosaicError.fileExists(finalURL)
    }
  }

  /// Claims `destination` and moves the staging file onto it. `false` when the name is taken.
  ///
  /// O_CREAT | O_EXCL atomically claims the final path and fails if another attempt has already
  /// published it. Unlike link(2), this is supported by network filesystems such as SMB (link(2)
  /// returns ENOTSUP there). fopen's C11 "x" mode maps to O_EXCL; Darwin.open is unavailable to
  /// Swift (its variadic mode parameter can't be called), so this is the accessible equivalent for
  /// an exclusive create. The claim is an empty file until the rename replaces it; it is removed
  /// again if the rename fails.
  private func publishExclusively(at destination: URL) throws -> Bool {
    let file = destination.withUnsafeFileSystemRepresentation { path in
      Darwin.fopen(path, "wx")
    }
    guard let file else {
      if errno == EEXIST { return false }
      throw MosaicError.processingFailed("Output publication failed (errno \(errno))")
    }
    Darwin.fclose(file)
    guard rename(stagingURL, to: destination) == 0 else {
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
}
