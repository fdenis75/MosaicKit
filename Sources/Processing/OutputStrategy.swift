import Foundation
import Synchronization

/// What a destination volume can do, as far as publishing a file is concerned (2.5.0, D6).
///
/// Read from `URLResourceValues`; `nil` means the volume did not say. Kept apart from the
/// decision (``OutputStrategy/choose(_:)``) so the whole decision table is testable without a
/// network share or an iCloud folder.
internal struct VolumeCapabilities: Sendable, Equatable {
  /// `volumeIsLocal`: `false` for SMB, AFP and NFS mounts.
  var isLocal: Bool?
  /// `volumeSupportsExclusiveRenaming`: `renamex_np(RENAME_EXCL)` works.
  var supportsExclusiveRenaming: Bool?
  /// `volumeSupportsHardLinks`: `link(2)` works (it returns `ENOTSUP` on SMB).
  var supportsHardLinks: Bool?
  /// `isUbiquitousItem` of the folder: an iCloud Drive folder.
  var isUbiquitous: Bool
  /// The path is under `~/Library/Mobile Documents` (iCloud Drive) or `~/Library/CloudStorage`
  /// (File Provider extensions: Dropbox, OneDrive, Google Drive…).
  var isInCloudStorage: Bool

  init(
    isLocal: Bool? = true, supportsExclusiveRenaming: Bool? = true, supportsHardLinks: Bool? = true,
    isUbiquitous: Bool = false, isInCloudStorage: Bool = false
  ) {
    self.isLocal = isLocal
    self.supportsExclusiveRenaming = supportsExclusiveRenaming
    self.supportsHardLinks = supportsHardLinks
    self.isUbiquitous = isUbiquitous
    self.isInCloudStorage = isInCloudStorage
  }

  /// What `directory` reports. A volume that does not answer leaves the value `nil`.
  static func probe(_ directory: URL) -> VolumeCapabilities {
    let keys: Set<URLResourceKey> = [
      .volumeIsLocalKey, .volumeSupportsExclusiveRenamingKey, .volumeSupportsHardLinksKey,
      .isUbiquitousItemKey,
    ]
    let values = try? directory.resourceValues(forKeys: keys)
    let path = directory.standardizedFileURL.path
    return VolumeCapabilities(
      isLocal: values?.volumeIsLocal,
      supportsExclusiveRenaming: values?.volumeSupportsExclusiveRenaming,
      supportsHardLinks: values?.volumeSupportsHardLinks,
      isUbiquitous: values?.isUbiquitousItem ?? false,
      isInCloudStorage: path.contains("/Library/Mobile Documents/")
        || path.contains("/Library/CloudStorage/"))
  }
}

/// How ``OutputTransaction`` publishes a file to one destination (2.5.0, decision D6, I-4).
///
/// The strategy is chosen once per destination folder, before the encoder starts, because it
/// decides where the staging file lives.
internal enum OutputStrategy: Sendable, Hashable, CaseIterable {
  /// A local volume: the staging file is in the destination folder, and publication is a rename
  /// (atomic replacement, or `renamex_np(RENAME_EXCL)` for atomic no-clobber).
  case localAtomic
  /// A network volume (SMB, AFP, NFS): the staging file is in a local temporary folder (encoders
  /// seek and rewrite, slow and fragile over the network); publication copies it sequentially to
  /// a hidden name in the destination folder, then renames.
  case remoteStaged
  /// An iCloud Drive or File Provider folder: the staging file is outside the synced folder, and
  /// publication runs inside an `NSFileCoordinator` write. **Not measured on a real iCloud
  /// Drive (Q14).**
  case coordinated

  /// Whether the staging file lives outside the destination folder.
  var stagesLocally: Bool { self != .localAtomic }

  /// The decision table. `.coordinated` is opt-in (``MosaicConfiguration/coordinatedPublication``):
  /// it was not measured on a real iCloud volume (Q14), so without `allowCoordinated` an iCloud
  /// or CloudStorage folder is published as in 2.4 (`.localAtomic`).
  static func choose(_ capabilities: VolumeCapabilities, allowCoordinated: Bool = false)
    -> OutputStrategy
  {
    if capabilities.isUbiquitous || capabilities.isInCloudStorage {
      return allowCoordinated ? .coordinated : .localAtomic
    }
    if capabilities.isLocal == false { return .remoteStaged }
    return .localAtomic
  }

  // MARK: Overrides for tests

  /// Forces a strategy, whatever the destination reports. Task-local so parallel tests do not
  /// see each other's override.
  @TaskLocal internal static var forced: OutputStrategy?
  /// Replaces the volume probe (a simulated SMB share, a volume without exclusive renaming…).
  @TaskLocal internal static var forcedCapabilities: VolumeCapabilities?

  // MARK: Detection

  private struct Entry {
    let capabilities: VolumeCapabilities
    let date: Date
  }
  private static let cache = Mutex<[String: Entry]>([:])
  /// A destination is probed again after this long: a share can be unmounted and mounted again
  /// at the same path.
  private static let cacheLifetime: TimeInterval = 60

  /// The capabilities of `directory`, probed at most once a minute per folder (a thumbnail export
  /// opens one transaction per file).
  static func capabilities(of directory: URL) -> VolumeCapabilities {
    if let forcedCapabilities { return forcedCapabilities }
    let key = directory.standardizedFileURL.path
    let now = Date()
    if let hit = cache.withLock({ $0[key] }), now.timeIntervalSince(hit.date) < cacheLifetime {
      return hit.capabilities
    }
    let probed = VolumeCapabilities.probe(directory)
    cache.withLock { $0[key] = Entry(capabilities: probed, date: now) }
    return probed
  }
}

/// How a no-clobber publication claims the final name (see ``OutputStrategy``).
internal enum NoClobberMethod: Sendable, Hashable {
  /// `renamex_np(RENAME_EXCL)`: atomic, no empty file at the final path.
  case exclusiveRename
  /// `link(2)` then remove the staging name: atomic, local volumes without exclusive renaming.
  case hardLink
  /// Create the final name empty (`O_EXCL`), then rename over it. Works on SMB, but an empty file
  /// is visible until the rename (I-4); it is removed again if the rename fails.
  case placeholderClaim

  /// What the volume says it supports. A runtime `ENOTSUP`/`EINVAL` moves down the list anyway.
  static func choose(_ capabilities: VolumeCapabilities) -> NoClobberMethod {
    if capabilities.supportsExclusiveRenaming != false { return .exclusiveRename }
    if capabilities.supportsHardLinks == true { return .hardLink }
    return .placeholderClaim
  }
}

/// Staging files of this process, so a sweep never deletes one in use, and where the local ones live.
internal enum OutputStaging {
  /// The prefix of every staging file, everywhere.
  static let prefix = ".mosaickit-"

  /// The local folder that remote and coordinated destinations stage in.
  static var localDirectory: URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(
      "MosaicKitStaging", isDirectory: true)
  }

  private static let live = Mutex<Set<String>>([])

  static func register(_ url: URL) { live.withLock { _ = $0.insert(url.standardizedFileURL.path) } }
  static func unregister(_ url: URL) {
    live.withLock { _ = $0.remove(url.standardizedFileURL.path) }
  }
  static func isLive(_ url: URL) -> Bool {
    live.withLock { $0.contains(url.standardizedFileURL.path) }
  }
}
