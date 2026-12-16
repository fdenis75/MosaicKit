import Foundation

/// A problem with an output path that is not an error: the output is still written, but where or
/// how the caller probably did not mean. ``MosaicConfiguration/planOutputs(for:runDate:)`` and
/// ``PreviewConfiguration/planOutputs(for:runDate:)`` report them before anything runs.
public enum OutputWarning: Sendable, Hashable, CustomStringConvertible {
  /// `outputDirectoryTemplate` starts with `/`, so it replaces the output folder instead of
  /// going under it (I-63). The associated value is the resolved folder.
  case absoluteDirectoryTemplate(String)
  /// The file name's own extension isn't the format's, so the format's was added after it (I-64):
  /// `clip.2020` becomes `clip.2020.heic`, `x.jpg` for a HEIC mosaic becomes `x.jpg.heic`.
  case extensionCorrected(literal: String, appended: String)
  /// A folder or file name segment is `..`: the output leaves the folder the template names.
  case parentDirectorySegment
  /// A folder or file name is over 255 UTF-8 bytes, which APFS and most volumes refuse.
  case nameTooLong(name: String, bytes: Int)
  /// `outputDirectoryTemplate` is set but the folder rule doesn't use it (`createOutputSubdirectory`
  /// is off, or `outputFolderLayout` is `baseFolder` or `configurationSubfolder`), so it has no
  /// effect. Before 2.4.0 this was silent. The associated value says why.
  case directoryTemplateIgnored(reason: String)
  /// `mirrorSourceTree` is on but the video has no folder below a source root: no `sourceRoot`
  /// is set or recorded, the source is remote, or it is outside the root. The tree is not mirrored.
  case sourceRootUnavailable
  /// The folder, or the nearest existing folder that would hold it, can't be written to (2.5.0,
  /// I-80). The generation would fail with ``MosaicError/outputNotWritable(_:)``.
  case folderNotWritable(URL)
  /// The volume has less free space than ``MosaicConfiguration/minimumFreeSpace`` (or a preview's
  /// default) asks for (2.5.0, I-80). Both figures are in bytes.
  case lowFreeSpace(folder: URL, availableBytes: Int64, requiredBytes: Int64)
  /// ``OutputFileMetadata/copySourceDates`` is on but the source is remote: it has no dates, so
  /// the output keeps its own (2.5.0, I-81).
  case sourceDatesUnavailable
  /// ``OutputFileMetadata/embedSourceInfo`` is on but the output's format has nowhere to put it
  /// (WebP, HEICS animation): the file is left as it is (2.5.0, I-81).
  case sourceInfoNotEmbedded(format: String)
  /// ``OutputFileMetadata/finderTags`` is set but Finder tags exist on macOS only (2.5.0, I-81).
  case finderTagsUnavailable

  public var description: String {
    switch self {
    case .absoluteDirectoryTemplate(let folder):
      return "The folder template is absolute: outputs go to \(folder), not under the output folder"
    case .extensionCorrected(let literal, let appended):
      return
        "The file name ends in .\(literal), not the format's .\(appended): .\(appended) was added"
    case .parentDirectorySegment:
      return "A path segment is '..': the output leaves the folder the template names"
    case .nameTooLong(let name, let bytes):
      return "\"\(name)\" is \(bytes) bytes long; file names are limited to 255"
    case .directoryTemplateIgnored(let reason):
      return "outputDirectoryTemplate has no effect: \(reason)"
    case .sourceRootUnavailable:
      return
        "mirrorSourceTree needs the video to be inside a source root (sourceRoot, or the folder a scan started from)"
    case .folderNotWritable(let folder):
      return "The output folder \(folder.path) is not writable"
    case .lowFreeSpace(let folder, let available, let required):
      return
        "\(folder.path) has \(available / 1_048_576) MB free; \(required / 1_048_576) MB are required"
    case .sourceDatesUnavailable:
      return "The source is remote and has no dates to copy: the output keeps its own"
    case .sourceInfoNotEmbedded(let format):
      return "A \(format) file cannot carry the source's name and the tool: nothing is embedded"
    case .finderTagsUnavailable:
      return "Finder tags exist on macOS only: the output is not tagged"
    }
  }
}

/// What a generation will do with one output file, from what is on disk now.
public enum PlannedOutputState: String, Codable, Sendable, CaseIterable, Hashable {
  /// Nothing is there: the file will be written.
  case willGenerate
  /// A file is already there and ``ExistingOutputPolicy/skip`` leaves it. The planned URL is
  /// that file, which can be an earlier run's (another timestamp in its name).
  case willSkip
  /// A file is there and ``ExistingOutputPolicy/overwrite`` replaces it.
  case willOverwrite
  /// A file is there and ``ExistingOutputPolicy/uniqueSuffix`` writes under the next free name.
  /// The planned URL is that name.
  case willRename
  /// A file is there and ``ExistingOutputPolicy/fail`` stops with ``MosaicError/fileExists(_:)``.
  case willFail
}

/// One file a generation writes (or leaves) for one video.
public struct PlannedOutput: Sendable, Hashable {
  /// What the file is.
  public enum Role: String, Codable, Sendable, CaseIterable, Hashable {
    /// The mosaic image.
    case mosaic
    /// The animated image (GIF, HEICS, WebP): next to the mosaic, or the only output with
    /// ``GifCreationMode/gifOnly``.
    case animation
    /// The preview video.
    case preview
    /// The `<output>.scenes.json` that scene-aware sampling writes beside an output.
    case sceneSidecar
    /// The `<output>.mosaickit.json` manifest of ``MosaicConfiguration/writeManifest`` (2.4.0).
    case manifest
  }

  public let role: Role
  /// The exact file the output ends up at, or already is: the requested path for
  /// ``PlannedOutputState/willGenerate`` and ``PlannedOutputState/willOverwrite``, the suffixed
  /// one for ``PlannedOutputState/willRename``, the earlier file for ``PlannedOutputState/willSkip``.
  public let url: URL
  /// What the generation does with it, from what is on disk now.
  public let state: PlannedOutputState
  /// The path the name resolves to before the policy looks at the disk. It differs from ``url``
  /// when an earlier run's file is skipped or a suffix is added.
  public let requestedURL: URL
  /// The file that is already there: the one skipped, replaced or avoided.
  public let existingURL: URL?
  /// What ``OutputFileMetadata`` will apply to this file (2.5.0, I-81); empty for a skipped file,
  /// a manifest and a sidecar, and when nothing is asked for.
  public let metadata: [OutputMetadataKind]
}

/// What a generation plans for one video: its folder, its files and what it noticed.
public struct OutputPlanEntry: Sendable {
  public let video: VideoInput
  /// The folder the files go in (the requested one: a skipped earlier file can sit in the same folder only).
  public let directory: URL
  /// The files, the main one first, then the animation, the scene sidecar and the manifest when there are any.
  public let outputs: [PlannedOutput]
  /// Paths that are probably not what was meant: see ``OutputWarning``.
  public let warnings: [OutputWarning]

  /// The mosaic, the preview, or the animation of ``GifCreationMode/gifOnly``.
  public var primary: PlannedOutput { outputs[0] }

  /// The planned output with `role`, if the plan has one.
  public func output(_ role: PlannedOutput.Role) -> PlannedOutput? {
    outputs.first { $0.role == role }
  }
}

/// Entries of a plan that would claim the same file.
///
/// Two videos with the same name and no folder of their own (a shared output folder over a
/// recursive scan) give one path: with ``ExistingOutputPolicy/skip`` the second would be handed
/// the first's file, with ``ExistingOutputPolicy/overwrite`` it would replace it. The batch
/// coordinators run the first and fail the others with ``MosaicError/outputCollision(_:firstSource:)``.
/// ``ExistingOutputPolicy/uniqueSuffix`` resolves these by renaming, so they are not listed then.
/// Paths are compared case-insensitively, as on a default macOS volume.
public struct OutputCollision: Sendable, Hashable {
  /// The path they share, as the first of them requests it.
  public let url: URL
  /// The positions in ``OutputPlan/entries``, in plan order; at least two.
  public let entryIndexes: [Int]
}

/// Where a batch's files will go, and what will happen to each, before anything runs.
///
/// Built by ``MosaicConfiguration/planOutputs(for:runDate:)`` and
/// ``PreviewConfiguration/planOutputs(for:runDate:)`` with the code the generators run, so the
/// URLs are the ones the generation writes (unless a file appears or disappears in between).
public struct OutputPlan: Sendable {
  /// Which generator the plan is for.
  public enum Kind: String, Codable, Sendable, Hashable {
    case mosaic
    case preview
  }

  public let kind: Kind
  /// The batch date that `{date}`, `{time}` and the default names' timestamp read.
  public let runDate: Date
  public let existingOutputPolicy: ExistingOutputPolicy
  /// One per video, in the order given.
  public let entries: [OutputPlanEntry]
  /// Videos that would claim one file. Empty with ``ExistingOutputPolicy/uniqueSuffix``.
  public let collisions: [OutputCollision]

  /// The entry of `video`, matched by ``VideoInput/id``.
  public func entry(for video: VideoInput) -> OutputPlanEntry? {
    entries.first { $0.video.id == video.id }
  }

  /// Every warning of every entry.
  public var warnings: [OutputWarning] {
    var all: [OutputWarning] = []
    for warning in entries.flatMap(\.warnings) where !all.contains(warning) { all.append(warning) }
    return all
  }
}
