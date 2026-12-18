import Foundation
import AVFoundation
import CoreGraphics

/// An enumeration representing errors that can occur during video mosaic generation.
public enum MosaicError: LocalizedError, DiagnosableError {
  /// The layout creation failed.
  case layoutCreationFailed(Error)
  /// The mosaic image rendering failed.
  case imageGenerationFailed(Error)
  /// Saving the generated mosaic file failed.
  case saveFailed(URL, Error)
  /// The mosaic target dimensions are invalid.
  case invalidDimensions(CGSize)
  /// The configuration parameters are invalid.
  case invalidConfiguration(String)
  /// A general error occurred during mosaic generation.
  case generationFailed(Error)
  /// A file already exists at the output destination URL.
  case fileExists(URL)
  /// Another source of the same batch already claims this output file (2.3.0). The batch
  /// coordinators fail the second and later videos with it instead of letting them overwrite
  /// the first one's output or be handed it as their own. `firstSource` is the video that runs.
  case outputCollision(URL, firstSource: URL)
  /// The output folder, or the nearest existing folder that would hold it, can't be written to
  /// (2.5.0, I-80). Thrown before any decoding. A read-only volume or folder; for a sandboxed app,
  /// a folder the app has no access to (see ``OutputLocation``).
  case outputNotWritable(URL)
  /// The volume of the output folder has less free space than ``MosaicConfiguration/minimumFreeSpace``
  /// asks for (2.5.0, I-80). Thrown before any decoding. Both figures are in bytes.
  case insufficientDiskSpace(URL, availableBytes: Int64, requiredBytes: Int64)
  /// Creating the Core Graphics or Core Image context failed.
  case contextCreationFailed
  /// Creating the final image destination failed.
  case imageCreationFailed
  /// The video file is invalid or cannot be read.
  case invalidVideo(String)
  /// Metal hardware acceleration is not supported on this device.
  case metalNotSupported
  /// Core image processing operation failed.
  case processingFailed(String)
  /// Scene analysis failed while scene-aware sampling was requested.
  case sceneDetectionFailed(SceneDetectionError)
  /// A step failed (2.6.0): carries the stage, the source file, the ffmpeg exit code and stderr
  /// tail, and the underlying error. Replaces ``processingFailed(_:)`` for ffmpeg runs.
  case stageFailed(StageFailure)

  /// The error that caused this one, when it wraps one. Read ``diagnostics`` for the whole chain.
  public var underlyingError: Error? {
    switch self {
    case .layoutCreationFailed(let error), .imageGenerationFailed(let error),
      .saveFailed(_, let error), .generationFailed(let error):
      return error
    case .stageFailed(let failure):
      return failure
    default:
      return nil
    }
  }

  public var extraDiagnostics: [ErrorDiagnostic] {
    if case .sceneDetectionFailed(let error) = self { return error.detail.map { [$0] } ?? [] }
    return []
  }

  public var errorDescription: String? {
    switch self {
    case .layoutCreationFailed(let error):
      return "Failed to create mosaic layout: \(ErrorDiagnostics.describe(error))"
    case .imageGenerationFailed(let error):
      return "Failed to generate mosaic image: \(ErrorDiagnostics.describe(error))"
    case .saveFailed(let url, let error):
      return "Failed to save mosaic image at \(url.path): \(ErrorDiagnostics.describe(error))"
    case .invalidDimensions(let size):
      return "Invalid mosaic dimensions: \(size)"
    case .invalidConfiguration(let message):
      return "Invalid mosaic configuration: \(message)"
    case .generationFailed(let error):
      return "Mosaic generation failed: \(ErrorDiagnostics.describe(error))"
    case .fileExists(let url):
      return "File already exists at \(url.path)"
    case .outputCollision(let url, let firstSource):
      return
        "Output \(url.path) is also the output of \(firstSource.lastPathComponent) in this batch; give the videos distinct folders or names, or use the uniqueSuffix policy"
    case .outputNotWritable(let url):
      return "The output folder \(url.path) is not writable"
    case .insufficientDiskSpace(let url, let available, let required):
      return
        "Not enough free space for the output at \(url.path): \(available / 1_048_576) MB available, \(required / 1_048_576) MB required"
    case .contextCreationFailed:
      return "Failed to create graphics context"
    case .imageCreationFailed:
      return "Failed to create image"
    case .invalidVideo(let message):
      return "Invalid video: \(message)"
    case .metalNotSupported:
      return "Metal is not supported on this device"
    case .processingFailed(let message):
      return "Processing failed: \(message)"
    case .sceneDetectionFailed(let error):
      return "Scene detection failed: \(error.plainDescription)"
    case .stageFailed(let failure):
      return failure.errorDescription
    }
  }
}

/// Errors that can occur during library operations.
public enum LibraryError: LocalizedError {
  /// Failed to create a library item.
  case itemCreationFailed(String)
  /// Failed to delete a library item.
  case itemDeletionFailed(String)
  /// Failed to move a library item.
  case itemMoveFailed(String)
  /// Failed to update a library item.
  case itemUpdateFailed(String)
  /// The library item was not found.
  case itemNotFound(String)
  /// The library operation is not supported.
  case operationNotSupported(String)
  /// A general error occurred during library operations.
  case operationFailed(String)

  public var errorDescription: String? {
    switch self {
    case .itemCreationFailed(let message):
      return "Failed to create library item: \(message)"
    case .itemDeletionFailed(let message):
      return "Failed to delete library item: \(message)"
    case .itemMoveFailed(let message):
      return "Failed to move library item: \(message)"
    case .itemUpdateFailed(let message):
      return "Failed to update library item: \(message)"
    case .itemNotFound(let message):
      return "Library item not found: \(message)"
    case .operationNotSupported(let message):
      return "Library operation not supported: \(message)"
    case .operationFailed(let message):
      return "Library operation failed: \(message)"
    }
  }
}
