import Foundation

extension SceneDetectionError {
  /// One plain-language sentence for each failure.
  var plainDescription: String {
    switch self {
    case .caused(let detail, let base):
      return "\(base.plainDescription) (\(detail.message), \(detail.domainAndCode))"
    case .detectorFailed(let detail):
      return "the detector failed: \(detail.message) (\(detail.domainAndCode))"
    case .noDetectorAvailable:
      return "no scene detector is available"
    case .modelUnavailable:
      return "the detection model could not be loaded"
    case .unsupportedSource:
      return "this video source cannot be analysed"
    case .decodingFailed:
      return "the video could not be decoded"
    case .invalidAnalysis:
      return "the analysis result was not usable"
    }
  }
}

/// How a scene-analysis failure is reported: cancellation is an outcome, never an error.
enum SceneFailure<E: Error> {
  case cancelled
  case failed(E)
}

enum SceneErrorMapping {
  /// Maps an error thrown by scene analysis for the mosaic pipeline.
  static func mosaic(_ error: Error) -> SceneFailure<MosaicError> {
    if error is CancellationError { return .cancelled }
    // A scene error keeps its recorded cause; any other error stays nested as thrown.
    if let scene = error as? SceneDetectionError { return .failed(.sceneDetectionFailed(scene)) }
    if let mosaic = error as? MosaicError { return .failed(mosaic) }
    return .failed(.generationFailed(error))
  }

  /// Maps an error thrown by scene analysis for the preview pipeline.
  static func preview(_ error: Error) -> SceneFailure<PreviewError> {
    if error is CancellationError { return .cancelled }
    if let scene = error as? SceneDetectionError { return .failed(.sceneDetectionFailed(scene)) }
    if let preview = error as? PreviewError {
      return preview.isCancelled ? .cancelled : .failed(preview)
    }
    return .failed(.extractionFailed("scene analysis", error))
  }
}

private extension PreviewError {
  var isCancelled: Bool {
    if case .cancelled = self { return true }
    return false
  }
}
