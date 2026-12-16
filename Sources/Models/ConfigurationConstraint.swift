import Foundation

/// A rule that `validate()` enforces, in a form a tool can read (2.4.0).
///
/// A command-line tool or a settings editor that has to say "these two options can't be combined"
/// or "this value is at most 240" used to copy the rule by hand and let it drift. Read
/// ``MosaicConfiguration/constraints`` and ``PreviewConfiguration/constraints`` instead: they list
/// each rule with the configuration keys (the JSON keys of the saved payload) it is about, and
/// the message `validate()` throws. A test runs every listed rule against a configuration that
/// breaks it, so a rule that is listed is enforced.
///
/// The list covers the rules that are about the configuration alone. What depends on the source
/// (a grid too fine for the video, a remote source with no output folder) or on the machine
/// (an encoder that is not registered, a missing ffmpeg) is reported by `validate()` and
/// `planOutputs`, not listed here.
public struct ConfigurationConstraint: Codable, Sendable, Hashable, Identifiable {
  /// What kind of rule it is.
  public enum Kind: String, Codable, Sendable, Hashable {
    /// The value of `fields[0]` is within `minimum` and `maximum`.
    case range
    /// The value of `fields[0]` is at most `maximum`.
    case maximum
    /// The options in `fields` can't all be on at once (or set to their non-default value).
    case exclusive
    /// `fields[0]` being set needs `fields[1]` to be set.
    case requires
    /// The value of `fields[0]` that `message` names is not allowed for this configuration type.
    case unsupportedValue
  }

  /// A stable name, `<type>.<rule>`, e.g. `mosaic.reduceSourceReads-useAccurateTimestamps`.
  public let id: String
  public let kind: Kind
  /// The configuration's JSON keys the rule is about. The first one is the one that is wrong
  /// when a ``Kind/range``, ``Kind/maximum`` or ``Kind/requires`` rule is broken.
  public let fields: [String]
  /// The bounds of a ``Kind/range`` or ``Kind/maximum``; `nil` for the others, or when open.
  public let minimum: Double?
  public let maximum: Double?
  /// Whether `minimum` itself is refused (`0 < fps`).
  public let minimumIsExclusive: Bool
  /// What the rule says, the way an error would.
  public let message: String

  init(
    _ id: String, _ kind: Kind, fields: [String], minimum: Double? = nil,
    maximum: Double? = nil, minimumIsExclusive: Bool = false, message: String
  ) {
    self.id = id
    self.kind = kind
    self.fields = fields
    self.minimum = minimum
    self.maximum = maximum
    self.minimumIsExclusive = minimumIsExclusive
    self.message = message
  }
}

extension MosaicConfiguration {
  /// The rules `validate()` enforces on a mosaic configuration (2.4.0). See
  /// ``ConfigurationConstraint``.
  public static let constraints: [ConfigurationConstraint] = [
    .init(
      "mosaic.compressionQuality", .range, fields: ["compressionQuality"], minimum: 0, maximum: 1,
      message: "Compression quality must be finite and between zero and one"),
    .init(
      "mosaic.gifFps", .range, fields: ["gifFps"], minimum: 0, maximum: 240,
      minimumIsExclusive: true,
      message: "Animation frame rate must be between zero (exclusive) and 240"),
    .init(
      "mosaic.reduceSourceReads-useAccurateTimestamps", .exclusive,
      fields: ["reduceSourceReads", "useAccurateTimestamps"],
      message: "reduceSourceReads can't be combined with useAccurateTimestamps"),
    .init(
      "mosaic.scenes-gifMode", .exclusive, fields: ["scenes", "gifMode"],
      message: "scenes can't be combined with an animated export (gifMode)"),
    .init(
      "mosaic.scenes.minimumShotDuration", .range, fields: ["scenes"], minimum: 0.1, maximum: 10,
      message: "scenes.minimumShotDuration must be finite and between 0.1 and 10 seconds"),
    .init(
      "mosaic.fullPathInName-mirrorSourceTree", .exclusive,
      fields: ["fullPathInName", "mirrorSourceTree"],
      message: "fullPathInName and mirrorSourceTree both carry the source's folders: use one"),
    .init(
      "mosaic.animationLoopCount", .range, fields: ["animationLoopCount"], minimum: 0,
      maximum: Double(UInt16.max), message: "animationLoopCount must be between 0 and 65535"),
    .init(
      "mosaic.outputFolderLayout-template", .requires,
      fields: ["outputFolderLayout", "outputDirectoryTemplate"],
      message: "outputFolderLayout is template but outputDirectoryTemplate is not set"),
    .init(
      "mosaic.skipIfUnchanged-writeManifest", .requires,
      fields: ["existingOutputPolicy", "writeManifest"],
      message: "The skipIfUnchanged policy compares manifests: set writeManifest"),
    .init(
      "mosaic.minimumFreeSpace", .range, fields: ["minimumFreeSpace"], minimum: 0,
      message: "minimumFreeSpace must not be negative"),
    .init(
      "mosaic.staleStagingMaxAge", .range, fields: ["staleStagingMaxAge"], minimum: 0,
      message: "staleStagingMaxAge must be finite and not negative"),
    .init(
      "mosaic.grid.cells", .maximum, fields: ["layout"],
      maximum: Double(GridSpecification.maximumCellCount),
      message: "A grid may have at most \(GridSpecification.maximumCellCount) cells"),
    .init(
      "mosaic.grid.aspectTolerance", .range, fields: ["layout"], minimum: 0, maximum: 0.25,
      message: "The grid aspect tolerance must be finite and between 0 and 0.25"),
  ]
}

extension PreviewConfiguration {
  /// The rules `validate()` enforces on a preview configuration (2.4.0). See
  /// ``ConfigurationConstraint``.
  public static let constraints: [ConfigurationConstraint] = [
    .init(
      "preview.targetDuration", .range, fields: ["targetDuration"], minimum: 0,
      minimumIsExclusive: true,
      message: "Target duration must be finite, positive and representable as media time"),
    .init(
      "preview.minimumExtractDuration", .range, fields: ["minimumExtractDuration"], minimum: 0,
      minimumIsExclusive: true, message: "Minimum extract duration must be finite and positive"),
    .init(
      "preview.maximumPlaybackSpeed", .range, fields: ["maximumPlaybackSpeed"], minimum: 1,
      message: "Maximum playback speed must be finite and at least one"),
    .init(
      "preview.compressionQuality", .range, fields: ["compressionQuality"], minimum: 0, maximum: 1,
      message: "Compression quality must be finite and between zero and one"),
    .init(
      "preview.scenes.minimumShotDuration", .range, fields: ["scenes"], minimum: 0.1, maximum: 10,
      message: "scenes.minimumShotDuration must be finite and between 0.1 and 10 seconds"),
    .init(
      "preview.fullPathInName-mirrorSourceTree", .exclusive,
      fields: ["fullPathInName", "mirrorSourceTree"],
      message: "fullPathInName and mirrorSourceTree both carry the source's folders: use one"),
    .init(
      "preview.outputFolderLayout-template", .requires,
      fields: ["outputFolderLayout", "outputDirectoryTemplate"],
      message: "outputFolderLayout is template but outputDirectoryTemplate is not set"),
    .init(
      "preview.skipIfUnchanged-writeManifest", .requires,
      fields: ["existingOutputPolicy", "writeManifest"],
      message: "The skipIfUnchanged policy compares manifests: set writeManifest"),
    .init(
      "preview.minimumFreeSpace", .range, fields: ["minimumFreeSpace"], minimum: 0,
      message: "minimumFreeSpace must not be negative"),
    .init(
      "preview.staleStagingMaxAge", .range, fields: ["staleStagingMaxAge"], minimum: 0,
      message: "staleStagingMaxAge must be finite and not negative"),
    .init(
      "preview.passthrough-showTimestampOverlay", .exclusive,
      fields: ["exportPresetName", "showTimestampOverlay"],
      message: "Passthrough export cannot render timestamp overlays"),
    .init(
      "preview.configurationSubfolder", .unsupportedValue, fields: ["outputFolderLayout"],
      message: "A preview has no configuration subfolder: use automatic, baseFolder or template"),
    .init(
      "preview.ffmpeg.crf", .range, fields: ["ffmpegEncodingOptions"], minimum: 0, maximum: 51,
      message: "FFmpeg CRF must be between zero and 51 (macOS only)"),
    .init(
      "preview.ffmpeg-showTimestampOverlay", .exclusive,
      fields: ["exportMode", "showTimestampOverlay"],
      message: "Timestamp overlays are not supported by the FFmpeg exporter (macOS only)"),
  ]
}
