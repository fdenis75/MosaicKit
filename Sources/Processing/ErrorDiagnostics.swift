import Foundation

/// One error of a failure chain, flattened to values a client can read, log or encode:
/// the `NSError` domain and code, the descriptions, and the errors nested under it
/// (`NSUnderlyingErrorKey`, or MosaicKit's own wrapped errors).
public struct ErrorDiagnostic: Sendable, Codable, Equatable {
  /// `NSError.domain` (for a Swift error, the bridged domain such as `MosaicKit.VideoError`).
  public var domain: String
  /// `NSError.code`.
  public var code: Int
  /// `localizedDescription`.
  public var message: String
  /// `localizedFailureReason`, when the error has one.
  public var failureReason: String?
  /// The errors this one wraps, outermost first.
  public var underlying: [ErrorDiagnostic]

  public init(
    domain: String, code: Int, message: String, failureReason: String? = nil,
    underlying: [ErrorDiagnostic] = []
  ) {
    self.domain = domain
    self.code = code
    self.message = message
    self.failureReason = failureReason
    self.underlying = underlying
  }

  /// This error and every nested one, depth first.
  public var flattened: [ErrorDiagnostic] {
    [self] + underlying.flatMap(\.flattened)
  }

  /// The `domain` and `code` text, for example `AVFoundationErrorDomain -11847`.
  public var domainAndCode: String { "\(domain) \(code)" }
}

/// An error that wraps another one. Adopted by ``VideoError``, ``MosaicError``, ``PreviewError``,
/// ``StageFailure`` and ``SceneDetectionError``; gives each the same `diagnostics` view.
public protocol DiagnosableError: Error {
  /// The error that caused this one, when there is one.
  var underlyingError: Error? { get }
  /// Details that have no error of their own, such as a detector's recorded failure.
  var extraDiagnostics: [ErrorDiagnostic] { get }
}

extension DiagnosableError {
  public var extraDiagnostics: [ErrorDiagnostic] { [] }

  /// This error and the whole chain under it, with `NSError` domain and code at every level.
  public var diagnostics: ErrorDiagnostic { ErrorDiagnostics.diagnostic(for: self) }

  /// Every error below this one, depth first (empty when nothing is nested).
  public var underlyingErrors: [ErrorDiagnostic] { diagnostics.underlying.flatMap(\.flattened) }
}

/// Reads the chain of an error: domain, code and nested errors, recursively.
public enum ErrorDiagnostics {
  /// The deepest chain followed, a guard against an error that nests itself.
  private static let maximumDepth = 8

  /// The diagnostic of `error` with everything nested under it.
  public static func diagnostic(for error: Error) -> ErrorDiagnostic {
    diagnostic(for: error, depth: 0)
  }

  /// `error` and each error nested under it, depth first.
  public static func chain(of error: Error) -> [ErrorDiagnostic] {
    diagnostic(for: error).flattened
  }

  /// Whether `error`, or any error nested under it, has this domain and code.
  public static func contains(_ error: Error, domain: String, code: Int) -> Bool {
    chain(of: error).contains { $0.domain == domain && $0.code == code }
  }

  /// `localizedDescription`, followed by the domain and code when the error comes from the system
  /// (`AVFoundationErrorDomain -11847`). MosaicKit's own errors describe themselves in full and
  /// are left as they are.
  public static func describe(_ error: Error) -> String {
    if error is DiagnosableError { return error.localizedDescription }
    let nsError = error as NSError
    return "\(error.localizedDescription) (\(nsError.domain) \(nsError.code))"
  }

  /// The last `limit` characters of `text`, trimmed, with an ellipsis when something was cut.
  /// `nil` for blank text.
  public static func tail(_ text: String, limit: Int = 1500) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    guard trimmed.count > limit else { return trimmed }
    return "…" + trimmed.suffix(limit)
  }

  private static func diagnostic(for error: Error, depth: Int) -> ErrorDiagnostic {
    let nsError = error as NSError
    var nested: [ErrorDiagnostic] = []
    if depth < maximumDepth {
      if let diagnosable = error as? DiagnosableError {
        if let inner = diagnosable.underlyingError {
          nested.append(diagnostic(for: inner, depth: depth + 1))
        }
        nested.append(contentsOf: diagnosable.extraDiagnostics)
      }
      if let inner = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
        nested.append(diagnostic(for: inner, depth: depth + 1))
      }
      // `NSDetailedErrors` (several errors at once, such as a validation failure).
      if let detailed = nsError.userInfo["NSDetailedErrors"] as? [Error] {
        nested.append(contentsOf: detailed.map { diagnostic(for: $0, depth: depth + 1) })
      }
    }
    return ErrorDiagnostic(
      domain: nsError.domain, code: nsError.code, message: error.localizedDescription,
      failureReason: nsError.localizedFailureReason, underlying: nested)
  }
}

/// The step of a run that failed.
public enum FailureStage: String, Sendable, Codable, CaseIterable {
  /// The preview's native AVFoundation export.
  case export
  /// The intermediate passthrough export before an ffmpeg encode.
  case passthroughExport
  /// The ffmpeg encode of a preview.
  case ffmpegEncode
  /// An ffmpeg or ffprobe run for frames, extracts, probing or copies.
  case ffmpegRun
  /// The copy (remux) of a source into a file AVFoundation reads.
  case ffmpegCopy
  /// Reading a frame from an ffmpeg-routed source.
  case frameExtraction
  /// Cutting preview extracts from an ffmpeg-routed source.
  case extraction
}

/// A failure with the stage it happened in and the source file it concerned, with what the
/// system said (AVFoundation status, ffmpeg exit code and stderr tail) and the error underneath.
public struct StageFailure: Error, LocalizedError, DiagnosableError, Sendable {
  public var stage: FailureStage
  /// What went wrong, in one phrase ("Export failed").
  public var message: String
  /// The video being processed.
  public var source: URL?
  /// The file being written.
  public var output: URL?
  /// `AVAssetExportSession.Status` or similar, as text (`failed`, `cancelled`, ...).
  public var avStatus: String?
  /// The ffmpeg exit code, when a process ran.
  public var exitCode: Int32?
  /// The end of ffmpeg's stderr, trimmed (see ``ErrorDiagnostics/tail(_:limit:)``).
  public var stderrTail: String?
  /// The error that caused the failure.
  public var underlyingError: Error?

  public init(
    stage: FailureStage, message: String, source: URL? = nil, output: URL? = nil,
    avStatus: String? = nil, exitCode: Int32? = nil, stderrTail: String? = nil,
    underlyingError: Error? = nil
  ) {
    self.stage = stage
    self.message = message
    self.source = source
    self.output = output
    self.avStatus = avStatus
    self.exitCode = exitCode
    self.stderrTail = stderrTail
    self.underlyingError = underlyingError
  }

  public var errorDescription: String? {
    var context = ["stage: \(stage.rawValue)"]
    if let source { context.append("source: \(source.lastPathComponent)") }
    if let avStatus { context.append("status: \(avStatus)") }
    if let exitCode { context.append("exit code: \(exitCode)") }
    var text = "\(message) [\(context.joined(separator: ", "))]"
    if let underlyingError { text += ": \(ErrorDiagnostics.describe(underlyingError))" }
    if let stderrTail { text += "\nffmpeg output: \(stderrTail)" }
    return text
  }

  public var failureReason: String? { underlyingError?.localizedDescription }
}

/// What the last ffmpeg copy of a source did before the router gave up on it and read the source
/// by decoding (``FFmpegFallback/lastCopyDiagnostic(for:)``).
public struct FFmpegCopyDiagnostic: Sendable, Equatable, CustomStringConvertible {
  public enum Reason: String, Sendable, Equatable {
    /// Every attempt exited with an error.
    case ffmpegFailed
    /// ffmpeg wrote a file, but AVFoundation could not decode a frame of it.
    case decodeCheckFailed
  }

  public var source: URL
  public var reason: Reason
  /// The label of the last attempt (`hvc1`, `copy`, `video only`).
  public var attempt: String
  /// The exit code of the last ffmpeg run. `nil` when ffmpeg succeeded but the copy didn't decode.
  public var exitCode: Int32?
  /// The end of ffmpeg's stderr for that run (for `decodeCheckFailed`, the decode error).
  public var stderrTail: String?

  public init(
    source: URL, reason: Reason, attempt: String, exitCode: Int32?, stderrTail: String?
  ) {
    self.source = source
    self.reason = reason
    self.attempt = attempt
    self.exitCode = exitCode
    self.stderrTail = stderrTail
  }

  public var description: String {
    var text =
      "ffmpeg copy of \(source.lastPathComponent) unusable (\(reason.rawValue), attempt \(attempt)"
    if let exitCode { text += ", exit code \(exitCode)" }
    text += ")"
    if let stderrTail { text += ": \(stderrTail)" }
    return text
  }
}
