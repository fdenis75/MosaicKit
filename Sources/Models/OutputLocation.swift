import Foundation

/// A folder outputs are written to, with an optional security-scoped bookmark (2.5.0, I-82).
///
/// A plain `URL` saved in a configuration loses its sandbox grant when the app quits: the next
/// launch decodes the path, but the process has no right to write there. A bookmark keeps the
/// grant, and follows the folder when the user renames or moves it.
///
/// Set it next to the plain properties, which stay as they are:
/// - ``MosaicConfiguration/outputLocation`` is used instead of `outputdirectory` when set;
/// - ``PreviewConfiguration/outputLocation`` instead of `outputDirectory`, and
///   ``PreviewConfiguration/ffmpegTempLocation`` instead of `ffmpegTempFolder`.
///
/// Every generation entry point (a generator, a coordinator batch, `planOutputs(for:)`,
/// `validateOutputLocation(for:)`) resolves the bookmark first, holds the grant for the whole run
/// and releases it afterwards. A bookmark that no longer resolves falls back to `url`. The
/// manifest never stores the bookmark data (it is private to the device and the user).
public struct OutputLocation: Codable, Sendable, Hashable {
  /// The folder. After a move or a rename, the path the bookmark resolved to when it was last
  /// refreshed.
  public var url: URL
  /// The bookmark, from ``bookmarking(_:)``. `nil`: `url` is used as it is.
  public var bookmarkData: Data?

  public init(url: URL, bookmarkData: Data? = nil) {
    self.url = url
    self.bookmarkData = bookmarkData
  }

  /// A location for `url` with a bookmark of it: security-scoped on macOS (the app must hold the
  /// grant now, usually from an open panel), the document-scoped kind elsewhere.
  public static func bookmarking(_ url: URL) throws -> OutputLocation {
    OutputLocation(url: url, bookmarkData: try url.bookmarkData(options: creationOptions))
  }

  /// The location after following its bookmark: the folder's current path, and fresh bookmark
  /// data when the old one was stale. Without bookmark data, or when it does not resolve, the
  /// location is returned as it is. It does not start access: the generators do.
  public func refreshed() -> OutputLocation {
    guard let resolved = Resolution(self) else { return self }
    return resolved.location
  }

  // MARK: Internal

  #if os(macOS)
    private static let creationOptions: URL.BookmarkCreationOptions = [.withSecurityScope]
    private static let resolutionOptions: URL.BookmarkResolutionOptions = [
      .withSecurityScope, .withoutUI,
    ]
  #else
    private static let creationOptions: URL.BookmarkCreationOptions = []
    private static let resolutionOptions: URL.BookmarkResolutionOptions = [.withoutUI]
  #endif

  /// The bookmark followed to a URL, and the location that goes with it.
  internal struct Resolution {
    let url: URL
    let location: OutputLocation

    init?(_ source: OutputLocation) {
      guard let data = source.bookmarkData else { return nil }
      var stale = false
      guard
        let url = try? URL(
          resolvingBookmarkData: data, options: OutputLocation.resolutionOptions, relativeTo: nil,
          bookmarkDataIsStale: &stale)
      else { return nil }
      self.url = url
      var refreshed = OutputLocation(url: url, bookmarkData: data)
      if stale {
        // Renewing needs the grant when the bookmark is security-scoped.
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        if let fresh = try? url.bookmarkData(options: OutputLocation.creationOptions) {
          refreshed.bookmarkData = fresh
        }
      }
      self.location = refreshed
    }
  }
}

/// A held grant on an ``OutputLocation`` (sandboxed apps), released on `stop()` or at deinit.
internal final class OutputLocationAccess: @unchecked Sendable {
  /// The location to use for the run: `url` is the resolved instance that holds the grant.
  let location: OutputLocation
  private let lock = NSLock()
  private var granted: URL?

  private init(location: OutputLocation, granted: URL?) {
    self.location = location
    self.granted = granted
  }

  /// Resolves the bookmark and starts access on the resolved URL. A location without bookmark
  /// data holds nothing (its URL may still be scoped: `SecurityScopedAccess` covers that).
  static func begin(_ location: OutputLocation) -> OutputLocationAccess {
    guard let resolution = OutputLocation.Resolution(location) else {
      return OutputLocationAccess(location: location, granted: nil)
    }
    let started = resolution.url.startAccessingSecurityScopedResource()
    return OutputLocationAccess(
      location: resolution.location, granted: started ? resolution.url : nil)
  }

  func stop() {
    lock.lock()
    let url = granted
    granted = nil
    lock.unlock()
    url?.stopAccessingSecurityScopedResource()
  }

  deinit { stop() }
}

/// The grants a configuration holds for the length of a run.
internal struct OutputGrants: Sendable {
  private let held: [OutputLocationAccess]
  init(_ held: [OutputLocationAccess] = []) { self.held = held }
  func stop() { held.forEach { $0.stop() } }
}

extension MosaicConfiguration {
  /// A copy without bookmark data, for what is written next to the outputs.
  internal func strippingBookmarks() -> MosaicConfiguration {
    var copy = self
    copy.outputLocation?.bookmarkData = nil
    return copy
  }

  /// The folder outputs go to: ``outputLocation`` when set, else `outputdirectory`. The one place
  /// that choice is made.
  internal var effectiveOutputDirectory: URL? { outputLocation?.url ?? outputdirectory }

  /// The configuration to run with, bookmark followed, and the grant that must be held until the
  /// run is over. Without an `outputLocation`, `self` and no grant, at no cost.
  internal func resolvingOutputLocation() -> (config: MosaicConfiguration, grants: OutputGrants) {
    guard let location = outputLocation else { return (self, OutputGrants()) }
    let access = OutputLocationAccess.begin(location)
    var config = self
    config.outputLocation = access.location
    return (config, OutputGrants([access]))
  }
}

extension PreviewConfiguration {
  /// A copy without bookmark data, for what is written next to the outputs.
  internal func strippingBookmarks() -> PreviewConfiguration {
    var copy = self
    copy.outputLocation?.bookmarkData = nil
    copy.ffmpegTempLocation?.bookmarkData = nil
    return copy
  }

  /// The folder outputs go to: ``outputLocation`` when set, else `outputDirectory`.
  internal var effectiveOutputDirectory: URL? { outputLocation?.url ?? outputDirectory }

  /// The ffmpeg working folder: ``ffmpegTempLocation`` when set, else `ffmpegTempFolder`.
  internal var effectiveFFmpegTempFolder: URL? { ffmpegTempLocation?.url ?? ffmpegTempFolder }

  /// See ``MosaicConfiguration/resolvingOutputLocation()``.
  internal func resolvingOutputLocations() -> (config: PreviewConfiguration, grants: OutputGrants) {
    guard outputLocation != nil || ffmpegTempLocation != nil else { return (self, OutputGrants()) }
    var config = self
    var held: [OutputLocationAccess] = []
    if let location = outputLocation {
      let access = OutputLocationAccess.begin(location)
      config.outputLocation = access.location
      held.append(access)
    }
    if let location = ffmpegTempLocation {
      let access = OutputLocationAccess.begin(location)
      config.ffmpegTempLocation = access.location
      held.append(access)
    }
    return (config, OutputGrants(held))
  }
}
