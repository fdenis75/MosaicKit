import Foundation
import OSLog
import CoreImage

/// What ``MosaicGeneratorProtocol/generateReportingOutcome(for:config:forIphone:)`` returns: the
/// file, and what was done with it.
public struct MosaicGenerationOutcome: Sendable {
  /// The mosaic, or with ``GifCreationMode/gifOnly`` the animation. After a skip it is the file
  /// that was already there, which can be an earlier run's.
  public let url: URL
  /// Whether the file was written, left, replaced or renamed.
  public let disposition: OutputDisposition

  public init(url: URL, disposition: OutputDisposition) {
    self.url = url
    self.disposition = disposition
  }
}

// @available(macOS 26, iOS 26, *)
public struct MosaicGenerationResult: Sendable {
  /// The video that was processed
  public let video: VideoInput

  /// The output URL of the generated mosaic
  public let outputURL: URL?

  /// What was done with the file at ``outputURL``: written, left because it existed, replaced or
  /// renamed. `nil` when generation failed.
  public let disposition: OutputDisposition?

  /// The error if generation failed
  public let error: Error?

  /// Whether generation was successful
  public var isSuccess: Bool {
    outputURL != nil && error == nil
  }

  /// Creates a new result instance
  public init(
    video: VideoInput, outputURL: URL? = nil, error: Error? = nil,
    disposition: OutputDisposition? = nil
  ) {
    self.video = video
    self.outputURL = outputURL
    self.error = error
    self.disposition = disposition ?? (outputURL != nil && error == nil ? .generated : nil)
  }
}

// @available(macOS 26, iOS 26, *)
public struct MosaicGenerationImage: Sendable {
  /// The video that was processed
  public let video: VideoInput

  /// The generated mosaic image
  public let image: CGImage?

  /// The error if generation failed
  public let error: Error?

  /// Whether generation was successful
  public var isSuccess: Bool {
    image != nil && error == nil
  }

  /// Creates a new image result instance
  public init(video: VideoInput, image: CGImage? = nil, error: Error? = nil) {
    self.video = video
    self.image = image
    self.error = error
  }
}

// @available(macOS 26, iOS 26, *)
public struct MosaicGenerationProgress: Sendable {
  /// The video being processed.
  public let video: VideoInput

  /// The progress value (0.0 to 1.0)
  public let progress: Double

  /// The status of the generation
  public let status: MosaicGenerationStatus

  /// The output URL if generation is complete
  public let outputURL: URL?

  /// The error if generation failed
  public let error: Error?

  /// Creates a new progress information instance
  public init(
    video: VideoInput,
    progress: Double,
    status: MosaicGenerationStatus,
    outputURL: URL? = nil,
    error: Error? = nil
  ) {
    self.video = video
    self.progress = progress
    self.status = status
    self.outputURL = outputURL
    self.error = error
  }
}

/// Status of mosaic generation
// @available(macOS 26, iOS 26, *)
public enum MosaicGenerationStatus: Sendable {
  /// Generation is queued
  case queued

  /// Scene analysis is running (only when scene-aware sampling is on)
  case detectingScenes

  /// Generation is in progress
  case inProgress

  case countingThumbnails
  case computingLayout
  case extractingThumbnails
  case creatingMosaic
  case savingMosaic

  /// Generation is complete
  case completed

  /// Generation failed
  case failed

  /// Generation was cancelled
  case cancelled
}
/// Coordinator for mosaic generation operations
/// Generic over Generator type to eliminate existential container overhead
// @available(macOS 26, iOS 26, *)
public actor MosaicGeneratorCoordinator<Generator: MosaicGeneratorProtocol> {

  // MARK: - Properties

  public let logger = Logger(subsystem: "com.mosaicKit", category: "mosaic-coordinator")
  public let signposter = OSSignposter(subsystem: "com.mosaicKit", category: "mosaic-coordinator")
  public let mosaicGenerator: Generator
  public var concurrencyLimit: Int
  /// Tracked tasks and progress handlers are keyed by attempt, not by video (I-15): two
  /// concurrent jobs on the same video must not overwrite or remove each other's entries.
  private var attemptTasks: [UUID: Task<MosaicGenerationResult, Error>] = [:]
  private var attemptImageTasks: [UUID: Task<MosaicGenerationImage, Error>] = [:]
  /// Video ID of each attempt, so `cancelGeneration(for:)` reaches every attempt on a video.
  private var attemptSources: [UUID: UUID] = [:]
  private var progressHandlers: [UUID: (MosaicGenerationProgress) -> Void] = [:]

  /// In-flight mosaic tasks keyed by video ID. With several concurrent attempts on one video
  /// it holds one of them. Kept for source compatibility; tracking is per attempt.
  public var activeTasks: [UUID: Task<MosaicGenerationResult, Error>] {
    var tasks: [UUID: Task<MosaicGenerationResult, Error>] = [:]
    for (attemptID, task) in attemptTasks {
      if let videoID = attemptSources[attemptID] { tasks[videoID] = task }
    }
    return tasks
  }

  /// Monotonic batch generation counter. `cancelAllGenerations()` bumps it so any
  /// in-flight batch loop notices, stops dequeuing queued videos, and throws
  /// `CancellationError` instead of silently starting the rest of the batch.
  private var batchEpoch: Int = 0

  // MARK: - Initialization

  /// Creates a new mosaic generator coordinator with a specific generator
  /// - Parameters:
  ///   - mosaicGenerator: The mosaic generator to use
  ///   - concurrencyLimit: Maximum number of concurrent generation tasks
  public init(
    mosaicGenerator: Generator,
    concurrencyLimit: Int = 0
  ) {
    self.mosaicGenerator = mosaicGenerator
    self.concurrencyLimit = concurrencyLimit
    logger.debug(
      "🎬 MosaicGeneratorCoordinator initialized with provided generator, concurrency limit: \(concurrencyLimit)"
    )
  }

  public func setConcurrencyLimit(_ limit: Int) {
    let oldLimit = self.concurrencyLimit
    self.concurrencyLimit = limit

    // Emit signpost event when concurrency limit changes
    signposter.emitEvent(
      "Concurrency Limit Changed",
      "Old: \(oldLimit), New: \(limit)")
    logger.debug("⚙️ Concurrency limit changed from \(oldLimit) to \(limit)")
  }
  // MARK: - Public Methods

  /// Generate a mosaic for a single video
  /// - Parameters:
  ///   - video: The video to generate a mosaic for
  ///   - config: The configuration for mosaic generation
  ///   - progressHandler: Handler for progress updates
  ///   - forIphone: Selects the legacy single-column iPhone layout.
  /// - Returns: The result of mosaic generation
  public func generateMosaic(
    for video: VideoInput, config: MosaicConfiguration, forIphone: Bool = false,
    progressHandler: @escaping @Sendable (MosaicGenerationProgress) -> Void
  ) async throws -> MosaicGenerationResult {

    logger.debug("🎯 Starting mosaic generation for video: \(video.title)")

    let videoID = video.id
    let attemptID = UUID()
    progressHandlers[attemptID] = progressHandler

    // Report initial progress
    progressHandler(
      MosaicGenerationProgress(
        video: video,
        progress: 0.0,
        status: .queued
      ))

    // Create and start task with userInitiated priority for single video generation
    // This ensures user-requested operations get priority over batch operations
    let task = Task<MosaicGenerationResult, Error>(priority: .userInitiated) {
      // Check for cancellation at start
      try Task.checkCancellation()

      do {
        // Report in-progress status
        progressHandler(
          MosaicGenerationProgress(
            video: video,
            progress: 0.0,
            status: .inProgress
          ))

        // Check for cancellation before expensive operation
        try Task.checkCancellation()

        // Generate mosaic
        await mosaicGenerator.setProgressHandler(for: video, handler: progressHandler)
        let outcome = try await mosaicGenerator.generateReportingOutcome(
          for: video, config: config, forIphone: forIphone)
        let outputURL = outcome.url

        // Report completion
        let result = MosaicGenerationResult(
          video: video, outputURL: outputURL, disposition: outcome.disposition)
        progressHandler(
          MosaicGenerationProgress(
            video: video,
            progress: 1.0,
            status: .completed,
            outputURL: outputURL
          ))

        logger.debug("✅ Mosaic generation completed for video: \(video.title)")
        return result
      } catch {
        // Report failure (or cancellation, with the matching status)
        let cancelled = Self.isCancellation(error)
        if cancelled {
          logger.debug("❌ Mosaic generation cancelled for video: \(video.title)")
        } else {
          logger.error(
            "❌ Mosaic generation failed for video: \(video.title) - \(error.localizedDescription)")
        }
        progressHandler(
          MosaicGenerationProgress(
            video: video,
            progress: 0.0,
            status: cancelled ? .cancelled : .failed,
            error: error
          ))
        throw error
      }
    }

    // Store task; clean up in a defer so failed generations don't leave
    // stale entries behind.
    attemptTasks[attemptID] = task
    attemptSources[attemptID] = videoID
    defer {
      attemptTasks[attemptID] = nil
      attemptSources[attemptID] = nil
      progressHandlers[attemptID] = nil
    }

    // Wait for task to complete, propagating caller cancellation (e.g. a batch
    // group child being cancelled) into the tracked task.
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  /// Generate a mosaic image for a single video without saving to disk
  /// - Parameters:
  ///   - video: The video to generate a mosaic for
  ///   - config: The configuration for mosaic generation
  ///   - forIphone: Whether to use iPhone-optimized layout
  ///   - progressHandler: Handler for progress updates
  /// - Returns: The result of mosaic image generation with CGImage
  public func generateMosaicImage(
    for video: VideoInput, config: MosaicConfiguration, forIphone: Bool = false,
    progressHandler: @escaping @Sendable (MosaicGenerationProgress) -> Void
  ) async throws -> MosaicGenerationImage {

    logger.debug("Starting mosaic image generation for video: \(video.title)")

    let videoID = video.id
    let attemptID = UUID()
    progressHandlers[attemptID] = progressHandler

    // Report initial progress
    progressHandler(
      MosaicGenerationProgress(
        video: video,
        progress: 0.0,
        status: .queued
      ))

    // Create and start task with userInitiated priority
    let task = Task<MosaicGenerationImage, Error>(priority: .userInitiated) {
      // Check for cancellation at start
      try Task.checkCancellation()

      do {
        // Report in-progress status
        progressHandler(
          MosaicGenerationProgress(
            video: video,
            progress: 0.0,
            status: .inProgress
          ))

        // Check for cancellation before expensive operation
        try Task.checkCancellation()

        // Generate mosaic image
        await mosaicGenerator.setProgressHandler(for: video, handler: progressHandler)
        let mosaicImage = try await mosaicGenerator.generateMosaicImage(
          for: video, config: config, forIphone: forIphone)

        // Report completion
        let result = MosaicGenerationImage(video: video, image: mosaicImage)
        progressHandler(
          MosaicGenerationProgress(
            video: video,
            progress: 1.0,
            status: .completed
          ))

        logger.debug("Mosaic image generation completed for video: \(video.title)")
        return result
      } catch {
        // Report failure (or cancellation, with the matching status)
        let cancelled = Self.isCancellation(error)
        if cancelled {
          logger.debug("Mosaic image generation cancelled for video: \(video.title)")
        } else {
          logger.error(
            "Mosaic image generation failed for video: \(video.title) - \(error.localizedDescription)"
          )
        }
        progressHandler(
          MosaicGenerationProgress(
            video: video,
            progress: 0.0,
            status: cancelled ? .cancelled : .failed,
            error: error
          ))
        throw error
      }
    }

    attemptImageTasks[attemptID] = task
    attemptSources[attemptID] = videoID
    defer {
      attemptImageTasks[attemptID] = nil
      attemptSources[attemptID] = nil
      progressHandlers[attemptID] = nil
    }

    // Propagate caller cancellation into the tracked task.
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  /// Generate mosaics for a batch of video inputs
  /// - Parameters:
  ///   - config: The configuration for mosaic generation
  ///   - progressHandler: Handler for progress updates
  ///   - forIphone: Selects the legacy single-column iPhone layout.
  ///   - videos: Source videos to process.
  /// - Returns: Array of generation results

  public func generateMosaicsforbatch(
    videos: [VideoInput], config: MosaicConfiguration, forIphone: Bool = false,
    progressHandler: @escaping @Sendable (MosaicGenerationProgress) -> Void
  ) async throws -> [MosaicGenerationResult] {
    return try await generateMosaicsForVideos(
      videos, config: config, forIphone: forIphone, progressHandler: progressHandler)
  }

  /// Generate mosaics for an array of file URLs, creating VideoInput lazily inside each task
  /// - Parameters:
  ///   - fileURLs: The file URLs to generate mosaics for
  ///   - config: The configuration for mosaic generation
  ///   - forIphone: Whether to use iPhone-optimized layout
  ///   - progressHandler: Handler for progress updates
  /// - Returns: Array of generation results
  public func generateMosaicsForFiles(
    _ fileURLs: [URL],
    config: MosaicConfiguration,
    forIphone: Bool = false,
    progressHandler: @escaping @Sendable (MosaicGenerationProgress) -> Void
  ) async throws -> [MosaicGenerationResult] {
    // One default-name timestamp per batch, and the batch order for `{index}`.
    let (resolved, grants) = config.resolvingOutputLocation()  // held for the whole batch (I-82)
    defer { grants.stop() }
    let config = resolved.withRunDate().withBatch(sources: fileURLs)
    logger.debug("🎬 Starting mosaic generation for \(fileURLs.count) file URLs")
    // Sources that would write the file of an earlier source of the batch fail instead (2.3.0).
    // The names only need the URLs, so nothing is inspected for it.
    // Captured before any suspension: a cancel during the sweep must still stop this batch.
    let epoch = batchEpoch
    let plan = config.planOutputs(
      for: fileURLs.map { VideoInput(canonicalID: UUID(), url: $0) }, runDate: nil,
      inspectDisk: false)
    let blocked = plan.blockedSources()
    // What interrupted runs left behind in these folders (2.5.0, I-79).
    await config.sweepStaleStaging(directories: plan.entries.map(\.directory))
    let signpostVideoID = signposter.makeSignpostID()
    return try await runBatch(
      fileURLs, config: config, epoch: epoch,
      describe: { $0.lastPathComponent },
      job: { @Sendable (fileURL: URL) async throws -> MosaicGenerationResult in
        try Task.checkCancellation()

        if let collision = blocked[fileURL] {
          let video = VideoInput(canonicalID: UUID(), url: fileURL)
          progressHandler(
            MosaicGenerationProgress(
              video: video, progress: 0.0, status: .failed, error: collision))
          return MosaicGenerationResult(video: video, error: collision)
        }

        let videoProcessState = self.signposter.beginInterval(
          "processing video", id: signpostVideoID,
          "URL: \(fileURL.lastPathComponent)")
        do {
          // Create VideoInput here to avoid blocking the main loop
          let video = await VideoInput(url: fileURL)
          self.logger.debug("starting generation for \(fileURL.lastPathComponent)")
          let result = try await self.generateMosaicForBatch(
            for: video,
            config: config,
            forIphone: forIphone,
            progressHandler: progressHandler,
            epoch: epoch
          )
          self.signposter.endInterval(
            "processing video", videoProcessState,
            "URL: \(fileURL.lastPathComponent)")
          self.logger.debug("finished generation for \(fileURL.lastPathComponent)")
          return result
        } catch {
          self.signposter.endInterval(
            "processing video", videoProcessState,
            "Error URL: \(fileURL.lastPathComponent)")
          // A batch-wide cancel tears the whole group down; a single-video
          // cancel or ordinary failure only affects this video's result.
          if await self.batchWasCancelled(epoch) {
            throw CancellationError()
          }
          let video = await VideoInput(url: fileURL)
          return MosaicGenerationResult(video: video, error: error)
        }
      })
  }
  /// Generate mosaics for all videos in a smart folder
  /// - Parameters:
  ///   - smartFolder: The smart folder to generate mosaics for
  ///   - config: The mosaic configuration to use
  ///   - progressHandler: Handler for progress updates
  /// - Returns: Array of generation results

  /// Generate mosaics for all videos in a folder
  /// - Parameters:
  ///   - folder: The folder to generate mosaics for
  ///   - config: The mosaic configuration to use
  ///   - progressHandler: Handler for progress updates
  /// - Returns: Array of generation results

  /// Generate mosaics for all videos in a playlist
  /// - Parameters:
  ///   - playlist: The playlist to generate mosaics for
  ///   - config: The mosaic configuration to use
  ///   - progressHandler: Handler for progress updates
  /// - Returns: Array of generation results

  /// Cancel mosaic generation for a specific video
  /// - Parameter video: The video to cancel mosaic generation for
  public func cancelGeneration(for video: VideoInput) async {
    logger.debug("❌ Cancelling mosaic generation for video: \(video.title)")

    // Cancel every attempt on this video and report the cancellation to its handler
    let attempts = attemptSources.filter { $0.value == video.id }.map(\.key)
    for attemptID in attempts {
      attemptTasks[attemptID]?.cancel()
      attemptTasks[attemptID] = nil
      attemptImageTasks[attemptID]?.cancel()
      attemptImageTasks[attemptID] = nil
      attemptSources[attemptID] = nil
      progressHandlers[attemptID]?(
        MosaicGenerationProgress(
          video: video,
          progress: 0.0,
          status: .cancelled
        ))
      progressHandlers[attemptID] = nil
    }

    // Cancel in generator - direct await instead of fire-and-forget Task
    await mosaicGenerator.cancel(for: video)
  }

  /// Cancel all ongoing mosaic generation operations.
  ///
  /// This cancels every in-flight generation *and* stops any running batch:
  /// videos still queued inside `generateMosaicsforbatch` /
  /// `generateMosaicsForFiles` are not started, and the batch call throws
  /// `CancellationError`.
  public func cancelAllGenerations() async {
    logger.debug("❌ Cancelling all mosaic generation tasks")

    // Stop in-flight batch loops from dequeuing further videos
    batchEpoch += 1

    // Cancel all tasks
    for (_, task) in attemptTasks { task.cancel() }
    for (_, task) in attemptImageTasks { task.cancel() }

    // Clear state
    attemptTasks.removeAll()
    attemptImageTasks.removeAll()
    attemptSources.removeAll()
    progressHandlers.removeAll()

    // Cancel in generator - direct await instead of fire-and-forget Task
    await mosaicGenerator.cancelAll()
  }

  // MARK: - Private Methods

  /// Whether a `cancelAllGenerations()` call happened after the batch that
  /// captured `epoch` started.
  private func batchWasCancelled(_ epoch: Int) -> Bool {
    batchEpoch != epoch
  }

  /// Batch entry point for `generateMosaic` that refuses to start work for a
  /// cancelled batch. The epoch guard and the task registration inside
  /// `generateMosaic` run in one actor-isolated window with no intervening
  /// suspension (same-actor call, no awaits before registration), so a
  /// concurrent `cancelAllGenerations()` either bumps the epoch first (guard
  /// throws, nothing starts) or finds the task registered and cancels it.
  private func generateMosaicForBatch(
    for video: VideoInput,
    config: MosaicConfiguration,
    forIphone: Bool,
    progressHandler: @escaping @Sendable (MosaicGenerationProgress) -> Void,
    epoch: Int
  ) async throws -> MosaicGenerationResult {
    guard batchEpoch == epoch else { throw CancellationError() }
    return try await generateMosaic(
      for: video,
      config: config,
      forIphone: forIphone,
      progressHandler: progressHandler
    )
  }

  /// Whether `error` represents cancellation (task-level or generator-level).
  private static func isCancellation(_ error: Error) -> Bool {
    if error is CancellationError { return true }
    if case MetalProcessorError.cancelled = error { return true }
    if case VideoError.cancelled = error { return true }
    return false
  }

  /// Find videos in a folder from the database
  /// - Parameters:
  ///   - folderURL: The URL of the folder to search
  ///   - recursive: Whether to search for videos recursively
  /// - Returns: Array of videos found in the folder

  /// Generate mosaics for multiple videos with optimized parallelism
  /// - Parameters:
  ///   - videos: The videos to generate mosaics for
  ///   - config: The configuration for mosaic generation
  ///   - progressHandler: Handler for progress updates
  /// - Returns: Array of generation results
  private func generateMosaicsForVideos(
    _ videos: [VideoInput],
    config: MosaicConfiguration,
    forIphone: Bool = false,
    progressHandler: @escaping @Sendable (MosaicGenerationProgress) -> Void
  ) async throws -> [MosaicGenerationResult] {
    // One default-name timestamp per batch, and the batch order for `{index}`.
    let (resolved, grants) = config.resolvingOutputLocation()  // held for the whole batch (I-82)
    defer { grants.stop() }
    let config = resolved.withRunDate().withBatch(videos)
    logger.debug("🎬 Starting mosaic generation for \(videos.count) videos")
    // Videos that would write the file of an earlier video of the batch fail instead (2.3.0).
    // Before any suspension: a cancel during the sweep must still stop this batch.
    let epoch = batchEpoch
    let plan = config.planOutputs(for: videos, runDate: nil, inspectDisk: false)
    let blocked = plan.blockedVideos()
    // What interrupted runs left behind in these folders (2.5.0, I-79).
    await config.sweepStaleStaging(directories: plan.entries.map(\.directory))
    let signpostVideoID = signposter.makeSignpostID()
    return try await runBatch(
      videos, config: config, epoch: epoch,
      describe: { $0.title },
      willEnqueue: { video in
        progressHandler(
          MosaicGenerationProgress(
            video: video,
            progress: 0.0,
            status: .queued
          ))
      },
      job: { @Sendable (video: VideoInput) async throws -> MosaicGenerationResult in
        if let collision = blocked[video.id] {
          progressHandler(
            MosaicGenerationProgress(
              video: video, progress: 0.0, status: .failed, error: collision))
          return MosaicGenerationResult(video: video, error: collision)
        }
        let videoProcessstate = self.signposter.beginInterval(
          "processing video", id: signpostVideoID, "Video: \(video.title)")
        do {
          // Check for cancellation at start
          try Task.checkCancellation()

          self.logger.debug("starting generation")
          let result = try await self.generateMosaicForBatch(
            for: video,
            config: config,
            forIphone: forIphone,
            progressHandler: progressHandler,
            epoch: epoch
          )
          self.logger.debug("finished generation")
          self.signposter.endInterval(
            "processing video", videoProcessstate, "Video: \(video.title)")
          return result
        } catch {
          self.signposter.endInterval(
            "processing video", videoProcessstate, "Error Video: \(video.title)")
          // A batch-wide cancel (or cancellation of the batch call itself)
          // tears the whole group down; a single-video cancel or ordinary
          // failure only affects this video's result. Report the terminal
          // .cancelled state before rethrowing so videos still shown as
          // .queued don't linger in that state.
          if await self.batchWasCancelled(epoch) || Task.isCancelled {
            progressHandler(
              MosaicGenerationProgress(
                video: video,
                progress: 0.0,
                status: .cancelled,
                error: error
              ))
            throw CancellationError()
          }
          return MosaicGenerationResult(video: video, error: error)
        }
      })
  }

  // MARK: - Batch runner (S-3)

  /// Concurrency for a new batch: `concurrencyLimit`, or when it is 0 an automatic limit
  /// from half the cores and an estimate of per-job memory for `config`.
  private func initialConcurrencyLimit(for config: MosaicConfiguration) -> Int {
    let configured = concurrencyLimit
    guard configured == 0 else {
      logger.debug("⚙️ Using configured concurrency limit: \(configured)")
      return configured
    }
    let processorCount = ProcessInfo.processInfo.activeProcessorCount
    let memoryGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
    // Half the cores, to avoid oversubscription; per-job memory estimate in GB.
    let cpuBasedLimit = max(2, processorCount / 2)
    // `.auto` ignores `config.width`: the screen is the canvas.
    let width = config.layout.layoutType == .auto ? config.autoScreen.pixelWidth : config.width
    let memoryPerTask = Double(width) * config.density.factor / 2000.0
    let memoryBasedLimit = max(2, Int(memoryGB / memoryPerTask))
    let limit = min(memoryBasedLimit, cpuBasedLimit)
    logger.debug(
      "⚙️ Using dynamic concurrency limit of \(limit) (CPU cores: \(processorCount), Memory: \(Int(memoryGB))GB)"
    )
    return limit
  }

  /// The sliding-window loop shared by `generateMosaicsforbatch` and
  /// `generateMosaicsForFiles`.
  ///
  /// - At most the effective limit of jobs run at once; a new job starts each time one
  ///   finishes. Results come back in completion order.
  /// - A non-zero limit set with `setConcurrencyLimit(_:)` mid-batch applies before the next
  ///   job starts; setting 0 keeps the current limit.
  /// - Once `cancelAllGenerations()` bumps `batchEpoch`, the batch starts no more jobs and
  ///   throws `CancellationError` (checked before each job starts and after each finishes).
  private func runBatch<Item: Sendable>(
    _ items: [Item],
    config: MosaicConfiguration,
    epoch: Int,
    describe: (Item) -> String,
    willEnqueue: (Item) -> Void = { _ in },
    job: @escaping @Sendable (Item) async throws -> MosaicGenerationResult
  ) async throws -> [MosaicGenerationResult] {
    let signpostID = signposter.makeSignpostID()
    let globalState = signposter.beginInterval(
      "Starting mosaic Generation for batch", id: signpostID)
    defer { signposter.endInterval("Starting mosaic Generation for batch", globalState) }

    let concurrencyState = signposter.beginInterval("Concurrency setup", id: signpostID)
    var effectiveConcurrencyLimit = initialConcurrencyLimit(for: config)
    signposter.endInterval("Concurrency setup", concurrencyState)

    let total = items.count
    return try await withThrowingTaskGroup(of: MosaicGenerationResult.self) { group in
      var results: [MosaicGenerationResult] = []
      var successCount = 0
      var failureCount = 0
      var activeTaskCount = 0

      for (index, item) in items.enumerated() {
        let configured = concurrencyLimit
        if configured != 0 && effectiveConcurrencyLimit != configured {
          signposter.emitEvent(
            "applying change of concurrency", id: signpostID,
            "Active: \(activeTaskCount)/\(effectiveConcurrencyLimit)")
          effectiveConcurrencyLimit = configured
        }

        // Wait for a slot: group.next() suspends until a job finishes.
        while activeTaskCount >= effectiveConcurrencyLimit {
          logger.debug(
            "Threshold reached: \(activeTaskCount)/\(effectiveConcurrencyLimit), waiting for task completion"
          )
          signposter.emitEvent(
            "Waiting for slot", id: signpostID,
            "Active: \(activeTaskCount)/\(effectiveConcurrencyLimit)")
          if let result = try await group.next() {
            results.append(result)
            activeTaskCount -= 1
            signposter.emitEvent("Result arrived", id: signpostID)
            if result.isSuccess { successCount += 1 } else { failureCount += 1 }
            let completed = results.count
            logger.debug(
              "🔄 Progress: \(Int(Double(completed) / Double(total) * 100))% (\(completed)/\(total) complete)"
            )
          }
        }

        let name = describe(item)
        // Stop dequeuing if cancelAllGenerations() arrived after this batch started
        if batchEpoch != epoch {
          logger.debug("❌ Batch cancelled — stopping before \(name)")
          group.cancelAll()
          throw CancellationError()
        }

        willEnqueue(item)
        activeTaskCount += 1
        signposter.emitEvent(
          "Task Added to Group", id: signpostID,
          "Item: \(name), Index: \(index), Active: \(activeTaskCount)/\(effectiveConcurrencyLimit)")
        group.addTask(priority: .medium) { @Sendable in
          try await job(item)
        }
      }

      while let result = try await group.next() {
        results.append(result)
        activeTaskCount -= 1
        if result.isSuccess { successCount += 1 } else { failureCount += 1 }
        let completed = results.count
        logger.debug(
          "🔄 Progress: \(Int(Double(completed) / Double(total) * 100))% (\(completed)/\(total) complete)"
        )

        if batchEpoch != epoch {
          logger.debug("❌ Batch cancelled during drain")
          group.cancelAll()
          throw CancellationError()
        }
      }

      logger.debug(
        "✅ Mosaic generation completed - Success: \(successCount), Failed: \(failureCount), Total: \(total)"
      )
      return results
    }
  }

}

// MARK: - Convenience Factory Functions

/// Creates a coordinator with a Metal generator
/// - Parameter concurrencyLimit: Maximum number of concurrent generation tasks
/// - Returns: A coordinator with Metal generator for maximum performance
public func createMosaicCoordinatorWithMetal(concurrencyLimit: Int = 0) throws
  -> MosaicGeneratorCoordinator<MetalMosaicGenerator>
{
  let generator = try MetalMosaicGenerator()
  return MosaicGeneratorCoordinator(mosaicGenerator: generator, concurrencyLimit: concurrencyLimit)
}

/// Creates a coordinator with the default Metal generator
/// - Parameter concurrencyLimit: Maximum number of concurrent generation tasks
/// - Returns: A coordinator with Metal generator
public func createDefaultMosaicCoordinator(concurrencyLimit: Int = 0) throws
  -> MosaicGeneratorCoordinator<MetalMosaicGenerator>
{
  try createMosaicCoordinatorWithMetal(concurrencyLimit: concurrencyLimit)
}

/// Creates a coordinator with a Metal generator that keeps scene analyses in `sceneCache`.
public func createMosaicCoordinatorWithMetal(
  concurrencyLimit: Int = 0, sceneCache: any SceneAnalysisCache
) throws -> MosaicGeneratorCoordinator<MetalMosaicGenerator> {
  let generator = try MetalMosaicGenerator(sceneCache: sceneCache)
  return MosaicGeneratorCoordinator(mosaicGenerator: generator, concurrencyLimit: concurrencyLimit)
}

/// Creates a coordinator with a Metal generator that keeps scene analyses in `sceneCacheRoot`.
public func createMosaicCoordinatorWithMetal(concurrencyLimit: Int = 0, sceneCacheRoot: URL) throws
  -> MosaicGeneratorCoordinator<MetalMosaicGenerator>
{
  let generator = try MetalMosaicGenerator(sceneCacheRoot: sceneCacheRoot)
  return MosaicGeneratorCoordinator(mosaicGenerator: generator, concurrencyLimit: concurrencyLimit)
}

// Placeholder for CoordinatorError - Define this properly elsewhere
enum CoordinatorError: Error {
  case missingVideoID
}
