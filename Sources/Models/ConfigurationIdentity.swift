import CryptoKit
import Foundation

// `{configId}` (2.4.0): a short fingerprint of every setting that changes the pixels of an
// output. It is computed like `SceneOptions.nameToken` (the first bytes of a SHA-256 over a
// canonical text), is never part of a default name or of `configurationHash`, and is there for
// templates and the manifest that want a name or a comparison that follows the settings.
//
// What is in: size, density, layout, format and quality, overlays, background, timestamp precision,
// scene sampling, animation settings (when an animation is made). What is out: where and under
// what name an output is written (folders, templates, policies, sanitization), progress and
// robustness switches, and the scene sidecar. The id is stable for a given release. A release
// that adds a pixel-affecting option, or a field to a nested type such as the overlay, can change
// it: an id compares configurations of one release, it is not a permanent key.

private func shortDigest(_ text: Data) -> String {
  SHA256.hash(data: text).prefix(4).map { String(format: "%02x", $0) }.joined()
}

private func canonicalJSON<T: Encodable>(_ value: T) -> Data {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
  return (try? encoder.encode(value)) ?? Data()
}

extension MosaicConfiguration {
  /// The settings of ``configId``.
  private struct PixelIdentity: Encodable {
    let hash: String
    let format: OutputFormat
    let compressionQuality: Double
    let density: DensityConfig
    let layout: LayoutConfiguration
    let includeMetadata: Bool
    let useAccurateTimestamps: Bool
    let reduceSourceReads: Bool
    let useMovieColorsForBg: Bool
    let backgroundColor: MosaicColor?
    let overlay: OverlayConfiguration
    let scenes: String
    let sceneMarking: Int?
    let gifMode: GifCreationMode
    let gifSize: GifSize?
    let animatedFormat: AnimatedFormat?
    let gifFps: Double?
    let animationLoopCount: Int?
  }

  /// An 8-digit hexadecimal fingerprint of every setting that changes the pixels of the mosaic
  /// and its animation (2.4.0): the `{configId}` token and the manifest's identity. Two
  /// configurations that differ only in where or under what name they write have the same id.
  public var configId: String {
    let animated = gifMode != .disabled
    let identity = PixelIdentity(
      hash: configurationHash, format: format, compressionQuality: compressionQuality,
      density: density, layout: layout, includeMetadata: includeMetadata,
      useAccurateTimestamps: useAccurateTimestamps, reduceSourceReads: reduceSourceReads,
      useMovieColorsForBg: useMovieColorsForBg,
      backgroundColor: useMovieColorsForBg ? nil : backgroundColor, overlay: overlay,
      scenes: scenes.nameToken,
      sceneMarking: scenes.mode == .on ? effectiveSceneMarking.rawValue : nil,
      gifMode: gifMode, gifSize: animated ? gifSize : nil,
      animatedFormat: animated ? animatedFormat : nil, gifFps: animated ? gifFps : nil,
      animationLoopCount: animated && animationLoopCount != 0 ? animationLoopCount : nil)
    return shortDigest(canonicalJSON(identity))
  }
}

extension PreviewConfiguration {
  private struct PixelIdentity: Encodable {
    let targetDuration: TimeInterval
    let minimumExtractDuration: TimeInterval?
    let maximumPlaybackSpeed: Double?
    let density: DensityConfig
    let format: VideoFormat
    let includeAudio: Bool
    let compressionQuality: Double
    let exportMode: PreviewExportMode
    let exportPresetName: nativeExportPreset?
    let sJSExportPresetName: SjSExportPreset?
    let exportMaxResolution: String?
    let ffmpegEncodingOptions: FFmpegEncodingOptions?
    let showTimestampOverlay: Bool
    let scenes: String
  }

  /// An 8-digit hexadecimal fingerprint of every setting that changes the preview video
  /// (2.4.0): duration, density, format, quality, export engine and presets, the timestamp
  /// overlay and scene sampling. The `{configId}` token and the manifest's identity.
  public var configId: String {
    let identity = PixelIdentity(
      targetDuration: targetDuration, minimumExtractDuration: minimumExtractDuration,
      maximumPlaybackSpeed: maximumPlaybackSpeed, density: density, format: format,
      includeAudio: includeAudio, compressionQuality: compressionQuality,
      exportMode: exportMode, exportPresetName: exportPresetName,
      sJSExportPresetName: sJSExportPresetName, exportMaxResolution: exportMaxResolutionRaw,
      ffmpegEncodingOptions: ffmpegEncodingOptions, showTimestampOverlay: showTimestampOverlay,
      scenes: scenes.nameToken)
    return shortDigest(canonicalJSON(identity))
  }
}
