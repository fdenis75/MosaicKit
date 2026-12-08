import Foundation
import AVFoundation
import CoreImage
import OSLog
import Metal
import VideoToolbox
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Thread-safe accumulator for per-frame average colours used by the Color DNA strip.
private actor FrameColorCollector {
    private let signposter = OSSignposter(subsystem: "com.mosaicKit", category: "frame-color-collector")
    private var colors: [Int: CGColor] = [:]

    func store(_ color: CGColor, at index: Int) {
        signposter.emitEvent("store")
        let intervalState = signposter.beginInterval("store")
        defer { signposter.endInterval("store", intervalState) }
        colors[index] = color
    }

    /// Returns colours sorted by frame index (temporal order), up to `count` entries.
    func orderedColors(count: Int) -> [CGColor] {
        signposter.emitEvent("orderedColors")
        let intervalState = signposter.beginInterval("orderedColors")
        defer { signposter.endInterval("orderedColors", intervalState) }
        return (0..<count).compactMap { colors[$0] }
    }
}

/// The pixel samples of the tiles the movie-color background is built from.
private actor BackgroundSampleCollector {
    private var samples: [Int: [SIMD3<UInt8>]] = [:]

    func store(_ pixels: [SIMD3<UInt8>], at index: Int) {
        samples[index] = pixels
    }

    /// In tile order, so the result does not depend on which frame was decoded first.
    func ordered() -> [SIMD3<UInt8>] {
        samples.sorted { $0.key < $1.key }.flatMap(\.value)
    }
}

/// A Metal-accelerated implementation of the MosaicGeneratorProtocol
public actor MetalMosaicGenerator: MosaicGeneratorProtocol {
    // MARK: - Properties
    
    private static let staticSignposter = OSSignposter(subsystem: "com.mosaicKit", category: "metal-mosaic-generator")
    private let logger = Logger(subsystem: "com.mosaicKit", category: "metal-mosaic-generator")
    private let metalProcessor: MetalImageProcessor
    private let layoutProcessor: LayoutProcessor
    private let signposter = OSSignposter(subsystem: "com.mosaicKit", category: "metal-mosaic-generator")

    private var generationTasks: [UUID: [UUID: Task<URL, Error>]] = [:]
    private var imageGenerationTasks: [UUID: [UUID: Task<CGImage, Error>]] = [:]
    /// Cancellers of thumbnail extractions and exports, keyed like `generationTasks`.
    private var thumbnailTaskCancellers: [UUID: [UUID: @Sendable () -> Void]] = [:]
    private var progressHandlerRevisions: [UUID: UUID] = [:]
    private var progressHandlers: [UUID: @Sendable (MosaicGenerationProgress) -> Void] = [:]
    
    // Performance metrics
    private var lastGenerationTime: CFAbsoluteTime = 0
    private var totalGenerationTime: CFAbsoluteTime = 0
    private var generationCount: Int = 0
    private let thumbnailProcessor: ThumbnailProcessor
    private var sceneProvider: (any SceneAnalysisProviding)?
    
    // MARK: - Initialization
    
    /// Initialize a new Metal-accelerated mosaic generator
    /// - Parameter layoutProcessor: The layout processor to use
    public init(layoutProcessor: LayoutProcessor = LayoutProcessor()) throws {
        try self.init(layoutProcessor: layoutProcessor, sceneProvider: nil)
    }

    /// Scene analyses are kept in `sceneCache`; use this to choose where (for example, an app's own
    /// folder). Mirrors ``PreviewVideoGenerator/init(sceneCache:)``. The default is
    /// ``SceneAnalyzer/defaultCacheRoot``.
    public init(layoutProcessor: LayoutProcessor = LayoutProcessor(), sceneCache: any SceneAnalysisCache) throws {
        try self.init(layoutProcessor: layoutProcessor, sceneCache: sceneCache, detectors: .shared)
    }

    /// Same, keeping the analyses in `sceneCacheRoot` (a ``DiskSceneCache`` there).
    public init(layoutProcessor: LayoutProcessor = LayoutProcessor(), sceneCacheRoot: URL) throws {
        try self.init(layoutProcessor: layoutProcessor, sceneCache: DiskSceneCache(root: sceneCacheRoot), detectors: .shared)
    }

    /// Same, with the detectors chosen too (tests and tools).
    init(layoutProcessor: LayoutProcessor = LayoutProcessor(), sceneCache: any SceneAnalysisCache, detectors: SceneDetectorRegistry) throws {
        try self.init(layoutProcessor: layoutProcessor, sceneProvider: SceneAnalyzer(cache: sceneCache, detectors: detectors))
    }

    init(layoutProcessor: LayoutProcessor = LayoutProcessor(), sceneCacheRoot: URL, detectors: SceneDetectorRegistry) throws {
        try self.init(layoutProcessor: layoutProcessor, sceneCache: DiskSceneCache(root: sceneCacheRoot), detectors: detectors)
    }

    /// Same, with the scene analysis supplied by `sceneProvider` (tests and tools). `nil` uses a
    /// `SceneAnalyzer` with the default disk cache, created on first use.
    init(layoutProcessor: LayoutProcessor = LayoutProcessor(), sceneProvider: (any SceneAnalysisProviding)?) throws {
        Self.staticSignposter.emitEvent("init")
        let intervalState = Self.staticSignposter.beginInterval("init")
        defer { Self.staticSignposter.endInterval("init", intervalState) }
        self.layoutProcessor = layoutProcessor
        self.thumbnailProcessor = ThumbnailProcessor(config: .default)
        self.metalProcessor = try MetalImageProcessor()
        self.sceneProvider = sceneProvider
    }

    /// The injected provider, else one `SceneAnalyzer` per generator on the default disk cache.
    private func resolvedSceneProvider() -> any SceneAnalysisProviding {
        if let sceneProvider { return sceneProvider }
        let analyzer = SceneAnalyzer(cache: DiskSceneCache(root: SceneAnalyzer.defaultCacheRoot))
        sceneProvider = analyzer
        return analyzer
    }
    
    // MARK: - MosaicGenerating
    

    /// Generate a mosaic for a video using Metal acceleration
    /// - Parameters:
    ///   - video: The video to generate a mosaic for
    ///   - config: The configuration for mosaic generation
    ///   - forIphone: Selects the legacy single-column iPhone layout.
    /// - Returns: The URL of the generated mosaic image
    public func generate(for video: VideoInput, config: MosaicConfiguration, forIphone: Bool = false) async throws -> URL {
        try await RemoteReadMeter.measure(url: video.url, operation: "mosaic") {
            try await generateUnmetered(for: video, config: config, forIphone: forIphone)
        }
    }

    private func generateUnmetered(for video: VideoInput, config: MosaicConfiguration, forIphone: Bool) async throws -> URL {
        signposter.emitEvent("generate")
        let intervalState = signposter.beginInterval("generate")
        defer { signposter.endInterval("generate", intervalState) }
        try config.validate()
        try config.validateOutputLocation(for: video)
        let config = Self.pinningScreen(config)
        let videoID = video.id

        try Task.checkCancellation()
        let attemptID = UUID()
        layoutProcessor.mosaicAspectRatio = config.layout.aspectRatio.ratio

        // Resolved once and reused for both the existence check below and the
        // actual save, so a `{time}` token in outputDirectoryTemplate can't
        // resolve to a different directory between the two (generation can
        // take many seconds).
        let referenceDate = config.runDate ?? Date()

        let attemptProgressHandler = progressHandlers[videoID]
        let handlerRevision = progressHandlerRevisions[videoID]
        let task = Task<URL, Error> {
            let startTime = CFAbsoluteTimeGetCurrent()
            defer { trackPerformance(startTime: startTime) }

            try Task.checkCancellation()

            // Early-exit: if the output already exists and `overwrite` is false,
            // skip generation entirely and return the existing URL.
            if !config.overwrite {
                if config.gifMode == .gifOnly {
                    let animURL = config.animatedOutputURL(for: video, referenceDate: referenceDate)
                    if SecurityScopedAccess.withAccess(to: animURL.deletingLastPathComponent(), { FileManager.default.fileExists(atPath: animURL.path) }) {
                        logger.debug("⏭️ Animation already exists, skipping generation: \(animURL.path)")
                        return animURL
                    }
                } else {
                    let rootFolder = config.outputdirectory ?? video.url.deletingLastPathComponent()
                    let outputDir = config.generateOutputDirectory(rootDirectory: rootFolder, videoInput: video, referenceDate: referenceDate)
                    let originalFilename = video.outputBaseName
                    let filename = config.generateFilename(originalFilename: originalFilename, videoInput: video, referenceDate: referenceDate)
                    let mosaicURL = outputDir.appendingPathComponent(filename)
                    if SecurityScopedAccess.withAccess(to: outputDir, { FileManager.default.fileExists(atPath: mosaicURL.path) }) {
                        if config.gifMode == .withMosaic {
                            let animationURL = config.animatedOutputURL(for: video, referenceDate: referenceDate)
                            if !FileManager.default.fileExists(atPath: animationURL.path) {
                                let source = try await SourceRouter.prepare(video.url, reduceReads: config.reduceSourceReads)
                                let duration = try await Self.duration(of: video, source: source)
                                guard duration.isFinite, duration > 0 else { throw MosaicError.invalidVideo("Invalid duration") }
                                // The same layout `planMosaic` computes (P2): one shared helper.
                                let (_, layout) = try makeLayout(for: video, duration: duration, config: config,
                                                                 forIphone: forIphone, progressHandler: nil)
                                // `config.overwrite` is false on this path.
                                try await exportAnimation(for: video, source: source, layout: layout, config: config,
                                              forIphone: forIphone, to: animationURL)
                            }
                        }
                        return mosaicURL
                    }
                }
            }
    
            let plan = try await planMosaic(for: video, config: config, forIphone: forIphone,
                                            progressHandler: attemptProgressHandler)
            let source = plan.source
            let layout = plan.layout
            let plannedConfig = plan.config

            let layoutTime = CFAbsoluteTimeGetCurrent()
            let executionTime = layoutTime - startTime
            logger.debug("layout process in \(executionTime) seconds")

            // Animation-only mode: skip mosaic entirely
            if plannedConfig.gifMode == .gifOnly {
                let animURL = config.animatedOutputURL(for: video, referenceDate: referenceDate)
                try SecurityScopedAccess.withAccess(to: animURL.deletingLastPathComponent()) {
                    try FileManager.default.createDirectory(
                        at: animURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true,
                        attributes: nil
                    )
                }
                try await exportAnimation(for: video, source: source, layout: layout, config: plannedConfig,
                                              forIphone: forIphone, to: animURL)
                logger.debug("💾 Animation-only saved to: \(animURL.path)")
                return animURL
            }

            let mosaic = try await composeMosaic(for: video, plan: plan, forIphone: forIphone,
                                                 progressHandler: attemptProgressHandler)

            attemptProgressHandler?(MosaicGenerationProgress(
                video: video,
                progress: 0.9,
                status: .savingMosaic
            ))
            // Save the mosaic to disk
            let mosaicURL = try await saveMosaic(
                mosaic,
                for: video,
                config: config,
                forIphone: forIphone,
                referenceDate: referenceDate,
                sceneSidecar: Self.sceneSidecar(for: plan)
            )

            attemptProgressHandler?(MosaicGenerationProgress(
                video: video,
                progress: 0.999,
                status: .savingMosaic
            ))

            // Generate animated image alongside the mosaic when requested
            if plannedConfig.gifMode == .withMosaic {
                let animURL = config.animatedOutputURL(for: video, referenceDate: referenceDate)

                if FileManager.default.fileExists(atPath: animURL.path) && !plannedConfig.overwrite {
                    logger.debug("⏭️ Animation already exists, skipping animation save: \(animURL.path)")
                } else {
                    try await exportAnimation(for: video, source: source, layout: layout, config: plannedConfig,
                                              forIphone: forIphone, to: animURL)
                    logger.debug("💾 Animation saved to: \(animURL.path)")
                }
            }

            return mosaicURL
        }

        generationTasks[videoID, default: [:]][attemptID] = task
        defer {
            generationTasks[videoID]?[attemptID] = nil
            if generationTasks[videoID]?.isEmpty == true { generationTasks[videoID] = nil }
            releaseProgressHandler(videoID: videoID, revision: handlerRevision)
        }

        // Bridge caller cancellation into the internal task: without this,
        // cancelling the awaiting task (e.g. a coordinator wrapper) would leave
        // the generation running to completion in the background.
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Generate a mosaic image for a video without saving to disk
    /// - Parameters:
    ///   - video: The video to generate a mosaic for
    ///   - config: The configuration for mosaic generation
    ///   - forIphone: Whether to use iPhone-optimized layout
    /// - Returns: The generated mosaic as a CGImage
    public func generateMosaicImage(for video: VideoInput, config: MosaicConfiguration, forIphone: Bool = false) async throws -> CGImage {
        try await RemoteReadMeter.measure(url: video.url, operation: "mosaic-image") {
            try await generateMosaicImageUnmetered(for: video, config: config, forIphone: forIphone)
        }
    }

    private func generateMosaicImageUnmetered(for video: VideoInput, config: MosaicConfiguration, forIphone: Bool) async throws -> CGImage {
        signposter.emitEvent("generateMosaicImage")
        let intervalState = signposter.beginInterval("generateMosaicImage")
        defer { signposter.endInterval("generateMosaicImage", intervalState) }
        try config.validate()
        let config = Self.pinningScreen(config)
        let videoID = video.id
        let attemptID = UUID()
        layoutProcessor.mosaicAspectRatio = config.layout.aspectRatio.ratio

        // Run the generation in a tracked task so cancel(for:) / cancelAll() reach
        // in-memory image generation the same way they reach file generation.
        let attemptProgressHandler = progressHandlers[videoID]
        let handlerRevision = progressHandlerRevisions[videoID]
        let task = Task<CGImage, Error> {
            let startTime = CFAbsoluteTimeGetCurrent()
            defer { trackPerformance(startTime: startTime) }
            try Task.checkCancellation()
            return try await performMosaicImageGeneration(for: video, config: config, forIphone: forIphone, attemptProgressHandler: attemptProgressHandler)
        }

        imageGenerationTasks[videoID, default: [:]][attemptID] = task
        defer {
            imageGenerationTasks[videoID]?[attemptID] = nil
            if imageGenerationTasks[videoID]?.isEmpty == true { imageGenerationTasks[videoID] = nil }
            releaseProgressHandler(videoID: videoID, revision: handlerRevision)
        }

        // Bridge caller cancellation into the tracked task (see generate(for:config:forIphone:)).
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Body of `generateMosaicImage(for:config:forIphone:)` — runs inside the tracked task.
    private func performMosaicImageGeneration(for video: VideoInput, config: MosaicConfiguration, forIphone: Bool, attemptProgressHandler: (@Sendable (MosaicGenerationProgress) -> Void)?) async throws -> CGImage {
        signposter.emitEvent("performMosaicImageGeneration")
        let intervalState = signposter.beginInterval("performMosaicImageGeneration")
        defer { signposter.endInterval("performMosaicImageGeneration", intervalState) }
        let plan = try await planMosaic(for: video, config: config, forIphone: forIphone,
                                        progressHandler: attemptProgressHandler)
        let mosaic = try await composeMosaic(for: video, plan: plan, forIphone: forIphone,
                                             progressHandler: attemptProgressHandler)

        attemptProgressHandler?(MosaicGenerationProgress(
            video: video,
            progress: 1.0,
            status: .completed
        ))

        try Task.checkCancellation()
        return mosaic
    }

    // MARK: - Shared composition path (S-2)

    /// Inputs of one mosaic composition, resolved once per attempt.
    struct MosaicPlan {
        let source: PreparedSource
        let layout: MosaicLayout
        /// The caller's configuration with the aspect ratio snapped to the computed layout.
        let config: MosaicConfiguration
        /// How the cells are sampled: the legacy policy, or the scene plan's explicit times.
        let sampling: ThumbnailProcessor.FrameSamplingPolicy
        /// Shot shown by each cell; empty unless scenes were applied.
        let cellShotIndex: [Int]
        /// What scene analysis did; `nil` when scenes are off or analysis was skipped.
        let sceneReport: SceneReport?
        /// Fingerprint of the analysed video, for the scene sidecar.
        var sceneFingerprint: String = ""
    }

    /// Validates the source, reports `.countingThumbnails` and `.computingLayout`, and computes
    /// the layout. Shared by `generate(for:config:forIphone:)` and
    /// `generateMosaicImage(for:config:forIphone:)`.
    func planMosaic(
        for video: VideoInput,
        config: MosaicConfiguration,
        forIphone: Bool,
        progressHandler: (@Sendable (MosaicGenerationProgress) -> Void)?
    ) async throws -> MosaicPlan {
        if config.scenes.mode == .on {
            progressHandler?(MosaicGenerationProgress(video: video, progress: 0.00, status: .detectingScenes))
        }
        let source = try await SourceRouter.prepare(video.url, reduceReads: config.reduceSourceReads)
        if case .asset(let asset) = source { try await Self.checkTransportStreamReadable(asset, url: video.url) }
        let duration = try await Self.duration(of: video, source: source)
        guard duration.isFinite, duration > 0, config.width > 0, config.width <= 16_384, (video.width ?? 1).isFinite, (video.height ?? 1).isFinite, (video.width ?? 1) > 0, (video.height ?? 1) > 0 else { throw MosaicError.invalidVideo("Invalid duration or dimensions") }
        if duration < 5.0 {
            throw MosaicError.invalidVideo("video too short")
        }
        let (frameCount, layout) = try makeLayout(
            for: video, duration: duration, config: config, forIphone: forIphone, progressHandler: progressHandler
        )
        logger.debug("📐 Generation plan for \(video.title) - width: \(config.width), density: \(config.density.name), requested frames: \(frameCount), layout positions: \(layout.positions.count), mosaic size: \(Int(layout.mosaicSize.width))x\(Int(layout.mosaicSize.height))")

        var adjustedConfig = config
        adjustedConfig.updateAspectRatio(new: AspectRatio.findNearest(to: layout.mosaicSize))

        var sampling = Self.samplingPolicy(for: config, forIphone: forIphone)
        var resolution = MosaicScenePlan.Resolution.legacy
        if config.scenes.mode == .on {
            progressHandler?(MosaicGenerationProgress(video: video, progress: 0.00, status: .detectingScenes))
            resolution = try await resolveScenes(
                for: video, source: source, duration: duration, options: config.scenes,
                cellCount: layout.positions.count)
            if !resolution.times.isEmpty { sampling = .explicit(resolution.times) }
        }
        return MosaicPlan(source: source, layout: layout, config: adjustedConfig, sampling: sampling,
                          cellShotIndex: resolution.shotIndexByCell, sceneReport: resolution.report,
                          sceneFingerprint: resolution.fingerprint)
    }

    /// Scene analysis for one mosaic. Cancellation is rethrown as `CancellationError` (the coordinator
    /// reports `.cancelled`); every other failure is typed. There is no silent fall back to legacy sampling.
    private func resolveScenes(
        for video: VideoInput,
        source: PreparedSource,
        duration: Double,
        options: SceneOptions,
        cellCount: Int
    ) async throws -> MosaicScenePlan.Resolution {
        // The detector opens the file itself, so only a plain file source can be analysed.
        guard case .asset(let asset) = source else { throw MosaicError.sceneDetectionFailed(.unsupportedSource) }
        let sceneSource = SceneSource(
            url: asset.url, duration: duration, fps: video.frameRate ?? 0,
            pixelSize: CGSize(width: video.width ?? 0, height: video.height ?? 0))
        do {
            return try await MosaicScenePlan.resolve(
                provider: resolvedSceneProvider(), source: sceneSource, options: options, cellCount: cellCount)
        } catch {
            switch SceneErrorMapping.mosaic(error) {
            case .cancelled: throw CancellationError()
            case .failed(let mapped): throw mapped
            }
        }
    }

    /// Throws ``VideoError/unsupportedCodec(_:_:)`` for an MPEG transport stream AVFoundation
    /// can't read video from (HEVC, AV1, MPEG-4 Part 2 in TS; I-38), instead of a "Cannot Open"
    /// or frame-extraction failure later. Loads the video tracks of transport streams only: other
    /// sources return at once, and the container is cached, so the common path does no I/O.
    private static func checkTransportStreamReadable(_ asset: AVURLAsset, url: URL) async throws {
        guard let unreadable = await RemoteVideoSupport.unreadableTransportStreamError(for: url) else { return }
        let videoTracks: [AVAssetTrack]
        do {
            videoTracks = try await asset.loadTracks(withMediaType: .video)
        } catch {
            // Only AVFoundation refusing the media; cancellation and network errors pass through.
            throw RemoteVideoSupport.isUnreadableMediaError(error) ? unreadable : error
        }
        if videoTracks.isEmpty { throw unreadable }
    }

    /// The duration planning uses: the input's own, else what the source reports.
    private static func duration(of video: VideoInput, source: PreparedSource) async throws -> Double {
        if let known = video.duration { return known }
        switch source {
        case .asset(let asset): return try await asset.load(.duration).seconds
        case .ffmpeg(let source): return source.info.duration
        }
    }

    /// `config` with the screen resolved, for ``LayoutType/auto``.
    private static func pinningScreen(_ config: MosaicConfiguration) -> MosaicConfiguration {
        guard config.layout.layoutType == .auto else { return config }
        var pinned = config
        pinned.pinnedScreen = config.autoScreen
        return pinned
    }

    /// Whether the mosaic is laid out by ``LayoutType/auto``: `forIphone` replaces it.
    private static func isAuto(_ config: MosaicConfiguration, forIphone: Bool) -> Bool {
        effectiveLayoutType(config: config, forIphone: forIphone) == .auto
    }

    /// The layout type that is actually calculated.
    ///
    /// An explicit rows × columns request wins over `forIphone` (P1): `forIphone` still selects the
    /// iPhone header styling, but it must not silently replace the user's grid with the iPhone
    /// layout.
    static func effectiveLayoutType(config: MosaicConfiguration, forIphone: Bool) -> LayoutType {
        if config.layout.layoutType == .fixedGrid { return .fixedGrid }
        return forIphone ? .phone : config.layout.layoutType
    }

    /// How frames are spread over the video: evenly for a fixed or `.auto` grid (read left to
    /// right, equal time steps), the weighted 20/60/20 split for every other layout (KB rules card #9).
    static func samplingPolicy(for config: MosaicConfiguration, forIphone: Bool = false) -> ThumbnailProcessor.FrameSamplingPolicy {
        config.layout.layoutType == .fixedGrid || isAuto(config, forIphone: forIphone) ? .uniform : .weighted
    }

    /// The crop a fixed grid in `.crop` mode applies to every frame: the drawn frame's aspect (the
    /// cell minus the render inset). `nil` for every other layout or fit, and when the cell is
    /// already within `aspectTolerance` of the video (then the frame is simply stretched).
    static func frameCrop(for video: VideoInput, layout: MosaicLayout, config: MosaicConfiguration) -> ThumbnailProcessor.FrameCrop? {
        guard config.layout.layoutType == .fixedGrid, let grid = config.layout.grid, grid.fit == .crop,
              let width = video.width, let height = video.height, width > 0, height > 0,
              let cell = layout.thumbnailSizes.first else { return nil }
        let inset = max(0, config.layout.spacing.rounded() - 4)
        let frameWidth = cell.width - inset
        let frameHeight = cell.height - inset
        guard frameWidth > 0, frameHeight > 0 else { return nil }
        let aspect = frameWidth / frameHeight
        let source = width / height
        let ratio = aspect / source
        guard max(ratio, 1 / ratio) - 1 > grid.aspectTolerance else { return nil }
        return ThumbnailProcessor.FrameCrop(aspect: aspect, sourceAspect: source)
    }

    /// The most distinct frames a video can fill: 90 % of `duration × frameRate`, since frames are
    /// sampled over the middle 90 % of the video. `nil` when the frame rate is unknown.
    static func distinctFrameBudget(duration: Double, frameRate: Double?) -> Int? {
        guard let frameRate, frameRate.isFinite, frameRate > 0, duration.isFinite, duration > 0 else { return nil }
        return Int((0.9 * duration * frameRate).rounded(.down))
    }

    /// The most cells ``LayoutType/auto`` fills without repeating pictures: the video's distinct
    /// frames, and in fast mode one per second of video, because fast timestamps are not finer
    /// than that. `nil` when neither limit is known.
    static func autoCellBudget(duration: Double, frameRate: Double?, accurate: Bool) -> Int? {
        let frames = distinctFrameBudget(duration: duration, frameRate: frameRate)
        guard !accurate, duration.isFinite, duration > 0 else { return frames }
        let spaced = Int(min(duration, 1_000_000).rounded(.down))
        return min(frames ?? spaced, spaced)
    }

    /// An upper bound for the height the header and the ColorDNA strip add on top of the cells,
    /// so a grid never plans a canvas the pipeline would reject (§3.4 of the fixed-grid spec).
    /// Also used by ``LayoutType/uneven``. A fixed header taller than the estimate reserves its
    /// own height.
    static func fixedGridReservedHeight(for config: MosaicConfiguration) -> Int {
        var header = config.includeMetadata ? Int((0.10 * Double(config.width)).rounded(.up)) + 32 : 0
        if config.includeMetadata, case .fixed(let height) = config.overlay.header.height { header = max(header, height) }
        let strip = config.overlay.colorDNA.show ? Int(config.overlay.colorDNA.height.rounded(.up)) : 0
        return header + strip
    }

    /// The exact height the header and the ColorDNA strip add for the fixed-aspect grid modes, so the
    /// planner can subtract it and the final image keeps the configured aspect. The header is sized
    /// from `W/20` (see `makeMetadataHeader`), so it does not depend on the cells.
    func fixedGridOverlayHeight(
        for video: VideoInput, config: MosaicConfiguration, forIphone: Bool, canvasWidth: Int? = nil
    ) -> Int {
        let width = canvasWidth
            ?? LayoutProcessor.fixedGridCanvasWidth(requestedWidth: config.width, mosaicAspectRatio: config.layout.aspectRatio)
        let header = config.includeMetadata
            ? thumbnailProcessor.metadataHeaderHeight(
                for: video, width: width, thumbnailHeight: CGFloat(width) / 20,
                forIphone: forIphone, headerConfig: config.overlay.header)
            : 0
        let strip = config.overlay.colorDNA.show ? Int(ColorDNAConfig.clampedHeight(config.overlay.colorDNA.height)) : 0
        return header + strip
    }

    /// The frame count and the layout for one video: shared by `planMosaic` and the backfill path
    /// of `generate`, so both always compute the same layout (P2).
    ///
    /// For a fixed grid the plan is checked first: an infeasible request throws a typed error
    /// before any progress event and before anything is decoded.
    private func makeLayout(
        for video: VideoInput,
        duration: Double,
        config: MosaicConfiguration,
        forIphone: Bool,
        progressHandler: (@Sendable (MosaicGenerationProgress) -> Void)?
    ) throws -> (frameCount: Int, layout: MosaicLayout) {
        let layoutType = Self.effectiveLayoutType(config: config, forIphone: forIphone)
        let grid = layoutType == .fixedGrid ? config.layout.grid : nil
        var aspectRatio = (video.width ?? 1.0) / (video.height ?? 1.0)
        let spacing = config.layout.spacing
        let reservedHeight = layoutType == .fixedGrid || layoutType == .uneven ? Self.fixedGridReservedHeight(for: config) : 0
        let fixedAspect = layoutType == .fixedGrid && (config.layout.grid?.fit ?? .adaptCanvas) != .adaptCanvas
        // `.custom` pads its grid so that the finished image has the mosaic aspect (I-53).
        let overlayHeight = fixedAspect || layoutType == .custom
            ? fixedGridOverlayHeight(for: video, config: config, forIphone: forIphone) : 0

        if layoutType == .auto {
            progressHandler?(MosaicGenerationProgress(video: video, progress: 0.00, status: .countingThumbnails))
            let screen = config.autoScreen
            let overlay = fixedGridOverlayHeight(for: video, config: config, forIphone: forIphone,
                                                 canvasWidth: screen.pixelWidth)
            progressHandler?(MosaicGenerationProgress(video: video, progress: 0.00, status: .computingLayout))
            // A short video gets larger frames rather than repeated ones.
            switch layoutProcessor.planAutoGrid(
                screen: screen, sourceAspect: aspectRatio,
                targetCount: LayoutProcessor.autoTargetCount(
                    screen: screen, sourceAspect: aspectRatio, density: config.density,
                    duration: duration, overlayHeight: overlay),
                spacing: spacing, overlayHeight: overlay,
                maximumCells: Self.autoCellBudget(duration: duration, frameRate: video.frameRate,
                                                  accurate: config.useAccurateTimestamps)
            ) {
            case .layout(let layout, _, _):
                return (layout.thumbCount, layout)
            case .infeasible(let issue, _):
                throw MosaicError.invalidConfiguration(issue.explanation)
            }
        }

        if layoutType == .fixedGrid {
            guard let grid else { throw MosaicError.invalidConfiguration("The fixedGrid layout needs LayoutConfiguration.grid (rows and columns)") }
            guard let width = video.width, let height = video.height, width > 0, height > 0 else {
                throw MosaicError.invalidVideo(FixedGridIssue.unknownSourceAspect.explanation)
            }
            aspectRatio = width / height
            if forIphone { logger.info("A fixedGrid layout takes precedence over forIphone for \(video.title, privacy: .public)") }
            if case .infeasible(let issue, _) = layoutProcessor.planFixedGrid(
                grid, sourceAspectRatio: aspectRatio, mosaicAspectRatio: config.layout.aspectRatio,
                mosaicWidth: config.width, spacing: spacing, reservedHeight: reservedHeight,
                overlayHeight: overlayHeight
            ) {
                throw MosaicError.invalidConfiguration(issue.explanation)
            }
            // More cells than distinct frames would repeat pictures by construction (T3).
            let cells = grid.rows * grid.columns
            if let budget = Self.distinctFrameBudget(duration: duration, frameRate: video.frameRate) {
                if cells > budget {
                    throw MosaicError.invalidVideo(
                        "This video has about \(budget) distinct frames (\(Int(duration.rounded())) s at \(String(format: "%g", video.frameRate ?? 0)) fps); a \(grid.rows) × \(grid.columns) grid needs \(cells). Use fewer cells"
                    )
                }
            } else {
                logger.debug("Frame rate unknown for \(video.title, privacy: .public): cannot check that \(cells) cells have distinct frames")
            }
            // Cells closer than the extraction tolerance snap to the same keyframe in fast mode (T4).
            if !config.useAccurateTimestamps, duration / Double(cells) < 0.5 {
                logger.warning("A \(cells)-cell grid takes a frame every \(String(format: "%.2f", duration / Double(cells))) s but fast timestamps tolerate 1 s: neighbors may repeat. Use useAccurateTimestamps for \(video.title, privacy: .public)")
            }
        }

        progressHandler?(MosaicGenerationProgress(video: video, progress: 0.00, status: .countingThumbnails))
        // `.classic` gets the same frame limit as `.auto` (I-53).
        let maximumCount = layoutType == .classic
            ? Self.autoCellBudget(duration: duration, frameRate: video.frameRate, accurate: config.useAccurateTimestamps)
            : nil
        var frameCount = layoutProcessor.calculateThumbnailCount(
            duration: duration,
            width: config.width,
            density: config.density,
            layoutType: layoutType,
            videoAR: aspectRatio,
            grid: grid
        )

        if let maximumCount { frameCount = min(frameCount, max(maximumCount, 1)) }
        progressHandler?(MosaicGenerationProgress(video: video, progress: 0.00, status: .computingLayout))
        let layout = layoutProcessor.calculateLayout(
            originalAspectRatio: aspectRatio,
            mosaicAspectRatio: config.layout.aspectRatio,
            thumbnailCount: frameCount,
            mosaicWidth: config.width,
            density: config.density,
            layoutType: layoutType,
            grid: grid,
            spacing: spacing,
            reservedHeight: reservedHeight,
            overlayHeight: overlayHeight,
            maximumCount: maximumCount
        )
        return (frameCount, layout)
    }

    /// The metadata header for `video` with its own text color, or `nil` when
    /// `config.includeMetadata` is off.
    /// Internal (not private) so tests can check the header without the mosaic background.
    func makeMetadataHeader(
        for video: VideoInput,
        layout: MosaicLayout,
        config: MosaicConfiguration,
        forIphone: Bool
    ) async throws -> CGImage? {
        try await prepareMetadataHeader(for: video, layout: layout, config: config, forIphone: forIphone)?.draw(nil)
    }

    /// The header's height and drawing, from one computation. It is drawn later, once the
    /// background it sits on is known.
    ///
    /// `.colorPalette` swatches need colors before the header is drawn, so a few frames are
    /// sampled first. That step is skipped, at no cost, unless the header asks for the field (I-10).
    private func prepareMetadataHeader(
        for video: VideoInput,
        layout: MosaicLayout,
        config: MosaicConfiguration,
        forIphone: Bool
    ) async throws -> MetadataHeader? {
        guard config.includeMetadata else { return nil }
        let headerConfig = config.overlay.header
        var swatchColors: [CGColor] = []
        if let swatchCount = headerConfig.paletteSwatchCount {
            do {
                swatchColors = try await thumbnailProcessor.paletteSwatchColors(
                    url: video.url, duration: video.duration, count: swatchCount,
                    reduceReads: config.reduceSourceReads
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                logger.warning("Palette swatches skipped for \(video.title, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        // The header's minimum height is a fraction of the cell height, which suits dense layouts
        // with small cells. A grid can have huge cells (a 1 × 1 grid at 5120 px has 2,880 px
        // ones), so for grids the cell height is capped at W/20, about the cell size `.custom`
        // makes at that width.
        // The fixed-aspect modes size it from exactly W/20, so the planner can know the header
        // height before the cells exist (`fixedGridOverlayHeight`).
        // `.auto` is a fixed-aspect grid too, and so is `.custom`, which ends at the mosaic aspect.
        let fixedAspect = Self.isAuto(config, forIphone: forIphone)
            || Self.effectiveLayoutType(config: config, forIphone: forIphone) == .custom
            || config.layout.layoutType == .fixedGrid && (config.layout.grid?.fit ?? .adaptCanvas) != .adaptCanvas
        let cellHeight = fixedAspect
            ? layout.mosaicSize.width / 20
            : config.layout.layoutType == .fixedGrid
                ? min(layout.thumbnailSize.height, layout.mosaicSize.width / 20)
                : layout.thumbnailSize.height
        let width = Int(layout.mosaicSize.width)
        let height = thumbnailProcessor.metadataHeaderHeight(
            for: video, width: width, thumbnailHeight: cellHeight,
            forIphone: forIphone, headerConfig: headerConfig)
        let processor = thumbnailProcessor
        let swatches = swatchColors
        return (height: height, draw: { textColor in
            var drawnConfig = headerConfig
            drawnConfig.textColor = headerConfig.textColor ?? textColor
            return processor.createMetadataHeader(
                for: video, width: width, thumbnailHeight: cellHeight,
                forIphone: forIphone, headerConfig: drawnConfig, swatchColors: swatches)
        })
    }

    /// Maps the Metal stream's progress (0.15 = first frames sampled ... 1.0 = image built) onto
    /// 0.02 ... 0.9 so the bar starts right after planning (0.0) and rises smoothly. It used to
    /// jump 0 -> 0.745, and the 0.9 "saving" report that follows then ran backwards from 0.984.
    static func creatingMosaicProgress(streamProgress progress: Double) -> Double {
        let streamed = min(max((progress - 0.15) / 0.85, 0), 1)
        return 0.02 + (0.88 * streamed)
    }

    /// Composes the mosaic image: metadata header, streamed frames through Metal (progress
    /// `.creatingMosaic`, 0.02 → 0.9), then the ColorDNA strip and the watermark.
    private func composeMosaic(
        for video: VideoInput,
        plan: MosaicPlan,
        forIphone: Bool,
        progressHandler: (@Sendable (MosaicGenerationProgress) -> Void)?
    ) async throws -> CGImage {
        let layout = plan.layout
        let config = plan.config
        let overlayConfig = config.overlay

        let header = try await prepareMetadataHeader(
            for: video, layout: layout, config: config, forIphone: forIphone
        )

        let colorCollector = overlayConfig.colorDNA.show ? FrameColorCollector() : nil
        let crop = Self.frameCrop(for: video, layout: layout, config: config)
        // The background represents the middle of the movie, not its opening.
        let sampleCollector = config.useMovieColorsForBg ? BackgroundSampleCollector() : nil
        let backgroundTiles: Set<Int>
        if sampleCollector != nil {
            let times = thumbnailProcessor.calculateExtractionTimes(
                duration: video.duration ?? 0, count: layout.positions.count,
                policy: plan.sampling)
            backgroundTiles = times.isEmpty
                ? Set(layout.positions.indices)
                : MosaicPalette.windowIndices(times: times.map(\.seconds), duration: video.duration)
        } else {
            backgroundTiles = []
        }
        let collectColor: @Sendable (Int, CGImage) async -> Void = { index, image in
            if let sampleCollector, backgroundTiles.contains(index) {
                await sampleCollector.store(MosaicPalette.samples(of: image), at: index)
            }
            if let collector = colorCollector {
                await collector.store(OverlayProcessor.averageColor(of: image), at: index)
            }
        }
        // With accurate timestamps `.auto` and `.classic` label tenths (I-52, I-53).
        let subsecondLabels = config.useAccurateTimestamps
            && [.auto, .classic].contains(Self.effectiveLayoutType(config: config, forIphone: forIphone))
        let processedStream = switch plan.source {
        case .asset(let asset):
            thumbnailProcessor.processedFramesStream(
                from: video.url, layout: layout, asset: asset,
                accurate: config.useAccurateTimestamps,
                snapToKeyframes: config.reduceSourceReads,
                labelConfig: overlayConfig.frameLabel,
                sampling: plan.sampling,
                crop: crop,
                subsecondLabels: subsecondLabels,
                collectColor: collectColor
            )
        case .ffmpeg(let source):
            thumbnailProcessor.processedFramesStream(
                from: source, layout: layout, duration: video.duration,
                labelConfig: overlayConfig.frameLabel,
                sampling: plan.sampling,
                crop: crop,
                subsecondLabels: subsecondLabels,
                collectColor: collectColor
            )
        }

        var backgroundSamples: (@Sendable () async -> [SIMD3<UInt8>])?
        if let sampleCollector {
            backgroundSamples = { await sampleCollector.ordered() }
        }

        var mosaic = try await metalProcessor.renderMosaic(
            stream: processedStream,
            layout: layout,
            config: config,
            header: header,
            backgroundSamples: backgroundSamples,
            forIphone: forIphone,
            progressHandler: { @Sendable progress in
                let scaledProgress = Self.creatingMosaicProgress(streamProgress: progress)
                progressHandler?(MosaicGenerationProgress(
                    video: video,
                    progress: scaledProgress,
                    status: .creatingMosaic
                ))
            }
        )

        // Shot marks go on the finished cells and header, before the strip and watermark change the canvas.
        if let report = plan.sceneReport, report.outcome == .applied, !plan.cellShotIndex.isEmpty {
            let headerHeight = header?.height ?? 0
            let cells = layout.positions.indices.map { i in
                CGRect(x: CGFloat(layout.positions[i].x), y: CGFloat(layout.positions[i].y + headerHeight),
                       width: layout.thumbnailSizes[i].width, height: layout.thumbnailSizes[i].height)
            }
            if let marked = SceneMarkOverlay.apply(
                to: mosaic, cells: cells, shotIndexByCell: plan.cellShotIndex, marking: config.effectiveSceneMarking,
                headerText: SceneMarkOverlay.headerText(shotsTotal: report.shotsTotal, shotsShown: report.shotsShown),
                headerHeight: headerHeight) {
                mosaic = marked
            }
        }

        if overlayConfig.colorDNA.show, let collector = colorCollector {
            let frameColors = await collector.orderedColors(count: layout.thumbCount)
            if let dnaImage = OverlayProcessor.applyColorDNA(
                to: mosaic, frameColors: frameColors, config: overlayConfig.colorDNA) {
                mosaic = dnaImage
            } else {
                // The mosaic is kept without the strip; say so instead of dropping it silently (I-18).
                logger.warning("ColorDNA strip requested for \(video.title, privacy: .public) but not drawn (\(frameColors.count) frame colors)")
            }
        }

        if let wmConfig = overlayConfig.watermark {
            if let watermarked = OverlayProcessor.applyWatermark(to: mosaic, config: wmConfig) {
                mosaic = watermarked
            } else {
                logger.warning("Watermark requested for \(video.title, privacy: .public) but not drawn")
            }
        }
        return mosaic
    }

    /// Extracts `layout.thumbCount` frames and writes the animated export to `url`, used by the
    /// three animation sites in `generate(for:config:forIphone:)`.
    private func exportAnimation(
        for video: VideoInput,
        source: PreparedSource,
        layout: MosaicLayout,
        config: MosaicConfiguration,
        forIphone: Bool,
        to url: URL
    ) async throws {
        let frames = try await thumbnailProcessor.extractAnimationFrames(
            from: video.url,
            source: source,
            count: layout.thumbCount,
            gifSize: config.gifSize,
            accurate: config.useAccurateTimestamps,
            snapToKeyframes: config.reduceSourceReads,
            policy: Self.samplingPolicy(for: config, forIphone: forIphone)
        )
        try AnimatedGifGenerator.save(frames: frames, to: url, format: config.animatedFormat,
                                      frameDelay: 1.0 / config.gifFps, overwrite: config.overwrite)
    }

    private func releaseProgressHandler(videoID: UUID, revision: UUID?) {
        signposter.emitEvent("releaseProgressHandler")
        let intervalState = signposter.beginInterval("releaseProgressHandler")
        defer { signposter.endInterval("releaseProgressHandler", intervalState) }
        guard generationTasks[videoID] == nil, imageGenerationTasks[videoID] == nil,
              progressHandlerRevisions[videoID] == revision else { return }
        progressHandlers[videoID] = nil
        progressHandlerRevisions[videoID] = nil
    }

    /// Cancel mosaic generation for a specific video
    /// - Parameter video: The video to cancel mosaic generation for
    public func cancel(for video: VideoInput) {
        signposter.emitEvent("cancel")
        let intervalState = signposter.beginInterval("cancel")
        defer { signposter.endInterval("cancel", intervalState) }
        generationTasks[video.id]?.values.forEach { $0.cancel() }
        generationTasks[video.id] = nil
        imageGenerationTasks[video.id]?.values.forEach { $0.cancel() }
        imageGenerationTasks[video.id] = nil
        thumbnailTaskCancellers[video.id]?.values.forEach { $0() }
        thumbnailTaskCancellers[video.id] = nil
    }

    /// Cancel all ongoing mosaic generation operations
    public func cancelAll() {
        signposter.emitEvent("cancelAll")
        let intervalState = signposter.beginInterval("cancelAll")
        defer { signposter.endInterval("cancelAll", intervalState) }
        generationTasks.values.forEach { $0.values.forEach { $0.cancel() } }
        generationTasks.removeAll()
        imageGenerationTasks.values.forEach { $0.values.forEach { $0.cancel() } }
        imageGenerationTasks.removeAll()
        thumbnailTaskCancellers.values.forEach { $0.values.forEach { $0() } }
        thumbnailTaskCancellers.removeAll()
    }
    
    /// Set a progress handler for a specific video
    /// - Parameters:
    ///   - video: The video to set the progress handler for
    ///   - handler: The progress handler
    public func setProgressHandler(for video: VideoInput, handler: @escaping @Sendable (MosaicGenerationProgress) -> Void) {
             signposter.emitEvent("setProgressHandler")
             let intervalState = signposter.beginInterval("setProgressHandler")
             defer { signposter.endInterval("setProgressHandler", intervalState) }
             progressHandlerRevisions[video.id] = UUID()
             progressHandlers[video.id] = handler
        }
    
    
    /// Get performance metrics for the Metal mosaic generator
    /// - Returns: A dictionary of performance metrics
    public func getPerformanceMetrics() -> [String: Any] {
        signposter.emitEvent("getPerformanceMetrics")
        let intervalState = signposter.beginInterval("getPerformanceMetrics")
        defer { signposter.endInterval("getPerformanceMetrics", intervalState) }
        var metrics: [String: Any] = [
            "averageGenerationTime": generationCount > 0 ? totalGenerationTime / Double(generationCount) : 0,
            "totalGenerationTime": totalGenerationTime,
            "generationCount": generationCount,
            "lastGenerationTime": lastGenerationTime
        ]
        
        // Add Metal processor metrics
        let metalMetrics = metalProcessor.getPerformanceMetrics()
        for (key, value) in metalMetrics {
            metrics["metal_\(key)"] = value
        }
        
        return metrics
    }
    
    /// Runs `operation` in a tracked task that `cancel(for:)` and `cancelAll()` reach, bridging the
    /// caller's cancellation into it. `operation` is nonisolated, so its work runs off this actor.
    internal func runTrackedThumbnailTask<T: Sendable>(
        for videoID: UUID,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let attemptID = UUID()
        let task = Task<T, Error> { try await operation() }
        thumbnailTaskCancellers[videoID, default: [:]][attemptID] = { task.cancel() }
        defer {
            thumbnailTaskCancellers[videoID]?[attemptID] = nil
            if thumbnailTaskCancellers[videoID]?.isEmpty == true { thumbnailTaskCancellers[videoID] = nil }
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: - Private Methods
    
    /// Save a mosaic image to disk
    /// - Parameters:
    ///   - mosaic: The mosaic image to save
    ///   - video: The video the mosaic was generated for
    ///   - config: The mosaic configuration
    ///   - referenceDate: The date/time used to resolve `{date}`/`{time}` tokens
    ///     in `config.outputDirectoryTemplate`. Callers should pass the same
    ///     `referenceDate` used for any earlier existence check on this same
    ///     save operation so a `{time}` token resolves to the same directory.
    /// - Returns: The URL of the saved mosaic
    private func saveMosaic(
        _ mosaic: CGImage,
        for video: VideoInput,
        config: MosaicConfiguration,
        forIphone: Bool = false,
        referenceDate fallbackDate: Date = Date(),
        sceneSidecar: SceneSidecar? = nil
    ) async throws -> URL {
        let referenceDate = config.runDate ?? fallbackDate
        let state = signposter.beginInterval("Save Mosaic")
        defer { signposter.endInterval("Save Mosaic", state) }
        signposter.emitEvent("saving mosaic","name : \(video.url.lastPathComponent)")

        // Determine base output directory
        var baseOutputDirectory: URL
        var mosaicURL: URL!

        // Use the video's folder when no explicit output directory is configured.
        let rootFolder = config.outputdirectory ?? video.url.deletingLastPathComponent()

        // Generate structured path: {root}/{service}/{creator}/{configHash}/
        baseOutputDirectory = config.generateOutputDirectory(rootDirectory: rootFolder, videoInput: video, referenceDate: referenceDate)

        // The structured directory doesn't exist yet: the grant comes from its nearest existing ancestor.
        let baseAccess = SecurityScopedAccess.begin(for: baseOutputDirectory)
        defer { baseAccess.stop() }

        try FileManager.default.createDirectory(at: baseOutputDirectory,
                                                withIntermediateDirectories: true,
                                                attributes: nil)

        // Generate filename using configuration method
        let originalFilename = video.outputBaseName
        let filename = config.generateFilename(originalFilename: originalFilename, videoInput: video, referenceDate: referenceDate)

        mosaicURL = baseOutputDirectory.appendingPathComponent(filename)

        let transaction = try OutputTransaction(finalURL: mosaicURL, overwrite: config.overwrite)
        defer { transaction.discard() }
        try Task.checkCancellation()
        
        try ImageFileWriter.write(mosaic, format: config.format, compressionQuality: config.compressionQuality,
                                  to: transaction.stagingURL, reportedURL: mosaicURL)

        try transaction.commit()
        // After the output is in place, inside the folder's access grant; a failure is logged only.
        SceneSidecarStore.record(options: config.scenes, forOutput: mosaicURL, sidecar: sceneSidecar)
        return mosaicURL
    }

    /// What goes in the sidecar of a mosaic; `nil` when analysis did not run.
    static func sceneSidecar(for plan: MosaicPlan) -> SceneSidecar? {
        guard let report = plan.sceneReport else { return nil }
        return SceneSidecar(fingerprint: plan.sceneFingerprint, detector: report.detector, report: report,
                            cellShotIndexes: plan.cellShotIndex)
    }
    
    /// Track performance metrics
    /// - Parameter startTime: The start time of the operation
    private func trackPerformance(startTime: CFAbsoluteTime) {
        signposter.emitEvent("trackPerformance")
        let intervalState = signposter.beginInterval("trackPerformance")
        defer { signposter.endInterval("trackPerformance", intervalState) }
        let executionTime = CFAbsoluteTimeGetCurrent() - startTime
        lastGenerationTime = executionTime
        totalGenerationTime += executionTime
        generationCount += 1
    }
}
