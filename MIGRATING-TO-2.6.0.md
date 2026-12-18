# Migrating to MosaicKit 2.6.0

Richer, structured errors. Source compatible except for code that switches exhaustively over `MosaicError`,
`PreviewError` or `SceneDetectionError` (new cases), and code that matches the messages or cases of the failures listed
under "Behaviour changes". Saved data does not change.

## API breaks (new enum cases)

Each new case makes an exhaustive `switch` without `default` stop compiling. Add the case, or a `default`.

| Type | New case | Meaning |
|---|---|---|
| `MosaicError` | `stageFailed(StageFailure)` | An ffmpeg or ffprobe run failed to start, to make its temporary files, or timed out; or an ffmpeg frame read failed |
| `PreviewError` | `stageFailed(StageFailure)` | An export, passthrough export or ffmpeg encode failed, or an ffmpeg extract could not be encoded |
| `SceneDetectionError` | `detectorFailed(ErrorDiagnostic)` | The detector failed with an error of its own |
| `SceneDetectionError` | `indirect caused(by: ErrorDiagnostic, SceneDetectionError)` | One of the known failures with the error that caused it |

`SceneDetectionError` stays `Codable` and `Equatable`. The five existing cases keep their meaning and encoding; build
the new ones with `SceneDetectionError.detectorFailed(wrapping:)` and `recordingCause(_:)`. `baseFailure` returns the
failure without its cause, `detail` returns the recorded `ErrorDiagnostic`.

## New public API

- `ErrorDiagnostic` (`Sendable, Codable, Equatable`): `domain`, `code`, `message`, `failureReason`, `underlying`,
  `flattened`, `domainAndCode`.
- `DiagnosableError` (protocol): `underlyingError`, `extraDiagnostics`, and from an extension `diagnostics` and
  `underlyingErrors` (every error below this one, depth first). Adopted by `VideoError`, `MosaicError`, `PreviewError`,
  `StageFailure` and `SceneDetectionError`. `VideoError.underlyingError` existed already; `MosaicError.underlyingError`
  and `PreviewError.underlyingError` are new.
- `ErrorDiagnostics`: `diagnostic(for:)`, `chain(of:)`, `contains(_:domain:code:)`, `describe(_:)`, `tail(_:limit:)`.
  The chain follows `NSUnderlyingErrorKey`, `NSDetailedErrors` and MosaicKit's own wrapped errors (depth limit 8).
- `StageFailure` (`LocalizedError, DiagnosableError, Sendable`) and `FailureStage` (`export`, `passthroughExport`,
  `ffmpegEncode`, `ffmpegRun`, `ffmpegCopy`, `frameExtraction`, `extraction`): `stage`, `message`, `source`, `output`,
  `avStatus`, `exitCode`, `stderrTail`, `underlyingError`.
- `FFmpegCopyDiagnostic` and `FFmpegFallback.lastCopyDiagnostic(for:)`.

```swift
do { _ = try await generator.generate(...) } catch let error as DiagnosableError {
  for item in error.diagnostics.flattened { log("\(item.domain) \(item.code): \(item.message)") }
  if case PreviewError.stageFailed(let failure) = error { log(failure.stage, failure.source, failure.stderrTail) }
}
```

## Behaviour changes

- `errorDescription` of `VideoError`, `MosaicError` and `PreviewError` ends a nested system error with
  `(<domain> <code>)`, for example `(AVFoundationErrorDomain -11800)`. MosaicKit's own errors are not annotated.
  `PreviewError.ffmpegEncodingFailed` shows only the last 1500 characters of the output in its description; the `output`
  payload is unchanged.
- The preview export paths (`exportWithSJSSession`, `exportWithNativeSession`, `FFmpegEncoder` passthrough and encode) throw
  `PreviewError.stageFailed` where they threw `encodingFailed("Export failed", error)` and similar. The AVFoundation error is in
  `underlyingError`. The interruption retry (-11847) and the resumable export checkpoint logic read both shapes.
  `ExportWatchdog.failure` returns `encodingFailed` as before unless a `stage` is passed.
- ffmpeg and ffprobe runs (`FFmpegRunner`) throw `MosaicError.stageFailed` (stage `ffmpegRun`) instead of
  `MosaicError.processingFailed(String)`. A timeout attaches the tail of stderr.
- A failed native frame read (`ThumbnailProcessor`) throws `MosaicError.stageFailed` (stage `frameExtraction`, source, AVFoundation error nested) instead of `processingFailed(String)`.
- A failed ffmpeg frame read throws `MosaicError.stageFailed` (stage `frameExtraction`) with exit code and stderr tail
  instead of `processingFailed`; a failed extract throws `PreviewError.stageFailed` (stage `extraction`) instead of
  `extractionFailed(String, nil)`.
- An ffmpeg copy that stalls (no progress for 120 s) or hits the one-hour limit throws `PreviewError.stageFailed` (stage `ffmpegCopy`, exit code, stderr tail, `PreviewError.exportStalled` as the underlying error). The preview ffmpeg encode still throws the bare `exportStalled(elapsedSeconds:)` (the retry logic matches it); its stderr tail goes to the log only.
- When every ffmpeg copy (remux, or seekable Matroska copy) of a source fails or does not decode, the router still falls back to
  decoding, but now logs the last attempt's exit code and stderr tail at error level (`com.mosaicKit`, `ffmpeg-routing`),
  records it for `FFmpegFallback.lastCopyDiagnostic(for:)`, and a frame read that then fails carries it in `stderrTail`.
- `avStatus` of `StageFailure` is declared but not filled yet: the export APIs in use throw instead of exposing a status.
  The AVFoundation error, with domain and code, is the underlying error.
