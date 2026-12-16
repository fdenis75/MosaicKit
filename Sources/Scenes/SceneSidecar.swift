import Foundation
import OSLog

/// What scene analysis did for one output, saved next to it as `<output file name>.scenes.json` so the
/// shot markers and the report can be read without the video or the analysis cache.
/// Never an input to planning: only the cache is.
public struct SceneSidecar: Sendable, Codable, Equatable {
  public static let currentSchemaVersion = 1

  public var schemaVersion: Int
  /// Fingerprint of the analysed video (the analysis cache key part).
  public var fingerprint: String
  public var detector: SceneDetectorIdentity
  public var report: SceneReport
  /// Preview only: where each shot sits in the output. Empty for a mosaic.
  public var markers: [PreviewSceneMarker]
  /// Mosaic only: the shot each cell shows. Empty for a preview.
  public var cellShotIndexes: [Int]

  public init(
    schemaVersion: Int = SceneSidecar.currentSchemaVersion,
    fingerprint: String,
    detector: SceneDetectorIdentity,
    report: SceneReport,
    markers: [PreviewSceneMarker] = [],
    cellShotIndexes: [Int] = []
  ) {
    self.schemaVersion = schemaVersion
    self.fingerprint = fingerprint
    self.detector = detector
    self.report = report
    self.markers = markers
    self.cellShotIndexes = cellShotIndexes
  }

  private enum CodingKeys: String, CodingKey {
    case schemaVersion, fingerprint, detector, report, markers, cellShotIndexes
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      schemaVersion: try c.decodeIfPresent(Int.self, forKey: .schemaVersion)
        ?? Self.currentSchemaVersion,
      fingerprint: try c.decodeIfPresent(String.self, forKey: .fingerprint) ?? "",
      detector: try c.decode(SceneDetectorIdentity.self, forKey: .detector),
      report: try c.decode(SceneReport.self, forKey: .report),
      markers: try c.decodeIfPresent([PreviewSceneMarker].self, forKey: .markers) ?? [],
      cellShotIndexes: try c.decodeIfPresent([Int].self, forKey: .cellShotIndexes) ?? [])
  }
}

/// Reads and writes scene sidecars.
public enum SceneSidecarStore {
  private static let logger = Logger(subsystem: "com.mosaicKit", category: "scene-sidecar")

  /// `<folder of output>/<output file name>.scenes.json`. The whole file name is kept, so
  /// `clip.jpg` and `clip.png` never share a sidecar.
  public static func url(forOutput output: URL) -> URL {
    output.deletingLastPathComponent().appendingPathComponent(
      output.lastPathComponent + ".scenes.json")
  }

  /// Writes atomically, replacing an earlier sidecar.
  public static func write(
    _ sidecar: SceneSidecar, forOutput output: URL, allowCoordinated: Bool = false
  ) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(sidecar)
    // Through the transaction, so a network share or an iCloud folder gets the same publication
    // as the output (a staged copy, a coordinated write), never a half-written file (2.5.0).
    let transaction = try OutputTransaction(
      finalURL: url(forOutput: output), overwrite: true, allowCoordinated: allowCoordinated)
    defer { transaction.discard() }
    try data.write(to: transaction.stagingURL)
    try transaction.commit()
  }

  /// `nil` when the sidecar is missing, unreadable or not a sidecar.
  public static func read(forOutput output: URL) -> SceneSidecar? {
    guard let data = try? Data(contentsOf: url(forOutput: output)) else { return nil }
    return try? JSONDecoder().decode(SceneSidecar.self, from: data)
  }

  /// Writes the sidecar when scenes and `writeSidecar` are on. A failure is logged and swallowed:
  /// a sidecar never fails a generation.
  ///
  /// Runs off the caller's actor: on a network share or an iCloud folder the publication waits for
  /// the volume.
  @concurrent
  static func record(
    options: SceneOptions, forOutput output: URL, sidecar: SceneSidecar?,
    allowCoordinated: Bool = false
  ) async {
    guard options.mode == .on, options.writeSidecar, let sidecar else { return }
    do {
      try write(sidecar, forOutput: output, allowCoordinated: allowCoordinated)
    } catch {
      logger.error(
        "Could not write the scene sidecar: \(error.localizedDescription, privacy: .public)")
    }
  }
}
