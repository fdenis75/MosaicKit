import AVFoundation
import Foundation
import Testing
@testable import MosaicKit

/// The error chain helper, the stage errors and the scene error payloads (2.6.0).
struct ErrorDiagnosticsTests {
  private let url = URL(fileURLWithPath: "/tmp/clip.avi")

  private func nested() -> NSError {
    let root = NSError(
      domain: NSOSStatusErrorDomain, code: -12345,
      userInfo: [NSLocalizedDescriptionKey: "root cause"])
    return NSError(
      domain: AVFoundationErrorDomain, code: -11800,
      userInfo: [
        NSLocalizedDescriptionKey: "The operation could not be completed",
        NSUnderlyingErrorKey: root,
      ])
  }

  @Test("diagnostic reads domain, code and the NSUnderlyingError chain")
  func chain() {
    let diagnostic = ErrorDiagnostics.diagnostic(for: nested())
    #expect(diagnostic.domain == AVFoundationErrorDomain)
    #expect(diagnostic.code == -11800)
    #expect(diagnostic.underlying.count == 1)
    #expect(diagnostic.underlying[0].domain == NSOSStatusErrorDomain)
    #expect(diagnostic.underlying[0].code == -12345)
    #expect(diagnostic.flattened.map(\.code) == [-11800, -12345])
  }

  @Test("contains finds a nested domain and code")
  func containsNested() {
    #expect(ErrorDiagnostics.contains(nested(), domain: NSOSStatusErrorDomain, code: -12345))
    #expect(!ErrorDiagnostics.contains(nested(), domain: NSOSStatusErrorDomain, code: 1))
  }

  @Test("describe adds domain and code for system errors, not for MosaicKit errors")
  func describe() {
    #expect(ErrorDiagnostics.describe(nested()).hasSuffix("(\(AVFoundationErrorDomain) -11800)"))
    let own = ErrorDiagnostics.describe(VideoError.cancelled)
    #expect(own == VideoError.cancelled.localizedDescription)
  }

  @Test("tail trims, cuts from the front and drops blank text")
  func tail() {
    #expect(ErrorDiagnostics.tail("  \n ") == nil)
    #expect(ErrorDiagnostics.tail(" boom \n") == "boom")
    let cut = ErrorDiagnostics.tail(String(repeating: "a", count: 100) + "END", limit: 10)
    #expect(cut == "…aaaaaaaEND")
  }

  @Test("A self-referencing chain stops")
  func depthGuard() {
    struct Loop: DiagnosableError { var underlyingError: Error? { Loop() } }
    #expect(ErrorDiagnostics.chain(of: Loop()).count <= 9)
  }

  @Test("VideoError, MosaicError and PreviewError expose the nested error and its domain and code")
  func errorsExposeUnderlying() {
    let video = VideoError.processingFailed(url, nested())
    #expect(video.underlyingErrors.map(\.code) == [-11800, -12345])
    #expect(video.errorDescription!.contains("\(AVFoundationErrorDomain) -11800"))

    let mosaic = MosaicError.saveFailed(url, nested())
    #expect((mosaic.underlyingError as NSError?)?.code == -11800)
    #expect(mosaic.errorDescription!.contains("-11800"))

    let preview = PreviewError.encodingFailed("x", nested())
    #expect(preview.underlyingErrors.first?.domain == AVFoundationErrorDomain)
    #expect(PreviewError.cancelled.underlyingError == nil)
  }

  @Test("StageFailure names the stage, source, exit code and stderr, and nests the cause")
  func stageFailure() {
    let failure = StageFailure(
      stage: .ffmpegRun, message: "ffmpeg did not finish within 60 s", source: url,
      exitCode: 9, stderrTail: "moov atom not found", underlyingError: nested())
    let text = failure.errorDescription!
    #expect(text.contains("stage: ffmpegRun"))
    #expect(text.contains("source: clip.avi"))
    #expect(text.contains("exit code: 9"))
    #expect(text.contains("moov atom not found"))
    #expect(text.contains("-11800"))
    #expect(failure.diagnostics.underlying.count == 1)

    let wrapped = MosaicError.stageFailed(failure)
    #expect(wrapped.errorDescription == text)
    #expect(wrapped.underlyingErrors.map(\.code).contains(-11800))
  }

  @Test("A watchdog with a stage reports the stage, source and the export error")
  func watchdogStage() {
    let failure = ExportWatchdog.failure(
      error: nested(), stalledSeconds: nil, cancelled: false, outputExists: true,
      failedMessage: "Export failed", missingOutputMessage: "missing",
      stage: .export, source: url, outputURL: url)
    guard case .stageFailed(let stage)? = failure else {
      Issue.record("expected stageFailed, got \(String(describing: failure))")
      return
    }
    #expect(stage.stage == .export)
    #expect(stage.source == url)
    #expect((stage.underlyingError as NSError?)?.code == -11800)

    let missing = ExportWatchdog.failure(
      error: nil, stalledSeconds: nil, cancelled: false, outputExists: false,
      failedMessage: "f", missingOutputMessage: "gone", stage: .passthroughExport, source: url)
    guard case .stageFailed(let none)? = missing else {
      Issue.record("expected stageFailed")
      return
    }
    #expect(none.message == "gone")
    #expect(none.underlyingError == nil)
  }

  @Test("An AVFoundation interruption is found in a stage failure")
  func interruption() {
    let interrupted = NSError(domain: AVFoundationErrorDomain, code: -11847)
    let failure = PreviewError.stageFailed(
      StageFailure(stage: .export, message: "Export failed", underlyingError: interrupted))
    #expect(failure.isAVInterruption)
    #expect(PreviewError.encodingFailed("x", interrupted).isAVInterruption)
    #expect(!PreviewError.encodingFailed("x", nested()).isAVInterruption)
  }

  @Test("Scene errors keep their meaning, record a cause and round-trip as Codable")
  func sceneErrors() throws {
    let caused = SceneDetectionError.decodingFailed.recordingCause(nested())
    #expect(caused.baseFailure == .decodingFailed)
    #expect(caused.detail?.code == -11800)
    #expect(caused.plainDescription.contains("could not be decoded"))
    #expect(caused.plainDescription.contains("-11800"))

    let wrapped = SceneDetectionError.detectorFailed(wrapping: nested())
    #expect(wrapped.detail?.underlying.first?.code == -12345)
    #expect(
      SceneDetectionError.detectorFailed(wrapping: SceneDetectionError.invalidAnalysis)
        == .invalidAnalysis)

    let data = try JSONEncoder().encode(caused)
    #expect(try JSONDecoder().decode(SceneDetectionError.self, from: data) == caused)

    let mapped = SceneErrorMapping.preview(caused)
    guard case .failed(let preview) = mapped, case .sceneDetectionFailed(let inner) = preview
    else {
      Issue.record("expected sceneDetectionFailed")
      return
    }
    #expect(inner == caused)
    #expect(preview.underlyingErrors.first?.code == -11800)
  }

  @Test("A foreign scene error stays nested through the mapping")
  func foreignSceneError() {
    guard case .failed(let mosaic) = SceneErrorMapping.mosaic(nested()),
      case .generationFailed(let inner) = mosaic
    else {
      Issue.record("expected generationFailed")
      return
    }
    #expect((inner as NSError).code == -11800)
    guard case .failed(let preview) = SceneErrorMapping.preview(nested()),
      case .extractionFailed(_, let previewInner?) = preview
    else {
      Issue.record("expected extractionFailed")
      return
    }
    #expect((previewInner as NSError).code == -11800)
  }

  @Test("FFmpegCopyDiagnostic reads back by source and clears")
  func copyDiagnostic() {
    let source = URL(fileURLWithPath: "/tmp/\(UUID().uuidString).mkv")
    let diagnostic = FFmpegCopyDiagnostic(
      source: source, reason: .ffmpegFailed, attempt: "hvc1", exitCode: 183,
      stderrTail: "Tag hvc1 incompatible")
    FFmpegFallback.recordCopyDiagnostic(diagnostic, for: source)
    #expect(FFmpegFallback.lastCopyDiagnostic(for: source) == diagnostic)
    #expect(diagnostic.description.contains("exit code 183"))
    #expect(diagnostic.description.contains("Tag hvc1 incompatible"))
    FFmpegFallback.recordCopyDiagnostic(nil, for: source)
    #expect(FFmpegFallback.lastCopyDiagnostic(for: source) == nil)
  }
}
