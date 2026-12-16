import Foundation

/// The checks that run before a long generation, so a read-only folder or a full disk fails in a
/// moment instead of after minutes of work (2.5.0, I-80).
internal enum OutputPreflight {
  /// 500 MB: the floor of a preview, and what the ffmpeg temporary folder has always needed.
  static let defaultPreviewMinimumFreeSpace: Int64 = 500 * 1_048_576

  /// A problem with a destination.
  enum Finding: Equatable {
    /// The folder, or the nearest existing ancestor that would hold it, can't be written to.
    case notWritable(URL)
    /// The volume has `available` bytes and the run asks for `required`.
    case lowFreeSpace(URL, available: Int64, required: Int64)
  }

  /// The nearest existing ancestor of `url` (itself, when it exists): the place that decides
  /// whether a folder that doesn't exist yet can be made.
  static func existingAncestor(of url: URL) -> URL {
    var candidate = url.standardizedFileURL
    for _ in 0..<64 {
      if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
      let parent = candidate.deletingLastPathComponent()
      if parent.path == candidate.path || parent.path.isEmpty { break }
      candidate = parent
    }
    return candidate
  }

  /// Bytes free on the volume that holds `url`. The "important usage" figure includes space the
  /// system can purge; a network volume may not report it, so the plain figure is the fallback.
  /// `nil` when the volume says nothing.
  static func availableSpace(at url: URL) -> Int64? {
    let probe = existingAncestor(of: url)
    let values = try? probe.resourceValues(forKeys: [
      .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
    ])
    if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
      return important
    }
    if let plain = values?.volumeAvailableCapacity { return Int64(plain) }
    return values?.volumeAvailableCapacityForImportantUsage
  }

  /// What is wrong with writing about `bytes` bytes into `directory` (which may not exist yet).
  ///
  /// - Parameter minimumFreeSpace: Free bytes the volume must have; `nil` or `0` checks only
  ///   that the folder is writable. A destination that stages locally (a network share, an iCloud
  ///   folder) is also checked on the local temporary volume.
  static func inspect(
    directory: URL, minimumFreeSpace: Int64?, allowCoordinated: Bool = false
  ) -> [Finding] {
    SecurityScopedAccess.withAccess(to: directory) {
      var findings: [Finding] = []
      let ancestor = existingAncestor(of: directory)
      var isDirectory: ObjCBool = false
      let exists = FileManager.default.fileExists(atPath: ancestor.path, isDirectory: &isDirectory)
      let writable = FileManager.default.isWritableFile(atPath: ancestor.path)
      if !exists || !isDirectory.boolValue || !writable {
        findings.append(.notWritable(ancestor))
      }
      guard let required = minimumFreeSpace, required > 0 else { return findings }
      if let available = availableSpace(at: ancestor), available < required {
        findings.append(.lowFreeSpace(ancestor, available: available, required: required))
      }
      // A destination that stages locally encodes in the temporary folder first.
      let capabilities = OutputStrategy.capabilities(of: ancestor)
      if (OutputStrategy.forced
        ?? OutputStrategy.choose(capabilities, allowCoordinated: allowCoordinated)).stagesLocally
      {
        let local = FileManager.default.temporaryDirectory
        if let available = availableSpace(at: local), available < required {
          findings.append(.lowFreeSpace(local, available: available, required: required))
        }
      }
      return findings
    }
  }

  /// Megabytes, rounded, for messages.
  static func megabytes(_ bytes: Int64) -> Int64 { bytes / 1_048_576 }

  /// The warnings of a plan for these findings.
  static func warnings(for findings: [Finding]) -> [OutputWarning] {
    findings.map {
      switch $0 {
      case .notWritable(let folder): return .folderNotWritable(folder)
      case .lowFreeSpace(let folder, let available, let required):
        return .lowFreeSpace(folder: folder, availableBytes: available, requiredBytes: required)
      }
    }
  }
}

extension MosaicConfiguration {
  /// The free space a run must find: ``minimumFreeSpace``, nothing when it is `nil`.
  internal var effectiveMinimumFreeSpace: Int64? { minimumFreeSpace }

  /// ``preflight(directories:)`` off the generator actor: it asks the volume, which on an
  /// unresponsive share can take as long as the mount's timeout (rules card #6).
  @concurrent
  internal nonisolated func preflightOffActor(directories: [URL]) async throws {
    try preflight(directories: directories)
  }

  /// Throws the typed error for the first problem with writing into `directories`.
  internal func preflight(directories: [URL]) throws {
    var seen = Set<String>()
    for directory in directories where seen.insert(directory.standardizedFileURL.path).inserted {
      let findings = OutputPreflight.inspect(
        directory: directory, minimumFreeSpace: effectiveMinimumFreeSpace,
        allowCoordinated: coordinatedPublication)
      for finding in findings {
        switch finding {
        case .notWritable(let folder): throw MosaicError.outputNotWritable(folder)
        case .lowFreeSpace(let folder, let available, let required):
          throw MosaicError.insufficientDiskSpace(
            folder, availableBytes: available, requiredBytes: required)
        }
      }
    }
  }
}

extension PreviewConfiguration {
  /// The free space a run must find: ``minimumFreeSpace``, else 500 MB. `0` turns the check off.
  internal var effectiveMinimumFreeSpace: Int64? {
    minimumFreeSpace ?? OutputPreflight.defaultPreviewMinimumFreeSpace
  }

  /// ``preflight(directories:)`` off the generator actor; see the mosaic counterpart.
  @concurrent
  internal nonisolated func preflightOffActor(directories: [URL]) async throws {
    try preflight(directories: directories)
  }

  /// Throws the typed error for the first problem with writing into `directories`.
  internal func preflight(directories: [URL]) throws {
    var seen = Set<String>()
    for directory in directories where seen.insert(directory.standardizedFileURL.path).inserted {
      let findings = OutputPreflight.inspect(
        directory: directory, minimumFreeSpace: effectiveMinimumFreeSpace,
        allowCoordinated: coordinatedPublication)
      for finding in findings {
        switch finding {
        case .notWritable(let folder): throw PreviewError.outputNotWritable(folder)
        case .lowFreeSpace(let folder, let available, let required):
          throw PreviewError.insufficientDiskSpace(
            folder, availableBytes: available, requiredBytes: required)
        }
      }
    }
  }
}
