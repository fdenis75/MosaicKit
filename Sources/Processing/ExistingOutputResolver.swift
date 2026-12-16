import Foundation

/// Decides what happens to an output whose file may already exist (``ExistingOutputPolicy``).
///
/// The generators run it before any decoding and ``MosaicConfiguration/planOutputs(for:runDate:)``
/// runs the same code, so a plan names the file a generation then writes.
internal enum ExistingOutputResolver {
  /// A file of at least one byte is an output; an empty one is what an interrupted publication
  /// leaves at the final path, and counts as absent.
  enum FileState { case absent, empty, present }

  /// The result of ``resolve(planned:policy:matchEarlierRuns:removeStale:reserved:)``.
  struct Target: Sendable, Hashable {
    /// The file the output ends up at, or already is.
    let url: URL
    let state: PlannedOutputState
    /// The earlier file that was found, when there is one.
    let existing: URL?
  }

  static func fileState(at url: URL) -> FileState {
    var info = stat()
    let found = url.withUnsafeFileSystemRepresentation { path in
      path.map { stat($0, &info) == 0 } ?? false
    }
    guard found else { return .absent }
    // A directory in the way isn't an output either; the publication fails on it.
    guard (info.st_mode & S_IFMT) == S_IFREG else { return .present }
    return info.st_size > 0 ? .present : .empty
  }

  /// - Parameters:
  ///   - planned: The path the output would get with no earlier file.
  ///   - matchEarlierRuns: With a default (timestamped) name, ``ExistingOutputPolicy/skip`` and
  ///     ``ExistingOutputPolicy/fail`` also count an earlier run's output of the same video: the
  ///     same name with another timestamp. Pass `false` for a template name.
  ///   - removeStale: Delete an empty file found at `planned` that is at least `staleClaimAge`
  ///     old, so the publication can claim the name. The generators pass `true`; a plan only looks.
  ///   - reserved: Paths other outputs of the same plan already take, for
  ///     ``ExistingOutputPolicy/uniqueSuffix``.
  ///   - inspectDisk: `false` looks at no file: every output is ``PlannedOutputState/willGenerate``
  ///     at its requested path. A collision check needs no more.
  ///   - unchanged: For ``ExistingOutputPolicy/skipIfUnchanged``: whether the existing file was
  ///     made from this source with these settings (its manifest says so). Without it every
  ///     existing file counts as changed.
  static func resolve(
    planned: URL,
    policy: ExistingOutputPolicy,
    matchEarlierRuns: Bool,
    removeStale: Bool = false,
    reserved: Set<String> = [],
    inspectDisk: Bool = true,
    unchanged: ((URL) -> Bool)? = nil
  ) -> Target {
    guard inspectDisk else { return Target(url: planned, state: .willGenerate, existing: nil) }
    let directory = planned.deletingLastPathComponent()
    return SecurityScopedAccess.withAccess(to: directory) {
      let state = fileState(at: planned)
      if state == .empty && removeStale && isStale(planned) {
        try? FileManager.default.removeItem(at: planned)
      }

      switch policy {
      case .overwrite:
        return state == .present
          ? Target(url: planned, state: .willOverwrite, existing: planned)
          : Target(url: planned, state: .willGenerate, existing: nil)
      case .skip, .fail:
        let found =
          state == .present
          ? planned : (matchEarlierRuns ? newestEarlierRun(of: planned) : nil)
        guard let found else { return Target(url: planned, state: .willGenerate, existing: nil) }
        return Target(
          url: found, state: policy == .skip ? .willSkip : .willFail, existing: found)
      case .skipIfUnchanged:
        let found =
          state == .present
          ? planned : (matchEarlierRuns ? newestEarlierRun(of: planned) : nil)
        guard let found else { return Target(url: planned, state: .willGenerate, existing: nil) }
        // A changed output is made again where it is, so a default name's earlier timestamp
        // doesn't leave a stale file beside the new one.
        return Target(
          url: found, state: unchanged?(found) == true ? .willSkip : .willOverwrite,
          existing: found)
      case .uniqueSuffix:
        guard state == .present || reserved.contains(key(planned)) else {
          return Target(url: planned, state: .willGenerate, existing: nil)
        }
        return Target(
          url: firstFreeSuffix(of: planned, reserved: reserved), state: .willRename,
          existing: state == .present ? planned : nil)
      }
    }
  }

  /// How long an empty file must have sat there before it counts as left by an interrupted
  /// publication. A running one holds its claim for microseconds between creating it and the
  /// rename; younger than this, it may be a concurrent run's.
  static let staleClaimAge: TimeInterval = 5

  private static func isStale(_ url: URL) -> Bool {
    guard
      let modified = try? FileManager.default.attributesOfItem(atPath: url.path)[
        .modificationDate] as? Date
    else { return true }
    return Date().timeIntervalSince(modified) >= staleClaimAge
  }

  /// `name_2.ext`, `name_3.ext`, … the first one that is free on disk and not `reserved`.
  static func firstFreeSuffix(of url: URL, reserved: Set<String> = []) -> URL {
    var attempt = 2
    while true {
      let candidate = suffixed(url, attempt)
      if fileState(at: candidate) == .absent && !reserved.contains(key(candidate)) {
        return candidate
      }
      attempt += 1
    }
  }

  /// `url` without a trailing `_N` (N ≥ 2) on its base name, and the next counter to try:
  /// `name_2.ext` gives (`name.ext`, 3), `name.ext` gives (`name.ext`, 2).
  static func splitSuffix(_ url: URL) -> (base: URL, next: Int) {
    let ext = url.pathExtension
    let name = url.deletingPathExtension().lastPathComponent
    guard let underscore = name.lastIndex(of: "_"),
      let n = Int(name[name.index(after: underscore)...]), n >= 2,
      name[name.index(after: underscore)...].allSatisfy({ $0.isASCII && $0.isNumber })
    else { return (url, 2) }
    let stem = String(name[..<underscore])
    let base = url.deletingLastPathComponent()
      .appendingPathComponent(ext.isEmpty ? stem : "\(stem).\(ext)")
    return (base, n + 1)
  }

  /// `url` with `_<attempt>` before its extension.
  static func suffixed(_ url: URL, _ attempt: Int) -> URL {
    let ext = url.pathExtension
    let base = url.deletingPathExtension().lastPathComponent
    return url.deletingLastPathComponent()
      .appendingPathComponent(ext.isEmpty ? "\(base)_\(attempt)" : "\(base)_\(attempt).\(ext)")
  }

  /// The newest file in `planned`'s folder that is the same default name from another run, or
  /// `nil` when `planned` isn't a default name or no such file exists.
  static func newestEarlierRun(of planned: URL) -> URL? {
    guard let wanted = OutputNaming.DefaultName(planned.lastPathComponent),
      let names = try? FileManager.default.contentsOfDirectory(
        atPath: planned.deletingLastPathComponent().path)
    else { return nil }
    var best: (name: String, parsed: OutputNaming.DefaultName)?
    for name in names where !name.hasPrefix(".") {
      guard let parsed = OutputNaming.DefaultName(name), parsed.isSameOutput(as: wanted) else {
        continue
      }
      let url = planned.deletingLastPathComponent().appendingPathComponent(name)
      guard fileState(at: url) == .present else { continue }
      if let current = best?.parsed,
        (current.timestamp, current.counter ?? 0) >= (parsed.timestamp, parsed.counter ?? 0)
      {
        continue
      }
      best = (name, parsed)
    }
    return best.map { planned.deletingLastPathComponent().appendingPathComponent($0.name) }
  }

  /// A path as a set key: standardized (`a//b` is `a/b`) and compared without case or Unicode
  /// normalization, as on a default macOS volume. A false clash on a case-sensitive volume
  /// costs one error; a missed clash on a case-insensitive one costs a wrong or replaced output.
  static func key(_ url: URL) -> String {
    url.standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased()
  }
}

extension PlannedOutput {
  /// What a generation that published `url` did with this planned output.
  internal func disposition(publishedAs url: URL) -> OutputDisposition {
    if state == .willSkip { return .skipped }
    // A replaced file keeps its own name, which an earlier run's timestamp can make differ
    // from the requested one (`skipIfUnchanged`).
    if state == .willOverwrite { return .overwritten }
    if ExistingOutputResolver.key(url) != ExistingOutputResolver.key(requestedURL) {
      return .renamed
    }
    return .generated
  }
}
