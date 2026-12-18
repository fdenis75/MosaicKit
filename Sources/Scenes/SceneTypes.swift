import Foundation

/// Rounds a time in seconds to 1 ms, the precision used everywhere scene times are stored.
@inline(__always)
func sceneRound(_ seconds: Double) -> Double { (seconds * 1000).rounded() / 1000 }

/// One piece of a video found by a scene detector: a shot, or a transition between shots.
public struct SceneSegment: Sendable, Codable, Equatable {
  public enum Kind: String, Sendable, Codable {
    case shot, dissolve, fade, wipe, otherTransition, unknown

    public init(from decoder: Decoder) throws {
      let raw = try decoder.singleValueContainer().decode(String.self)
      self = Kind(rawValue: raw) ?? .unknown
    }
  }

  public enum Boundary: String, Sendable, Codable {
    case start, hardCut, transition, jump

    public init(from decoder: Decoder) throws {
      let raw = try decoder.singleValueContainer().decode(String.self)
      self = Boundary(rawValue: raw) ?? .jump
    }
  }

  public var kind: Kind
  /// Seconds, rounded to 1 ms.
  public var start: Double
  /// Seconds, rounded to 1 ms.
  public var duration: Double
  public var boundaryBefore: Boundary
  public var confidence: Double?

  public init(
    kind: Kind, start: Double, duration: Double, boundaryBefore: Boundary, confidence: Double? = nil
  ) {
    self.kind = kind
    self.start = sceneRound(start)
    self.duration = sceneRound(duration)
    self.boundaryBefore = boundaryBefore
    self.confidence = confidence
  }

  private enum CodingKeys: String, CodingKey {
    case kind, start, duration, boundaryBefore, confidence
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      kind: try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .unknown,
      start: try c.decode(Double.self, forKey: .start),
      duration: try c.decode(Double.self, forKey: .duration),
      boundaryBefore: try c.decodeIfPresent(Boundary.self, forKey: .boundaryBefore) ?? .jump,
      confidence: try c.decodeIfPresent(Double.self, forKey: .confidence))
  }
}

/// Who produced an analysis. Part of the cache key; never part of a file name.
public struct SceneDetectorIdentity: Sendable, Codable, Equatable, Hashable {
  public var id: String
  public var version: String
  public var algorithmVersion: Int

  public init(id: String, version: String, algorithmVersion: Int) {
    self.id = id
    self.version = version
    self.algorithmVersion = algorithmVersion
  }
}

/// What a detector can tell apart.
public struct SceneCapabilities: Sendable, Codable, Equatable {
  public var detectsTransitions: Bool
  public var typedSegments: Bool
  public var providesConfidence: Bool

  public init(
    detectsTransitions: Bool = false, typedSegments: Bool = false, providesConfidence: Bool = false
  ) {
    self.detectsTransitions = detectsTransitions
    self.typedSegments = typedSegments
    self.providesConfidence = providesConfidence
  }

  private enum CodingKeys: String, CodingKey {
    case detectsTransitions, typedSegments, providesConfidence
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      detectsTransitions: try c.decodeIfPresent(Bool.self, forKey: .detectsTransitions) ?? false,
      typedSegments: try c.decodeIfPresent(Bool.self, forKey: .typedSegments) ?? false,
      providesConfidence: try c.decodeIfPresent(Bool.self, forKey: .providesConfidence) ?? false)
  }
}

/// The cached result of scanning one video.
public struct SceneAnalysis: Sendable, Codable, Equatable {
  public static let currentSchemaVersion = 1

  public var schemaVersion: Int
  public var fingerprint: String
  public var detector: SceneDetectorIdentity
  public var capabilities: SceneCapabilities
  public var duration: Double
  public var segments: [SceneSegment]
  public var createdAt: Date
  public var detectionSeconds: Double

  public init(
    schemaVersion: Int = SceneAnalysis.currentSchemaVersion,
    fingerprint: String,
    detector: SceneDetectorIdentity,
    capabilities: SceneCapabilities,
    duration: Double,
    segments: [SceneSegment],
    createdAt: Date,
    detectionSeconds: Double
  ) {
    self.schemaVersion = schemaVersion
    self.fingerprint = fingerprint
    self.detector = detector
    self.capabilities = capabilities
    self.duration = sceneRound(duration)
    self.segments = segments
    self.createdAt = createdAt
    self.detectionSeconds = detectionSeconds
  }
}

/// Scene settings for one request. Off by default; off never changes any output.
public struct SceneOptions: Sendable, Codable, Equatable {
  public enum Mode: String, Sendable, Codable {
    case off, on

    public init(from decoder: Decoder) throws {
      let raw = try decoder.singleValueContainer().decode(String.self)
      self = Mode(rawValue: raw) ?? .off
    }
  }

  public var mode: Mode
  /// Shots shorter than this are not sampled. Validated 0.1...10 s; nil uses the output's default.
  public var minimumShotDuration: Double?
  /// Write `<output name>.scenes.json` next to each output. Not part of names or `configurationHash`.
  public var writeSidecar: Bool

  public static let off = SceneOptions()

  public init(mode: Mode = .off, minimumShotDuration: Double? = nil, writeSidecar: Bool = true) {
    self.mode = mode
    self.minimumShotDuration = minimumShotDuration
    self.writeSidecar = writeSidecar
  }

  private enum CodingKeys: String, CodingKey { case mode, minimumShotDuration, writeSidecar }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      mode: try c.decodeIfPresent(Mode.self, forKey: .mode) ?? .off,
      minimumShotDuration: try c.decodeIfPresent(Double.self, forKey: .minimumShotDuration),
      writeSidecar: try c.decodeIfPresent(Bool.self, forKey: .writeSidecar) ?? true)
  }
}

/// How a mosaic shows shot changes. Stored as a list of names.
public struct SceneMarking: OptionSet, Sendable, Codable, Equatable, Hashable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }

  public static let divider = SceneMarking(rawValue: 1 << 0)
  public static let badge = SceneMarking(rawValue: 1 << 1)
  public static let border = SceneMarking(rawValue: 1 << 2)

  public static let `default`: SceneMarking = [.divider, .badge]

  private static let names: [(String, SceneMarking)] = [
    ("divider", .divider), ("badge", .badge), ("border", .border),
  ]

  public init(from decoder: Decoder) throws {
    let list = try decoder.singleValueContainer().decode([String].self)
    self = SceneMarking(list.compactMap { name in Self.names.first { $0.0 == name }?.1 })
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(Self.names.filter { contains($0.1) }.map(\.0))
  }
}

/// What scene analysis did for one output.
public struct SceneReport: Sendable, Codable, Equatable {
  public enum Outcome: String, Sendable, Codable { case applied, noCuts }

  public var outcome: Outcome
  public var detector: SceneDetectorIdentity
  public var shotsTotal: Int
  public var shotsShown: Int
  public var cacheHit: Bool

  public init(
    outcome: Outcome, detector: SceneDetectorIdentity, shotsTotal: Int, shotsShown: Int,
    cacheHit: Bool
  ) {
    self.outcome = outcome
    self.detector = detector
    self.shotsTotal = shotsTotal
    self.shotsShown = shotsShown
    self.cacheHit = cacheHit
  }
}

/// Where one shot sits in a preview, in output time and in source time.
public struct PreviewSceneMarker: Sendable, Codable, Equatable {
  public var shotIndex: Int
  public var outputStart: Double
  public var outputDuration: Double
  public var sourceStart: Double
  public var sourceDuration: Double

  public init(
    shotIndex: Int, outputStart: Double, outputDuration: Double, sourceStart: Double,
    sourceDuration: Double
  ) {
    self.shotIndex = shotIndex
    self.outputStart = outputStart
    self.outputDuration = outputDuration
    self.sourceStart = sourceStart
    self.sourceDuration = sourceDuration
  }
}

/// Why scene analysis could not run. Cancellation is `CancellationError`, never one of these.
public enum SceneDetectionError: Error, Sendable, Codable, Equatable, DiagnosableError {
  case noDetectorAvailable
  case modelUnavailable
  case unsupportedSource
  case decodingFailed
  case invalidAnalysis
  /// The detector failed with an error of its own (2.6.0). The payload is that error's chain
  /// (domain, code, description, nested errors) as values, so this type stays `Codable`.
  case detectorFailed(ErrorDiagnostic)
  /// A known failure with the error that caused it (2.6.0), for example `.decodingFailed` with
  /// the AVFoundation error that made the decode fail. Same meaning as `kind`.
  indirect case caused(by: ErrorDiagnostic, SceneDetectionError)

  /// Wraps `error` as a `detectorFailed` (an existing `SceneDetectionError` is returned as it is).
  public static func detectorFailed(wrapping error: Error) -> SceneDetectionError {
    if let scene = error as? SceneDetectionError { return scene }
    return .detectorFailed(ErrorDiagnostics.diagnostic(for: error))
  }

  /// The same failure with `error` recorded as its cause.
  public func recordingCause(_ error: Error) -> SceneDetectionError {
    .caused(by: ErrorDiagnostics.diagnostic(for: error), baseFailure)
  }

  /// The failure without any recorded cause: one of the five original cases, or `detectorFailed`.
  public var baseFailure: SceneDetectionError {
    if case .caused(_, let base) = self { return base.baseFailure }
    return self
  }

  /// What the detector reported, when it recorded something.
  public var detail: ErrorDiagnostic? {
    switch self {
    case .detectorFailed(let detail): return detail
    case .caused(let detail, _): return detail
    default: return nil
    }
  }

  public var underlyingError: Error? { nil }
  public var extraDiagnostics: [ErrorDiagnostic] { detail.map { [$0] } ?? [] }
}
