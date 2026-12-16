import Foundation

/// A `{token}` placeholder that an output naming template accepts.
///
/// Apps that let people edit `outputDirectoryTemplate` or `filenameTemplate` read the lists
/// published on each configuration, for example to fill a token picker or a help popover:
///
/// - ``MosaicConfiguration/directoryTemplateTokens``
/// - ``MosaicConfiguration/filenameTemplateTokens``
/// - ``PreviewConfiguration/directoryTemplateTokens``
/// - ``PreviewConfiguration/filenameTemplateTokens``
///
/// Each list is exactly the set of tokens its template resolves. A token missing from the
/// list is left in the name as typed.
public struct NamingToken: Sendable, Hashable, Identifiable {
  /// The token's name without braces, such as `density`.
  public let name: String

  /// One line describing the value the token resolves to, with an example.
  public let summary: String

  /// The text to type in a template, such as `{density}`.
  public var placeholder: String { "{\(name)}" }

  /// The token's name.
  public var id: String { name }

  init(_ name: String, _ summary: String) {
    self.name = name
    self.summary = summary
  }
}

// MARK: - Shared tokens

extension NamingToken {
  static let root = NamingToken(
    "root",
    "The output folder (`outputdirectory`, or the video's folder). It is the absolute base wherever it appears."
  )
  static let videoName = NamingToken(
    "name",
    "The video's file name, non-alphanumerics replaced by `_`, e.g. `My_Movie`; mosaics prefix the folder path when `fullPathInName` is on."
  )
  static let density = NamingToken("density", "The density level, e.g. `M` or `XL`.")
  static let date = NamingToken("date", "The run date, `yyyy-MM-dd`, e.g. `2026-12-14`.")
  static let time = NamingToken("time", "The run time, `HH-mm-ss`, e.g. `09-30-05`.")
  static let scenes = NamingToken(
    "scenes", "`scenes` when scene-aware sampling is on, otherwise `noscenes`.")
}

// MARK: - Mosaic tokens

extension NamingToken {
  static let mosaicExt = NamingToken(
    "ext", "The image file extension, e.g. `heic`, `jpg`, `png`, `webp`.")
  static let mosaicHash = NamingToken(
    "hash",
    "The configuration hash, `<width>_<density>_<aspectRatio>_<layout>`, e.g. `4000_M_16-9_custom`."
  )
  static let mosaicWidth = NamingToken("width", "The mosaic width in pixels, e.g. `4000`.")
  static let mosaicAspectRatio = NamingToken(
    "aspectRatio", "The aspect ratio with `-` for `:`, e.g. `16-9`.")
  static let mosaicLayout = NamingToken(
    "layout",
    "The layout token, e.g. `custom`, `fixedGrid-4x6`, `auto-3024x1964@2x`; `+sc` is added for scene mosaics."
  )
}

// MARK: - Preview tokens

extension NamingToken {
  static let previewExt = NamingToken("ext", "The video file extension, e.g. `mp4`, `mov`, `m4v`.")
  static let previewDuration = NamingToken(
    "duration", "The target duration, e.g. `45s`, `2m`, `1m30s`.")
  static let previewFormat = NamingToken(
    "format", "The container format, e.g. `mp4`, `mov`, `m4v`.")
  static let previewExportMode = NamingToken(
    "exportMode",
    "The export mode's display name: `Apple Native`, `Custom AvFoundation Export` or `FFmpeg`.")
  static let previewAudio = NamingToken(
    "audio", "`audio` when audio is included, otherwise `noaudio`.")
}

// MARK: - Published lists

extension MosaicConfiguration {
  /// The tokens that ``outputDirectoryTemplate`` resolves, in display order.
  public static let directoryTemplateTokens: [NamingToken] = [
    .root, .mosaicHash, .mosaicWidth, .density, .mosaicAspectRatio, .mosaicLayout, .date, .time,
  ]

  /// The tokens that ``filenameTemplate`` resolves, in display order.
  public static let filenameTemplateTokens: [NamingToken] = [
    .videoName, .mosaicExt, .mosaicWidth, .density, .mosaicAspectRatio, .mosaicLayout, .mosaicHash,
    .scenes, .date,
  ]
}

extension PreviewConfiguration {
  /// The tokens that ``outputDirectoryTemplate`` resolves, in display order.
  public static let directoryTemplateTokens: [NamingToken] = [
    .root, .previewDuration, .density, .previewFormat, .previewExportMode, .date, .time,
  ]

  /// The tokens that ``filenameTemplate`` resolves, in display order.
  public static let filenameTemplateTokens: [NamingToken] = [
    .videoName, .previewExt, .previewDuration, .density, .previewFormat, .previewExportMode,
    .previewAudio, .scenes, .date, .time,
  ]
}
