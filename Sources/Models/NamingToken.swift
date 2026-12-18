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
    "The video's file name made safe by `nameSanitization` (a preview replaces every non-alphanumeric by `_`, a mosaic the usual symbols), e.g. `My_Movie`; with `fullPathInName` a file name template gets the folder path in front."
  )
  static let density = NamingToken("density", "The density level, e.g. `M` or `XL`.")
  static let date = NamingToken(
    "date",
    "The run date, `yyyy-MM-dd`, e.g. `2026-12-14`. `{date:<pattern>}` formats it with a `DateFormatter` pattern, e.g. `{date:yyyyMMdd}` is `20261214` (a `/` makes folders in a folder template, `-` in a file name)."
  )
  static let time = NamingToken("time", "The run time, `HH-mm-ss`, e.g. `09-30-05`.")
  static let scenes = NamingToken(
    "scenes", "`scenes` when scene-aware sampling is on, otherwise `noscenes`.")
}

// MARK: - Tokens that mosaic, animation and preview share (2.4.0)

extension NamingToken {
  static let parent = NamingToken(
    "parent", "The name of the video's own folder, e.g. `Season_1`; empty for a remote source.")
  static let relativeDir = NamingToken(
    "relativeDir",
    "The video's folders below the source root, e.g. `Show/Season_1`; empty without a source root or outside it. In a file name the folders are joined by `_`."
  )
  static let sourceExt = NamingToken(
    "sourceExt", "The source's file extension, lowercased, e.g. `mp4`, `mkv`.")
  static let sourceId = NamingToken(
    "sourceId",
    "8 hex digits of a SHA-256 of the source's address: short and stable while the source stays where it is, e.g. `3fa9c01b`."
  )
  static let sourceResolution = NamingToken(
    "sourceResolution", "The source's size in pixels, e.g. `1920x1080`; empty when unknown.")
  static let index = NamingToken(
    "index",
    "The video's rank in its batch, zero-padded to at least three digits, e.g. `007`; `001` for a lone video."
  )
  static let year = NamingToken("year", "The run date's year, e.g. `2026`.")
  static let month = NamingToken("month", "The run date's month, two digits, e.g. `12`.")
  static let day = NamingToken("day", "The run date's day, two digits, e.g. `16`.")
  static let frames = NamingToken(
    "frames",
    "The frame count the density rule asks for (mosaics) or the number of extracts (previews), e.g. `48`; empty when the video's duration is unknown. A finished layout can hold a few more or fewer cells."
  )
  static let quality = NamingToken(
    "quality", "The compression quality in percent, e.g. `40`.")
  static let configId = NamingToken(
    "configId",
    "8 hex digits that follow every setting that changes the pixels (`configId` on the configuration), e.g. `a41c07d2`."
  )

  /// The tokens every folder and file name template reads, after the output's own.
  fileprivate static let sourceAndRun: [NamingToken] = [
    .parent, .relativeDir, .sourceExt, .sourceId, .sourceResolution, .index, .year, .month, .day,
    .frames, .quality, .configId,
  ]
}

// MARK: - Animation tokens (2.4.0)

extension NamingToken {
  static let animationExt = NamingToken(
    "ext", "The animation's file extension: `gif`, `heics` or `webp`, from `animatedFormat`.")
  static let fps = NamingToken("fps", "The animation frame rate, e.g. `10` or `12.5`.")
  static let gifSize = NamingToken("gifSize", "`nochange`, `large` or `small`.")
  static let animatedFormat = NamingToken(
    "animatedFormat", "`gif`, `heic` or `webp`.")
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
  public static let directoryTemplateTokens: [NamingToken] =
    [
      .root, .mosaicHash, .mosaicWidth, .density, .mosaicAspectRatio, .mosaicLayout, .date, .time,
      .videoName, .scenes,
    ] + NamingToken.sourceAndRun

  /// The tokens that ``filenameTemplate`` resolves, in display order.
  public static let filenameTemplateTokens: [NamingToken] =
    [
      .videoName, .mosaicExt, .mosaicWidth, .density, .mosaicAspectRatio, .mosaicLayout,
      .mosaicHash, .scenes, .date, .time,
    ] + NamingToken.sourceAndRun

  /// The tokens that ``animationOutputDirectoryTemplate`` resolves: those of the mosaic's folder
  /// template, plus `{fps}`, `{gifSize}`, `{animatedFormat}` and `{ext}`.
  public static let animationDirectoryTemplateTokens: [NamingToken] =
    directoryTemplateTokens + [.fps, .gifSize, .animatedFormat, .animationExt]

  /// The tokens that ``animationFilenameTemplate`` resolves: those of the mosaic's file name
  /// template, plus `{fps}`, `{gifSize}` and `{animatedFormat}`; `{ext}` is the animation's.
  public static let animationFilenameTemplateTokens: [NamingToken] =
    filenameTemplateTokens.map { $0.name == "ext" ? .animationExt : $0 }
    + [.fps, .gifSize, .animatedFormat]
}

extension PreviewConfiguration {
  /// The tokens that ``outputDirectoryTemplate`` resolves, in display order.
  public static let directoryTemplateTokens: [NamingToken] =
    [
      .root, .previewDuration, .density, .previewFormat, .previewExportMode, .date, .time,
      .videoName,
    ]
    + NamingToken.sourceAndRun

  /// The tokens that ``filenameTemplate`` resolves, in display order.
  public static let filenameTemplateTokens: [NamingToken] =
    [
      .videoName, .previewExt, .previewDuration, .density, .previewFormat, .previewExportMode,
      .previewAudio, .scenes, .date, .time,
    ] + NamingToken.sourceAndRun
}
