import Foundation
import AVFoundation
import OSLog
import SJSAssetExportSession

/// Selects which encoding engine to use when generating a preview video.
public enum PreviewExportMode: String, Codable, Sendable, Hashable {
  /// Apple's `AVAssetExportSession` with a preset-based quality selector.
  case native
  /// `SJSAssetExportSession` with fine-grained codec and bitrate control.
  case sjs
  /// Passthrough export to a temp file followed by FFmpeg transcoding.
  /// Requires `PreviewConfiguration.ffmpegBinaryPath` to be set.
  case ffmpeg

  public var displayString: String {
    switch self {
    case .native:
      return "Apple Native"
    case .sjs:
      return "Custom AvFoundation Export"
    case .ffmpeg:
      return "FFmpeg"
    }
  }
}

/// Configuration for video preview generation
// @available(macOS 26, iOS 26, *)
public struct PreviewConfiguration: Codable, Sendable, Hashable {

  private static let logger = Logger(subsystem: "com.mosaicKit", category: "PreviewConfiguration")

  // MARK: - Properties

  /// Target duration for the preview video (in seconds)
  public var targetDuration: TimeInterval

  /// Minimum duration for each extract (in seconds).
  ///
  /// Set to `nil` to disable minimum extract duration adjustment.
  public var minimumExtractDuration: TimeInterval?

  /// Maximum playback speed multiplier.
  ///
  /// Set to `nil` to allow the calculated playback speed without an upper cap.
  public var maximumPlaybackSpeed: Double?

  /// Density level determining the number of extracts
  public var density: DensityConfig

  /// Output video format
  public var format: VideoFormat

  /// Whether to include audio in the preview
  public var includeAudio: Bool

  /// Output directory (if nil, uses video's parent directory)
  public var outputDirectory: URL?

  /// Whether to include full path in the output filename
  public var fullPathInName: Bool

  /// Compression quality (0.0 - 1.0, where 1.0 is highest quality).
  /// Used by the SJSAssetExportSession export path to determine codec and bitrate,
  /// and by the native export path for quality-based preset selection via ``VideoFormat/exportPreset(quality:)``.
  public var compressionQuality: Double

  /// Selects the encoding engine. Replaces the deprecated ``useNativeExport`` flag.
  ///
  /// - `.native` — `AVAssetExportSession` with preset-based quality control.
  /// - `.sjs` — `SJSAssetExportSession` with fine-grained codec / bitrate control.
  /// - `.ffmpeg` — passthrough export to a temp file, then FFmpeg transcode to the
  ///   final destination. Requires ``ffmpegBinaryPath`` and is macOS-only.
  public var exportMode: PreviewExportMode

  /// Absolute path to the `ffmpeg` binary.
  /// Required (and validated before composition starts) when ``exportMode`` is `.ffmpeg`.
  public var ffmpegBinaryPath: String?

  /// Directory used for the intermediate passthrough file during the FFmpeg pipeline.
  /// When `nil`, a unique subdirectory under `FileManager.default.temporaryDirectory` is
  /// created automatically and deleted after encoding completes.
  public var ffmpegTempFolder: URL?

  /// Encoding options forwarded to the FFmpeg process.
  /// When `nil`, options are derived from ``compressionQuality`` via
  /// ``FFmpegEncodingOptions/from(quality:format:)``.
  public var ffmpegEncodingOptions: FFmpegEncodingOptions?

  /// Deprecated. Use ``exportMode`` instead.
  ///
  /// Reading returns `true` when `exportMode == .native`.
  /// Writing maps `true → .native` and `false → .sjs`.
  @available(*, deprecated, renamed: "exportMode")
  public var useNativeExport: Bool {
    get { exportMode == .native }
    set { exportMode = newValue ? .native : .sjs }
  }

  /// The AVAssetExportSession preset to use when ``exportMode`` is `.native`.
  /// If nil, a preset is automatically selected based on ``compressionQuality`` via ``VideoFormat/exportPreset(quality:)``.
  /// Common presets: AVAssetExportPresetHighestQuality, AVAssetExportPresetHEVC1920x1080,
  /// AVAssetExportPreset1920x1080, AVAssetExportPresetMediumQuality, etc.
  public var exportPresetName: nativeExportPreset?

  /// The SJSAssetExportSession preset to use when ``exportMode`` is `.sjs`.
  public var sJSExportPresetName: SjSExportPreset?

  /// What to do when the output file already exists (2.3.0). The default, ``ExistingOutputPolicy/skip``,
  /// returns the existing file without decoding anything; ``ExistingOutputPolicy/overwrite``
  /// replaces it, ``ExistingOutputPolicy/uniqueSuffix`` writes beside it and
  /// ``ExistingOutputPolicy/fail`` throws ``MosaicError/fileExists(_:)``.
  ///
  /// With the default file name (which holds the run's timestamp), `skip` and `fail` look for an
  /// earlier run's `<name>_preview_<timestamp>.<ext>` in the folder, not for the exact name. A
  /// preview's folder and name carry nothing of its settings, so an earlier preview of the same
  /// video counts as done whatever its duration or format; a `filenameTemplate` with
  /// `{duration}`, `{density}` and the like tells them apart.
  public var existingOutputPolicy: ExistingOutputPolicy = .skip

  /// Whether to overwrite existing output files: `existingOutputPolicy == .overwrite`.
  ///
  /// Kept for existing callers and for the saved key. Setting it `true` selects
  /// ``ExistingOutputPolicy/overwrite``; setting it `false` selects ``ExistingOutputPolicy/skip``
  /// unless the policy is `uniqueSuffix` or `fail`, which it leaves alone.
  public var overwrite: Bool {
    get { existingOutputPolicy == .overwrite }
    set {
      if newValue {
        existingOutputPolicy = .overwrite
      } else if existingOutputPolicy == .overwrite {
        existingOutputPolicy = .skip
      }
    }
  }

  /// When `false`, all `AppLifecycleMonitor.shared.waitUntilForeground()` calls
  /// are skipped. Set to `false` for daemons, XPC services, or CLI tools where
  /// the application lifecycle never transitions — the foreground wait would
  /// otherwise block indefinitely. Default is `true`.
  public var enableAppLifecycleMonitor: Bool = true

  /// When `false`, stall errors are propagated immediately without retrying.
  /// When `true` (default), the coordinator retries up to 3 times, waiting for
  /// the app to foreground between attempts.
  public var enableExportRetry: Bool = true

  /// Whether to burn in a small timestamp pill over each extract showing its source
  /// timecode (e.g. `"12:34"`).
  ///
  /// Default is `false`. Implemented via `AVVideoCompositionCoreAnimationTool`, which is
  /// only honoured by ``PreviewExportMode/native`` and ``PreviewExportMode/sjs`` — both
  /// apply the generated `AVVideoComposition` during export. ``PreviewExportMode/ffmpeg``
  /// uses a passthrough export that does not apply the video composition, so this setting
  /// has no effect when `exportMode == .ffmpeg`.
  public var showTimestampOverlay: Bool = false

  /// Whether an interrupted `.native` export can continue where it stopped (macOS and
  /// iOS 27; ignored earlier).
  ///
  /// Default is `false`. Applies only when the extracts play at normal speed and the preset
  /// is not passthrough; otherwise the export runs as usual. A resumable export writes its
  /// data twice, is not parallelized on macOS, and keeps a checkpoint after a cancel: see
  /// ``ResumablePreviewExports``.
  public var enableResumableExport: Bool = false

  /// Where checkpoints are kept; ``ResumablePreviewExports/defaultDirectory`` when `nil`.
  public var resumableExportDirectory: URL?

  /// Optional token-based template controlling the output directory layout.
  ///
  /// When `nil` (default), the legacy `{root}` layout is used.
  /// When set, the template is resolved against the tokens listed in
  /// ``directoryTemplateTokens``: `{root}`, `{duration}`, `{density}`, `{format}`,
  /// `{exportMode}`, `{date}`, `{time}` (the batch's run date and time, as in the file name).
  /// Empty tokens are skipped; unknown tokens are left as-is. A template that starts with `/`
  /// and has no `{root}` is absolute: it replaces `outputDirectory` (2.3.0, I-63).
  public var outputDirectoryTemplate: String? = nil

  /// Optional token-based template controlling the output filename.
  ///
  /// When `nil` (default), the legacy filename layout is used. When set, the
  /// template is resolved against the tokens listed in ``filenameTemplateTokens``:
  /// `{name}`, `{ext}`, `{duration}`, `{density}`, `{format}`, `{exportMode}`, `{audio}`,
  /// `{scenes}` (`scenes` or `noscenes`), `{date}`, `{time}` (`HH-mm-ss`,
  /// opt-in run timestamp; the default name has none). The template
  /// must end with `{ext}` or a literal extension; if no extension is
  /// present, `.{ext}` is appended automatically.
  public var filenameTemplate: String? = nil

  /// The folder a scan started from; the output tree is relative to it (2.4.0). See
  /// ``MosaicConfiguration/sourceRoot``.
  public var sourceRoot: URL? = nil

  /// Whether to copy the source's folder tree, relative to ``sourceRoot``, below the output
  /// folder (2.4.0). See ``MosaicConfiguration/mirrorSourceTree``. Can't be combined with
  /// ``fullPathInName``.
  public var mirrorSourceTree: Bool = false

  /// Where the output folder comes from (2.4.0). A preview has no configuration subfolder:
  /// ``OutputFolderLayout/configurationSubfolder`` is rejected by `validate()`.
  public var outputFolderLayout: OutputFolderLayout = .automatic

  /// How names taken from the source are made safe (2.4.0). The preview default,
  /// ``NameSanitization/strict``, is the behavior of every earlier version.
  public var nameSanitization: NameSanitization = .strict

  /// Whether to write `<output>.mosaickit.json` next to the preview (2.4.0). See
  /// ``MosaicConfiguration/writeManifest``. Off by default.
  public var writeManifest: Bool = false

  /// How old a hidden `.mosaickit-*` staging file must be before a batch deletes it (2.5.0, I-79):
  /// the coordinator batch methods sweep the folders they write to, and the local staging folder,
  /// before they start. Seconds since the file was last modified; never less than
  /// ``OutputMaintenance/minimumStagingAge``, and never a file a run of this process holds. `nil`
  /// turns the automatic sweep off. Default 24 hours. See ``OutputMaintenance``.
  public var staleStagingMaxAge: TimeInterval? = OutputMaintenance.defaultStagingAge

  /// Free bytes the output volume must have before a preview starts (2.5.0, I-80); also the
  /// room the ffmpeg temporary folder needs. `nil` means 500 MB, the figure the ffmpeg path
  /// always used; `0` turns the free-space check off. A folder that is not writable fails with
  /// ``PreviewError/outputNotWritable(_:)``, a volume with less room with
  /// ``PreviewError/insufficientDiskSpace(_:availableBytes:requiredBytes:)``;
  /// ``planOutputs(for:runDate:)`` reports the same as warnings.
  public var minimumFreeSpace: Int64?

  /// Metadata the output files carry: the source's dates, the source's name and the tool inside
  /// the file, Finder tags (2.5.0, I-81). Everything is off by default. See ``OutputFileMetadata``.
  public var fileMetadata: OutputFileMetadata = .none

  /// Publish into an iCloud Drive or File Provider (`~/Library/CloudStorage`) folder through
  /// `NSFileCoordinator` (2.5.0, I-4; opt-in since 2.5.1, I-83). **Off by default**: this path was not measured on a real
  /// iCloud volume (open question Q14), so such folders are published as in 2.4 (staged in the
  /// folder, then renamed) until it is. Turn it on to try it; ignored for every other volume.
  public var coordinatedPublication: Bool = false

  /// The output folder with a security-scoped bookmark (2.5.0, I-82). When set it replaces
  /// `outputDirectory`. See ``OutputLocation``.
  public var outputLocation: OutputLocation? = nil

  /// The ffmpeg working folder with a security-scoped bookmark (2.5.0, I-82). When set it
  /// replaces `ffmpegTempFolder`.
  public var ffmpegTempLocation: OutputLocation? = nil

  /// Scene-aware sampling: where the extracts come from. Off by default; off changes no output.
  /// The default file name is the same either way; `{scenes}` in `filenameTemplate` resolves to
  /// `scenes` or `noscenes`.
  public var scenes: SceneOptions = .off

  /// Backing store for `exportMaxResolution`.
  ///
  /// Stored as a raw `String?` so `PreviewConfiguration` remains fully `Codable`
  /// on macOS 15+ even though `ExportMaxResolution` itself requires macOS 26+.
  /// Defaults to `"1080p"` (mirrors `ExportMaxResolution._1080p`; decision D3, I-13).
  private var _exportMaxResolutionRaw: String? = Self.defaultExportMaxResolutionRaw

  /// The default maximum export resolution, as `ExportMaxResolution._1080p.rawValue`. Used by
  /// the property default, the macOS 26 initializer and the decoder.
  private static let defaultExportMaxResolutionRaw = "1080p"

  /// Internal accessor for the raw resolution value, used by the video-generation
  /// pipeline to pass the preference through without requiring an `#available` context.
  var exportMaxResolutionRaw: String? { _exportMaxResolutionRaw }

  /// The batch's start time: gives every file of a batch the same default-name timestamp. Set
  /// once by the generator or coordinator; not persisted. `nil`: each generation uses its own start.
  internal var runDate: Date?

  /// The rank of each source in the batch, for `{index}`. Not persisted.
  internal var batchRanks: BatchRanks?

  /// A copy with ``runDate`` set to now, unless a batch already set it.
  internal func withRunDate() -> PreviewConfiguration {
    var copy = self
    copy.runDate = runDate ?? Date()
    return copy
  }

  /// A copy that knows the batch's order, so `{index}` reads the same in the plan and in the run.
  /// An order a caller pinned with ``pinnedForBatch(_:runDate:)`` is kept.
  internal func withBatch(_ videos: [VideoInput]) -> PreviewConfiguration {
    guard batchRanks == nil else { return self }
    var copy = self
    copy.batchRanks = BatchRanks(sources: videos.map(\.url))
    return copy
  }

  /// Maximum output resolution for the export. Defaults to 1080p.
  ///
  /// Only effective on macOS 26+ / iOS 26+. The underlying downscaling relies on
  /// `AVVideoComposition.Configuration` and related AVFoundation types introduced
  /// in macOS 26 / iOS 26. On earlier OS versions the value is persisted and
  /// round-trips correctly through `Codable`, but the export uses full source resolution.
  ///
  /// Wrap all read/write access in `if #available(macOS 26, iOS 26, *)`.
  @available(macOS 26, iOS 26, *)
  public var exportMaxResolution: ExportMaxResolution? {
    get { _exportMaxResolutionRaw.flatMap(ExportMaxResolution.init(rawValue:)) }
    set { _exportMaxResolutionRaw = newValue?.rawValue }
  }

  // MARK: - CodingKeys

  private enum CodingKeys: String, CodingKey {
    case targetDuration, minimumExtractDuration, maximumPlaybackSpeed
    case density, format, includeAudio, outputDirectory
    case fullPathInName, compressionQuality
    // exportMode supersedes useNativeExport; both keys are kept for backward compatibility
    case exportMode, useNativeExport
    case exportPresetName, sJSExportPresetName
    /// Encodes/decodes as `"exportMaxResolution"` for backward compatibility
    /// even though the backing stored property is `_exportMaxResolutionRaw`.
    case exportMaxResolution
    case overwrite, outputDirectoryTemplate, filenameTemplate
    case existingOutputPolicy
    case ffmpegBinaryPath, ffmpegTempFolder, ffmpegEncodingOptions
    case enableAppLifecycleMonitor, enableExportRetry
    case showTimestampOverlay
    case enableResumableExport, resumableExportDirectory
    case scenes
    case sourceRoot, mirrorSourceTree, outputFolderLayout, nameSanitization, writeManifest
    case staleStagingMaxAge, minimumFreeSpace, fileMetadata, outputLocation, ffmpegTempLocation,
      coordinatedPublication
  }

  // MARK: - Initialization

  /// Creates a `PreviewConfiguration` for all supported OS versions (macOS 15+).
  ///
  /// To set a maximum export resolution on macOS 26+, assign `exportMaxResolution`
  /// after construction:
  /// ```swift
  /// var config = PreviewConfiguration()
  /// if #available(macOS 26, iOS 26, *) {
  ///     config.exportMaxResolution = ._1080p
  /// }
  /// ```
  public init(
    targetDuration: TimeInterval = 60,
    minimumExtractDuration: TimeInterval? = nil,
    maximumPlaybackSpeed: Double? = nil,
    density: DensityConfig = .m,
    format: VideoFormat = .mp4,
    includeAudio: Bool = true,
    outputDirectory: URL? = nil,
    fullPathInName: Bool = false,
    compressionQuality: Double = 0.8,
    exportMode: PreviewExportMode = .native,
    exportPresetName: nativeExportPreset? = .AVAssetExportPresetHEVC1920x1080,
    sjSExportPresetName: SjSExportPreset? = .hevc,
    ffmpegBinaryPath: String? = nil,
    ffmpegTempFolder: URL? = nil,
    ffmpegEncodingOptions: FFmpegEncodingOptions? = nil,
    enableAppLifecycleMonitor: Bool = true,
    enableExportRetry: Bool = true
  ) {
    self.targetDuration = targetDuration
    self.minimumExtractDuration = minimumExtractDuration
    self.maximumPlaybackSpeed = maximumPlaybackSpeed
    self.density = density
    self.format = format
    self.includeAudio = includeAudio
    self.outputDirectory = outputDirectory
    self.fullPathInName = fullPathInName
    self.compressionQuality = min(max(compressionQuality, 0.0), 1.0)
    self.exportMode = exportMode
    self.exportPresetName = exportPresetName
    self.sJSExportPresetName = sjSExportPresetName ?? .hevc
    self.ffmpegBinaryPath = ffmpegBinaryPath
    self.ffmpegTempFolder = ffmpegTempFolder
    self.ffmpegEncodingOptions = ffmpegEncodingOptions
    self.enableAppLifecycleMonitor = enableAppLifecycleMonitor
    self.enableExportRetry = enableExportRetry
    // _exportMaxResolutionRaw keeps its property default, 1080p.
  }

  /// Deprecated. Choose the export backend using the initializer’s `exportMode` argument.
  @available(*, deprecated, renamed: "init(exportMode:)")
  public init(
    targetDuration: TimeInterval = 60,
    minimumExtractDuration: TimeInterval? = nil,
    maximumPlaybackSpeed: Double? = nil,
    density: DensityConfig = .m,
    format: VideoFormat = .mp4,
    includeAudio: Bool = true,
    outputDirectory: URL? = nil,
    fullPathInName: Bool = false,
    compressionQuality: Double = 0.8,
    useNativeExport: Bool,
    exportPresetName: nativeExportPreset? = .AVAssetExportPresetHEVC1920x1080,
    sjSExportPresetName: SjSExportPreset? = .hevc
  ) {
    self.init(
      targetDuration: targetDuration, minimumExtractDuration: minimumExtractDuration,
      maximumPlaybackSpeed: maximumPlaybackSpeed, density: density, format: format,
      includeAudio: includeAudio, outputDirectory: outputDirectory,
      fullPathInName: fullPathInName, compressionQuality: compressionQuality,
      exportMode: useNativeExport ? .native : .sjs, exportPresetName: exportPresetName,
      sjSExportPresetName: sjSExportPresetName, ffmpegBinaryPath: nil,
      ffmpegTempFolder: nil, ffmpegEncodingOptions: nil,
      enableAppLifecycleMonitor: true, enableExportRetry: true)
  }

  /// Creates a `PreviewConfiguration` with an explicit maximum export resolution.
  ///
  /// Requires macOS 26+ / iOS 26+ because `ExportMaxResolution` relies on
  /// `AVVideoComposition.Configuration` (introduced in macOS 26 / iOS 26).
  @available(macOS 26, iOS 26, *)
  public init(
    targetDuration: TimeInterval = 60,
    minimumExtractDuration: TimeInterval? = nil,
    maximumPlaybackSpeed: Double? = nil,
    density: DensityConfig = .m,
    format: VideoFormat = .mp4,
    includeAudio: Bool = true,
    outputDirectory: URL? = nil,
    fullPathInName: Bool = false,
    compressionQuality: Double = 0.8,
    exportMode: PreviewExportMode = .native,
    exportPresetName: nativeExportPreset? = .AVAssetExportPresetHEVC1920x1080,
    sjSExportPresetName: SjSExportPreset? = .hevc,
    maxResolution: ExportMaxResolution? = ._1080p,
    ffmpegBinaryPath: String? = nil,
    ffmpegTempFolder: URL? = nil,
    ffmpegEncodingOptions: FFmpegEncodingOptions? = nil,
    enableAppLifecycleMonitor: Bool = true,
    enableExportRetry: Bool = true
  ) {
    self.init(
      targetDuration: targetDuration, minimumExtractDuration: minimumExtractDuration,
      maximumPlaybackSpeed: maximumPlaybackSpeed, density: density, format: format,
      includeAudio: includeAudio, outputDirectory: outputDirectory,
      fullPathInName: fullPathInName, compressionQuality: compressionQuality,
      exportMode: exportMode, exportPresetName: exportPresetName,
      sjSExportPresetName: sjSExportPresetName, ffmpegBinaryPath: ffmpegBinaryPath,
      ffmpegTempFolder: ffmpegTempFolder, ffmpegEncodingOptions: ffmpegEncodingOptions,
      enableAppLifecycleMonitor: enableAppLifecycleMonitor, enableExportRetry: enableExportRetry)
    self._exportMaxResolutionRaw = maxResolution?.rawValue ?? Self.defaultExportMaxResolutionRaw
  }

  /// The effective export preset: explicit ``exportPresetName`` if set, otherwise derived from quality.
  public var effectiveExportPreset: String {
    exportPresetName?.rawValue ?? format.exportPreset(quality: compressionQuality)
  }

  /// A mode-agnostic description of the encoding settings this configuration will produce.
  ///
  /// Normalises the settings of ``exportMode`` (`.native`, `.sjs`, `.ffmpeg`) into a single
  /// shared shape — codec, profile/level, resolution, audio — so UI code can present "what
  /// will this export actually produce?" without branching on `exportMode`.
  public var exportDescription: PreviewExportDescription {
    switch exportMode {
    case .native: return .native(config: self)
    case .sjs: return .sjs(config: self)
    case .ffmpeg: return .ffmpeg(config: self)
    }
  }

  // MARK: - Codable

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    targetDuration = try container.decode(TimeInterval.self, forKey: .targetDuration)
    minimumExtractDuration = try container.decodeIfPresent(
      TimeInterval.self, forKey: .minimumExtractDuration)
    maximumPlaybackSpeed = try container.decodeIfPresent(Double.self, forKey: .maximumPlaybackSpeed)
    density = try container.decode(DensityConfig.self, forKey: .density)
    format = try container.decode(VideoFormat.self, forKey: .format)
    includeAudio = try container.decode(Bool.self, forKey: .includeAudio)
    outputDirectory = try container.decodeIfPresent(URL.self, forKey: .outputDirectory)
    fullPathInName = try container.decode(Bool.self, forKey: .fullPathInName)
    compressionQuality = min(
      max(try container.decode(Double.self, forKey: .compressionQuality), 0.0), 1.0)
    // Backward compat: prefer `exportMode`; fall back to mapping the old `useNativeExport` bool
    if let mode = try container.decodeIfPresent(PreviewExportMode.self, forKey: .exportMode) {
      exportMode = mode
    } else {
      let legacy = try container.decodeIfPresent(Bool.self, forKey: .useNativeExport) ?? true
      exportMode = legacy ? .native : .sjs
    }
    exportPresetName = try container.decodeIfPresent(
      nativeExportPreset.self, forKey: .exportPresetName)
    sJSExportPresetName =
      try container.decodeIfPresent(SjSExportPreset.self, forKey: .sJSExportPresetName) ?? .hevc
    // Decoded as String? so this round-trips correctly on all OS versions.
    // ExportMaxResolution itself requires macOS 26+; storing as a raw value keeps
    // PreviewConfiguration Codable on macOS 15+.
    _exportMaxResolutionRaw =
      try container.decodeIfPresent(String.self, forKey: .exportMaxResolution)
      ?? Self.defaultExportMaxResolutionRaw
    // `existingOutputPolicy` (2.3.0) wins when present. A payload from before it has only the
    // `overwrite` flag: `true` is `.overwrite`, anything else `.skip`.
    let savedOverwrite = try container.decodeIfPresent(Bool.self, forKey: .overwrite) ?? false
    existingOutputPolicy =
      try container.decodeIfPresent(ExistingOutputPolicy.self, forKey: .existingOutputPolicy)
      ?? (savedOverwrite ? .overwrite : .skip)
    outputDirectoryTemplate = try container.decodeIfPresent(
      String.self, forKey: .outputDirectoryTemplate)
    filenameTemplate = try container.decodeIfPresent(String.self, forKey: .filenameTemplate)
    ffmpegBinaryPath = try container.decodeIfPresent(String.self, forKey: .ffmpegBinaryPath)
    ffmpegTempFolder = try container.decodeIfPresent(URL.self, forKey: .ffmpegTempFolder)
    ffmpegEncodingOptions = try container.decodeIfPresent(
      FFmpegEncodingOptions.self, forKey: .ffmpegEncodingOptions)
    enableAppLifecycleMonitor =
      try container.decodeIfPresent(Bool.self, forKey: .enableAppLifecycleMonitor) ?? true
    enableExportRetry = try container.decodeIfPresent(Bool.self, forKey: .enableExportRetry) ?? true
    showTimestampOverlay =
      try container.decodeIfPresent(Bool.self, forKey: .showTimestampOverlay) ?? false
    enableResumableExport =
      try container.decodeIfPresent(Bool.self, forKey: .enableResumableExport) ?? false
    resumableExportDirectory = try container.decodeIfPresent(
      URL.self, forKey: .resumableExportDirectory)
    scenes = try container.decodeIfPresent(SceneOptions.self, forKey: .scenes) ?? .off
    // Keys added in 2.4.0.
    sourceRoot = try container.decodeIfPresent(URL.self, forKey: .sourceRoot)
    mirrorSourceTree = try container.decodeIfPresent(Bool.self, forKey: .mirrorSourceTree) ?? false
    outputFolderLayout =
      try container.decodeIfPresent(OutputFolderLayout.self, forKey: .outputFolderLayout)
      ?? .automatic
    nameSanitization =
      try container.decodeIfPresent(NameSanitization.self, forKey: .nameSanitization) ?? .strict
    writeManifest = try container.decodeIfPresent(Bool.self, forKey: .writeManifest) ?? false
    // Keys added in 2.5.0. A saved `null` (sweep off) is told from a missing key (the default).
    staleStagingMaxAge =
      container.contains(.staleStagingMaxAge)
      ? try container.decodeIfPresent(TimeInterval.self, forKey: .staleStagingMaxAge)
      : OutputMaintenance.defaultStagingAge
    minimumFreeSpace = try container.decodeIfPresent(Int64.self, forKey: .minimumFreeSpace)
    fileMetadata =
      try container.decodeIfPresent(OutputFileMetadata.self, forKey: .fileMetadata) ?? .none
    outputLocation = try container.decodeIfPresent(OutputLocation.self, forKey: .outputLocation)
    coordinatedPublication =
      try container.decodeIfPresent(Bool.self, forKey: .coordinatedPublication) ?? false
    ffmpegTempLocation = try container.decodeIfPresent(
      OutputLocation.self, forKey: .ffmpegTempLocation)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(targetDuration, forKey: .targetDuration)
    try container.encode(minimumExtractDuration, forKey: .minimumExtractDuration)
    try container.encode(maximumPlaybackSpeed, forKey: .maximumPlaybackSpeed)
    try container.encode(density, forKey: .density)
    try container.encode(format, forKey: .format)
    try container.encode(includeAudio, forKey: .includeAudio)
    try container.encodeIfPresent(outputDirectory, forKey: .outputDirectory)
    try container.encode(fullPathInName, forKey: .fullPathInName)
    try container.encode(compressionQuality, forKey: .compressionQuality)
    try container.encode(exportMode, forKey: .exportMode)
    try container.encodeIfPresent(exportPresetName, forKey: .exportPresetName)
    try container.encodeIfPresent(sJSExportPresetName, forKey: .sJSExportPresetName)
    try container.encodeIfPresent(_exportMaxResolutionRaw, forKey: .exportMaxResolution)
    try container.encode(overwrite, forKey: .overwrite)
    try container.encode(existingOutputPolicy, forKey: .existingOutputPolicy)
    try container.encodeIfPresent(outputDirectoryTemplate, forKey: .outputDirectoryTemplate)
    try container.encodeIfPresent(filenameTemplate, forKey: .filenameTemplate)
    try container.encodeIfPresent(ffmpegBinaryPath, forKey: .ffmpegBinaryPath)
    try container.encodeIfPresent(ffmpegTempFolder, forKey: .ffmpegTempFolder)
    try container.encodeIfPresent(ffmpegEncodingOptions, forKey: .ffmpegEncodingOptions)
    try container.encode(enableAppLifecycleMonitor, forKey: .enableAppLifecycleMonitor)
    try container.encode(enableExportRetry, forKey: .enableExportRetry)
    try container.encode(showTimestampOverlay, forKey: .showTimestampOverlay)
    try container.encode(enableResumableExport, forKey: .enableResumableExport)
    try container.encodeIfPresent(resumableExportDirectory, forKey: .resumableExportDirectory)
    try container.encode(scenes, forKey: .scenes)
    try container.encodeIfPresent(sourceRoot, forKey: .sourceRoot)
    try container.encode(mirrorSourceTree, forKey: .mirrorSourceTree)
    try container.encode(outputFolderLayout, forKey: .outputFolderLayout)
    try container.encode(nameSanitization, forKey: .nameSanitization)
    try container.encode(writeManifest, forKey: .writeManifest)
    try container.encode(staleStagingMaxAge, forKey: .staleStagingMaxAge)
    try container.encodeIfPresent(minimumFreeSpace, forKey: .minimumFreeSpace)
    try container.encode(fileMetadata, forKey: .fileMetadata)
    try container.encodeIfPresent(outputLocation, forKey: .outputLocation)
    try container.encode(coordinatedPublication, forKey: .coordinatedPublication)
    try container.encodeIfPresent(ffmpegTempLocation, forKey: .ffmpegTempLocation)
  }

  // MARK: - Extract Calculation

  /// Base number of video extracts based on density (before duration adjustment)
  public var baseExtractCount: Int {
    switch density.name {
    case "XXL": return 4
    case "XL": return 8
    case "L": return 12
    case "M": return 16
    case "S": return 24
    case "XS": return 32
    case "XXS": return 48
    default:
      // For custom densities, calculate based on factor (base 16)
      return Self.safeInteger(16.0 * density.factor, fallback: 1)
    }
  }

  /// Base extract count for a given density name (static variant of ``baseExtractCount``).
  /// - Parameter density: Density name string (e.g. "XL", "M", "XXS")
  /// - Returns: Number of extracts for the given density
  public static func exterEtractCount(density: String) -> Int {
    switch density.uppercased() {
    case "XXL": return 4
    case "XL": return 8
    case "L": return 12
    case "M": return 16
    case "S": return 24
    case "XS": return 32
    case "XXS": return 48
    default:
      // For custom densities, calculate based on factor (base 16)
      return max(1, 16)
    }

  }

  /// Calculate number of video extracts based on density and video duration
  /// - Parameter videoDuration: Duration of the input video in seconds
  /// - Returns: Total extract count (base count + duration-based adjustment)
  public func extractCount(forVideoDuration videoDuration: TimeInterval) -> Int {
    guard videoDuration.isFinite, videoDuration > 0 else { return 1 }
    let durationAdjustment = ((videoDuration > 1800.00) ? 8.0 : 4.0) * log(videoDuration)
    let totalCount = Double(baseExtractCount) + durationAdjustment
    Self.logger.debug("extractCount(forVideoDuration:) -> \(totalCount)")
    return Self.safeInteger(totalCount.rounded(), fallback: 1)
  }
  public static func extractCountExt(
    forVideoDuration videoDuration: TimeInterval, density: String, targetDuration: TimeInterval
  ) -> Int {
    guard videoDuration.isFinite, videoDuration > 0 else { return 1 }
    let durationAdjustment = ((videoDuration > 1800.00) ? 8.0 : 4.0) * log(videoDuration)
    let totalCount = Double(self.exterEtractCount(density: density)) + durationAdjustment
    Self.logger.debug("extractCount(forVideoDuration:) -> \(totalCount)")
    return Self.safeInteger(totalCount.rounded(), fallback: 1)
  }

  /// Calculate the duration per extract and playback speed
  /// - Parameter videoDuration: Duration of the input video in seconds
  /// - Returns: Tuple of (extractDuration, playbackSpeed)
  public func calculateExtractParameters(forVideoDuration videoDuration: TimeInterval) -> (
    extractDuration: TimeInterval, playbackSpeed: Double
  ) {
    guard videoDuration.isFinite, videoDuration > 0,
      targetDuration.isFinite, targetDuration > 0
    else { return (0, 1) }
    let count = extractCount(forVideoDuration: videoDuration)
    let baseExtractDuration = targetDuration / Double(count)
    guard let minimumExtractDuration = normalizedMinimumExtractDuration else {
      return (baseExtractDuration, 1.0)
    }

    if baseExtractDuration >= minimumExtractDuration {
      // Each extract can meet the configured minimum duration at normal speed.
      return (baseExtractDuration, 1.0)
    } else {
      // Need to speed up playback to fit extracts
      let minimumTotalDuration = minimumExtractDuration * Double(count)
      let requiredSpeed = minimumTotalDuration / targetDuration
      let cappedSpeed =
        normalizedMaximumPlaybackSpeed.map { min(requiredSpeed, $0) } ?? requiredSpeed

      // Calculate actual extract duration based on capped speed
      let actualExtractDuration = targetDuration * cappedSpeed / Double(count)
      guard actualExtractDuration.isFinite, cappedSpeed.isFinite else {
        return (baseExtractDuration, 1)
      }
      return (actualExtractDuration, cappedSpeed)
    }
  }

  // MARK: - Output Path Generation

  /// What the templates can read about `video` in this run.
  internal func namingContext(for video: VideoInput, date: Date) -> OutputNamingContext {
    OutputNamingContext(
      video: video, date: date, sourceRoot: sourceRoot,
      rank: batchRanks?.rank(of: video.url) ?? 1, batchSize: batchRanks?.size ?? 1)
  }

  /// Generate output directory for preview video
  /// - Parameters:
  ///   - videoInput: The source video
  ///   - referenceDate: The date/time used to resolve `{date}`/`{time}` in
  ///     `outputDirectoryTemplate`. `nil` uses the batch's run date, else now, so the folder and
  ///     the file name of one run agree.
  /// - Returns: URL for output directory
  public func generateOutputDirectory(for videoInput: VideoInput, referenceDate: Date? = nil)
    -> URL
  {
    resolvedOutputDirectory(for: videoInput, referenceDate: referenceDate).url
  }

  /// ``generateOutputDirectory(for:referenceDate:)`` and what it noticed.
  internal func resolvedOutputDirectory(
    for videoInput: VideoInput, referenceDate: Date?
  ) -> (url: URL, warnings: [OutputWarning]) {
    let baseDirectory = effectiveOutputDirectory ?? videoInput.url.deletingLastPathComponent()
    let date = referenceDate ?? runDate ?? Date()
    let context = namingContext(for: videoInput, date: date)
    var warnings: [OutputWarning] = []

    var folder = baseDirectory
    var usedTemplate: String?
    let usesTemplate: Bool
    switch outputFolderLayout {
    case .automatic, .template: usesTemplate = outputDirectoryTemplate != nil
    case .baseFolder, .configurationSubfolder:
      usesTemplate = false
      if outputDirectoryTemplate != nil {
        warnings.append(
          .directoryTemplateIgnored(reason: "outputFolderLayout is \(outputFolderLayout.rawValue)"))
      }
    }
    if usesTemplate, let template = outputDirectoryTemplate {
      let resolved = OutputPathResolver.directory(
        template: template, root: baseDirectory,
        values: directoryTemplateValues(context: context, rootURL: baseDirectory), date: date)
      folder = resolved.url
      warnings += resolved.warnings
      usedTemplate = template
    }
    if mirrorSourceTree, !(usedTemplate?.contains("{relativeDir}") ?? false) {
      if let components = context.relativeComponents(nameSanitization) {
        folder = components.filter { !$0.isEmpty }.reduce(folder) { $0.appendingPathComponent($1) }
      } else {
        warnings.append(.sourceRootUnavailable)
      }
    }
    return (folder, warnings)
  }

  /// Generate filename for the preview video
  ///
  /// The default name is `<name>_preview_<yyyy-MM-dd_HH-mm-ss>.<ext>` (2.0.6, as for mosaics):
  /// all files of one batch share the timestamp. Because the name holds the time, a later run
  /// finds an earlier preview with ``ExistingOutputPolicy/skip`` by pattern (2.3.0), not by name.
  /// - Parameters:
  ///   - videoInput: The source video
  ///   - referenceDate: The date/time used to resolve `{date}`/`{time}` in `filenameTemplate`.
  ///     `nil` uses `runDate`, else now.
  /// - Returns: Filename string
  public func generateFilename(for videoInput: VideoInput, referenceDate: Date? = nil) -> String {
    resolvedFilename(for: videoInput, referenceDate: referenceDate).name
  }

  /// ``generateFilename(for:referenceDate:)`` and what it noticed.
  internal func resolvedFilename(
    for videoInput: VideoInput, referenceDate: Date?
  ) -> (name: String, warnings: [OutputWarning]) {
    let referenceDate = referenceDate ?? runDate ?? Date()
    let originalFilename = nameSanitization.apply(to: videoInput.outputBaseName)
    let sanitizedPath = nameSanitization.apply(
      to: videoInput.url.deletingLastPathComponent().path)

    if let template = filenameTemplate {
      // `{name}` is the video's name, with its folder path in front under `fullPathInName` (the
      // same rule as for mosaics, I-65): the front of the path goes first, so the video's own
      // name stays within the 255-byte file name limit.
      let name =
        fullPathInName
        ? OutputPathResolver.trimmedFromFront(
          "\(sanitizedPath)_\(originalFilename)", toBytes: 200)
        : originalFilename
      return OutputPathResolver.filename(
        template: template,
        values: filenameTemplateValues(
          context: namingContext(for: videoInput, date: referenceDate), name: name),
        fileExtension: format.fileExtension, date: referenceDate)
    }

    let timestamp = OutputPathResolver.timestampString(referenceDate)
    let name =
      fullPathInName
      ? "\(sanitizedPath)_\(originalFilename)_preview_\(timestamp).\(format.fileExtension)"
      : "\(originalFilename)_preview_\(timestamp).\(format.fileExtension)"
    return (name, OutputPathResolver.segmentWarnings(in: [name]))
  }

  // MARK: - Template Resolution

  /// The extract count, for `{frames}`; `nil` when the duration is unknown.
  private func requestedFrameCount(for video: VideoInput) -> Int? {
    guard let duration = video.duration, duration.isFinite, duration > 0 else { return nil }
    return extractCount(forVideoDuration: duration)
  }

  /// `40` for a compression quality of 0.4.
  private var qualityToken: String {
    String(min(max(Int((compressionQuality.isFinite ? compressionQuality : 0) * 100), 0), 100))
  }

  /// The value of each ``directoryTemplateTokens`` entry, keyed by token name.
  internal func directoryTemplateValues(
    context: OutputNamingContext, rootURL: URL
  ) -> [String: String?] {
    var values = context.sharedValues(sanitization: nameSanitization, joiner: "/")
    values.merge(
      [
        "root": rootURL.path,
        "name": nameSanitization.apply(to: context.video.outputBaseName),
        "exportMode": exportMode.displayString,
        "duration": formatDuration(targetDuration),
        "density": density.name,
        "format": format.rawValue,
        "frames": requestedFrameCount(for: context.video).map(String.init),
        "quality": qualityToken,
        "configId": configId,
        "date": OutputPathResolver.dateString(context.date),
        "time": OutputPathResolver.timeString(context.date),
      ]
    ) { $1 }
    return values
  }

  /// The value of each ``filenameTemplateTokens`` entry, keyed by token name.
  internal func filenameTemplateValues(
    context: OutputNamingContext, name: String
  ) -> [String: String?] {
    var values = context.sharedValues(sanitization: nameSanitization, joiner: "_")
    values.merge(
      [
        "name": name,
        "ext": format.fileExtension,
        "duration": formatDuration(targetDuration),
        "density": density.name,
        "format": format.rawValue,
        "exportMode": exportMode.displayString,
        "audio": includeAudio ? "audio" : "noaudio",
        "scenes": scenes.mode == .on ? "scenes" : "noscenes",
        "frames": requestedFrameCount(for: context.video).map(String.init),
        "quality": qualityToken,
        "configId": configId,
        "date": OutputPathResolver.dateString(context.date),
        "time": OutputPathResolver.timeString(context.date),
      ]
    ) { $1 }
    return values
  }

  /// Format duration for filename (e.g., "30s", "1m", "2m30s")
  private func formatDuration(_ duration: TimeInterval) -> String {
    let totalSeconds = Self.safeInteger(duration, fallback: 0)
    let minutes = totalSeconds / 60
    let seconds = totalSeconds % 60

    if minutes == 0 {
      return "\(seconds)s"
    } else if seconds == 0 {
      return "\(minutes)m"
    } else {
      return "\(minutes)m\(seconds)s"
    }
  }

  // MARK: - Hashable

  public func hash(into hasher: inout Hasher) {
    hasher.combine(targetDuration)
    hasher.combine(minimumExtractDuration)
    hasher.combine(maximumPlaybackSpeed)
    hasher.combine(density)
    hasher.combine(format)
    hasher.combine(includeAudio)
    hasher.combine(compressionQuality)
    hasher.combine(exportMode)
    hasher.combine(exportPresetName)
  }

  private var normalizedMinimumExtractDuration: TimeInterval? {
    guard let minimumExtractDuration,
      minimumExtractDuration.isFinite,
      minimumExtractDuration > 0
    else {
      return nil
    }
    return minimumExtractDuration
  }

  private var normalizedMaximumPlaybackSpeed: Double? {
    guard let maximumPlaybackSpeed,
      maximumPlaybackSpeed.isFinite
    else {
      return nil
    }
    return max(1.0, maximumPlaybackSpeed)
  }
}

// MARK: - Predefined Durations

// @available(macOS 26, iOS 26, *)
extension PreviewConfiguration {
  /// Common preview durations (30 second increments from 30s to 5m)
  public static let standardDurations: [TimeInterval] = [
    30,  // 30 seconds
    60,  // 1 minute
    90,  // 1:30
    120,  // 2 minutes
    150,  // 2:30
    180,  // 3 minutes
    210,  // 3:30
    240,  // 4 minutes
    270,  // 4:30
    300,  // 5 minutes
  ]

  /// Get display label for a duration
  public static func durationLabel(for duration: TimeInterval) -> String {
    let totalSeconds = Self.safeInteger(duration, fallback: 0)
    let minutes = totalSeconds / 60
    let seconds = totalSeconds % 60

    if minutes == 0 {
      return "\(seconds)s"
    } else if seconds == 0 {
      return "\(minutes)m"
    } else {
      return "\(minutes):\(String(format: "%02d", seconds))"
    }
  }
}
extension PreviewConfiguration: CustomDebugStringConvertible {
  public var debugDescription: String {
    let durationLabel = Self.durationLabel(for: targetDuration)
    let audioLabel = includeAudio ? "audio" : "no audio"
    let exportDetail: String
    switch exportMode {
    case .native:
      exportDetail = "native(preset: \(exportPresetName?.displayString ?? effectiveExportPreset))"
    case .sjs:
      let codec = sJSExportPresetName?.displayString ?? "default"
      let res = _exportMaxResolutionRaw ?? "auto"
      exportDetail = "SJS(codec: \(codec), maxRes: \(res))"
    case .ffmpeg:
      let codec = ffmpegEncodingOptions?.videoCodec.rawValue ?? "derived"
      let binary = ffmpegBinaryPath ?? "unset"
      exportDetail = "FFmpeg(codec: \(codec), binary: \(binary))"
    }
    return
      "PreviewConfiguration(duration: \(durationLabel), density: \(density.name), format: \(format.rawValue), \(audioLabel), export: \(exportDetail))"
  }
}

extension String {
  func replacingNonAlphanumerics(with replacement: String = "_") -> String {
    let allowed = CharacterSet.alphanumerics
    return self.unicodeScalars.map { allowed.contains($0) ? String($0) : replacement }.joined()
  }
}

extension PreviewConfiguration {
  /// A nontrapping fallback for legacy formatting and calculation helpers.
  /// Invalid values return the fallback; positive values are bounded below Int.max.
  private static func safeInteger(_ value: Double, fallback: Int) -> Int {
    guard value.isFinite, value >= Double(fallback) else { return fallback }
    guard value < Double(Int.max) else { return Int.max - 1 }
    return Int(value)
  }
}

extension PreviewConfiguration {
  /// A copy that pins the batch's run date and order, for a caller that generates a batch one
  /// video at a time with `PreviewVideoGenerator.generate`. Same contract as
  /// ``MosaicConfiguration/pinnedForBatch(_:runDate:)``: without it each file gets `{index}` 001
  /// and its own start time; with it the names equal the batch entry points' and
  /// ``planOutputs(for:runDate:)``'s for the same list and date. Not persisted.
  ///
  /// - Parameters:
  ///   - videos: The batch in order; `{index}` is the position in this list.
  ///   - runDate: The batch's start time. Defaults to now.
  public func pinnedForBatch(_ videos: [VideoInput], runDate: Date = Date()) -> PreviewConfiguration
  {
    pinnedForBatch(sources: videos.map(\.url), runDate: runDate)
  }

  /// Same as ``pinnedForBatch(_:runDate:)``, from the source URLs.
  public func pinnedForBatch(sources: [URL], runDate: Date = Date()) -> PreviewConfiguration {
    var copy = self
    copy.runDate = runDate
    copy.batchRanks = BatchRanks(sources: sources)
    return copy
  }
}
