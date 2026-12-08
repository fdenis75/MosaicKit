import Foundation
import AVFoundation
import OSLog
import Synchronization
import QuartzCore
import UniformTypeIdentifiers
import SJSAssetExportSession
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Builds the scene provider of one run. It receives a sink for the detection fraction (0...1).
typealias PreviewSceneProviderFactory = @Sendable (@escaping @Sendable (Double) -> Void) -> any SceneAnalysisProviding

/// Thread-safe cancellation token
final class CancellationToken: Sendable {
    private let _cancelled = Mutex<Bool>(false)

    var isCancelled: Bool { _cancelled.withLock { $0 } }

    func cancel() { _cancelled.withLock { $0 = true } }
}

/// Thread-safe tracker for the last time export progress changed.
/// Used to detect stalled exports that stop making forward progress.
final class ExportProgressTracker: Sendable {
    private struct State { var time: Date = Date(); var value: Double = -1 }
    private let _state = Mutex<State>(State())

    /// Record that progress changed. Only updates the timestamp when the value actually moves.
    func recordProgress(_ value: Double) {
        _state.withLock { s in
            if value != s.value { s.value = value; s.time = Date() }
        }
    }

    /// Seconds since the last time progress actually changed.
    var secondsSinceLastProgress: TimeInterval {
        _state.withLock { Date().timeIntervalSince($0.time) }
    }

    /// The last recorded progress value (0…1), or 0 before any was recorded.
    var lastValue: Double {
        _state.withLock { max($0.value, 0) }
    }
}

/// Serializes callback delivery and prevents late exporter events after completion.
internal final class PreviewProgressDelivery: Sendable {
    private let terminal = Mutex<Bool>(false)
    private let handler: (@Sendable (PreviewGenerationProgress) -> Void)?

    internal init(handler: (@Sendable (PreviewGenerationProgress) -> Void)?) {
        self.handler = handler
    }

    internal func send(_ progress: PreviewGenerationProgress) {
        terminal.withLock { finished in
            guard !finished else { return }
            if !progress.status.isActive { finished = true }
            handler?(progress)
        }
    }

    internal func finish() { terminal.withLock { $0 = true } }
}

/// Actor responsible for generating preview videos from source videos
// @available(macOS 26, iOS 26, *)
public actor PreviewVideoGenerator {

    // MARK: - Properties

    private let logger = Logger(subsystem: "com.mosaicKit", category: "PreviewVideoGenerator")
    private var progressHandlers: [UUID: @Sendable (PreviewGenerationProgress) -> Void] = [:]
    private var cancellationTokens: [UUID: (sourceID: UUID, token: CancellationToken)] = [:]

    // MARK: - Initialization

    private let sceneProviderFactory: PreviewSceneProviderFactory

    public init() {
        sceneProviderFactory = { PreviewScenePlan.defaultProvider(progress: $0) }
    }

    /// Scene analyses are kept in `sceneCache`; use this to choose where (for example, an app's own folder).
    public init(sceneCache: any SceneAnalysisCache) {
        sceneProviderFactory = { SceneAnalyzer(cache: sceneCache, progress: $0) }
    }

    /// Same, with the detectors chosen too (tests and tools).
    init(sceneCache: any SceneAnalysisCache, detectors: SceneDetectorRegistry) {
        sceneProviderFactory = { SceneAnalyzer(cache: sceneCache, detectors: detectors, progress: $0) }
    }

    /// Builds the provider of each run; it receives a sink for the detection fraction (0...1).
    init(sceneProviderFactory: @escaping PreviewSceneProviderFactory) {
        self.sceneProviderFactory = sceneProviderFactory
    }

    // MARK: - Public Methods

    /// Generate a preview video
    /// - Parameters:
    ///   - video: The source video
    ///   - config: Preview configuration
    ///   - progressHandler: Optional callback for progress updates during this operation.
    ///   - progressHandler: Optional callback for progress updates during this operation.
    /// - Returns: URL of the generated preview
    public func generate(
        for video: VideoInput,
        config: PreviewConfiguration,
        progressHandler: (@Sendable (PreviewGenerationProgress) -> Void)? = nil
    ) async throws -> URL {
        try await generateReportingScenes(for: video, config: config, progressHandler: progressHandler).url
    }

    /// Same as `generate`, and also reports what scene analysis did and where each shot sits in the output.
    public func generateReportingScenes(
        for video: VideoInput,
        config: PreviewConfiguration,
        progressHandler: (@Sendable (PreviewGenerationProgress) -> Void)? = nil
    ) async throws -> PreviewOutcome {
        let config = config.withRunDate()  // the existence check and the save must agree on the name
        let registeredHandler = progressHandlers.removeValue(forKey: video.id)
        let delivery = PreviewProgressDelivery(handler: progressHandler ?? registeredHandler)
        let handler: (@Sendable (PreviewGenerationProgress) -> Void)? = { delivery.send($0) }
        defer { delivery.finish() }
        try config.validate()
        try config.validateOutputLocation(for: video)
        try Task.checkCancellation()
        logger.info("Starting preview generation for \(video.title)")

        // Early-exit: if the resolved output already exists and `overwrite` is
        // false, short-circuit and return the existing URL.
        if !config.overwrite {
            let outputDir = config.generateOutputDirectory(for: video)
            let filename = config.generateFilename(for: video)
            let existingURL = outputDir.appendingPathComponent(filename)
            if SecurityScopedAccess.withAccess(to: outputDir, { FileManager.default.fileExists(atPath: existingURL.path) }) {
                logger.info("Preview already exists, skipping generation: \(existingURL.path)")
                handler?(PreviewGenerationProgress(video: video, progress: 1, status: .completed, outputURL: existingURL))
                return PreviewOutcome(url: existingURL)
            }
        }

        // Create cancellation token
        let token = CancellationToken()
        let attemptID = UUID()
        cancellationTokens[attemptID] = (video.id, token)

        defer {
            cancellationTokens.removeValue(forKey: attemptID)
        }

        // Report analyzing status (scenes on: detection is the first thing that happens)
        handler?(PreviewGenerationProgress(
            video: video, progress: 0, status: config.scenes.mode == .on ? .detectingScenes : .analyzing))

        // Bridge structured Task cancellation into the token: cancelling the
        // surrounding task (coordinator wrapper or batch group child) flips the
        // token, which every phase check and export watchdog polls. Without this
        // bridge, task-level cancellation is invisible to the generation logic.
        return try await withTaskCancellationHandler {
            do {
                if token.isCancelled { throw PreviewError.cancelled }

                let outcome = try await PreviewGenerationLogic.generate(
                    for: video,
                    config: config,
                    sceneProviderFactory: sceneProviderFactory,
                    progressHandler: { progress, status, url, message in
                        guard status != .completed else { return }
                        handler?(PreviewGenerationProgress(video: video, progress: progress, status: status, outputURL: url, message: message))
                    },
                    cancellationCheck: { [token] in
                        token.isCancelled
                    }
                )

                // Report completion
                handler?(PreviewGenerationProgress(video: video, progress: 1, status: .completed, outputURL: outcome.url))
                logger.info("Preview generation completed: \(outcome.url.lastPathComponent)")

                return outcome
            } catch {
                if token.isCancelled {
                    throw PreviewError.cancelled
                }
                throw error
            }
        } onCancel: { [token] in
            token.cancel()
        }
    }

    /// Set progress handler for a video
    public func setProgressHandler(
        for video: VideoInput,
        handler: @escaping @Sendable (PreviewGenerationProgress) -> Void
    ) {
        progressHandlers[video.id] = handler
    }

    /// Cancel generation for a specific video
    public func cancel(for video: VideoInput) {
        logger.info("Cancelling preview generation for \(video.title)")
        for entry in cancellationTokens.values where entry.sourceID == video.id { entry.token.cancel() }
    }

    /// Generate a preview composition without exporting to file (for video player playback)
    /// - Parameters:
    ///   - video: The source video
    ///   - config: Preview configuration
    /// - Returns: AVPlayerItem configured with the preview composition
    public func generateComposition(
        for video: VideoInput,
        config: PreviewConfiguration,
        progressHandler: (@Sendable (PreviewGenerationProgress) -> Void)? = nil
    ) async throws -> AVPlayerItem {
        let registeredHandler = progressHandlers.removeValue(forKey: video.id)
        let delivery = PreviewProgressDelivery(handler: progressHandler ?? registeredHandler)
        let handler: (@Sendable (PreviewGenerationProgress) -> Void)? = { delivery.send($0) }
        defer { delivery.finish() }
        try config.validate()
        try Task.checkCancellation()
        logger.info("Starting preview composition generation for \(video.title)")

        // Create cancellation token
        let token = CancellationToken()
        let attemptID = UUID()
        cancellationTokens[attemptID] = (video.id, token)

        defer {
            cancellationTokens.removeValue(forKey: attemptID)
        }

        // Report analyzing status
        handler?(PreviewGenerationProgress(video: video, progress: 0, status: .analyzing))

        // Bridge structured Task cancellation into the token (see generate(for:config:)).
        return try await withTaskCancellationHandler {
            do {
                if token.isCancelled { throw PreviewError.cancelled }

                let playerItem = try await PreviewGenerationLogic.generateComposition(
                    for: video,
                    config: config,
                    progressHandler: { progress, status, url, message in
                        guard status != .completed else { return }
                        handler?(PreviewGenerationProgress(video: video, progress: progress, status: status, outputURL: url, message: message))
                    },
                    cancellationCheck: { [token] in
                        token.isCancelled
                    }
                )

                // Report completion
                handler?(PreviewGenerationProgress(video: video, progress: 1, status: .completed))
                logger.info("Preview composition generated successfully")

                return playerItem
            } catch {
                if token.isCancelled {
                    throw PreviewError.cancelled
                }
                throw error
            }
        } onCancel: { [token] in
            token.cancel()
        }
    }

    /// Cancel all active generations
    public func cancelAll() {
        logger.info("Cancelling all preview generations")
        for entry in cancellationTokens.values {
            entry.token.cancel()
        }
    }

}

// MARK: - Generation logic

struct PreviewGenerationLogic {
    private static let logger = Logger(subsystem: "com.mosaicKit", category: "PreviewGenerationLogic")

    private struct PreviewOverlayCue {
        let compositionStart: CMTime
        let displayDuration: CMTime
        let text: String
        /// "shot i/N", shown beside the timestamp pill; scene-aware previews only.
        var shotText: String? = nil
    }
    
    static func generate(
        for video: VideoInput,
        config: PreviewConfiguration,
        sceneProviderFactory: PreviewSceneProviderFactory? = nil,
        progressHandler: @escaping @Sendable (Double, PreviewGenerationStatus, URL?, String?) -> Void,
        cancellationCheck: @escaping @Sendable () -> Bool
    ) async throws -> PreviewOutcome {
        try await RemoteReadMeter.measure(url: video.url, operation: "preview") {
            try await generateUnmetered(for: video, config: config, sceneProviderFactory: sceneProviderFactory,
                                        progressHandler: progressHandler, cancellationCheck: cancellationCheck)
        }
    }

    private static func generateUnmetered(
        for video: VideoInput,
        config: PreviewConfiguration,
        sceneProviderFactory: PreviewSceneProviderFactory?,
        progressHandler: @escaping @Sendable (Double, PreviewGenerationStatus, URL?, String?) -> Void,
        cancellationCheck: @escaping @Sendable () -> Bool
    ) async throws -> PreviewOutcome {
        logger.info("Starting preview generation logic for \(video.title)")

        // On macOS, the system throttles or briefly suspends background processes,
        // which stalls AVAssetExportSession and AVVideoCompositionCoreAnimationTool
        // (both depend on VideoToolbox / Core Animation resources that are
        // deprioritised when another window has focus).
        // Holding a .userInitiated activity token tells the scheduler to keep
        // this process at full priority for the duration of the export.
        #if os(macOS)
        let exportActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled, .automaticTerminationDisabled],
            reason: "MosaicKit preview video generation"
        )
        defer { ProcessInfo.processInfo.endActivity(exportActivity) }

        #endif



        if cancellationCheck() { throw PreviewError.cancelled }

        // With scenes on, `.detectingScenes` has already been the first status reported.
        if config.scenes.mode != .on { progressHandler(0.0, .analyzing, nil, nil) }
        
        // Extracts of a source only ffmpeg decodes live in this folder until the export is done.
        let extractFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MosaicKitExtracts", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: extractFolder) }
        let source = try await previewSource(for: video, config: config, extractFolder: extractFolder,
                                             sceneProviderFactory: sceneProviderFactory,
                                             progressHandler: progressHandler, cancellationCheck: cancellationCheck)
        // The export reads the source's files after `source` is last used: keep them until it ends.
        let reading = KeptAlive(object: source.asset)
        defer { withExtendedLifetime(reading) {} }
        let asset = source.asset
        let timestamps = source.timestamps
        let extractDuration = source.extractDuration
        let playbackSpeed = source.playbackSpeed
        let sceneReport = source.sceneReport
        let sceneMarkers = source.markers
        let sceneFingerprint = source.sceneFingerprint

        if cancellationCheck() { throw PreviewError.cancelled }

        // FFmpeg preflight: validate binary before starting the expensive composition step
        if config.exportMode == .ffmpeg {
            guard let binaryPath = config.ffmpegBinaryPath else {
                throw PreviewError.invalidConfiguration("ffmpegBinaryPath must be set when exportMode is .ffmpeg")
            }
            try FFmpegEncoder.validate(binaryPath: binaryPath)
        }

        // Compose
        progressHandler(0.05, .composing, nil, "Composing \(timestamps.count) segments...")

        // Resolve custom target size based on export mode
        var customTargetSize: CGSize? = nil
        switch config.exportMode {
        case .native:
            customTargetSize = resolutionLimit(for: config.effectiveExportPreset)
        case .ffmpeg:
            if let res = config.ffmpegEncodingOptions?.maxResolution
                ?? FFmpegEncodingOptions.from(quality: config.compressionQuality, format: config.format).maxResolution {
                customTargetSize = res.cgSize
            }
        case .sjs:
            break
        }
        
        let videoComposition = try await composeVideoSegments(
            asset: asset,
            timestamps: timestamps,
            extractDuration: extractDuration,
            playbackSpeed: playbackSpeed,
            includeAudio: config.includeAudio,
            // Passthrough exports cannot apply a video composition. Do not build a
            // scaling composition from the default resolution cap in that mode.
            maxResolutionRaw: config.effectiveExportPreset == nativeExportPreset.AVAssetExportPresetPassthrough.rawValue ? nil : config.exportMaxResolutionRaw,
            customTargetSize: customTargetSize,
            includeOverlayCues: config.showTimestampOverlay,
            labelStarts: source.labelStarts,
            shotLabels: source.shotLabels,
            audioRamps: source.shotLabels != nil,
            video: video,
            progressHandler: progressHandler,
            cancellationCheck: cancellationCheck
        )
        
        if cancellationCheck() { throw PreviewError.cancelled }
        
        // Export — route based on configuration
        progressHandler(0.10, .encoding, nil, "Encoding preview video...")
        let returnURL: URL
        switch config.exportMode {
        case .native:
            returnURL = try await exportWithNativeSession(
                composition: videoComposition.composition,
                audioMix: videoComposition.audioMix,
                videoComposition: videoComposition.videoComposition,
                playbackSpeed: playbackSpeed,
                config: config,
                video: video,
                progressHandler: progressHandler,
                cancellationCheck: cancellationCheck
            )
        case .sjs:
            returnURL = try await exportWithSJSSession(
                composition: videoComposition.composition,
                audioMix: videoComposition.audioMix,
                videoComposition: videoComposition.videoComposition,
                config: config,
                video: video,
                progressHandler: progressHandler,
                cancellationCheck: cancellationCheck
            )
        case .ffmpeg:
            returnURL = try await exportWithFFmpeg(
                composition: videoComposition.composition,
                audioMix: videoComposition.audioMix,
                videoComposition: videoComposition.videoComposition,
                config: config,
                video: video,
                progressHandler: progressHandler,
                cancellationCheck: cancellationCheck
            )
        }

        if let sceneReport {
            SceneSidecarStore.record(
                options: config.scenes, forOutput: returnURL,
                sidecar: SceneSidecar(fingerprint: sceneFingerprint, detector: sceneReport.detector,
                                      report: sceneReport, markers: sceneMarkers))
        }
        return PreviewOutcome(url: returnURL, scenes: sceneReport, markers: sceneMarkers)
    }
    
    /// Generate a preview composition without exporting (for video player playback)
    @MainActor
    static func generateComposition(
        for video: VideoInput,
        config: PreviewConfiguration,
        progressHandler: @escaping @Sendable (Double, PreviewGenerationStatus, URL?, String?) -> Void,
        cancellationCheck: @escaping @Sendable () -> Bool
    ) async throws -> AVPlayerItem {
        logger.info("Starting preview composition generation logic for \(video.title)")
        
        if cancellationCheck() { throw PreviewError.cancelled }
        
        progressHandler(0.0, .analyzing, nil, nil)
        
        // The player item outlives this call, so extracts go to the (evicted) cache folder.
        // Scene-aware extracts are an export feature: playback keeps the legacy extracts.
        let source = try await previewSource(for: video, config: config,
                                             extractFolder: FFmpegFallback.currentSettings?.cacheDirectory,
                                             sceneProviderFactory: nil,
                                             progressHandler: progressHandler, cancellationCheck: cancellationCheck)
        let asset = source.asset
        let timestamps = source.timestamps
        let extractDuration = source.extractDuration
        let playbackSpeed = source.playbackSpeed

        if cancellationCheck() { throw PreviewError.cancelled }

        // Compose
        // AVVideoCompositionCoreAnimationTool (used for timestamp pills) is not supported
        // during live AVPlayerItem playback — omit overlay cues in this path.
        progressHandler(0.05, .composing, nil, "Composing \(timestamps.count) segments...")
        let compositionResult = try await
        composeVideoSegments(
            asset: asset,
            timestamps: timestamps,
            extractDuration: extractDuration,
            playbackSpeed: playbackSpeed,
            includeAudio: config.includeAudio,
            maxResolutionRaw: config.exportMaxResolutionRaw,
            includeOverlayCues: false,
            video: video,
            progressHandler: progressHandler,
            cancellationCheck: cancellationCheck
        )

        if cancellationCheck() { throw PreviewError.cancelled }

        // Create player item from composition
        progressHandler(0.20, .composing, nil, "Creating player item...")

        let playerItem = AVPlayerItem(asset: compositionResult.composition)
        
        // Apply video composition for scaling
        if let vc = compositionResult.videoComposition {
            playerItem.videoComposition = vc
        }
        
        // Apply audio mix if available
        if let mix = compositionResult.audioMix {
            playerItem.audioMix = mix
        }
        
        // The item outlives this call and plays the source's cached files.
        FFmpegCache.keep(asset, aliveWith: playerItem)
        FFmpegCache.keep(asset, aliveWith: compositionResult.composition)
        
        progressHandler(1.0, .completed, nil, "Composition ready for playback")
        logger.info("Preview composition created successfully")
        
        return playerItem
    }
    
    /// Only keeps an object alive; it is never read, so it needs no isolation.
    private struct KeptAlive: @unchecked Sendable {
        let object: AnyObject
    }

    /// What a preview is composed from: the source and where its extracts are in it.
    private struct PreviewSource {
        let asset: AVAsset
        let timestamps: [(start: CMTime, duration: CMTime)]
        let extractDuration: TimeInterval
        let playbackSpeed: Double
        /// The times the timestamp pills show, when `timestamps` aren't times of the source.
        var labelStarts: [CMTime]? = nil
        /// What scene analysis did; `nil` when it did not run.
        var sceneReport: SceneReport? = nil
        /// Set when scene extracts are used; empty otherwise.
        var markers: [PreviewSceneMarker] = []
        /// Fingerprint of the analysed video, for the scene sidecar.
        var sceneFingerprint: String = ""
        /// One "shot i/N" pill text per extract, only when scene extracts are used.
        var shotLabels: [String]? = nil
    }

    /// Opens `video` and picks its extracts. For a source only ffmpeg decodes, the extracts are
    /// encoded first and the returned source is those files joined.
    private static func previewSource(
        for video: VideoInput,
        config: PreviewConfiguration,
        extractFolder: URL?,
        sceneProviderFactory: PreviewSceneProviderFactory?,
        progressHandler: @escaping @Sendable (Double, PreviewGenerationStatus, URL?, String?) -> Void,
        cancellationCheck: @escaping @Sendable () -> Bool
    ) async throws -> PreviewSource {
        let scenesOn = config.scenes.mode == .on && sceneProviderFactory != nil
        let options = [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        // `cancel(for:)` only flips a token: poll it so a remux or copy in progress stops too.
        let prepared = try await polling(cancellationCheck) {
            UncheckedSource(try await SourceRouter.prepare(video.url, options: options))
        }.value

        switch prepared {
        case .asset(let asset):
            try await validateVideo(asset: asset, video: video, config: config)
            if cancellationCheck() { throw PreviewError.cancelled }
            let videoDuration = CMTimeGetSeconds(try await asset.load(.duration))
            let (extractDuration, playbackSpeed) = config.calculateExtractParameters(forVideoDuration: videoDuration)
            let extractCount = config.extractCount(forVideoDuration: videoDuration)

            var resolution: PreviewSceneResolution?
            if scenesOn, let sceneProviderFactory {
                resolution = try await resolveScenes(
                    asset: asset, options: config.scenes, duration: videoDuration, count: extractCount,
                    slotDuration: extractDuration, factory: sceneProviderFactory,
                    progressHandler: progressHandler, cancellationCheck: cancellationCheck)
            }
            progressHandler(0.05, .analyzing, nil, "Calculating timestamps...")

            if let resolution, resolution.report.outcome == .applied, !resolution.extracts.isEmpty {
                let extracts = resolution.extracts
                let timestamps = extracts.map {
                    (start: CMTime(seconds: $0.start, preferredTimescale: 600),
                     duration: CMTime(seconds: $0.duration, preferredTimescale: 600))
                }
                let total = resolution.report.shotsTotal
                return PreviewSource(
                    asset: asset, timestamps: timestamps, extractDuration: extractDuration,
                    playbackSpeed: playbackSpeed, sceneReport: resolution.report,
                    markers: PreviewScenePlan.markers(extracts: extracts, playbackSpeed: playbackSpeed),
                    sceneFingerprint: resolution.fingerprint,
                    shotLabels: extracts.map { PreviewScenePlan.shotPillText(shotIndex: $0.shotIndex, total: total) })
            }

            let timestamps = try await calculateExtractTimestamps(
                asset: asset, video: video,
                extractCount: extractCount,
                extractDuration: extractDuration)
            return PreviewSource(asset: asset, timestamps: timestamps,
                                 extractDuration: extractDuration, playbackSpeed: playbackSpeed,
                                 sceneReport: resolution?.report,
                                 sceneFingerprint: resolution?.fingerprint ?? "")

        case .ffmpeg(let source):
            #if os(macOS)
            let videoDuration = source.info.duration
            try validateDuration(videoDuration, config: config)
            // The detector reads the source file itself; a source only ffmpeg decodes has no such file.
            if scenesOn, videoDuration >= SceneAnalyzer.minimumDetectableDuration {
                throw PreviewError.sceneDetectionFailed(.unsupportedSource)
            }
            let (extractDuration, playbackSpeed) = config.calculateExtractParameters(forVideoDuration: videoDuration)
            progressHandler(0.05, .analyzing, nil, "Calculating timestamps...")
            let timestamps = extractTimestamps(
                totalDuration: videoDuration,
                extractCount: config.extractCount(forVideoDuration: videoDuration),
                extractDuration: extractDuration)
            guard let extractFolder else { throw PreviewError.invalidConfiguration("The ffmpeg fallback is not enabled") }
            let extracts = try await polling(cancellationCheck) {
                UncheckedExtracts(try await FFmpegExtracts.make(
                    from: source, extracts: timestamps, includeAudio: config.includeAudio, in: extractFolder
                ) { done in
                    progressHandler(0.05, .analyzing, nil, "Decoding extract \(done)/\(timestamps.count) with ffmpeg...")
                })
            }.value
            return PreviewSource(asset: extracts.asset, timestamps: extracts.ranges,
                                 extractDuration: extractDuration, playbackSpeed: playbackSpeed,
                                 labelStarts: timestamps.map(\.start))
            #else
            throw PreviewError.invalidConfiguration("The ffmpeg fallback is only available on macOS")
            #endif
        }
    }

    /// Asks the scene provider for the shots of `asset`'s file, reporting the detection fraction.
    /// Cancellation throws `PreviewError.cancelled`; any other failure is a typed error, never a silent fallback.
    private static func resolveScenes(
        asset: AVAsset,
        options: SceneOptions,
        duration: Double,
        count: Int,
        slotDuration: Double,
        factory: PreviewSceneProviderFactory,
        progressHandler: @escaping @Sendable (Double, PreviewGenerationStatus, URL?, String?) -> Void,
        cancellationCheck: @escaping @Sendable () -> Bool
    ) async throws -> PreviewSceneResolution? {
        guard duration >= SceneAnalyzer.minimumDetectableDuration else { return nil }
        progressHandler(0, .detectingScenes, nil, "Detecting scenes...")
        guard let url = (asset as? AVURLAsset)?.url, url.isFileURL else {
            throw PreviewError.sceneDetectionFailed(.unsupportedSource)
        }
        var fps = 0.0
        var pixelSize = CGSize.zero
        if let track = try await asset.loadTracks(withMediaType: .video).first {
            fps = Double(try await track.load(.nominalFrameRate))
            pixelSize = try await track.load(.naturalSize)
        }
        let source = SceneSource(url: url, duration: duration, fps: fps, pixelSize: pixelSize)
        let provider = factory { fraction in
            progressHandler(PreviewScenePlan.detectionProgress(fraction), .detectingScenes, nil, "Detecting scenes...")
        }
        do {
            // Boxed in an array: `polling` treats a nil result as "not finished".
            let resolved = try await polling(cancellationCheck) {
                try await PreviewScenePlan.resolve(
                    provider: provider, source: source, options: options, count: count, slotDuration: slotDuration)
                    .map { [$0] } ?? []
            }
            return resolved.first
        } catch {
            switch SceneErrorMapping.preview(error) {
            case .cancelled: throw PreviewError.cancelled
            case .failed(let failure): throw failure
            }
        }
    }

    private struct UncheckedSource: @unchecked Sendable {
        let value: PreparedSource
        init(_ value: PreparedSource) { self.value = value }
    }

    private struct UncheckedExtracts: @unchecked Sendable {
        let value: FFmpegExtracts
        init(_ value: FFmpegExtracts) { self.value = value }
    }

    /// Runs `work`, cancelling it when `cancellationCheck` turns true.
    private static func polling<Value: Sendable>(
        _ cancellationCheck: @escaping @Sendable () -> Bool,
        _ work: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await withThrowingTaskGroup(of: Value?.self) { group in
            group.addTask { try await work() }
            group.addTask {
                while !cancellationCheck() { try await Task.sleep(for: .milliseconds(200)) }
                throw PreviewError.cancelled
            }
            defer { group.cancelAll() }
            while let result = try await group.next() {
                if let result { return result }
            }
            throw PreviewError.cancelled
        }
    }

    /// The source must be long enough for the extracts asked of it.
    private static func validateDuration(_ durationSeconds: Double, config: PreviewConfiguration) throws {
        guard durationSeconds.isFinite, durationSeconds > 0 else {
            throw PreviewError.invalidConfiguration("Source duration must be finite and positive")
        }
        let (extractDuration, _) = config.calculateExtractParameters(forVideoDuration: durationSeconds)
        let minimumRequired = extractDuration * Double(config.extractCount(forVideoDuration: durationSeconds))
        guard durationSeconds >= minimumRequired else {
            throw PreviewError.insufficientVideoDuration(required: minimumRequired, actual: durationSeconds)
        }
    }

    private static func validateVideo(asset: AVAsset, video: VideoInput, config: PreviewConfiguration) async throws {
        logger.info("🔍 Validating video: \(video.title)")
        
        // Check for video tracks
        let tracks = try await asset.loadTracks(withMediaType: .video)
        logger.info("📹 Video tracks found: \(tracks.count)")
        
        guard !tracks.isEmpty else {
            logger.error("❌ No video tracks in asset")
            throw PreviewError.noVideoTracks
        }
        
        // Log track details
        for (index, track) in tracks.enumerated() {
            let naturalSize = try await track.load(.naturalSize)
            let nominalFrameRate = try await track.load(.nominalFrameRate)
            logger.info("  Track \(index): \(naturalSize.width)x\(naturalSize.height) @ \(nominalFrameRate)fps")
        }
        
        // Check duration
        let duration = try await asset.load(.duration)
        let durationSeconds = CMTimeGetSeconds(duration)
        logger.info("⏱️  Video duration: \(durationSeconds)s")
        
        try validateDuration(durationSeconds, config: config)

        logger.info("✅ Video validation passed")
    }
    
    private static func calculateExtractTimestamps(
        asset: AVAsset,
        video: VideoInput,
        extractCount: Int,
        extractDuration: TimeInterval
    ) async throws -> [(start: CMTime, duration: CMTime)] {
        let duration = try await asset.load(.duration)
        return extractTimestamps(totalDuration: CMTimeGetSeconds(duration), extractCount: extractCount,
                                 extractDuration: extractDuration)
    }

    private static func extractTimestamps(
        totalDuration: TimeInterval,
        extractCount: Int,
        extractDuration: TimeInterval
    ) -> [(start: CMTime, duration: CMTime)] {
        // Use biased distribution (skip first/last 5%, concentrate in middle)
        let skipStart = totalDuration * 0.05
        let skipEnd = totalDuration * 0.05
        let usableDuration = totalDuration - skipStart - skipEnd
        
        // Divide into thirds with different weights
        let firstThirdEnd = skipStart + (usableDuration * 0.333)
        let secondThirdEnd = skipStart + (usableDuration * 0.667)
        
        // Allocate extracts: 20% in first third, 60% in middle, 20% in last third
        let firstThirdCount = Int(Double(extractCount) * 0.2)
        let middleThirdCount = Int(Double(extractCount) * 0.6)
        let lastThirdCount = extractCount - firstThirdCount - middleThirdCount
        
        var timestamps: [(start: CMTime, duration: CMTime)] = []
        
        // Helper to add timestamps for a section
        func addTimestamps(count: Int, sectionStart: TimeInterval, sectionEnd: TimeInterval) {
            guard count > 0 else { return }
            let sectionDuration = sectionEnd - sectionStart
            let step = sectionDuration / Double(count)
            
            for i in 0..<count {
                let startTime = sectionStart + (step * Double(i))
                // Ensure the extract fits in the video
                let maxStartTime = totalDuration - extractDuration
                let clampedStartTime = min(startTime, maxStartTime)
                
                timestamps.append((
                    start: CMTime(seconds: clampedStartTime, preferredTimescale: 600),
                    duration: CMTime(seconds: extractDuration, preferredTimescale: 600)
                ))
            }
        }
        
        // Add timestamps for each section
        addTimestamps(count: firstThirdCount, sectionStart: skipStart, sectionEnd: firstThirdEnd)
        addTimestamps(count: middleThirdCount, sectionStart: firstThirdEnd, sectionEnd: secondThirdEnd)
        addTimestamps(count: lastThirdCount, sectionStart: secondThirdEnd, sectionEnd: totalDuration - skipEnd)
        
        // Sort by start time
        timestamps.sort { CMTimeCompare($0.start, $1.start) == -1 }
        
        // Deduplicate timestamps that were clamped to the same start time
        var deduplicated: [(start: CMTime, duration: CMTime)] = []
        for ts in timestamps {
            if let last = deduplicated.last,
               abs(CMTimeGetSeconds(ts.start) - CMTimeGetSeconds(last.start)) < 0.01 {
                // Skip duplicate — timestamps clamped to maxStartTime
                continue
            }
            deduplicated.append(ts)
        }
        
        if deduplicated.count < timestamps.count {
            logger.info("Deduplicated timestamps: \(timestamps.count) -> \(deduplicated.count)")
        }
        
        logger.info("Calculated \(deduplicated.count) extract timestamps")
        return deduplicated
    }
    
    /// - Parameter maxResolutionRaw: Raw `String` value of an `ExportMaxResolution` case, or `nil`.
    ///   Passed as a plain `String` so this function is callable on macOS 15+.
    ///   The actual downscaling (`AVVideoComposition.Configuration` & friends) is gated
    ///   behind `#available(macOS 26, iOS 26, *)` inside the function body.
    private static func composeVideoSegments(
        asset: AVAsset,
        timestamps: [(start: CMTime, duration: CMTime)],
        extractDuration: TimeInterval,
        playbackSpeed: Double,
        includeAudio: Bool,
        maxResolutionRaw: String?,
        customTargetSize: CGSize? = nil,
        includeOverlayCues: Bool = false,
        labelStarts: [CMTime]? = nil,
        shotLabels: [String]? = nil,
        audioRamps: Bool = false,
        video: VideoInput,
        progressHandler: @escaping @Sendable (Double, PreviewGenerationStatus, URL?, String?) -> Void,
        cancellationCheck: @escaping @Sendable () -> Bool
    ) async throws -> (composition: AVMutableComposition, audioMix: AVMutableAudioMix?, videoComposition: AVVideoComposition?) {
        logger.debug("Starting composition with \(timestamps.count) segments, playback speed: \(playbackSpeed)x")
        let composition = AVMutableComposition()
        
        // Get asset duration for validation
        let assetDuration = try await asset.load(.duration)
        let assetDurationSeconds = CMTimeGetSeconds(assetDuration)
        guard assetDurationSeconds.isFinite, assetDurationSeconds > 0, !timestamps.isEmpty,
              playbackSpeed.isFinite, playbackSpeed > 0 else {
            throw PreviewError.invalidConfiguration("Invalid composition timing")
        }

        // Load source tracks ONCE before the loop
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            logger.error("No video tracks found in asset")
            throw PreviewError.noVideoTracks
        }
        
        let audioTrack: AVAssetTrack? = includeAudio
        ? try await asset.loadTracks(withMediaType: .audio).first
        : nil
        
        if includeAudio && audioTrack == nil {
            logger.warning("Audio requested but no audio tracks found in asset")
        }
        
        // Create composition tracks
        guard let compositionVideoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            logger.error("Failed to create composition video track")
            throw PreviewError.compositionFailed("Failed to create composition video track", nil)
        }
        compositionVideoTrack.preferredTransform = try await videoTrack.load(.preferredTransform)
        
        var compositionAudioTrack: AVMutableCompositionTrack?
        if audioTrack != nil {
            compositionAudioTrack = composition.addMutableTrack(
                withMediaType: .audio,
                preferredTrackID: kCMPersistentTrackID_Invalid
            )
        }
        
        // Insert segments
        var insertTime = CMTime.zero
        let progressStep = 0.05 / Double(timestamps.count)
        var overlayCues: [PreviewOverlayCue] = []
        var outputRanges: [CMTimeRange] = []
        
        for (index, timestamp) in timestamps.enumerated() {
            if cancellationCheck() {
                logger.warning("Composition cancelled at segment \(index + 1)")
                throw PreviewError.cancelled
            }
            
            let timeRange = CMTimeRange(start: timestamp.start, duration: timestamp.duration)
            let endTime = CMTimeAdd(timestamp.start, timestamp.duration)
            
            guard timestamp.start.seconds.isFinite, timestamp.start.seconds >= 0,
                  timestamp.duration.seconds.isFinite, timestamp.duration.seconds > 0,
                  CMTimeCompare(endTime, assetDuration) <= 0 else {
                throw PreviewError.compositionFailed("Segment \(index + 1) is outside the source time range", nil)
            }
            
            do {
                let compositionStart = insertTime

                // Insert video segment
                try compositionVideoTrack.insertTimeRange(timeRange, of: videoTrack, at: insertTime)
                // Insert audio segment from pre-loaded track
                if let srcAudio = audioTrack, let dstAudio = compositionAudioTrack {
                    try dstAudio.insertTimeRange(timeRange, of: srcAudio, at: insertTime)
                }

                // Apply time scaling on the COMPOSITION (scales all tracks atomically)
                let segmentOutputDuration: CMTime
                if playbackSpeed != 1.0 {
                    let scaledDuration = CMTime(
                        seconds: CMTimeGetSeconds(timestamp.duration) / playbackSpeed,
                        preferredTimescale: 600
                    )
                    let scaleRange = CMTimeRange(start: insertTime, duration: timestamp.duration)
                    composition.scaleTimeRange(scaleRange, toDuration: scaledDuration)
                    segmentOutputDuration = scaledDuration
                    insertTime = CMTimeAdd(insertTime, scaledDuration)
                } else {
                    segmentOutputDuration = timestamp.duration
                    insertTime = CMTimeAdd(insertTime, timestamp.duration)
                }

                outputRanges.append(CMTimeRange(start: compositionStart, duration: segmentOutputDuration))
                overlayCues.append(
                    PreviewOverlayCue(
                        compositionStart: compositionStart,
                        displayDuration: CMTime(
                            seconds: min(1.0, CMTimeGetSeconds(segmentOutputDuration)),
                            preferredTimescale: 600
                        ),
                        text: formatExtractTimestamp(seconds: CMTimeGetSeconds(labelStarts?[index] ?? timestamp.start)),
                        shotText: shotLabels?[index]
                    )
                )
                
                let progress = 0.05 + (progressStep * Double(index + 1))
                progressHandler(progress, .composing, nil, "Composing segment \(index + 1)/\(timestamps.count)")
                
            } catch let error as NSError {
                throw PreviewError.compositionFailed("Failed to insert segment \(index + 1); composition discarded", error)
            }
        }
        
        let finalDuration = CMTimeGetSeconds(insertTime)
        logger.info("All segments inserted. Final composition duration: \(finalDuration)s")
        
        // Validate segments on composition tracks
        if let videoSegments = compositionVideoTrack.segments {
            do {
                try compositionVideoTrack.validateSegments(videoSegments)
            } catch {
                throw PreviewError.compositionFailed("Invalid video segments", error)
            }
        }
        if let compAudioTrack = compositionAudioTrack, let audioSegments = compAudioTrack.segments {
            do {
                try compAudioTrack.validateSegments(audioSegments)
            } catch {
                throw PreviewError.compositionFailed("Invalid audio segments", error)
            }
        }
        
        // Create audio mix if we have audio and time-scaling is in play.
        // .timeDomain is used instead of .spectral: both support offline export, but .spectral's
        // FFT-based pitch correction is CPU-intensive enough to stall the remakerOfflineMixer
        // thread when the process is backgrounded. .timeDomain uses less CPU at the cost of
        // minor artifacts above ~1.5×, which is acceptable for preview generation.
        // .varispeed is playback-only and causes AudioQueue rate-change conflicts during export.
        var audioMix: AVMutableAudioMix?
        if let compAudioTrack = compositionAudioTrack {
            audioMix = makeAudioMix(track: compAudioTrack, playbackSpeed: playbackSpeed,
                                    rampRanges: audioRamps ? outputRanges : nil)
        }
        
        let videoComp = try await buildVideoComposition(
            composition: composition,
            sourceVideoTrack: videoTrack,
            compositionVideoTrack: compositionVideoTrack,
            overlayCues: includeOverlayCues ? overlayCues : [],
            maxResolutionRaw: maxResolutionRaw,
            customTargetSize: customTargetSize
        )
        
        return (composition, audioMix, videoComp)
    }

    /// The audio mix of a preview: time-domain pitch correction when sped up, and, for scene-aware
    /// previews (`rampRanges` is the output range of each extract), 30 ms fades at every join so a cut
    /// does not click. `nil` when neither applies, which keeps scenes-off exports as they were.
    internal static func makeAudioMix(
        track: AVMutableCompositionTrack,
        playbackSpeed: Double,
        rampRanges: [CMTimeRange]?
    ) -> AVMutableAudioMix? {
        let ramps = rampRanges.map { PreviewScenePlan.joinRamps(outputRanges: $0) } ?? []
        guard playbackSpeed != 1.0 || !ramps.isEmpty else { return nil }
        let params = AVMutableAudioMixInputParameters(track: track)
        params.trackID = track.trackID
        if playbackSpeed != 1.0 { params.audioTimePitchAlgorithm = .timeDomain }
        for ramp in ramps {
            params.setVolumeRamp(fromStartVolume: ramp.fadeIn ? 0 : 1, toEndVolume: ramp.fadeIn ? 1 : 0, timeRange: ramp.range)
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        return mix
    }

    private static func buildVideoComposition(
        composition: AVMutableComposition,
        sourceVideoTrack: AVAssetTrack,
        compositionVideoTrack: AVMutableCompositionTrack,
        overlayCues: [PreviewOverlayCue],
        maxResolutionRaw: String?,
        customTargetSize: CGSize? = nil
    ) async throws -> AVVideoComposition? {
        let naturalSize = try await sourceVideoTrack.load(.naturalSize)
        let preferredTransform = try await sourceVideoTrack.load(.preferredTransform)
        let nominalFrameRate = try await sourceVideoTrack.load(.nominalFrameRate)
        let transformedSize = naturalSize.applying(preferredTransform)
        let sourceWidth = abs(transformedSize.width)
        let sourceHeight = abs(transformedSize.height)
        guard sourceWidth.isFinite, sourceHeight.isFinite, sourceWidth > 0, sourceHeight > 0,
              sourceWidth <= 32_768, sourceHeight <= 32_768 else {
            throw PreviewError.invalidConfiguration("Source video dimensions are invalid or exceed supported limits")
        }

        var renderSize = CGSize(width: sourceWidth, height: sourceHeight)
        var finalTransform = preferredTransform

        // Resolve target constraints
        var targetMaxWidth = sourceWidth
        var targetMaxHeight = sourceHeight
        var needsScaling = false

        if let customSize = customTargetSize {
            // The export preset already defines its own output resolution (e.g. an
            // AVAssetExportSession preset like "HEVC1920x1080"). That resolution is
            // authoritative: it's the resize "forced by the preset", and the exporter
            // will apply it regardless. Intersecting it with `exportMaxResolution` here
            // would either be a no-op (when the two agree) or fight the preset (when
            // they don't) — in both cases producing a redundant second resize pass.
            targetMaxWidth = customSize.width
            targetMaxHeight = customSize.height
            needsScaling = true
        } else if #available(macOS 26, iOS 26, *),
                  let rawRes = maxResolutionRaw,
                  let maxRes = ExportMaxResolution(rawValue: rawRes) {
            // No preset-forced resolution (e.g. "same as source" presets) — fall back
            // to the configured `exportMaxResolution` cap.
            targetMaxWidth = CGFloat(maxRes.maxWidth)
            targetMaxHeight = CGFloat(maxRes.maxHeight)
            // Resolution presets are expressed in landscape coordinates. Preserve
            // the equivalent portrait bound for rotated sources.
            if sourceHeight > sourceWidth {
                swap(&targetMaxWidth, &targetMaxHeight)
            }
            needsScaling = true
        }

        if needsScaling && (sourceWidth > targetMaxWidth || sourceHeight > targetMaxHeight) {
            let scaleX = targetMaxWidth / sourceWidth
            let scaleY = targetMaxHeight / sourceHeight
            let scale = min(scaleX, scaleY)
            renderSize = CGSize(
                width: (sourceWidth * scale).rounded(.down),
                height: (sourceHeight * scale).rounded(.down)
            )
            finalTransform = preferredTransform.concatenating(
                CGAffineTransform(scaleX: scale, y: scale)
            )

            logger.info("Scaling composition from \(Int(sourceWidth))x\(Int(sourceHeight)) to \(Int(renderSize.width))x\(Int(renderSize.height))")
        }

        // Identity geometry needs no render pass; the composition carries timing.
        guard !overlayCues.isEmpty || finalTransform != .identity || renderSize != naturalSize else {
            return nil
        }

        // Intentionally always uses the legacy (deprecated) construction path:
        // AVVideoComposition.Configuration(for:prototypeInstruction:) auto-derives
        // per-segment layer instructions from the composition's own track geometry,
        // discarding the scale transform set on the prototype instruction. That
        // resizes the render canvas without scaling the rendered frame content.
        // AVMutableVideoCompositionLayerInstruction.setTransform is the only path
        // that actually honours `finalTransform`.
        return buildLegacyVideoComposition(
            composition: composition,
            compositionVideoTrack: compositionVideoTrack,
            overlayCues: overlayCues,
            finalTransform: finalTransform,
            renderSize: renderSize,
            nominalFrameRate: nominalFrameRate
        )
    }

    internal static func frameDuration(for nominalFrameRate: Float) -> CMTime {
        CMTime(seconds: 1.0 / Double(nominalFrameRate.isFinite && nominalFrameRate > 0 ? nominalFrameRate : 30), preferredTimescale: 600_000)
    }

    private static func buildLegacyVideoComposition(
        composition: AVMutableComposition,
        compositionVideoTrack: AVMutableCompositionTrack,
        overlayCues: [PreviewOverlayCue],
        finalTransform: CGAffineTransform,
        renderSize: CGSize,
        nominalFrameRate: Float
    ) -> AVVideoComposition {
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: composition.duration)

        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compositionVideoTrack)
        layerInstruction.setTransform(finalTransform, at: .zero)
        instruction.layerInstructions = [layerInstruction]

        let videoComposition = AVMutableVideoComposition()
        videoComposition.instructions = [instruction]
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = frameDuration(for: nominalFrameRate)

        if !overlayCues.isEmpty {
            videoComposition.animationTool = makeOverlayAnimationTool(
                renderSize: renderSize,
                cues: overlayCues
            )
        }

        return videoComposition
    }

    private static func makeOverlayAnimationTool(
        renderSize: CGSize,
        cues: [PreviewOverlayCue]
    ) -> AVVideoCompositionCoreAnimationTool {
        CATransaction.begin()
        CATransaction.setValue(kCFBooleanTrue, forKey: kCATransactionDisableActions)

        let parentLayer = CALayer()
        parentLayer.frame = CGRect(origin: .zero, size: renderSize)

        let videoLayer = CALayer()
        videoLayer.frame = parentLayer.frame
        parentLayer.addSublayer(videoLayer)

        let overlayLayer = CALayer()
        overlayLayer.frame = parentLayer.frame
        parentLayer.addSublayer(overlayLayer)

        for cue in cues {
            let timestampPill = makeTimestampPillLayer(
                text: cue.text,
                renderSize: renderSize,
                startTime: CMTimeGetSeconds(cue.compositionStart),
                duration: CMTimeGetSeconds(cue.displayDuration)
            )
            overlayLayer.addSublayer(timestampPill)
            if let shotText = cue.shotText {
                overlayLayer.addSublayer(
                    makeTimestampPillLayer(
                        text: shotText,
                        renderSize: renderSize,
                        startTime: CMTimeGetSeconds(cue.compositionStart),
                        duration: CMTimeGetSeconds(cue.displayDuration),
                        originX: timestampPill.frame.maxX + 8
                    )
                )
            }
        }

        let tool: AVVideoCompositionCoreAnimationTool
        if #available(macOS 26, iOS 26, *) {
            let configuration = AVVideoCompositionCoreAnimationTool.Configuration(
                postProcessingAsVideoLayer: videoLayer,
                containingLayer: parentLayer
            )
            tool = AVVideoCompositionCoreAnimationTool(configuration: configuration)
        } else {
            tool = AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: videoLayer, in: parentLayer)
        }

        CATransaction.commit()
        return tool
    }

    private static func makeTimestampPillLayer(
        text: String,
        renderSize: CGSize,
        startTime: TimeInterval,
        duration: TimeInterval,
        originX: CGFloat? = nil
    ) -> CALayer {
        let fontSize = max(18, min(renderSize.width * 0.028, 32))
        let horizontalPadding = fontSize * 0.65
        let verticalPadding = fontSize * 0.34
        let margin = max(18, min(renderSize.width * 0.03, 32))

        let attributedText = NSAttributedString(
            string: text,
            attributes: [
                .font: previewTimestampFont(size: fontSize),
                .foregroundColor: previewTimestampTextColor()
            ]
        )
        let textBounds = attributedText.boundingRect(
            with: CGSize(width: renderSize.width, height: renderSize.height),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).integral

        let pillWidth = ceil(textBounds.width + (horizontalPadding * 2))
        let pillHeight = ceil(textBounds.height + (verticalPadding * 2))

        let pillLayer = CALayer()
        pillLayer.frame = CGRect(
            x: originX ?? margin,
            y: margin,
            width: pillWidth,
            height: pillHeight
        )
        pillLayer.backgroundColor = previewTimestampBackgroundColor().cgColor
        pillLayer.cornerRadius = pillHeight / 2
        pillLayer.opacity = 0

        // CATextLayer does not render reliably in AVVideoCompositionCoreAnimationTool's
        // offline export context. Render the text into a CGImage via CoreText instead
        // and use a plain CALayer whose .contents is the image.
        let textLayer = CALayer()
        textLayer.frame = CGRect(
            x: horizontalPadding,
            y: (pillHeight - textBounds.height) / 2,
            width: textBounds.width,
            height: textBounds.height
        )
        textLayer.contents = renderTextToCGImage(
            text: text,
            fontSize: fontSize,
            size: CGSize(width: textBounds.width, height: textBounds.height)
        )
        textLayer.contentsGravity = .resize
        pillLayer.addSublayer(textLayer)

        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.values = [0, 1, 1, 0]
        animation.keyTimes = [0, 0.001, 0.999, 1]
        animation.beginTime = AVCoreAnimationBeginTimeAtZero + startTime
        animation.duration = max(0.01, duration)
        animation.isRemovedOnCompletion = false
        animation.fillMode = .both
        pillLayer.add(animation, forKey: "extractTimestampVisibility")

        return pillLayer
    }

    /// Render `text` into a CGImage using CoreText.
    ///
    /// CoreText draws in a bottom-left-origin CGContext, which is the same coordinate
    /// system used by AVVideoCompositionCoreAnimationTool during offline export on both
    /// macOS and iOS. This avoids the rendering problems that `CATextLayer` exhibits
    /// in that context (text invisible or misplaced).
    private static func renderTextToCGImage(
        text: String,
        fontSize: CGFloat,
        size: CGSize
    ) -> CGImage? {
        let width  = Int(ceil(size.width))
        let height = Int(ceil(size.height))
        guard width > 0, height > 0 else { return nil }

        // Build a CoreText line with CGColor so the foreground colour survives
        // the CGContext rendering path (NSColor/UIColor are not safe here).
        #if canImport(AppKit)
        let ctFont = previewTimestampFont(size: fontSize) as CTFont
        #elseif canImport(UIKit)
        let ctFont = previewTimestampFont(size: fontSize) as CTFont
        #endif
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: ctFont,
            kCTForegroundColorAttributeName: CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        ]
        let cfString = CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary)!
        let line = CTLineCreateWithAttributedString(cfString)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Centre the glyphs vertically within the image using CoreText metrics.
        let bounds = CTLineGetBoundsWithOptions(line, [])
        let baselineY = (CGFloat(height) - bounds.height) / 2 - bounds.origin.y
        ctx.textPosition = CGPoint(x: 0, y: baselineY)
        CTLineDraw(line, ctx)

        return ctx.makeImage()
    }

    static func formatExtractTimestamp(seconds: Double) -> String {
        let totalSeconds = max(0, Int(seconds.rounded(.down)))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
    }

    #if canImport(AppKit)
    private static func previewTimestampFont(size: CGFloat) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
    }

    private static func previewTimestampTextColor() -> NSColor {
        .white
    }

    private static func previewTimestampBackgroundColor() -> NSColor {
        NSColor(calibratedWhite: 0.08, alpha: 0.84)
    }
    #elseif canImport(UIKit)
    private static func previewTimestampFont(size: CGFloat) -> UIFont {
        UIFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
    }

    private static func previewTimestampTextColor() -> UIColor {
        .white
    }

    private static func previewTimestampBackgroundColor() -> UIColor {
        UIColor(white: 0.08, alpha: 0.84)
    }
    #endif
    
    /// Export using the FFmpeg pipeline: passthrough export to temp file, then FFmpeg transcode.
    @MainActor
    private static func exportWithFFmpeg(
        composition: AVMutableComposition,
        audioMix: AVMutableAudioMix?,
        videoComposition: AVVideoComposition?,
        config: PreviewConfiguration,
        video: VideoInput,
        progressHandler: @escaping @Sendable (Double, PreviewGenerationStatus, URL?, String?) -> Void,
        cancellationCheck: @escaping @Sendable () -> Bool
    ) async throws -> URL {
        logger.info("Starting FFmpeg pipeline for \(video.title)")
        return try await FFmpegEncoder.encode(
            composition: composition,
            audioMix: audioMix,
            videoComposition: videoComposition,
            config: config,
            video: video,
            progressHandler: progressHandler,
            cancellationCheck: cancellationCheck
        )
    }

    /// Export using SJSAssetExportSession (custom exporter with fine-grained codec/bitrate control)
    private static func exportWithSJSSession(
        composition: AVMutableComposition,
        audioMix: AVMutableAudioMix?,
        videoComposition: AVVideoComposition?,
        config: PreviewConfiguration,
        video: VideoInput,
        progressHandler: @escaping @Sendable (Double, PreviewGenerationStatus, URL?, String?) -> Void,
        cancellationCheck: @escaping @Sendable () -> Bool
    ) async throws -> URL {
        logger.info("Starting SJS export for \(video.title)")
        
        // Get original video dimensions from composition
        guard let compositionVideoTrack = composition.tracks(withMediaType: .video).first else {
            throw PreviewError.noVideoTracks
        }
        
        let naturalSize = try await compositionVideoTrack.load(.naturalSize)
        
        // Prepare output URL
        let finalURL = try prepareOutputURL(config: config, video: video)
        let transaction = try OutputTransaction(finalURL: finalURL, overwrite: config.overwrite)
        defer { transaction.discard() }
        let outputURL = transaction.stagingURL
        
        // Remove existing file if present
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }
        // Resolution capping for the SJS render size.
        // `ExportMaxResolution.maxWidth/maxHeight` require macOS 26+ / iOS 26+.
        // On earlier OS versions renderSize stays at naturalSize (full source resolution).
        var renderSize: CGSize = naturalSize
        if #available(macOS 26, iOS 26, *),
           let maxRes = config.exportMaxResolution,
           let compVideoTrack = composition.tracks(withMediaType: .video).first {
            let naturalSize = try await compVideoTrack.load(.naturalSize)
            let preferredTransform = try await compVideoTrack.load(.preferredTransform)
            let transformedSize = naturalSize.applying(preferredTransform)
            let sourceWidth = abs(transformedSize.width)
            let sourceHeight = abs(transformedSize.height)
            renderSize = CGSize(width: sourceWidth, height: sourceHeight)
            let targetMaxWidth = CGFloat(maxRes.maxWidth)
            let targetMaxHeight = CGFloat(maxRes.maxHeight)

            // Only downscale — never upscale
            if sourceWidth > targetMaxWidth || sourceHeight > targetMaxHeight {
                let scaleX = targetMaxWidth / sourceWidth
                let scaleY = targetMaxHeight / sourceHeight
                let scale = min(scaleX, scaleY)

                let renderWidth = (sourceWidth * scale).rounded(.down)
                let renderHeight = (sourceHeight * scale).rounded(.down)
                renderSize = CGSize(width: renderWidth, height: renderHeight)
            }
        }
            // Create export session with SJSAssetExportSession
            let exporter = ExportSession()
            
            // The writer must match what the video composition renders. `renderSize` above is the
            // landscape-bound estimate (used when there is no composition); the composition's own
            // size also swaps the bounds for portrait sources (I-7).
            let writerSize: CGSize = {
                if let size = videoComposition?.renderSize, size.width > 0, size.height > 0 { return size }
                return renderSize
            }()
            let (videoConfig, audioBitrate) = videoSettings(
                for: config.compressionQuality,
                presetname: config.sJSExportPresetName,
                renderSize: writerSize
            )
            
            logger.info("SJS export: format=\(config.format.rawValue), q.uality=, audioBitrate=\(audioBitrate)")

            // Stall detection: ExportWatchdog (S-4) cancels the export when progress stops.
            let progressTracker = ExportProgressTracker()
            progressTracker.recordProgress(0)

            // Start progress monitoring task
            let progressTask = Task {
                for await progress in exporter.progressStream {
                    if cancellationCheck() { break }
                    let progressValue = Double(progress)
                    progressTracker.recordProgress(progressValue)
                    let exportProgress = 0.10 + (progressValue * 0.90)
                    progressHandler(exportProgress, .encoding, nil, "Encoding: \(Int(progressValue * 100))%")
                    if progressValue >= 1.0 { return }
                }
            }
            
            // Perform the export — detached at userInitiated priority so the export is
            // not deprioritized when the calling process goes to the background.
            //
            // SJSAssetExportSession has no cancelExport()-style API: its SampleWriter
            // responds to Swift task cancellation only. The export therefore runs in a
            // *stored* detached task so the stall/cancellation monitor (and structured
            // cancellation of this function) can cancel it — a fire-and-forget
            // `Task.detached { … }.value` would be unreachable and run to completion.
            //
            // Safe: composition is created and fully configured on this actor before the cast;
            // SJSAssetExportSession only reads the asset during the export call below.
            nonisolated(unsafe) let compositionAsset = composition as AVAsset
            nonisolated(unsafe) let exportAudioMix = audioMix as AVAudioMix?

            let exportTask: Task<Void, Error>
            if let vc = videoComposition {
                // Use the raw-settings overload so we can pass our custom video composition for scaling.
                exportTask = Task.detached(priority: .userInitiated) {
                    try await exporter.export(
                        asset: compositionAsset,
                        audioOutputSettings: AudioOutputSettings.default.settingsDictionary,
                        mix: exportAudioMix,
                        videoOutputSettings: videoConfig.settingsDictionary,
                        composition: vc,
                        to: outputURL,
                        as: config.format.avFileType
                    )
                }
            } else {
                exportTask = Task.detached(priority: .userInitiated) {
                    try await exporter.export(
                        asset: compositionAsset,
                        audio: .default,
                        mix: exportAudioMix,
                        video: videoConfig,
                        to: outputURL,
                        as: config.format.avFileType
                    )
                }
            }

            // Stall + cancellation watchdog (S-4). SJS has no cancelExport(): cancelling the
            // stored export task is how the export is stopped.
            let watchdog = ExportWatchdog(label: "SJS", progress: progressTracker,
                                          isCancellationRequested: cancellationCheck) { reason in
                exportTask.cancel()
                if reason == .stalled { progressTask.cancel() }
            }
            defer { watchdog.invalidate() }

            var exportError: Error?
            do {
                try await withTaskCancellationHandler {
                    try await exportTask.value
                } onCancel: {
                    exportTask.cancel()
                }
            } catch {
                exportError = error
            }
            watchdog.invalidate()
            progressTask.cancel()
            await progressTask.value

            if let failure = watchdog.failure(error: exportError, outputURL: outputURL,
                                              failedMessage: "Export failed",
                                              missingOutputMessage: "Export completed but output file not found") {
                // Clean up partial output file on failure
                try? FileManager.default.removeItem(at: outputURL)
                switch failure {
                case .exportStalled: logger.error("SJS export stalled and was cancelled")
                case .cancelled: logger.info("SJS export cancelled")
                default:
                    // Export error or missing output: both report .failed, as before S-4.
                    let message = exportError?.localizedDescription ?? failure.localizedDescription
                    logger.error("SJS export failed: \(message)")
                    progressHandler(1.0, .failed, nil, message)
                }
                throw failure
            }

            let fileSize = (try? FileManager.default.attributesOfItem(atPath: outputURL.path)[.size] as? Int64) ?? 0
            logger.info("SJS export completed: \(outputURL.lastPathComponent) (\(String(format: "%.2f", Double(fileSize) / 1_048_576.0)) MB)")

            if cancellationCheck() { throw PreviewError.cancelled }
            try transaction.commit()
            return finalURL
        }
    
        
        /// Prepare the output URL: create the output directory and return the full file URL
        static func prepareOutputURL(config: PreviewConfiguration, video: VideoInput) throws -> URL {
            let outputDirectory = config.generateOutputDirectory(for: video)
            
            // The directory may not exist yet; the grant comes from its nearest existing ancestor.
            let access = SecurityScopedAccess.begin(for: outputDirectory)
            defer { access.stop() }

            do {
                try FileManager.default.createDirectory(
                    at: outputDirectory,
                    withIntermediateDirectories: true,
                    attributes: nil
                )
            } catch {
                throw PreviewError.outputDirectoryCreationFailed(outputDirectory, error)
            }
            
            let filename = config.generateFilename(for: video)
            return outputDirectory.appendingPathComponent(filename)
        }
        
        /// Determine video and audio settings based on quality level and original dimensions.
        ///
        /// Resolution capping is handled by the caller via `renderSize`; this function
        /// does not reference `ExportMaxResolution` directly and is available on all OS versions.
        private static func videoSettings(
            for quality: Double,
            presetname: SjSExportPreset?,
            renderSize: CGSize
        ) -> (video: VideoOutputSettings, audioBitrate: Int) {
            // The codec comes from the explicit preset, or from the quality tier shared with
            // `PreviewExportDescription` (I-6). The writer always uses `renderSize`, which the
            // caller takes from the video composition so it matches what is rendered (I-7).
            let codec = presetname?.SJSCodec ?? PreviewQualityTier(quality: quality).sjsCodec
            let videoConfig: VideoOutputSettings = .codec(codec, width: Int(renderSize.width), height: Int(renderSize.height))
            return (videoConfig, 128_000)  // 128 kbps audio
        }

    private static func resolutionLimit(for presetName: String) -> CGSize? {
        nativeExportPreset.maxResolution(forPresetName: presetName)
    }
    

    
    /// Export using AVAssetExportSession (Apple's native preset-based exporter)
    /// @MainActor ensures exportSession and its Task closures share the same isolation,
    /// avoiding 'sending' parameter errors for the non-Sendable AVAssetExportSession.
    @MainActor
    private static func exportWithNativeSession(
        composition: AVMutableComposition,
        audioMix: AVMutableAudioMix?,
        videoComposition: AVVideoComposition?,
        playbackSpeed: Double,
        config: PreviewConfiguration,
        video: VideoInput,
        progressHandler: @escaping @Sendable (Double, PreviewGenerationStatus, URL?, String?) -> Void,
        cancellationCheck: @escaping @Sendable () -> Bool
    ) async throws -> URL {
        logger.info("Starting native export for \(video.title)")



        // Prepare output URL
        let finalURL = try prepareOutputURL(config: config, video: video)

        func export(_ checkpoint: ResumablePreviewExports.Checkpoint?) async throws -> URL {
            try await runNativeExport(
                composition: composition, audioMix: audioMix, videoComposition: videoComposition,
                checkpoint: checkpoint, finalURL: finalURL, config: config, video: video,
                progressHandler: progressHandler, cancellationCheck: cancellationCheck
            )
        }

        #if compiler(>=6.4)
        if #available(macOS 27, iOS 27, *),
           ResumablePreviewExports.isEligible(config: config, playbackSpeed: playbackSpeed),
           let key = ResumablePreviewExports.key(source: video.url, composition: composition,
                                                 renderSize: videoComposition?.renderSize, config: config) {
            let root = config.resumableExportDirectory ?? ResumablePreviewExports.defaultDirectory
            if let checkpoint = ResumablePreviewExports.claim(key: key, in: root) {
                defer { checkpoint.release() }
                // Off the main actor: it walks every file of every checkpoint.
                Task.detached(priority: .utility) { ResumablePreviewExports.sweep(in: root) }
                do {
                    return try await export(checkpoint)
                } catch let unusable as ResumablePreviewExports.Unusable {
                    logger.warning("Exporting \(video.title) without resumption: \(unusable.reason)")
                    checkpoint.discard()
                }
            }
        }
        #endif
        return try await export(nil)
    }

    /// One `AVAssetExportSession` attempt. With a `checkpoint` the export is made resumable.
    @MainActor
    private static func runNativeExport(
        composition: AVMutableComposition,
        audioMix: AVMutableAudioMix?,
        videoComposition: AVVideoComposition?,
        checkpoint: ResumablePreviewExports.Checkpoint?,
        finalURL: URL,
        config: PreviewConfiguration,
        video: VideoInput,
        progressHandler: @escaping @Sendable (Double, PreviewGenerationStatus, URL?, String?) -> Void,
        cancellationCheck: @escaping @Sendable () -> Bool
    ) async throws -> URL {
        let transaction = try OutputTransaction(finalURL: finalURL, overwrite: config.overwrite)
        defer { transaction.discard() }
        try checkpoint?.prepare()
        let outputURL = checkpoint?.output(pathExtension: finalURL.pathExtension) ?? transaction.stagingURL

        // Remove existing file if present
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }
       // Use the effective preset (explicit or derived from quality)
        let preset = config.effectiveExportPreset
        logger.info("Native export: preset=\(preset), format=\(config.format.rawValue), quality=\(config.compressionQuality)")

        guard let exportSession = AVAssetExportSession(
            asset: composition,
            presetName: preset
        ) else {
            throw PreviewError.encodingFailed("Failed to create export session with preset '\(preset)'", nil)
        }
        
        exportSession.outputURL = outputURL
        exportSession.outputFileType = config.format.avFileType
        
#if os(macOS)
        // A resumable export rejects parallelized export.
        exportSession.allowsParallelizedExport = checkpoint == nil
        #endif
        exportSession.shouldOptimizeForNetworkUse = true

        // Apply video composition for resolution scaling
        if var vc = videoComposition {
            // Without this a resumable export of a composition built by hand never progresses.
            if checkpoint != nil, let track = composition.tracks(withMediaType: .video).first,
               let copy = vc.mutableCopy() as? AVMutableVideoComposition {
                copy.sourceTrackIDForFrameTiming = track.trackID
                vc = copy
            }
            exportSession.videoComposition = vc
        }
        if let mix = audioMix {
            exportSession.audioMix = mix
        }

        #if compiler(>=6.4)
        if #available(macOS 27, iOS 27, *), let checkpoint {
            exportSession.directoryForTemporaryFiles = checkpoint.segments
            nonisolated(unsafe) let session = exportSession
            switch await session.configureForResumableExport() {
            case .resumable(let resuming):
                logger.info("Resumable export, resuming=\(resuming)")
            case .notResumable(let reason):
                throw ResumablePreviewExports.Unusable(reason: "\(reason)")
            @unknown default:
                throw ResumablePreviewExports.Unusable(reason: "unknown resumption state")
            }
        }
        #endif

        // Stall detection: ExportWatchdog (S-4) cancels the export when progress stops.
        let progressTracker = ExportProgressTracker()
        progressTracker.recordProgress(0)

        // Progress monitoring
        let progressMonitor = Task {
            for await state in exportSession.states(updateInterval: 5) {
                if Task.isCancelled { return }
                switch state {
                case .pending:
                    progressHandler(0, .queued, nil, "Pending")
                case .waiting:
                    progressHandler(0, .queued, nil, "Waiting")
                case let .exporting(progress):
                    let progressValue = progress.fractionCompleted
                    progressTracker.recordProgress(progressValue)
                    progressHandler(0.10 + (progressValue * 0.90), .encoding, nil, "Encoding: \(Int(progressValue * 100))%")
                    if progressValue >= 0.999 { return }
                @unknown default:
                    break
                }
            }
        }
        defer { progressMonitor.cancel() }

        if cancellationCheck() { throw PreviewError.cancelled }

        // Cancellation + stall watchdog (S-4)
        nonisolated(unsafe) let sessionRef = exportSession
        let watchdog = ExportWatchdog(label: "native", progress: progressTracker,
                                      isCancellationRequested: cancellationCheck) { _ in
            sessionRef.cancelExport()
        }
        defer { watchdog.invalidate() }

        // Perform the export — detached at userInitiated priority so the export is
        // not deprioritized when the calling process goes to the background.
        var exportError: Error?
        do {
            try await Task.detached(priority: .userInitiated) {
                try await sessionRef.export(to: outputURL, as: config.format.avFileType)
            }.value
        } catch {
            exportError = error
        }
        watchdog.invalidate()

        if let failure = watchdog.failure(error: exportError, outputURL: outputURL,
                                          failedMessage: "Export failed",
                                          missingOutputMessage: "Export completed but output file not found") {
            try? FileManager.default.removeItem(at: outputURL)
            if checkpoint != nil,
               !ResumablePreviewExports.keepsCheckpoint(after: failure, progress: progressTracker.lastValue) {
                throw ResumablePreviewExports.Unusable(reason: "\(failure)")
            }
            throw failure
        }

        if checkpoint != nil {
            let expected = composition.tracks(withMediaType: .video).first?.timeRange.end.seconds ?? 0
            try await ResumablePreviewExports.checkDuration(of: outputURL, expected: expected)
        }

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: outputURL.path)[.size] as? Int64) ?? 0
        logger.info("Native export completed: \(outputURL.lastPathComponent) (\(String(format: "%.2f", Double(fileSize) / 1_048_576.0)) MB)")

        progressMonitor.cancel()
        await progressMonitor.value
        if cancellationCheck() { throw PreviewError.cancelled }
        if checkpoint != nil {
            // The checkpoint can be on another volume than the destination: move, then publish.
            try FileManager.default.moveItem(at: outputURL, to: transaction.stagingURL)
        }
        try transaction.commit()
        checkpoint?.discard()
        return finalURL
    }

}
