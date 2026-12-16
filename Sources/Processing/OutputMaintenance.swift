import Foundation
import OSLog

#if os(macOS)
  import Darwin
#endif

/// What ``OutputMaintenance/removeStaleStaging(in:olderThan:recursive:)`` did.
public struct StagingSweepResult: Sendable, Hashable {
  /// The staging files that were deleted.
  public let removed: [URL]
  /// Their total size in bytes.
  public let removedBytes: Int64
  /// Staging files that were left because they are too recent to be sure they are abandoned.
  public let skippedRecent: Int
  /// Staging files that were left because a run of this process, or on macOS another process,
  /// holds them.
  public let skippedInUse: Int

  /// How many files were deleted.
  public var removedCount: Int { removed.count }

  public init(
    removed: [URL] = [], removedBytes: Int64 = 0, skippedRecent: Int = 0, skippedInUse: Int = 0
  ) {
    self.removed = removed
    self.removedBytes = removedBytes
    self.skippedRecent = skippedRecent
    self.skippedInUse = skippedInUse
  }

  /// The sum of two sweeps.
  public func merging(_ other: StagingSweepResult) -> StagingSweepResult {
    StagingSweepResult(
      removed: removed + other.removed, removedBytes: removedBytes + other.removedBytes,
      skippedRecent: skippedRecent + other.skippedRecent,
      skippedInUse: skippedInUse + other.skippedInUse)
  }
}

/// Housekeeping for what an interrupted generation leaves behind (2.5.0, I-79).
///
/// Every output is encoded into a hidden `.mosaickit-<UUID>.<ext>` staging file (in the output
/// folder, or in a local temporary folder for a network or iCloud destination) and renamed into
/// place. A crash, a force quit or a lost connection leaves that file behind, sometimes several
/// gigabytes of preview. The batch coordinators sweep the folders of a batch before they start
/// (``MosaicConfiguration/staleStagingMaxAge``); this is the same sweep for an app that wants to
/// run it on its own schedule.
public enum OutputMaintenance {
  /// The age a staging file must reach before a batch sweeps it: 24 hours.
  public static let defaultStagingAge: TimeInterval = 24 * 3_600

  /// A file modified more recently than this is never deleted, whatever age is asked for: an
  /// encoder of another process may be writing it.
  public static let minimumStagingAge: TimeInterval = 5 * 60

  private static let logger = Logger(subsystem: "com.mosaicKit", category: "output-maintenance")

  /// The local folder that network and iCloud destinations stage in. Sweep it with
  /// ``removeStaleStaging(in:olderThan:recursive:)`` too.
  public static var localStagingDirectory: URL { OutputStaging.localDirectory }

  /// Deletes the `.mosaickit-*` files of `directory` that are at least `age` old.
  ///
  /// A file is never deleted when:
  /// - it was modified in the last ``minimumStagingAge`` (a live encoder writes continuously),
  /// - it belongs to a generation running in this process, or
  /// - on macOS, another process of this user holds it open.
  ///
  /// Where the system does not allow the last check (iOS, a sandbox), the age is the guard, so
  /// keep `age` well above the longest export you run. Only regular files whose name starts with
  /// `.mosaickit-` are touched; the scene sidecar and the manifest are not.
  ///
  /// - Parameters:
  ///   - directory: The folder to look in. A missing folder is not an error.
  ///   - age: Seconds since the last modification. Default ``defaultStagingAge``.
  ///   - recursive: Also look in sub-folders. Default `false`: staging files sit directly in the
  ///     output folder.
  /// - Returns: What was deleted and what was left, and why.
  @discardableResult
  public static func removeStaleStaging(
    in directory: URL, olderThan age: TimeInterval = defaultStagingAge, recursive: Bool = false
  ) -> StagingSweepResult {
    let threshold = max(age, minimumStagingAge)
    let now = Date()
    return SecurityScopedAccess.withAccess(to: directory) {
      let fileManager = FileManager.default
      let keys: [URLResourceKey] = [
        .isRegularFileKey, .contentModificationDateKey, .fileSizeKey,
      ]
      var candidates: [URL] = []
      if recursive {
        if let enumerator = fileManager.enumerator(
          at: directory, includingPropertiesForKeys: keys, options: [])
        {
          for case let url as URL in enumerator
          where url.lastPathComponent.hasPrefix(OutputStaging.prefix) {
            candidates.append(url)
          }
        }
      } else if let urls = try? fileManager.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: keys, options: [])
      {
        candidates = urls.filter { $0.lastPathComponent.hasPrefix(OutputStaging.prefix) }
      }

      var result = StagingSweepResult()
      for url in candidates {
        guard let values = try? url.resourceValues(forKeys: Set(keys)),
          values.isRegularFile == true
        else { continue }
        let modified = values.contentModificationDate ?? now
        guard now.timeIntervalSince(modified) >= threshold else {
          result = result.merging(StagingSweepResult(skippedRecent: 1))
          continue
        }
        guard !OutputStaging.isLive(url), !isHeldOpen(url) else {
          result = result.merging(StagingSweepResult(skippedInUse: 1))
          continue
        }
        do {
          try fileManager.removeItem(at: url)
          result = result.merging(
            StagingSweepResult(removed: [url], removedBytes: Int64(values.fileSize ?? 0)))
        } catch {
          logger.error(
            "Could not remove \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)"
          )
        }
      }
      if result.removedCount > 0 {
        logger.info(
          "Removed \(result.removedCount) stale staging file(s) from \(directory.lastPathComponent, privacy: .public)"
        )
      }
      return result
    }
  }

  /// ``removeStaleStaging(in:olderThan:recursive:)`` for the folders a batch writes to, and for
  /// the local staging folder. Folders that do not exist yet are skipped.
  @discardableResult
  internal static func removeStaleStaging(inAll directories: [URL], olderThan age: TimeInterval)
    -> StagingSweepResult
  {
    var seen = Set<String>()
    var result = StagingSweepResult()
    for directory in directories + [localStagingDirectory] {
      let key = directory.standardizedFileURL.path
      guard seen.insert(key).inserted else { continue }
      var isDirectory: ObjCBool = false
      // The nearest existing ancestor holds the security-scoped grant: look from inside it.
      let exists = SecurityScopedAccess.withAccess(to: directory) {
        FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory)
      }
      guard exists, isDirectory.boolValue else { continue }
      result = result.merging(removeStaleStaging(in: directory, olderThan: age))
    }
    return result
  }

  /// Whether a process of this user has `url` open. Always `false` where the system does not say.
  private static func isHeldOpen(_ url: URL) -> Bool {
    #if os(macOS)
      var pids = [pid_t](repeating: 0, count: 8)
      let bytes = url.withUnsafeFileSystemRepresentation { path -> Int32 in
        guard let path else { return 0 }
        return proc_listpidspath(
          UInt32(PROC_ALL_PIDS), 0, path, 0, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
      }
      return bytes > 0
    #else
      return false
    #endif
  }
}

extension MosaicConfiguration {
  /// The batch's first act: removes what earlier interrupted runs left in the folders this batch
  /// writes to (I-79). Off the generator actor: listing a share can be slow.
  @concurrent
  internal nonisolated func sweepStaleStaging(directories: [URL]) async {
    guard let age = staleStagingMaxAge else { return }
    OutputMaintenance.removeStaleStaging(inAll: directories, olderThan: age)
  }
}

extension PreviewConfiguration {
  /// See ``MosaicConfiguration/sweepStaleStaging(directories:)``.
  @concurrent
  internal nonisolated func sweepStaleStaging(directories: [URL]) async {
    guard let age = staleStagingMaxAge else { return }
    OutputMaintenance.removeStaleStaging(inAll: directories, olderThan: age)
  }
}
