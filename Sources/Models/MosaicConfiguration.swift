import CryptoKit
import Foundation
import CoreGraphics
import ImageIO

/// A platform-independent, codable color representation used for mosaic backgrounds.
public struct MosaicColor: Codable, Sendable, Equatable {
  /// The red component value of the color (ranging from 0.0 to 1.0).
  public var red: Double
  /// The green component value of the color (ranging from 0.0 to 1.0).
  public var green: Double
  /// The blue component value of the color (ranging from 0.0 to 1.0).
  public var blue: Double
  /// The alpha (opacity) component value of the color (ranging from 0.0 to 1.0).
  public var alpha: Double

  /// Initializes a new color with the specified red, green, blue, and alpha components.
  ///
  /// - Parameters:
  ///   - red: The red component value.
  ///   - green: The green component value.
  ///   - blue: The blue component value.
  ///   - alpha: The alpha opacity value.
  public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
    self.red = red
    self.green = green
    self.blue = blue
    self.alpha = alpha
  }

  /// The default solid mid-gray background color.
  public static let defaultGray = MosaicColor(red: 0.5, green: 0.5, blue: 0.5)

  /// The `CGColor` representation of this color for Core Graphics rendering.
  public var cgColor: CGColor {
    CGColor(red: red, green: green, blue: blue, alpha: alpha)
  }
}

/// A structure containing the configuration settings for video mosaic generation.
public struct MosaicConfiguration: Codable, Sendable {
  // MARK: - Properties

  /// The width of the output mosaic in pixels.
  public var width: Int

  /// The density configuration for frame extraction.
  public var density: DensityConfig

  /// The output format for the mosaic.
  public var format: OutputFormat

  /// The layout configuration for the mosaic.
  public var layout: LayoutConfiguration

  /// Whether to include metadata overlay.
  public var includeMetadata: Bool

  /// Whether to use accurate timestamps for frame extraction.
  public var useAccurateTimestamps: Bool

  /// The compression quality for JPEG/HEIF output (0.0 to 1.0).
  public var compressionQuality: Double

  /// Optional custom output directory. When nil, uses a default derived from the video's location.
  public var outputdirectory: URL? = nil

  /// Whether to include the full directory path in the filename.
  public var fullPathInName: Bool

  /// Whether to derive the background color from the movie's dominant colors.
  /// When `true` (default), a blurred gradient built from the video's dominant
  /// colors is used as the mosaic background.
  /// When `false`, `backgroundColor` is used instead.
  public var useMovieColorsForBg: Bool

  /// The solid background color used when `useMovieColorsForBg` is `false`.
  /// Ignored when `useMovieColorsForBg` is `true`.
  public var backgroundColor: MosaicColor

  /// Overlay and annotation configuration: per-frame labels, header fields,
  /// watermark, and Color DNA strip.
  public var overlay: OverlayConfiguration

  /// Controls whether an animated GIF is created and how.
  public var gifMode: GifCreationMode

  /// Controls the output dimensions of the animated GIF frames.
  public var gifSize: GifSize

  /// Container format for the animated image export.
  public var animatedFormat: AnimatedFormat

  /// Target frame rate (frames per second) for the animated image export.
  /// Controls the frame delay passed to `AnimatedGifGenerator.save(...)`.
  public var gifFps: Double

  /// What to do when the output file already exists (2.3.0). The default, ``ExistingOutputPolicy/skip``,
  /// returns the existing file without decoding anything; ``ExistingOutputPolicy/overwrite``
  /// replaces it, ``ExistingOutputPolicy/uniqueSuffix`` writes beside it and
  /// ``ExistingOutputPolicy/fail`` throws ``MosaicError/fileExists(_:)``.
  ///
  /// With the default file name (which holds the run's timestamp), `skip` and `fail` look for an
  /// earlier run's `<name>_mosaic_<timestamp>.<ext>` in the folder, not for the exact name.
  /// ``planOutputs(for:runDate:)`` tells what a run will do with each file.
  public var existingOutputPolicy: ExistingOutputPolicy = MissingKeyDefault.existingOutputPolicy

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

  /// Whether to create a subdirectory inside the output directory before
  /// saving the mosaic.
  ///
  /// When `true` (default), the resolved subdirectory (from
  /// `outputDirectoryTemplate`, or the legacy `{configurationHash}` folder
  /// when no template is set) is created inside `outputdirectory` (or the
  /// video's folder). When `false`, mosaics are saved directly into
  /// `outputdirectory` with no extra subdirectory — `outputDirectoryTemplate`
  /// is ignored in that case.
  public var createOutputSubdirectory: Bool = true

  /// Whether to read as little of the source as possible. Off by default.
  ///
  /// When `true`:
  /// - An `http`/`https` source is read with small byte-range requests made only on demand,
  ///   instead of AVFoundation's own loader, which reads about 0.5 MB ahead on every seek. On a
  ///   10-minute 1080p source this roughly halves the bytes a mosaic downloads, for more (smaller)
  ///   requests. The server must support byte-range requests. A local file is read as before.
  /// - Every frame of the mosaic, the animation and the header's palette swatches is taken from
  ///   the nearest keyframe, so nothing past a keyframe is decoded. Frames can move from their
  ///   sampled time by up to half the keyframe interval, and when keyframes are farther apart
  ///   than the sampled frames, neighboring tiles show the same frame.
  ///
  /// It can't be combined with `useAccurateTimestamps`. It isn't part of
  /// ``configurationHash``, like `useAccurateTimestamps`: switching it doesn't move outputs.
  public var reduceSourceReads: Bool = false

  /// Scene-aware sampling: where the cells come from. Off by default; off changes no output.
  /// When on, the layout token (and so ``configurationHash`` and the `{layout}`/`{hash}` tokens)
  /// carries `+sc`, so a scene mosaic never overwrites a plain one. `writeSidecar` is not part
  /// of any name. Can't be combined with an animated export.
  public var scenes: SceneOptions = .off

  /// How a scene mosaic shows shot changes. Only read when ``scenes`` is on. Not part of names.
  public var sceneMarking: SceneMarking = .default

  /// ``sceneMarking`` as drawn: the `.uneven` layout has no uniform cell edges to divide, so it
  /// drops the divider.
  var effectiveSceneMarking: SceneMarking {
    layout.layoutType == .uneven ? sceneMarking.subtracting(.divider) : sceneMarking
  }

  /// Optional token-based template controlling the output directory layout.
  ///
  /// When `nil` (default), the legacy `{root}/{configHash}/` layout is used.
  /// When set, the template is resolved against the tokens listed in
  /// ``directoryTemplateTokens`` (unknown tokens are left as-is, empty tokens are skipped):
  /// `{root}`, `{hash}`, `{width}`, `{density}`, `{aspectRatio}`, `{layout}`,
  /// `{date}`, `{time}`. Ignored when `createOutputSubdirectory` is `false`.
  public var outputDirectoryTemplate: String? = nil

  /// Optional token-based template controlling the output filename.
  ///
  /// When `nil` (default), the legacy filename layout is used. When set, the
  /// template is resolved against the tokens listed in ``filenameTemplateTokens``:
  /// `{name}`, `{ext}`, `{width}`, `{density}`, `{aspectRatio}`, `{layout}`, `{hash}`,
  /// `{scenes}` (`scenes` or `noscenes`), `{date}`. The template must end
  /// with `{ext}` or a literal extension; if no extension is present,
  /// `.{ext}` is appended automatically.
  public var filenameTemplate: String? = nil

  /// The folder a scan started from; the output tree is relative to it (2.4.0).
  ///
  /// It gives `{relativeDir}` its value and ``mirrorSourceTree`` the tree to copy. `nil` falls back
  /// to the ``VideoInput/sourceRoot`` that `scanVideos(in:recursive:)` and `discoverVideos` record
  /// on every input, so a scanned batch needs no setting. A source outside the root, a remote
  /// source and a missing root give an empty `{relativeDir}` and, with ``mirrorSourceTree``, a
  /// plan warning.
  public var sourceRoot: URL? = nil

  /// Whether to copy the source's folder tree, relative to ``sourceRoot``, below the output folder (2.4.0).
  ///
  /// With the default layout, `<output>/<hash>/Season 1/film_mosaic_….heic`. The tree is appended
  /// to the folder that ``outputFolderLayout`` gives, unless the folder template already has
  /// `{relativeDir}`. It can't be combined with ``fullPathInName``, which puts the same
  /// information in the file name.
  public var mirrorSourceTree: Bool = false

  /// Where the output folder comes from (2.4.0): the default, ``OutputFolderLayout/automatic``,
  /// is the historical rule driven by ``createOutputSubdirectory`` and ``outputDirectoryTemplate``.
  public var outputFolderLayout: OutputFolderLayout = MissingKeyDefault.outputFolderLayout

  /// How names taken from the source are made safe (2.4.0). The mosaic default,
  /// ``NameSanitization/standard``, is the behavior of every earlier version.
  public var nameSanitization: NameSanitization = MissingKeyDefault.nameSanitization

  /// Optional file name template of the animation (2.4.0), when ``gifMode`` is on.
  ///
  /// The tokens are those of ``animationFilenameTemplateTokens``: the mosaic file name tokens, plus
  /// `{fps}`, `{gifSize}` and `{animatedFormat}`, and `{ext}` is the animation's extension.
  /// `nil` derives the name from the mosaic's: `<name>_<gifSize>_<fps>fps_<timestamp>.<ext>`.
  /// The earlier `small -<name>_mosaic_<timestamp>.<ext>` is
  /// `{gifSize} -{name}_mosaic_{date:yyyy-MM-dd_HH-mm-ss}`.
  public var animationFilenameTemplate: String? = nil

  /// Optional folder template of the animation (2.4.0): by default the animation goes in the
  /// mosaic's folder. Tokens: ``animationDirectoryTemplateTokens``.
  public var animationOutputDirectoryTemplate: String? = nil

  /// How many times the animation repeats (2.4.0): `0`, the value of every earlier version, is
  /// forever. It is written to the file for GIF, HEICS and WebP; players differ in whether `1`
  /// means one play or one repeat after the first. 0 to 65 535.
  public var animationLoopCount: Int = MissingKeyDefault.animationLoopCount

  /// Whether to write `<output>.mosaickit.json` next to the output (2.4.0): the source, the
  /// ``configId``, the full configuration, the MosaicKit version, the run date and the paths of
  /// the outputs. It is what ``ExistingOutputPolicy/skipIfUnchanged`` compares. Off by default.
  public var writeManifest: Bool = false

  /// How old a hidden `.mosaickit-*` staging file must be before a batch deletes it (2.5.0, I-79):
  /// the coordinator batch methods sweep the folders they write to, and the local staging folder,
  /// before they start. Seconds since the file was last modified; never less than
  /// ``OutputMaintenance/minimumStagingAge``, and never a file a run of this process holds. `nil`
  /// turns the automatic sweep off. Default 24 hours. See ``OutputMaintenance``.
  public var staleStagingMaxAge: TimeInterval? = OutputMaintenance.defaultStagingAge

  /// Free bytes the output volume must have before a generation starts (2.5.0, I-80). A folder
  /// that is not writable, or a volume with less room, fails in a moment with
  /// ``MosaicError/outputNotWritable(_:)`` or ``MosaicError/insufficientDiskSpace(_:availableBytes:requiredBytes:)``
  /// instead of after the work; ``planOutputs(for:runDate:)`` reports the same as warnings. `nil`
  /// (the default) checks only that the folder is writable.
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
  /// `outputdirectory`; each generation resolves the bookmark and holds the grant for the run.
  /// `nil` (the default): `outputdirectory` is used as before.
  public var outputLocation: OutputLocation? = nil

  /// `outputdirectory` under the spelling `PreviewConfiguration` uses. The saved key is still
  /// `outputdirectory`.
  public var outputDirectory: URL? {
    get { outputdirectory }
    set { outputdirectory = newValue }
  }

  // MARK: - Codable

  /// Values for keys that configurations saved by older versions don't have (I-24). They
  /// match the designated initializer's defaults. Every key added after 1.0 falls back to
  /// one of these: `overlay` (1.1.0); `gifMode`, `gifSize`, `animatedFormat` (1.1.11);
  /// `overwrite` (1.1.16); `gifFps` (1.4.0); `createOutputSubdirectory` (1.6.0);
  /// `reduceSourceReads` (1.17.0); `existingOutputPolicy` (2.3.0, derived from `overwrite`); `outputFolderLayout`,
  /// `nameSanitization`, `animationLoopCount` (2.4.0; the other 2.4.0 keys default to `nil`/`false`).
  /// Add new keys here, never as a required `decode`.
  private enum MissingKeyDefault {
    static let overlay = OverlayConfiguration.default
    static let gifMode = GifCreationMode.disabled
    static let gifSize = GifSize.nochange
    static let animatedFormat = AnimatedFormat.webp
    static let gifFps: Double = 10
    static let overwrite = false
    static let existingOutputPolicy = ExistingOutputPolicy.skip
    static let createOutputSubdirectory = true
    static let reduceSourceReads = false
    static let scenes = SceneOptions.off
    static let sceneMarking = SceneMarking.default
    static let outputFolderLayout = OutputFolderLayout.automatic
    static let nameSanitization = NameSanitization.standard
    static let animationLoopCount = 0
  }

  /// The screen ``LayoutType/auto`` fills, resolved once per generation so the layout and the
  /// file name agree. Not persisted; `nil` means "look the screen up now".
  var pinnedScreen: AutoScreen?

  /// The batch's start time, set once by the coordinator so every file of a batch gets the same
  /// default-name timestamp. Not persisted. `nil` means each generation uses its own start time.
  var runDate: Date?

  /// The rank of each source in the batch, for `{index}`. Not persisted; `nil` ranks a lone video 1 of 1.
  var batchRanks: BatchRanks?

  /// A copy with ``runDate`` set to now, unless a batch or ``pinnedForBatch(_:runDate:)`` already set it.
  func withRunDate() -> MosaicConfiguration {
    var copy = self
    copy.runDate = runDate ?? Date()
    return copy
  }

  /// A copy that knows the batch's order, so `{index}` reads the same in the plan and in the run.
  /// An order a caller pinned with ``pinnedForBatch(_:runDate:)`` is kept.
  func withBatch(_ videos: [VideoInput]) -> MosaicConfiguration {
    withBatch(sources: videos.map(\.url))
  }

  func withBatch(sources: [URL]) -> MosaicConfiguration {
    guard batchRanks == nil else { return self }
    var copy = self
    copy.batchRanks = BatchRanks(sources: sources)
    return copy
  }

  /// ``pinnedScreen``, else the largest screen, else the configured width and aspect.
  var autoScreen: AutoScreen {
    pinnedScreen ?? AutoScreen.resolve(width: width, aspectRatio: layout.aspectRatio)
  }

  private enum CodingKeys: String, CodingKey {
    case width, density, format, layout, includeMetadata, useAccurateTimestamps,
      compressionQuality, outputdirectory, fullPathInName, useMovieColorsForBg,
      backgroundColor, overlay, gifMode, gifSize, animatedFormat, gifFps,
      overwrite, createOutputSubdirectory, outputDirectoryTemplate, filenameTemplate,
      reduceSourceReads, scenes, sceneMarking, existingOutputPolicy,
      sourceRoot, mirrorSourceTree, outputFolderLayout, nameSanitization,
      animationFilenameTemplate, animationOutputDirectoryTemplate, animationLoopCount,
      writeManifest, staleStagingMaxAge, minimumFreeSpace, fileMetadata, outputLocation,
      coordinatedPublication
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    width = try container.decode(Int.self, forKey: .width)
    density = try container.decode(DensityConfig.self, forKey: .density)
    format = try container.decode(OutputFormat.self, forKey: .format)
    layout = try container.decode(LayoutConfiguration.self, forKey: .layout)
    includeMetadata = try container.decode(Bool.self, forKey: .includeMetadata)
    useAccurateTimestamps = try container.decode(Bool.self, forKey: .useAccurateTimestamps)
    compressionQuality = try container.decode(Double.self, forKey: .compressionQuality)
    outputdirectory = try container.decodeIfPresent(URL.self, forKey: .outputdirectory)
    fullPathInName = try container.decode(Bool.self, forKey: .fullPathInName)
    useMovieColorsForBg = try container.decode(Bool.self, forKey: .useMovieColorsForBg)
    backgroundColor = try container.decode(MosaicColor.self, forKey: .backgroundColor)
    // Keys added after 1.0: absent from older saved configurations (I-24).
    overlay =
      try container.decodeIfPresent(OverlayConfiguration.self, forKey: .overlay)
      ?? MissingKeyDefault.overlay
    gifMode =
      try container.decodeIfPresent(GifCreationMode.self, forKey: .gifMode)
      ?? MissingKeyDefault.gifMode
    gifSize =
      try container.decodeIfPresent(GifSize.self, forKey: .gifSize) ?? MissingKeyDefault.gifSize
    animatedFormat =
      try container.decodeIfPresent(AnimatedFormat.self, forKey: .animatedFormat)
      ?? MissingKeyDefault.animatedFormat
    gifFps = try container.decodeIfPresent(Double.self, forKey: .gifFps) ?? MissingKeyDefault.gifFps
    // `existingOutputPolicy` (2.3.0) wins when present. A payload from before it has only the
    // `overwrite` flag: `true` is `.overwrite`, anything else `.skip`.
    let savedOverwrite =
      try container.decodeIfPresent(Bool.self, forKey: .overwrite) ?? MissingKeyDefault.overwrite
    existingOutputPolicy =
      try container.decodeIfPresent(ExistingOutputPolicy.self, forKey: .existingOutputPolicy)
      ?? (savedOverwrite ? .overwrite : MissingKeyDefault.existingOutputPolicy)
    // A missing key keeps the previous, unconditional subdirectory creation.
    createOutputSubdirectory =
      try container.decodeIfPresent(Bool.self, forKey: .createOutputSubdirectory)
      ?? MissingKeyDefault.createOutputSubdirectory
    outputDirectoryTemplate = try container.decodeIfPresent(
      String.self, forKey: .outputDirectoryTemplate)
    filenameTemplate = try container.decodeIfPresent(String.self, forKey: .filenameTemplate)
    reduceSourceReads =
      try container.decodeIfPresent(Bool.self, forKey: .reduceSourceReads)
      ?? MissingKeyDefault.reduceSourceReads
    scenes =
      try container.decodeIfPresent(SceneOptions.self, forKey: .scenes) ?? MissingKeyDefault.scenes
    sceneMarking =
      try container.decodeIfPresent(SceneMarking.self, forKey: .sceneMarking)
      ?? MissingKeyDefault.sceneMarking
    // Keys added in 2.4.0.
    sourceRoot = try container.decodeIfPresent(URL.self, forKey: .sourceRoot)
    mirrorSourceTree = try container.decodeIfPresent(Bool.self, forKey: .mirrorSourceTree) ?? false
    outputFolderLayout =
      try container.decodeIfPresent(OutputFolderLayout.self, forKey: .outputFolderLayout)
      ?? MissingKeyDefault.outputFolderLayout
    nameSanitization =
      try container.decodeIfPresent(NameSanitization.self, forKey: .nameSanitization)
      ?? MissingKeyDefault.nameSanitization
    animationFilenameTemplate = try container.decodeIfPresent(
      String.self, forKey: .animationFilenameTemplate)
    animationOutputDirectoryTemplate = try container.decodeIfPresent(
      String.self, forKey: .animationOutputDirectoryTemplate)
    animationLoopCount =
      try container.decodeIfPresent(Int.self, forKey: .animationLoopCount)
      ?? MissingKeyDefault.animationLoopCount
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
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(width, forKey: .width)
    try container.encode(density, forKey: .density)
    try container.encode(format, forKey: .format)
    try container.encode(layout, forKey: .layout)
    try container.encode(includeMetadata, forKey: .includeMetadata)
    try container.encode(useAccurateTimestamps, forKey: .useAccurateTimestamps)
    try container.encode(compressionQuality, forKey: .compressionQuality)
    try container.encodeIfPresent(outputdirectory, forKey: .outputdirectory)
    try container.encode(fullPathInName, forKey: .fullPathInName)
    try container.encode(useMovieColorsForBg, forKey: .useMovieColorsForBg)
    try container.encode(backgroundColor, forKey: .backgroundColor)
    try container.encode(overlay, forKey: .overlay)
    try container.encode(gifMode, forKey: .gifMode)
    try container.encode(gifSize, forKey: .gifSize)
    try container.encode(animatedFormat, forKey: .animatedFormat)
    try container.encode(gifFps, forKey: .gifFps)
    try container.encode(overwrite, forKey: .overwrite)
    try container.encode(existingOutputPolicy, forKey: .existingOutputPolicy)
    try container.encode(createOutputSubdirectory, forKey: .createOutputSubdirectory)
    try container.encodeIfPresent(outputDirectoryTemplate, forKey: .outputDirectoryTemplate)
    try container.encodeIfPresent(filenameTemplate, forKey: .filenameTemplate)
    try container.encode(reduceSourceReads, forKey: .reduceSourceReads)
    try container.encode(scenes, forKey: .scenes)
    try container.encode(sceneMarking, forKey: .sceneMarking)
    try container.encodeIfPresent(sourceRoot, forKey: .sourceRoot)
    try container.encode(mirrorSourceTree, forKey: .mirrorSourceTree)
    try container.encode(outputFolderLayout, forKey: .outputFolderLayout)
    try container.encode(nameSanitization, forKey: .nameSanitization)
    try container.encodeIfPresent(animationFilenameTemplate, forKey: .animationFilenameTemplate)
    try container.encodeIfPresent(
      animationOutputDirectoryTemplate, forKey: .animationOutputDirectoryTemplate)
    try container.encode(animationLoopCount, forKey: .animationLoopCount)
    try container.encode(writeManifest, forKey: .writeManifest)
    try container.encode(staleStagingMaxAge, forKey: .staleStagingMaxAge)
    try container.encodeIfPresent(minimumFreeSpace, forKey: .minimumFreeSpace)
    try container.encode(fileMetadata, forKey: .fileMetadata)
    try container.encodeIfPresent(outputLocation, forKey: .outputLocation)
    try container.encode(coordinatedPublication, forKey: .coordinatedPublication)
  }

  // MARK: - Initialization

  /// Creates a new MosaicConfiguration instance.
  public init(
    width: Int = 2000,
    density: DensityConfig = .default,
    format: OutputFormat = .heif,
    layout: LayoutConfiguration = .default,
    includeMetadata: Bool = true,
    useAccurateTimestamps: Bool = false,
    compressionQuality: Double = 0.4,
    outputdirectory: URL? = nil,
    fullPathInName: Bool = false,
    useMovieColorsForBg: Bool = true,
    backgroundColor: MosaicColor = .defaultGray,
    overlay: OverlayConfiguration = .default,
    gifMode: GifCreationMode = .disabled,
    gifSize: GifSize = .nochange,
    animatedFormat: AnimatedFormat = .webp,
    gifFps: Double = 10
  ) {
    self.width = width
    self.density = density
    self.format = format
    self.layout = layout
    self.includeMetadata = includeMetadata
    self.useAccurateTimestamps = useAccurateTimestamps
    self.compressionQuality = compressionQuality
    self.outputdirectory = outputdirectory
    self.fullPathInName = fullPathInName
    self.useMovieColorsForBg = useMovieColorsForBg
    self.backgroundColor = backgroundColor
    self.overlay = overlay
    self.gifMode = gifMode
    self.gifSize = gifSize
    self.animatedFormat = animatedFormat
    self.gifFps = gifFps
  }

  public init(
    density: DensityConfig = .default,
    outputdirectory: URL? = nil,
    fullPathInName: Bool = false,
    gifMode: GifCreationMode = .disabled,
    gifSize: GifSize = .nochange,
    animatedFormat: AnimatedFormat = .webp,
    gifFps: Double = 10
  ) {
    self.init(
      width: 2000, density: density, format: .heif, layout: .default,
      includeMetadata: true, useAccurateTimestamps: false, compressionQuality: 0.3,
      outputdirectory: outputdirectory, fullPathInName: fullPathInName,
      useMovieColorsForBg: true, backgroundColor: .defaultGray, overlay: .default,
      gifMode: gifMode, gifSize: gifSize, animatedFormat: animatedFormat, gifFps: gifFps)
  }

  public init(
    width: Int = 2000,
    density: DensityConfig = .default,
    format: OutputFormat = .heif,
    layout: LayoutConfiguration = .default,
    includeMetadata: Bool = true,
    useAccurateTimestamps: Bool = false,
    compressionQuality: Double = 0.4,
    outputdirectory: URL? = nil,
    fullPathInName: Bool = false,
    useMovieColorsForBg: Bool = true,
    backgroundColor: MosaicColor = .defaultGray,
    overlay: OverlayConfiguration = .default,
    gifFps: Double = 10
  ) {
    self.init(
      width: width, density: density, format: format, layout: layout,
      includeMetadata: includeMetadata, useAccurateTimestamps: useAccurateTimestamps,
      compressionQuality: compressionQuality, outputdirectory: outputdirectory,
      fullPathInName: fullPathInName, useMovieColorsForBg: useMovieColorsForBg,
      backgroundColor: backgroundColor, overlay: overlay,
      gifMode: .disabled, gifSize: .small, animatedFormat: .webp, gifFps: gifFps)
  }

  /// Creates a MosaicConfiguration instance.
  /// - Note: The `forIphone` parameter no longer controls the background color.
  ///   Use `useMovieColorsForBg` and `backgroundColor` instead.
  @available(
    *, deprecated,
    renamed:
      "init(width:density:format:layout:includeMetadata:useAccurateTimestamps:compressionQuality:outputdirectory:fullPathInName:useMovieColorsForBg:backgroundColor:)"
  )
  public init(
    width: Int = 2000,
    density: DensityConfig = .default,
    format: OutputFormat = .heif,
    layout: LayoutConfiguration = .default,
    includeMetadata: Bool = true,
    useAccurateTimestamps: Bool = false,
    compressionQuality: Double = 0.4,
    outputdirectory: URL? = nil,
    fullPathInName: Bool = false,
    forIphone: Bool
  ) {
    // forIphone == true previously meant solid gray; map that to the new params
    self.init(
      width: width, density: density, format: format, layout: layout,
      includeMetadata: includeMetadata, useAccurateTimestamps: useAccurateTimestamps,
      compressionQuality: compressionQuality, outputdirectory: outputdirectory,
      fullPathInName: fullPathInName, useMovieColorsForBg: !forIphone,
      backgroundColor: .defaultGray, overlay: .default,
      gifMode: .disabled, gifSize: .nochange, animatedFormat: .gif, gifFps: 10)
  }

  /// Default configuration for mosaic generation
  public static var `default`: MosaicConfiguration {
    MosaicConfiguration(
      width: 2000,
      density: .xl,
      format: .heif,
      layout: LayoutConfiguration(layoutType: .custom),
      compressionQuality: 0.4
    )
  }

  public mutating func updateAspectRatio(new: AspectRatio) {
    self.layout.aspectRatio = new
  }

  // MARK: - Helper Methods

  /// Generate a configuration hash string for folder naming
  /// Format: "{width}_{density}_{aspectRatio}_{layoutType}"
  /// Example: "5120_XL_16-9_custom"
  ///
  /// `.auto` ignores width and aspect ratio, so its hash leaves them out and ends with the
  /// screen resolution: `"M_auto-5120x2880@2x"`.
  public var configurationHash: String {
    if layout.layoutType == .auto { return "\(density.name)_\(layoutToken)" }
    let aspectRatioString = layout.aspectRatio.rawValue.replacingOccurrences(of: ":", with: "-")
    return "\(width)_\(density.name)_\(aspectRatioString)_\(layoutToken)"
  }

  /// The layout part of ``configurationHash`` and the `{layout}` template token.
  ///
  /// Every existing layout type is its raw value, unchanged. A `.fixedGrid` token carries every
  /// grid parameter that can change the pixels of an image (rows, columns, fit mode, spacing,
  /// and the tolerance where the fit mode reads it), so changing one never returns an earlier
  /// file when `overwrite` is off:
  /// `fixedGrid-6x8-sp4` for `.adaptCanvas`, `fixedGrid-6x8-letterbox-tol0.02-sp4` otherwise.
  /// `minimumFill` is left out on purpose: it only decides whether a request is accepted.
  ///
  /// A `.auto` token carries the screen's pixel size, and its scale when that isn't 1 (the
  /// frame size depends on it): `auto-1920x1080`, `auto-5120x2880@2x` (I-50).
  internal var layoutToken: String { baseLayoutToken + scenes.nameToken }

  private var baseLayoutToken: String {
    if layout.layoutType == .auto {
      let screen = autoScreen
      let size = "\(layout.layoutType.rawValue)-\(screen.pixelWidth)x\(screen.pixelHeight)"
      return screen.scale == 1 ? size : "\(size)@\(Self.tokenNumber(Double(screen.scale)))x"
    }
    guard layout.layoutType == .fixedGrid, let grid = layout.grid else {
      return layout.layoutType.rawValue
    }
    // The renderer never uses a gutter below 4 px, but it insets every cell by the exact
    // spacing, so the token keeps the exact value: `6.6` and `7.4` give different pixels.
    var token = "fixedGrid-\(grid.rows)x\(grid.columns)"
    if grid.fit != .adaptCanvas {
      token += "-\(grid.fit.rawValue)-tol\(Self.tokenNumber(grid.aspectTolerance))"
    }
    return token + "-sp\(Self.tokenNumber(max(4, Double(layout.spacing))))"
  }

  /// A number for a hash or file name: exact, locale-independent, no trailing zero
  /// (`4`, `12`, `7.4`, `0.035`).
  static func tokenNumber(_ value: Double) -> String {
    if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
    return String(describing: value)
  }

}

/// An enumeration representing the output container formats for animated image export.
public enum AnimatedFormat: String, Codable, Sendable {
  /// Animated GIF format (`com.compuserve.gif`) for universal compatibility.
  case gif
  /// Animated HEIC sequence format (`public.heics`) for high-quality Apple platform export.
  case heic
  /// Animated WebP format (`org.webmproject.webp`) for web-compatible compression.
  case webp

  /// The file extension associated with the format.
  public var fileExtension: String {
    switch self {
    case .gif: return "gif"
    case .heic: return "heics"
    case .webp: return "webp"
    }
  }

  /// The Uniform Type Identifier (UTI) used by `CGImageDestination`.
  public var uti: String {
    switch self {
    case .gif: return "com.compuserve.gif"
    case .heic: return "public.heics"
    case .webp: return "org.webmproject.webp"
    }
  }

  /// A boolean value indicating whether this format can be written on the current platform.
  ///
  /// GIF and HEIC rely on `CGImageDestination`, whereas WebP uses the libwebp encoder from `MosaicKitWebP`.
  public var isWritable: Bool {
    if self == .webp { return true }
    let supported = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
    return supported.contains(uti)
  }
}

/// An enumeration controlling how an animated image is created alongside the mosaic.
public enum GifCreationMode: String, Codable, Sendable {
  /// Do not create any animated images.
  case disabled
  /// Create both the static mosaic and an animated image sequence.
  case withMosaic
  /// Create only the animated image sequence, skipping static mosaic generation.
  case gifOnly
}

/// An enumeration representing the size presets for animated image frames.
public enum GifSize: String, Codable, Sendable {
  /// Preserves the original source video dimensions without downscaling.
  case nochange
  /// Scales frames down to a maximum height of 720 pixels (720p).
  case large
  /// Scales frames down to a maximum height of 540 pixels (540p).
  case small

  /// The string identifier for the size preset.
  public var name: String {
    switch self {
    case .nochange: return "nochange"
    case .large: return "large"
    case .small: return "small"
    }
  }
}

/// An enumeration representing the output formats for video mosaic images.
public enum OutputFormat: String, Codable, Sendable {
  /// Joint Photographic Experts Group format (.jpg).
  case jpeg
  /// Portable Network Graphics format (.png).
  case png
  /// High Efficiency Image Format (.heic).
  case heif
  /// WebP format (.webp), encoded by the `MosaicKitWebP` product.
  case webp

  /// The file extension associated with the output format.
  public var fileExtension: String {
    switch self {
    case .jpeg: return "jpg"
    case .png: return "png"
    case .heif: return "heic"
    case .webp: return "webp"
    }
  }
}

extension MosaicConfiguration {
  /// A copy that draws nothing derived from the source's metadata: no metadata header, a solid
  /// background instead of movie-derived colors, and no ColorDNA strip.
  ///
  /// It saves drawing work, and the header's palette-swatch pass when the header has one, but
  /// it doesn't otherwise change how much of the source is read: the background and ColorDNA
  /// colors come from frames that are decoded anyway. Use ``reduceSourceReads`` to read less.
  /// It is a runtime transformation, not a stored setting, so it never appears in saved templates.
  public func minimal() -> MosaicConfiguration {
    var copy = self
    copy.includeMetadata = false
    copy.useMovieColorsForBg = false
    copy.overlay.colorDNA.show = false
    return copy
  }
}

extension SceneOptions {
  /// The part scene options add to a mosaic's layout token: empty when off, `+sc` for the
  /// defaults, `+sc-<4 hex>` (a stable SHA-256 of the options that change the output) when the
  /// minimum shot is set. `writeSidecar` and the detector never appear.
  var nameToken: String {
    guard mode == .on else { return "" }
    guard let minimumShotDuration else { return "+sc" }
    let digest = SHA256.hash(data: Data("minimumShotDuration=\(minimumShotDuration)".utf8))
    return "+sc-" + digest.prefix(2).map { String(format: "%02x", $0) }.joined()
  }
}

extension MosaicConfiguration {
  /// A copy that pins the batch's run date and order, for a caller that generates a batch one
  /// video at a time with `MosaicGeneratorCoordinator.generateMosaic(for:config:forIphone:progressHandler:)`.
  ///
  /// `generateMosaicsforbatch` and
  /// `generateMosaicsForFiles` pin both
  /// themselves. A single-video call does not, so each file would get `{index}` 001 and its own
  /// start time for `{date}`, `{time}`, `{year}`, `{month}`, `{day}` and the default names'
  /// timestamp, in the folder, file and animation templates. Generate every video of the batch
  /// with the returned configuration and the names are the ones the batch entry points give and
  /// ``planOutputs(for:runDate:)`` reports for the same list and date.
  ///
  /// Pinning is not persisted and is not part of ``configId``. A video that is not in `videos`
  /// ranks 1. The batch entry points and ``planOutputs(for:runDate:)`` keep a pinned date and
  /// order instead of replacing them with their own list.
  ///
  /// - Parameters:
  ///   - videos: The batch in order; `{index}` is the position (first occurrence of a URL) in this list.
  ///   - runDate: The batch's start time. Defaults to now.
  public func pinnedForBatch(_ videos: [VideoInput], runDate: Date = Date()) -> MosaicConfiguration
  {
    pinnedForBatch(sources: videos.map(\.url), runDate: runDate)
  }

  /// Same as ``pinnedForBatch(_:runDate:)``, from the source URLs.
  public func pinnedForBatch(sources: [URL], runDate: Date = Date()) -> MosaicConfiguration {
    var copy = self
    copy.runDate = runDate
    copy.batchRanks = BatchRanks(sources: sources)
    return copy
  }
}
