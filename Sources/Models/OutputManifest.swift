import Foundation
import OSLog

/// The MosaicKit release a manifest was written by (2.4.0). Bump it with the release.
public enum MosaicKitInfo {
  public static let version = "2.4.0"
}

/// A refusal to read a manifest.
public enum OutputManifestError: Error, Equatable, LocalizedError {
  /// The manifest's `formatVersion` is newer than this MosaicKit reads.
  case unsupportedFormatVersion(found: Int, supported: Int)
  /// The file is not a manifest (not JSON, or without the identity keys).
  case notAManifest

  public var errorDescription: String? {
    switch self {
    case .unsupportedFormatVersion(let found, let supported):
      return
        "The manifest has format version \(found); this MosaicKit reads up to version \(supported)"
    case .notAManifest:
      return "The file is not a MosaicKit manifest"
    }
  }
}

/// What ``MosaicConfiguration/writeManifest`` and ``PreviewConfiguration/writeManifest`` write
/// next to an output: `<output file name>.mosaickit.json` (2.4.0).
///
/// It says what the output was made from (the source, the configuration, the MosaicKit release,
/// the run) and where its files are, so a library can tell "done with these settings" from "done
/// with others" (``ExistingOutputPolicy/skipIfUnchanged``) without decoding anything.
///
/// The format follows the compatibility rules of the planned `.mosaic` document (PRD F-3, F-8):
///
/// - `formatVersion` is `1`. A manifest of a **higher** version is refused with
///   ``OutputManifestError/unsupportedFormatVersion(found:supported:)``; unknown keys of the
///   current version are ignored.
/// - Only `formatVersion`, `kind` and `configId` are required (the identity). Every other key
///   is read with `decodeIfPresent` and falls back to a default, so a manifest from an earlier
///   release of the same version keeps reading.
/// - Source metadata is raw: seconds, bytes, pixels, never formatted strings. Dates are ISO 8601.
///
/// It is **not** the scene sidecar (`<output>.scenes.json`, ``SceneSidecarStore``), which stays a
/// separate file with its own purpose.
public struct OutputManifest: Codable, Sendable {
  /// The format this release writes and reads.
  public static let currentFormatVersion = 1
  /// Appended to the primary output's file name.
  public static let fileSuffix = ".mosaickit.json"

  public var formatVersion: Int
  /// `mosaic` or `preview`.
  public var kind: OutputPlan.Kind
  /// ``MosaicConfiguration/configId`` or ``PreviewConfiguration/configId`` of the run.
  public var configId: String
  /// ``MosaicKitInfo/version`` of the writer.
  public var kitVersion: String
  /// The batch's run date.
  public var runDate: Date?
  public var source: Source
  /// The files the run produced or kept.
  public var outputs: [Output]
  /// The full configuration of a mosaic run, as it was (`nil` for a preview, or when it can no
  /// longer be read by this release).
  public var mosaicConfiguration: MosaicConfiguration?
  /// The full configuration of a preview run.
  public var previewConfiguration: PreviewConfiguration?

  /// The source video, in raw units.
  public struct Source: Codable, Sendable, Hashable {
    public var name: String
    /// The file path for a local source, the absolute URL for a remote one.
    public var path: String
    /// Bytes.
    public var byteCount: Int64?
    /// Seconds.
    public var duration: Double?
    /// Pixels.
    public var width: Double?
    public var height: Double?
    /// Frames per second.
    public var frameRate: Double?
    public var codec: String?
    /// Bits per second.
    public var bitrate: Int64?

    public init(
      name: String, path: String, byteCount: Int64? = nil, duration: Double? = nil,
      width: Double? = nil, height: Double? = nil, frameRate: Double? = nil, codec: String? = nil,
      bitrate: Int64? = nil
    ) {
      self.name = name
      self.path = path
      self.byteCount = byteCount
      self.duration = duration
      self.width = width
      self.height = height
      self.frameRate = frameRate
      self.codec = codec
      self.bitrate = bitrate
    }

    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
      path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
      byteCount = try c.decodeIfPresent(Int64.self, forKey: .byteCount)
      duration = try c.decodeIfPresent(Double.self, forKey: .duration)
      width = try c.decodeIfPresent(Double.self, forKey: .width)
      height = try c.decodeIfPresent(Double.self, forKey: .height)
      frameRate = try c.decodeIfPresent(Double.self, forKey: .frameRate)
      codec = try c.decodeIfPresent(String.self, forKey: .codec)
      bitrate = try c.decodeIfPresent(Int64.self, forKey: .bitrate)
    }

    /// The source of `video`. A local file with no recorded size gets it from the file system.
    init(video: VideoInput) {
      var bytes = video.fileSize
      if bytes == nil, video.url.isFileURL,
        let size = try? FileManager.default.attributesOfItem(atPath: video.url.path)[.size]
          as? NSNumber
      {
        bytes = size.int64Value
      }
      self.init(
        name: video.outputBaseName,
        path: video.url.isFileURL ? video.url.path : video.url.absoluteString,
        byteCount: bytes, duration: video.duration, width: video.width, height: video.height,
        frameRate: video.frameRate, codec: video.metadata.codec, bitrate: video.metadata.bitrate)
    }

    /// Whether `other` is the same source: the same address, and the same size and duration
    /// wherever both sides know them.
    func isSameSource(as other: Source) -> Bool {
      guard path == other.path else { return false }
      if let a = byteCount, let b = other.byteCount, a != b { return false }
      if let a = duration, let b = other.duration, abs(a - b) > 0.001 { return false }
      return true
    }
  }

  /// One file of the run.
  public struct Output: Codable, Sendable, Hashable {
    /// `mosaic`, `animation`, `preview` or `sceneSidecar` (``PlannedOutput/Role``).
    public var role: String
    /// The file's name.
    public var name: String
    /// The file's path when it was written. Prefer `name` next to the manifest if the folder moved.
    public var path: String
    /// What ``OutputFileMetadata`` did to the file (`sourceDates`, `sourceInfo`, `finderTags`;
    /// 2.5.0). Empty when nothing was asked for.
    public var metadata: [String]

    public init(role: String, name: String, path: String, metadata: [String] = []) {
      self.role = role
      self.name = name
      self.path = path
      self.metadata = metadata
    }

    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      role = try c.decodeIfPresent(String.self, forKey: .role) ?? ""
      name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
      path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
      metadata = try c.decodeIfPresent([String].self, forKey: .metadata) ?? []
    }
  }

  public init(
    kind: OutputPlan.Kind, configId: String, runDate: Date?, source: Source, outputs: [Output],
    mosaicConfiguration: MosaicConfiguration? = nil,
    previewConfiguration: PreviewConfiguration? = nil
  ) {
    self.formatVersion = Self.currentFormatVersion
    self.kind = kind
    self.configId = configId
    self.kitVersion = MosaicKitInfo.version
    self.runDate = runDate
    self.source = source
    self.outputs = outputs
    self.mosaicConfiguration = mosaicConfiguration
    self.previewConfiguration = previewConfiguration
  }

  private enum CodingKeys: String, CodingKey {
    case formatVersion, kind, configId, kitVersion, runDate, source, outputs
    case mosaicConfiguration, previewConfiguration
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    // The version first: a newer format may have changed what the other keys mean.
    let version = try c.decode(Int.self, forKey: .formatVersion)
    guard version <= Self.currentFormatVersion else {
      throw OutputManifestError.unsupportedFormatVersion(
        found: version, supported: Self.currentFormatVersion)
    }
    formatVersion = version
    kind = try c.decode(OutputPlan.Kind.self, forKey: .kind)
    configId = try c.decode(String.self, forKey: .configId)
    kitVersion = try c.decodeIfPresent(String.self, forKey: .kitVersion) ?? ""
    runDate = try c.decodeIfPresent(Date.self, forKey: .runDate)
    source = try c.decodeIfPresent(Source.self, forKey: .source) ?? Source(name: "", path: "")
    outputs = try c.decodeIfPresent([Output].self, forKey: .outputs) ?? []
    // The configuration is for reading back; an identity that matched must never fail on it.
    mosaicConfiguration = try? c.decodeIfPresent(
      MosaicConfiguration.self, forKey: .mosaicConfiguration)
    previewConfiguration = try? c.decodeIfPresent(
      PreviewConfiguration.self, forKey: .previewConfiguration)
  }
}

/// Reads and writes manifests.
public enum OutputManifestStore {
  private static let logger = Logger(subsystem: "com.mosaicKit", category: "output-manifest")

  /// `<folder of output>/<output file name>.mosaickit.json`.
  public static func url(forOutput output: URL) -> URL {
    output.deletingLastPathComponent().appendingPathComponent(
      output.lastPathComponent + OutputManifest.fileSuffix)
  }

  private static func decoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }

  /// Decodes manifest data. Throws ``OutputManifestError`` for a newer format version or for data
  /// that is not a manifest.
  public static func decode(_ data: Data) throws -> OutputManifest {
    do {
      return try decoder().decode(OutputManifest.self, from: data)
    } catch let error as OutputManifestError {
      throw error
    } catch {
      throw OutputManifestError.notAManifest
    }
  }

  /// The manifest of `output`; `nil` when there is none. A manifest that can't be read throws.
  public static func read(forOutput output: URL) throws -> OutputManifest? {
    let url = url(forOutput: output)
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    return try decode(Data(contentsOf: url))
  }

  /// The JSON of `manifest`: pretty, sorted keys, ISO 8601 dates.
  public static func encode(_ manifest: OutputManifest) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    return try encoder.encode(manifest)
  }

  /// Writes the manifest of `output` through ``OutputTransaction``, replacing an earlier one.
  /// A failure is logged and swallowed: a manifest never fails a generation (the next run just
  /// finds none and makes the output again).
  @concurrent
  static func record(
    _ manifest: OutputManifest, forOutput output: URL, allowCoordinated: Bool = false
  ) async {
    do {
      let target = url(forOutput: output)
      let transaction = try OutputTransaction(
        finalURL: target, overwrite: true, allowCoordinated: allowCoordinated)
      defer { transaction.discard() }
      try encode(manifest).write(to: transaction.stagingURL)
      try transaction.commit()
    } catch {
      logger.error(
        "Could not write the manifest: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Whether the output at `output` was made from `source` with the settings `configId`
  /// describes, by its manifest. No manifest, an unreadable one, another kind, id or source: `false`.
  static func isUnchanged(
    output: URL, kind: OutputPlan.Kind, configId: String, source: OutputManifest.Source
  ) -> Bool {
    guard let manifest = try? read(forOutput: output) else { return false }
    return manifest.kind == kind && manifest.configId == configId
      && manifest.source.isSameSource(as: source)
  }
}

extension OutputManifest {
  /// The files of a run as manifest entries.
  fileprivate static func entries(_ files: [PublishedOutput]) -> [Output] {
    files.map {
      Output(
        role: $0.role.rawValue, name: $0.url.lastPathComponent, path: $0.url.path,
        metadata: $0.metadata.map(\.rawValue))
    }
  }
}

extension MosaicConfiguration {
  /// Writes the manifest of a run when ``writeManifest`` is on. `files` lists the outputs the run
  /// published (the first is the primary one the manifest sits next to); a scene sidecar is
  /// added when the run wrote one.
  func recordManifest(
    for video: VideoInput, files: [PublishedOutput], date: Date
  ) async {
    guard writeManifest, let primary = files.first else { return }
    var files = files
    if scenes.mode == .on, scenes.writeSidecar {
      files.append(
        PublishedOutput(role: .sceneSidecar, url: SceneSidecarStore.url(forOutput: primary.url)))
    }
    await OutputManifestStore.record(
      OutputManifest(
        kind: .mosaic, configId: configId, runDate: date, source: .init(video: video),
        outputs: OutputManifest.entries(files), mosaicConfiguration: strippingBookmarks()),
      forOutput: primary.url, allowCoordinated: coordinatedPublication)
  }
}

extension PreviewConfiguration {
  /// Writes the manifest of a run when ``writeManifest`` is on.
  func recordManifest(for video: VideoInput, output: PublishedOutput, date: Date) async {
    guard writeManifest else { return }
    var files = [output]
    if scenes.mode == .on, scenes.writeSidecar {
      files.append(
        PublishedOutput(role: .sceneSidecar, url: SceneSidecarStore.url(forOutput: output.url)))
    }
    await OutputManifestStore.record(
      OutputManifest(
        kind: .preview, configId: configId, runDate: date, source: .init(video: video),
        outputs: OutputManifest.entries(files), previewConfiguration: strippingBookmarks()),
      forOutput: output.url, allowCoordinated: coordinatedPublication)
  }
}
