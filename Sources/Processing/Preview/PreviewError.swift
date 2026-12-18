import AVFoundation
import Foundation

/// An enumeration representing errors that can occur during preview video generation.
// @available(macOS 26, iOS 26, *)
public enum PreviewError: LocalizedError, DiagnosableError, Sendable {
  /// The preview configuration parameters are invalid.
  case invalidConfiguration(String)
  /// Loading the video asset failed.
  case videoLoadFailed(URL, Error)
  /// Extracting video clips or frames failed.
  case extractionFailed(String, Error?)
  /// Composing the video segments failed.
  case compositionFailed(String, Error?)
  /// Encoding the composed preview video failed.
  case encodingFailed(String, Error?)
  /// Saving the generated preview file failed.
  case saveFailed(URL, Error)
  /// Processing the audio track failed.
  case audioProcessingFailed(Error)
  /// The preview generation was cancelled.
  case cancelled
  /// The source video's duration is too short to generate a preview.
  case insufficientVideoDuration(required: TimeInterval, actual: TimeInterval)
  /// The video asset has no video tracks.
  case noVideoTracks
  /// Creating the target output directory failed.
  case outputDirectoryCreationFailed(URL, Error)
  /// The output folder, or the nearest existing folder that would hold it, can't be written to
  /// (2.5.0, I-80). Thrown before any work.
  case outputNotWritable(URL)
  /// The volume holds less free space than ``PreviewConfiguration/minimumFreeSpace`` asks for
  /// (2.5.0, I-80), or than the ffmpeg temporary folder needs. Both figures are in bytes.
  case insufficientDiskSpace(URL, availableBytes: Int64, requiredBytes: Int64)
  /// The export operation stalled without forward progress.
  case exportStalled(elapsedSeconds: Int)
  /// The FFmpeg binary could not be found.
  case ffmpegNotFound(path: String)
  /// The FFmpeg encoding process failed.
  case ffmpegEncodingFailed(exitCode: Int32, output: String)
  /// Scene analysis failed while scene-aware extraction was requested.
  case sceneDetectionFailed(SceneDetectionError)
  /// A step failed (2.6.0): carries the stage, the source file, the AVFoundation status or ffmpeg
  /// exit code and stderr tail, and the underlying error. Replaces the context-free
  /// ``encodingFailed(_:_:)`` of the export paths.
  case stageFailed(StageFailure)

  /// The error that caused this one, when it wraps one. Read ``diagnostics`` for the whole chain.
  public var underlyingError: Error? {
    switch self {
    case .videoLoadFailed(_, let error), .saveFailed(_, let error),
      .audioProcessingFailed(let error), .outputDirectoryCreationFailed(_, let error):
      return error
    case .extractionFailed(_, let error), .compositionFailed(_, let error),
      .encodingFailed(_, let error):
      return error
    case .stageFailed(let failure):
      return failure
    default:
      return nil
    }
  }

  /// Whether an export failed because AVFoundation was interrupted (`AVErrorSessionWasInterrupted`,
  /// -11847), for example when the app went to the background. The error may be nested.
  var isAVInterruption: Bool {
    switch self {
    case .encodingFailed(_, let error?):
      return ErrorDiagnostics.contains(error, domain: AVFoundationErrorDomain, code: -11847)
    case .stageFailed(let failure):
      return failure.underlyingError.map {
        ErrorDiagnostics.contains($0, domain: AVFoundationErrorDomain, code: -11847)
      } ?? false
    default:
      return false
    }
  }

  public var extraDiagnostics: [ErrorDiagnostic] {
    if case .sceneDetectionFailed(let error) = self { return error.detail.map { [$0] } ?? [] }
    return []
  }

  public var errorDescription: String? {
    switch self {
    case .invalidConfiguration(let message):
      return "Invalid configuration: \(message)"
    case .videoLoadFailed(let url, let error):
      return "Failed to load video at \(url.lastPathComponent): \(ErrorDiagnostics.describe(error))"
    case .extractionFailed(let message, let error):
      if let error = error {
        return "Extraction failed: \(message) - \(ErrorDiagnostics.describe(error))"
      } else {
        return "Extraction failed: \(message)"
      }
    case .compositionFailed(let message, let error):
      if let error = error {
        return "Composition failed: \(message) - \(ErrorDiagnostics.describe(error))"
      } else {
        return "Composition failed: \(message)"
      }
    case .encodingFailed(let message, let error):
      if let error = error {
        return "Encoding failed: \(message) - \(ErrorDiagnostics.describe(error))"
      } else {
        return "Encoding failed: \(message)"
      }
    case .saveFailed(let url, let error):
      return "Failed to save to \(url.lastPathComponent): \(ErrorDiagnostics.describe(error))"
    case .audioProcessingFailed(let error):
      return "Audio processing failed: \(ErrorDiagnostics.describe(error))"
    case .cancelled:
      return "Preview generation was cancelled"
    case .insufficientVideoDuration(let required, let actual):
      return
        "Video too short: requires at least \(Int(required))s, but video is only \(Int(actual))s"
    case .noVideoTracks:
      return "Video file contains no video tracks"
    case .outputDirectoryCreationFailed(let url, let error):
      return "Failed to create output directory at \(url.path): \(ErrorDiagnostics.describe(error))"
    case .outputNotWritable(let url):
      return "The output folder \(url.path) is not writable"
    case .insufficientDiskSpace(let url, let available, let required):
      return
        "Not enough free space at \(url.path): \(available / 1_048_576) MB available, \(required / 1_048_576) MB required"
    case .exportStalled(let elapsed):
      return "Export stalled: no progress for \(elapsed) seconds"
    case .ffmpegNotFound(let path):
      return "FFmpeg binary not found or not executable at: \(path)"
    case .ffmpegEncodingFailed(let code, let output):
      return "FFmpeg exited with code \(code): \(ErrorDiagnostics.tail(output) ?? "no output")"
    case .sceneDetectionFailed(let error):
      return "Scene detection failed: \(error.plainDescription)"
    case .stageFailed(let failure):
      return failure.errorDescription
    }
  }

  public var failureReason: String? {
    switch self {
    case .invalidConfiguration:
      return "The preview configuration contains invalid parameters"
    case .videoLoadFailed:
      return "The video file could not be loaded or is corrupted"
    case .extractionFailed:
      return "Failed to extract video segments"
    case .compositionFailed:
      return "Failed to compose video segments"
    case .encodingFailed:
      return "Failed to encode the final video"
    case .saveFailed:
      return "Failed to save the output file"
    case .audioProcessingFailed:
      return "Failed to process audio tracks"
    case .cancelled:
      return "User cancelled the operation"
    case .insufficientVideoDuration:
      return "Source video is too short for the requested preview configuration"
    case .noVideoTracks:
      return "The file does not contain valid video data"
    case .outputDirectoryCreationFailed:
      return "Could not create the output directory"
    case .outputNotWritable:
      return "The output folder cannot be written to"
    case .insufficientDiskSpace:
      return "The volume does not have the free space the preview needs"
    case .exportStalled:
      return "The export encoder stopped making progress"
    case .ffmpegNotFound:
      return "The specified FFmpeg binary was not found"
    case .ffmpegEncodingFailed:
      return "FFmpeg failed to encode the video"
    case .sceneDetectionFailed:
      return "The video could not be split into shots"
    case .stageFailed(let failure):
      return failure.failureReason ?? "A step of the preview failed"
    }
  }

  public var recoverySuggestion: String? {
    switch self {
    case .invalidConfiguration:
      return "Check the preview duration, density, and other settings"
    case .videoLoadFailed:
      return "Verify the video file exists and is in a supported format"
    case .extractionFailed, .compositionFailed:
      return "Try using a lower density or shorter duration"
    case .encodingFailed:
      return "Try using a different format or lower quality setting"
    case .saveFailed:
      return "Check that you have write permissions for the output directory"
    case .audioProcessingFailed:
      return "Try generating the preview without audio"
    case .cancelled:
      return nil
    case .insufficientVideoDuration(let required, _):
      return "Use a shorter preview duration (less than \(Int(required))s) or lower density"
    case .noVideoTracks:
      return "Verify the file is a valid video file"
    case .outputDirectoryCreationFailed:
      return "Check disk space and permissions"
    case .outputNotWritable:
      return "Pick a writable output folder, or check that the volume is not read-only"
    case .insufficientDiskSpace:
      return "Free some space, pick another volume, or lower minimumFreeSpace"
    case .exportStalled:
      return "Try a different export preset, lower quality, or a different format"
    case .ffmpegNotFound:
      return "Check that the ffmpeg binary path is correct and the binary is executable"
    case .ffmpegEncodingFailed:
      return "Check the ffmpeg encoding options or try a different codec/quality setting"
    case .sceneDetectionFailed:
      return "Turn scene detection off, or check that a scene detector is available"
    case .stageFailed(let failure):
      switch failure.stage {
      case .ffmpegEncode, .ffmpegRun, .ffmpegCopy, .frameExtraction, .extraction:
        return "Check the ffmpeg output in the error details, or try another source or codec"
      case .export, .passthroughExport:
        return "Try a different format or lower quality setting"
      }
    }
  }
}
