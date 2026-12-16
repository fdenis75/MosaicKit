import AVFoundation
import Foundation
import ImageIO
import OSLog

/// What ``OutputFileMetadata/embedSourceInfo`` writes inside a file: where it came from, and
/// what made it (2.5.0, I-81).
internal struct SourceStamp: Sendable, Equatable {
  /// The source's file name, or its full path (or URL) with ``OutputFileMetadata/includeSourcePath``.
  let source: String
  /// `MosaicKit <version>`.
  let tool: String

  /// `nil` unless the metadata asks for the stamp.
  init?(video: VideoInput, metadata: OutputFileMetadata) {
    guard metadata.embedSourceInfo else { return nil }
    if metadata.includeSourcePath {
      source = video.url.isFileURL ? video.url.path : video.url.absoluteString
    } else {
      source = video.url.isFileURL ? video.url.lastPathComponent : video.outputBaseName
    }
    tool = "MosaicKit \(MosaicKitInfo.version)"
  }

  // MARK: Images

  /// XMP: `xmp:CreatorTool` and `dc:source`. HEIC, JPEG, PNG and GIF carry it.
  func xmp() -> CGImageMetadata {
    let metadata = CGImageMetadataCreateMutable()
    CGImageMetadataSetValueWithPath(metadata, nil, "xmp:CreatorTool" as CFString, tool as CFString)
    CGImageMetadataSetValueWithPath(metadata, nil, "dc:source" as CFString, source as CFString)
    return metadata
  }

  /// The TIFF `Software` tag, merged into the image properties of a still.
  var tiffProperties: [String: Any] {
    [kCGImagePropertyTIFFDictionary as String: [kCGImagePropertyTIFFSoftware as String: tool]]
  }

  // MARK: Movies

  /// The movie's software item and a description (`Source: <name>`; MP4 drops the common `source` item) for an export session.
  func movieMetadata() -> [AVMetadataItem] {
    func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
      let item = AVMutableMetadataItem()
      item.identifier = identifier
      item.value = value as NSString
      item.dataType = kCMMetadataBaseDataType_UTF8 as String
      item.extendedLanguageTag = "und"
      return item
    }
    return [
      item(.commonIdentifierSoftware, tool),
      item(.commonIdentifierDescription, "Source: \(source)"),
    ]
  }

  /// `-metadata` arguments for ffmpeg: the container's `comment` carries both facts (ffmpeg
  /// writes its own `encoder` tag).
  var ffmpegArguments: [String] {
    ["-metadata", "comment=\(source) · \(tool)"]
  }
}

extension OutputFileMetadata {
  /// What an output is, for deciding what can be written in it.
  enum Target: Sendable, Equatable {
    case still(OutputFormat)
    case animation(AnimatedFormat)
    case preview
    /// A manifest, a sidecar: nothing is applied.
    case none
  }

  /// Whether the file can carry the stamp inside.
  static func canEmbed(in target: Target) -> Bool {
    switch target {
    case .still(let format): return format != .webp
    case .animation(let format): return format == .gif
    case .preview: return true
    case .none: return false
    }
  }

  private static func formatName(_ target: Target) -> String {
    switch target {
    case .still(let format): return format.rawValue
    case .animation(let format): return format.rawValue
    case .preview: return "preview"
    case .none: return "none"
    }
  }

  /// What will be applied to an output of `target` made from `video`, and what was asked for but
  /// can't be. `kinds` follows the order of ``OutputMetadataKind/allCases``.
  func plan(for target: Target, video: VideoInput) -> (
    kinds: [OutputMetadataKind], warnings: [OutputWarning]
  ) {
    guard target != .none, !isEmpty else { return ([], []) }
    var kinds: [OutputMetadataKind] = []
    var warnings: [OutputWarning] = []
    if copySourceDates {
      if video.url.isFileURL {
        kinds.append(.sourceDates)
      } else {
        warnings.append(.sourceDatesUnavailable)
      }
    }
    if embedSourceInfo {
      if Self.canEmbed(in: target) {
        kinds.append(.sourceInfo)
      } else {
        warnings.append(.sourceInfoNotEmbedded(format: Self.formatName(target)))
      }
    }
    if !finderTags.isEmpty {
      #if os(macOS)
        kinds.append(.finderTags)
      #else
        warnings.append(.finderTagsUnavailable)
      #endif
    }
    return (kinds, warnings)
  }

  private static let logger = Logger(subsystem: "com.mosaicKit", category: "file-metadata")

  /// Sets the source's dates and the Finder tags on the published `output`, and returns what it
  /// applied together with `embedded` (what the encoder already wrote inside). A failure is
  /// logged and swallowed: metadata never fails a generation.
  @discardableResult
  func finish(
    output: URL, video: VideoInput, target: Target, embedded: Bool
  ) -> [OutputMetadataKind] {
    guard target != .none, !isEmpty else { return [] }
    var applied: [OutputMetadataKind] = []
    if copySourceDates, video.url.isFileURL,
      let attributes = try? FileManager.default.attributesOfItem(atPath: video.url.path)
    {
      var dates: [FileAttributeKey: Any] = [:]
      if let created = attributes[.creationDate] { dates[.creationDate] = created }
      if let modified = attributes[.modificationDate] { dates[.modificationDate] = modified }
      do {
        try FileManager.default.setAttributes(dates, ofItemAtPath: output.path)
        applied.append(.sourceDates)
      } catch {
        Self.logger.error(
          "Could not copy the source's dates to \(output.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)"
        )
      }
    }
    if embedded { applied.append(.sourceInfo) }
    #if os(macOS)
      if !finderTags.isEmpty {
        do {
          var values = URLResourceValues()
          values.tagNames = finderTags
          var url = output
          try url.setResourceValues(values)
          applied.append(.finderTags)
        } catch {
          Self.logger.error(
            "Could not set Finder tags on \(output.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)"
          )
        }
      }
    #endif
    return OutputMetadataKind.allCases.filter(applied.contains)
  }
}

/// A file a run published, with what ``OutputFileMetadata`` did to it. What a manifest lists.
internal struct PublishedOutput: Sendable {
  let role: PlannedOutput.Role
  let url: URL
  var metadata: [OutputMetadataKind] = []
}

extension MosaicConfiguration {
  /// The stamp to write inside an output of `target`, when it is asked for and the format takes it.
  func sourceStamp(for video: VideoInput, target: OutputFileMetadata.Target) -> SourceStamp? {
    guard OutputFileMetadata.canEmbed(in: target) else { return nil }
    return SourceStamp(video: video, metadata: fileMetadata)
  }

  /// Sets the source's dates and the Finder tags on a published mosaic or animation, and returns
  /// what the file now carries (2.5.0, I-81).
  @concurrent
  func finishOutput(
    _ url: URL, role: PlannedOutput.Role, video: VideoInput
  ) async -> PublishedOutput {
    let target: OutputFileMetadata.Target
    switch role {
    case .mosaic: target = .still(format)
    case .animation: target = .animation(animatedFormat)
    default: target = .none
    }
    let embedded = fileMetadata.embedSourceInfo && OutputFileMetadata.canEmbed(in: target)
    return PublishedOutput(
      role: role, url: url,
      metadata: fileMetadata.finish(output: url, video: video, target: target, embedded: embedded))
  }
}

extension PreviewConfiguration {
  /// The stamp to write inside the preview movie, when it is asked for.
  func sourceStamp(for video: VideoInput) -> SourceStamp? {
    SourceStamp(video: video, metadata: fileMetadata)
  }

  /// Sets the source's dates and the Finder tags on a published preview.
  @concurrent
  func finishOutput(_ url: URL, video: VideoInput) async -> PublishedOutput {
    PublishedOutput(
      role: .preview, url: url,
      metadata: fileMetadata.finish(
        output: url, video: video, target: .preview, embedded: fileMetadata.embedSourceInfo))
  }
}
