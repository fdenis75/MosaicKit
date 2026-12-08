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
    public var outputdirectory:  URL? = nil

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

    /// Whether to overwrite existing output files. When `false` (default),
    /// generation short-circuits and returns the existing URL if the output
    /// file already exists at the resolved path.
    public var overwrite: Bool = false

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
    /// When set, the template is resolved against the following tokens
    /// (unknown tokens are left as-is, empty tokens are skipped):
    /// `{root}`, `{hash}`, `{width}`, `{density}`, `{aspectRatio}`, `{layout}`,
    /// `{date}`, `{time}`. Ignored when `createOutputSubdirectory` is `false`.
    public var outputDirectoryTemplate: String? = nil

    /// Optional token-based template controlling the output filename.
    ///
    /// When `nil` (default), the legacy filename layout is used. When set, the
    /// template is resolved against the following tokens: `{name}`, `{ext}`,
    /// `{width}`, `{density}`, `{aspectRatio}`, `{layout}`, `{hash}`,
    /// `{scenes}` (`scenes` or `noscenes`), `{service}`, `{creator}`, `{date}`. The template must end
    /// with `{ext}` or a literal extension; if no extension is present,
    /// `.{ext}` is appended automatically.
    public var filenameTemplate: String? = nil

    // MARK: - Codable

    /// Values for keys that configurations saved by older versions don't have (I-24). They
    /// match the designated initializer's defaults. Every key added after 1.0 falls back to
    /// one of these: `overlay` (1.1.0); `gifMode`, `gifSize`, `animatedFormat` (1.1.11);
    /// `overwrite` (1.1.16); `gifFps` (1.4.0); `createOutputSubdirectory` (1.6.0);
    /// `reduceSourceReads` (1.17.0).
    /// Add new keys here, never as a required `decode`.
    private enum MissingKeyDefault {
        static let overlay = OverlayConfiguration.default
        static let gifMode = GifCreationMode.disabled
        static let gifSize = GifSize.nochange
        static let animatedFormat = AnimatedFormat.webp
        static let gifFps: Double = 10
        static let overwrite = false
        static let createOutputSubdirectory = true
        static let reduceSourceReads = false
        static let scenes = SceneOptions.off
        static let sceneMarking = SceneMarking.default
    }

    /// The screen ``LayoutType/auto`` fills, resolved once per generation so the layout and the
    /// file name agree. Not persisted; `nil` means "look the screen up now".
    var pinnedScreen: AutoScreen?

    /// The batch's start time, set once by the coordinator so every file of a batch gets the same
    /// default-name timestamp. Not persisted. `nil` means each generation uses its own start time.
    var runDate: Date?

    /// A copy with ``runDate`` set to now, unless a batch already set it.
    func withRunDate() -> MosaicConfiguration {
        var copy = self
        copy.runDate = runDate ?? Date()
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
             reduceSourceReads, scenes, sceneMarking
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
        overlay = try container.decodeIfPresent(OverlayConfiguration.self, forKey: .overlay) ?? MissingKeyDefault.overlay
        gifMode = try container.decodeIfPresent(GifCreationMode.self, forKey: .gifMode) ?? MissingKeyDefault.gifMode
        gifSize = try container.decodeIfPresent(GifSize.self, forKey: .gifSize) ?? MissingKeyDefault.gifSize
        animatedFormat = try container.decodeIfPresent(AnimatedFormat.self, forKey: .animatedFormat) ?? MissingKeyDefault.animatedFormat
        gifFps = try container.decodeIfPresent(Double.self, forKey: .gifFps) ?? MissingKeyDefault.gifFps
        overwrite = try container.decodeIfPresent(Bool.self, forKey: .overwrite) ?? MissingKeyDefault.overwrite
        // A missing key keeps the previous, unconditional subdirectory creation.
        createOutputSubdirectory = try container.decodeIfPresent(Bool.self, forKey: .createOutputSubdirectory)
            ?? MissingKeyDefault.createOutputSubdirectory
        outputDirectoryTemplate = try container.decodeIfPresent(String.self, forKey: .outputDirectoryTemplate)
        filenameTemplate = try container.decodeIfPresent(String.self, forKey: .filenameTemplate)
        reduceSourceReads = try container.decodeIfPresent(Bool.self, forKey: .reduceSourceReads)
            ?? MissingKeyDefault.reduceSourceReads
        scenes = try container.decodeIfPresent(SceneOptions.self, forKey: .scenes) ?? MissingKeyDefault.scenes
        sceneMarking = try container.decodeIfPresent(SceneMarking.self, forKey: .sceneMarking)
            ?? MissingKeyDefault.sceneMarking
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
        try container.encode(createOutputSubdirectory, forKey: .createOutputSubdirectory)
        try container.encodeIfPresent(outputDirectoryTemplate, forKey: .outputDirectoryTemplate)
        try container.encodeIfPresent(filenameTemplate, forKey: .filenameTemplate)
        try container.encode(reduceSourceReads, forKey: .reduceSourceReads)
        try container.encode(scenes, forKey: .scenes)
        try container.encode(sceneMarking, forKey: .sceneMarking)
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
        self.init(width: 2000, density: density, format: .heif, layout: .default,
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
        self.init(width: width, density: density, format: format, layout: layout,
                  includeMetadata: includeMetadata, useAccurateTimestamps: useAccurateTimestamps,
                  compressionQuality: compressionQuality, outputdirectory: outputdirectory,
                  fullPathInName: fullPathInName, useMovieColorsForBg: useMovieColorsForBg,
                  backgroundColor: backgroundColor, overlay: overlay,
                  gifMode: .disabled, gifSize: .small, animatedFormat: .webp, gifFps: gifFps)
    }
    
    /// Creates a MosaicConfiguration instance.
    /// - Note: The `forIphone` parameter no longer controls the background color.
    ///   Use `useMovieColorsForBg` and `backgroundColor` instead.
    @available(*, deprecated, renamed: "init(width:density:format:layout:includeMetadata:useAccurateTimestamps:compressionQuality:outputdirectory:fullPathInName:useMovieColorsForBg:backgroundColor:)")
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
        self.init(width: width, density: density, format: format, layout: layout,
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

    public mutating func updateAspectRatio(new: AspectRatio)
    {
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
        guard layout.layoutType == .fixedGrid, let grid = layout.grid else { return layout.layoutType.rawValue }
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
    private static func tokenNumber(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return String(describing: value)
    }

    /// Returns the URL where the animated image would be saved for a given video.
    /// Placed in the same directory as the mosaic, same base filename, with the
    /// extension determined by `animatedFormat` (`.gif`, `.heics`, or `.webp`).
    ///
    /// - Parameters:
    ///   - referenceDate: The date/time used to resolve `{date}`/`{time}`
    ///   tokens in `outputDirectoryTemplate`. Defaults to `Date()`; callers that
    ///   also call `generateOutputDirectory(...)` for the same logical save
    ///   operation (e.g. an existence check followed by the actual save) should
    ///   pass the same `referenceDate` to both so a `{time}` token can't resolve
    ///   to two different directories.
    ///   - video: Source video used to resolve the output path.
    public func animatedOutputURL(for video: VideoInput, referenceDate: Date? = nil) -> URL {
        let referenceDate = referenceDate ?? runDate ?? Date()
        let rootFolder = outputdirectory ?? video.url.deletingLastPathComponent()
        let outputDir = generateOutputDirectory(rootDirectory: rootFolder, videoInput: video, referenceDate: referenceDate)
        let originalFilename = video.outputBaseName
        let mosaicFilename = generateFilename(originalFilename: originalFilename, videoInput: video, referenceDate: referenceDate)

        let animFilename = "\(gifSize.name) -" + (mosaicFilename as NSString).deletingPathExtension + ".\(animatedFormat.fileExtension)"
        return outputDir.appendingPathComponent(animFilename)
    }

    /// Returns the URL where the animated GIF would be saved for a given video.
    @available(*, deprecated, renamed: "animatedOutputURL(for:)")
    public func gifOutputURL(for video: VideoInput) -> URL {
        animatedOutputURL(for: video)
    }

    /// Sanitize a string for use in file paths
    private static func sanitizeForFilePath(_ string: String) -> String {
        let invalidCharacters = CharacterSet(charactersIn: "/:@#$%^&*(){}[]|\\<>?\"'+,=!`~;")
        let components = string.components(separatedBy: invalidCharacters)
        return components.joined(separator: "_").replacingOccurrences(of: " ", with: "_")
    }

    /// Generate the structured output path.
    /// Format: `{rootDir}/{configHash}/`
    /// - Parameters:
    ///   - rootDirectory: The root directory for output
    ///   - videoInput: The video input (used for template token resolution)
    ///   - referenceDate: The date/time used to resolve `{date}`/`{time}` tokens
    ///     in `outputDirectoryTemplate`. Defaults to `Date()`; callers that
    ///     resolve the output directory more than once for the same logical
    ///     save operation (e.g. an existence check followed by the actual
    ///     save) should pass the same `referenceDate` to every call so a
    ///     `{time}` token can't resolve to two different directories.
    /// - Returns: The full output directory URL
    public func generateOutputDirectory(rootDirectory: URL, videoInput: VideoInput, referenceDate: Date = Date()) -> URL {
        // Skip subdirectory creation entirely when disabled.
        guard createOutputSubdirectory else {
            return rootDirectory
        }

        // When a custom template is provided, resolve it instead of the legacy layout.
        if let template = outputDirectoryTemplate {
            return resolveDirectoryTemplate(template, rootURL: rootDirectory, videoInput: videoInput, referenceDate: referenceDate)
        }

        var path = rootDirectory

        // Add configuration hash
        path = path.appendingPathComponent(configurationHash)

        return path
    }

    /// Resolve `outputDirectoryTemplate` against the available token set.
    ///
    /// - Parameters:
    ///   - template: The raw template string containing `{token}` placeholders.
    ///   - rootURL: The root URL used to substitute `{root}` and as the
    ///     absolute base for the resulting URL.
    ///   - videoInput: Source of `{service}`, `{creator}`, and related tokens.
    ///   - referenceDate: The date/time used to resolve `{date}`/`{time}`.
    /// - Returns: The resolved output directory URL.
    private func resolveDirectoryTemplate(
        _ template: String,
        rootURL: URL,
        videoInput: VideoInput,
        referenceDate: Date
    ) -> URL {
        let today = Self.todayString(referenceDate)
        let now = Self.timeString(referenceDate)
        let values: [String: String?] = [
            "root": rootURL.path,
            "hash": configurationHash,
            "width": String(width),
            "density": density.name,
            "aspectRatio": layout.aspectRatio.rawValue.replacingOccurrences(of: ":", with: "-"),
            "layout": layoutToken,
            "date": today,
            "time": now
        ]

        // Split template by "/" so that empty components (from nil tokens) can
        // be filtered out cleanly. The `{root}` token, when present, is always
        // taken as the absolute base — even if it isn't the first component.
        let components = template.split(separator: "/", omittingEmptySubsequences: false).map(String.init)

        var resolvedRoot: URL = rootURL
        var trailing: [String] = []
        var sawRoot = false

        for (idx, component) in components.enumerated() {
            // Replace tokens in this component; skip the component if it
            // resolves to an empty string (e.g. nil service/creator).
            let resolved = Self.applyTokens(to: component, values: values)

            if !sawRoot && component.contains("{root}") {
                // Use the root URL itself; any extra literal text around
                // {root} is appended as a sub-path component if non-empty.
                resolvedRoot = rootURL
                let extra = resolved.replacingOccurrences(of: rootURL.path, with: "")
                let trimmed = extra.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !trimmed.isEmpty {
                    trailing.append(trimmed)
                }
                sawRoot = true
                continue
            }

            // Skip empty resolved components (e.g. when {service} was nil).
            if resolved.isEmpty { continue }

            // If the very first segment is an absolute path (e.g. user-supplied
            // "/Volumes/Foo"), treat it as the absolute base.
            if idx == 0 && !sawRoot && resolved.hasPrefix("/") {
                resolvedRoot = URL(fileURLWithPath: resolved)
                sawRoot = true
                continue
            }

            trailing.append(resolved)
        }

        var result = resolvedRoot
        for part in trailing {
            result = result.appendingPathComponent(part)
        }
        return result
    }

    /// Generate the output filename.
    /// Format: {originalFilename}_mosaic_{yyyy-MM-dd_HH-mm-ss}.{extension}
    /// Or with fullPathInName: _volumes_ext-3_dir1_dir2_{originalFilename}_mosaic_{timestamp}.{extension}
    /// The timestamp is `referenceDate`; every file of one batch gets the same one.
    /// - Parameters:
    ///   - originalFilename: The original video filename
    ///   - videoInput: The video input; its URL gives the path when `fullPathInName` is set
    ///   - referenceDate: Timestamp for the default name; `nil` uses `runDate`, else now
    /// - Returns: The sanitized filename (default: `<name>_mosaic_<timestamp>.<ext>`)
    public func generateFilename(originalFilename: String, videoInput: VideoInput, referenceDate: Date? = nil) -> String {
        if let template = filenameTemplate {
            return resolveFilenameTemplate(
                template,
                originalFilename: originalFilename,
                videoInput: videoInput
            )
        }

        let sanitizedName = Self.sanitizeForFilePath(originalFilename)

        // Build base filename
        var filename: String

        if fullPathInName {
            // Include full path: _volumes_ext-3_dir1_dir2_movie
            let fullPath = videoInput.url.deletingLastPathComponent().path
            let pathComponents = fullPath.components(separatedBy: "/").filter { !$0.isEmpty }
            let sanitizedPath = pathComponents.map { Self.sanitizeForFilePath($0) }.joined(separator: "_")
            filename = "_\(sanitizedPath)_\(sanitizedName)"
        } else {
            filename = sanitizedName
        }

        // Truncate if too long (reserve space for suffix)
        let maxBaseLength = 200
        if filename.count > maxBaseLength {
            filename = String(filename.prefix(maxBaseLength))
        }

        // Default name: the run's timestamp, not the hash (the folder already carries the hash).
        return "\(filename)_mosaic_\(Self.timestampString(referenceDate ?? runDate ?? Date())).\(format.fileExtension)"
    }

    /// Resolve `filenameTemplate` against the available token set.
    /// The template must end with `{ext}` or a literal extension; if no
    /// extension is detected, `.{ext}` is appended automatically.
    private func resolveFilenameTemplate(
        _ template: String,
        originalFilename: String,
        videoInput: VideoInput
    ) -> String {
        let today = Self.todayString(Date())
        var filename: String
        let sanitizedName: String = Self.sanitizeForFilePath(originalFilename)
        if fullPathInName {
            // Include full path: _volumes_ext-3_dir1_dir2_movie
            let fullPath = videoInput.url.deletingLastPathComponent().path
            let pathComponents = fullPath.components(separatedBy: "/").filter { !$0.isEmpty }
            let sanitizedPath = pathComponents.map { Self.sanitizeForFilePath($0) }.joined(separator: "_")
            filename = "_\(sanitizedPath)_\(sanitizedName)"
            // Keep room for the rest of the template within the 255-byte file name limit. The
            // front of the path goes first, so the video's own name stays.
            while filename.utf8.count > 200 { filename.removeFirst() }
        } else {
            filename = sanitizedName
        }
        
        let values: [String: String?] = [
            "name": filename,
            "ext": format.fileExtension,
            "width": String(width),
            "density": density.name,
            "aspectRatio": layout.aspectRatio.rawValue.replacingOccurrences(of: ":", with: "-"),
            "layout": layoutToken,
            "hash": configurationHash,
            "scenes": scenes.mode == .on ? "scenes" : "noscenes",
            "date": today
        ]

        var resolved = Self.applyTokens(to: template, values: values)

        // Ensure the filename ends with an extension. The template can end
        // with `{ext}` (already substituted) or a literal extension; if not,
        // append `.{ext}` automatically.
        let lastPathExt = (resolved as NSString).pathExtension
        if lastPathExt.isEmpty {
            resolved = "\(resolved).\(format.fileExtension)"
        }

        return resolved
    }

    /// Substitute `{token}` placeholders in `input` using the provided value
    /// map. Tokens whose value is `nil` resolve to an empty string. Unknown
    /// tokens are left untouched.
    fileprivate static func applyTokens(to input: String, values: [String: String?]) -> String {
        var output = input
        for (key, value) in values {
            let placeholder = "{\(key)}"
            guard output.contains(placeholder) else { continue }
            let replacement = value ?? ""
            output = output.replacingOccurrences(of: placeholder, with: replacement)
        }
        return output
    }

    /// `date` formatted as `yyyy-MM-dd`.
    fileprivate static func todayString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// `date` formatted as `yyyy-MM-dd_HH-mm-ss` (default file name suffix).
    fileprivate static func timestampString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter.string(from: date)
    }

    /// `date` formatted as `HH-mm-ss` (filesystem-safe, no colons).
    fileprivate static func timeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH-mm-ss"
        return formatter.string(from: date)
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
        case .gif:  return "gif"
        case .heic: return "heics"
        case .webp: return "webp"
        }
    }

    /// The Uniform Type Identifier (UTI) used by `CGImageDestination`.
    public var uti: String {
        switch self {
        case .gif:  return "com.compuserve.gif"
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
