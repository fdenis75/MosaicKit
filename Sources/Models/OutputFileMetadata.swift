import Foundation

/// One thing ``OutputFileMetadata`` can put on an output file.
public enum OutputMetadataKind: String, Codable, Sendable, CaseIterable, Hashable {
  /// The file's creation and modification dates are the source video's.
  case sourceDates
  /// The source's name and the tool (`MosaicKit <version>`) are written inside the file (EXIF,
  /// XMP, or the movie's metadata atoms).
  case sourceInfo
  /// Finder tags (macOS).
  case finderTags
}

/// Metadata an output file carries (2.5.0, I-81). Everything is off by default: an output is
/// exactly what it was before.
///
/// It applies to the mosaic, the animation and the preview, not to the manifest or the scene
/// sidecar. ``OutputPlanEntry`` lists, per output, what will be applied
/// (``PlannedOutput/metadata``) and warns about what can't (``OutputWarning``), and the manifest
/// records what was (`OutputManifest.Output.metadata`).
///
/// Dates and Finder tags are set on the file after it is published. A skipped output (it already
/// existed) is left as it is.
public struct OutputFileMetadata: Codable, Sendable, Hashable {
  /// Give the output the source video's creation and modification dates, so a library sorts
  /// mosaics and previews by when the video was shot. A remote source has none: the dates are
  /// not copied and the plan warns (``OutputWarning/sourceDatesUnavailable``).
  public var copySourceDates: Bool

  /// Write the source's file name and `MosaicKit <version>` inside the file:
  /// - still images (HEIC, JPEG, PNG): XMP (`xmp:CreatorTool`, `dc:source`) and the TIFF
  ///   `Software` tag;
  /// - a GIF animation: XMP on its first frame;
  /// - preview movies (`.native`, `.sjs` and `.ffmpeg` export): the movie's software and description
  ///   metadata.
  ///
  /// A WebP mosaic, a HEICS animation and an animated WebP have nowhere to put it (the WebP
  /// encoder is injected and writes pixels only): they are left as they are and the plan warns
  /// (``OutputWarning/sourceInfoNotEmbedded(format:)``).
  public var embedSourceInfo: Bool

  /// With ``embedSourceInfo``, write the source's full path (or URL) instead of its file name.
  /// Off by default: a shared mosaic should not tell where the video lives. Has no effect alone.
  public var includeSourcePath: Bool

  /// Finder tag names to put on the output (macOS; ignored elsewhere, where the plan warns:
  /// ``OutputWarning/finderTagsUnavailable``). An empty list tags nothing.
  public var finderTags: [String]

  public init(
    copySourceDates: Bool = false, embedSourceInfo: Bool = false, includeSourcePath: Bool = false,
    finderTags: [String] = []
  ) {
    self.copySourceDates = copySourceDates
    self.embedSourceInfo = embedSourceInfo
    self.includeSourcePath = includeSourcePath
    self.finderTags = finderTags
  }

  /// Nothing applied: the default.
  public static let none = OutputFileMetadata()

  /// Whether nothing is asked for.
  public var isEmpty: Bool {
    !copySourceDates && !embedSourceInfo && finderTags.isEmpty
  }

  private enum CodingKeys: String, CodingKey {
    case copySourceDates, embedSourceInfo, includeSourcePath, finderTags
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    copySourceDates = try container.decodeIfPresent(Bool.self, forKey: .copySourceDates) ?? false
    embedSourceInfo = try container.decodeIfPresent(Bool.self, forKey: .embedSourceInfo) ?? false
    includeSourcePath =
      try container.decodeIfPresent(Bool.self, forKey: .includeSourcePath) ?? false
    finderTags = try container.decodeIfPresent([String].self, forKey: .finderTags) ?? []
  }
}
