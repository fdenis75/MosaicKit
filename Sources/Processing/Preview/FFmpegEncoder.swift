import Foundation
import AVFoundation
import OSLog
import Synchronization
#if os(macOS)
  import Darwin
#endif

/// Handles the FFmpeg encoding stage of the passthrough pipeline.
///
/// Flow:
///  1. Validate the ffmpeg binary.
///  2. Export the `AVMutableComposition` to a temp `.mov` file using the
///     `AVAssetExportPresetPassthrough` preset (no re-encode, fastest possible).
///  3. Run the ffmpeg process to transcode the temp file to the final destination.
///  4. Clean up the temp file regardless of outcome.
///
/// `Process` is macOS-only; on iOS/macCatalyst all entry points throw
/// `PreviewError.invalidConfiguration`.
enum FFmpegEncoder {

  private static let logger = Logger(subsystem: "com.mosaicKit", category: "FFmpegEncoder")

  // MARK: - Validation

  /// Verify that `path` points to an executable file.
  /// Call before starting the composition to fail fast.
  static func validate(binaryPath: String) throws {
    #if os(macOS)
      let fm = FileManager.default
      // Resolve symlinks so /opt/homebrew/bin/ffmpeg → real Cellar path before checking.
      let resolvedPath = URL(fileURLWithPath: binaryPath).resolvingSymlinksInPath().path
      guard fm.fileExists(atPath: resolvedPath) else {
        throw PreviewError.ffmpegNotFound(path: binaryPath)
      }
      guard fm.isExecutableFile(atPath: resolvedPath) else {
        throw PreviewError.ffmpegNotFound(path: binaryPath)
      }
    #else
      throw PreviewError.invalidConfiguration("FFmpeg export is only supported on macOS")
    #endif
  }

  // MARK: - Disk space preflight

  /// Rough check: available space on the volume of `url` must be at least `minimumMB` MB.
  /// Throws ``PreviewError/insufficientDiskSpace(_:availableBytes:requiredBytes:)`` (2.5.0; it
  /// was `invalidConfiguration`). A volume that reports nothing passes.
  static func checkTempDiskSpace(at url: URL, minimumMB: Int = 500) throws {
    try checkFreeSpace(at: url, minimumBytes: Int64(minimumMB) * 1_048_576)
  }

  /// The same check in bytes; `0` (or less) checks nothing.
  static func checkFreeSpace(at url: URL, minimumBytes: Int64) throws {
    guard minimumBytes > 0, let available = OutputPreflight.availableSpace(at: url) else {
      return  // off, or the volume can't say: proceed optimistically
    }
    guard available >= minimumBytes else {
      throw PreviewError.insufficientDiskSpace(
        url, availableBytes: available, requiredBytes: minimumBytes)
    }
  }

  // MARK: - Main encode entry point

  /// Export `composition` via passthrough to a temp file, then transcode to `outputURL` using ffmpeg.
  ///
  /// - Parameters:
  ///   - composition: The fully assembled `AVMutableComposition`.
  ///   - audioMix: Optional audio mix.
  ///   - videoComposition: Optional video composition (scaling / overlays). Not applied during
  ///     passthrough — the composition's built-in scaling handles resolution at composition time.
  ///   - config: Preview configuration (provides binary path, temp folder, encoding options, format).
  ///   - video: Source video metadata used for progress reporting.
  ///   - progressHandler: Called with (fraction 0–1, status, outputURL?, message?).
  ///   - cancellationCheck: Returns `true` if the operation has been cancelled.
  /// - Returns: The final output `URL`.
  @MainActor
  static func encode(
    composition: AVMutableComposition,
    audioMix: AVMutableAudioMix?,
    videoComposition: AVVideoComposition?,
    config: PreviewConfiguration,
    video: VideoInput,
    progressHandler: @escaping @Sendable (Double, PreviewGenerationStatus, URL?, String?) -> Void,
    cancellationCheck: @escaping @Sendable () -> Bool
  ) async throws -> URL {
    #if os(macOS)
      guard let binaryPath = config.ffmpegBinaryPath else {
        throw PreviewError.invalidConfiguration(
          "ffmpegBinaryPath is required when exportMode is .ffmpeg")
      }

      // Resolve / create temp directory
      let tempDir = try resolveTempDirectory(from: config.effectiveFFmpegTempFolder)
      let tempURL = tempDir.appendingPathComponent("\(UUID().uuidString)_passthrough.mov")

      // Disk space preflight on the temp volume
      try checkFreeSpace(at: tempDir, minimumBytes: config.effectiveMinimumFreeSpace ?? 0)

      // Determine final output URL
      let finalURL = try PreviewGenerationLogic.prepareOutputURL(config: config, video: video)
      let transaction = try OutputTransaction(
        finalURL: finalURL, policy: config.existingOutputPolicy,
        allowCoordinated: config.coordinatedPublication)
      defer { transaction.discard() }
      let outputURL = transaction.stagingURL

      logger.info(
        "FFmpeg pipeline: passthrough → \(tempURL.lastPathComponent), encode → \(outputURL.lastPathComponent)"
      )

      // Ensure temp artefacts are always cleaned up
      defer {
        try? FileManager.default.removeItem(at: tempURL)
        // Only remove auto-created temp dirs (those under MosaicKitFFmpeg), not user-specified ones
        if config.effectiveFFmpegTempFolder == nil {
          try? FileManager.default.removeItem(at: tempDir)
        }
      }

      // MARK: Phase 1 – Passthrough export to temp file

      progressHandler(0.10, .encoding, nil, "Passthrough export…")

      try await exportPassthrough(
        source: video.url,
        composition: composition,
        audioMix: audioMix,
        outputURL: tempURL,
        progressHandler: { fraction, message in
          // Map passthrough progress to 0.10 → 0.30
          progressHandler(0.10 + fraction * 0.20, .encoding, nil, message)
        },
        cancellationCheck: cancellationCheck
      )

      if cancellationCheck() {
        try? FileManager.default.removeItem(at: outputURL)
        throw PreviewError.cancelled
      }

      // MARK: Phase 2 – FFmpeg transcode

      progressHandler(0.30, .encoding, nil, "FFmpeg encoding…")

      let options =
        config.ffmpegEncodingOptions
        ?? FFmpegEncodingOptions.from(quality: config.compressionQuality, format: config.format)

      var args = options.buildArguments(
        inputURL: tempURL,
        outputURL: outputURL,
        includeAudio: config.includeAudio
      )
      // The source and the tool inside the container, before the output path (2.5.0, I-81).
      if let stamp = config.sourceStamp(for: video) {
        args.insert(contentsOf: stamp.ffmpegArguments, at: args.count - 1)
      }

      // Remove any partial output from a previous failed attempt
      if FileManager.default.fileExists(atPath: outputURL.path) {
        try? FileManager.default.removeItem(at: outputURL)
      }

      do {
        try await runFFmpeg(
          binaryPath: binaryPath,
          arguments: args,
          totalDuration: composition.duration.seconds,
          progressHandler: { fraction, message in
            // Map ffmpeg progress to 0.30 → 1.00
            progressHandler(0.30 + fraction * 0.70, .encoding, nil, message)
          },
          cancellationCheck: cancellationCheck
        )
      } catch {
        try? FileManager.default.removeItem(at: outputURL)
        throw error
      }

      guard FileManager.default.fileExists(atPath: outputURL.path) else {
        throw PreviewError.stageFailed(
          StageFailure(
            stage: .ffmpegEncode, message: "FFmpeg produced no output file", source: video.url,
            output: outputURL))
      }

      let fileSize =
        (try? FileManager.default.attributesOfItem(atPath: outputURL.path)[.size] as? Int64) ?? 0
      logger.info(
        "FFmpeg encode completed: \(outputURL.lastPathComponent) (\(String(format: "%.2f", Double(fileSize) / 1_048_576.0)) MB)"
      )

      if cancellationCheck() { throw PreviewError.cancelled }
      return try await transaction.commitAsync(isCancelled: cancellationCheck)

    #else
      throw PreviewError.invalidConfiguration("FFmpeg export is only supported on macOS")
    #endif
  }

  // MARK: - Passthrough export

  #if os(macOS)
    @MainActor
    private static func exportPassthrough(
      source: URL,
      composition: AVMutableComposition,
      audioMix: AVMutableAudioMix?,
      outputURL: URL,
      progressHandler: @escaping @Sendable (Double, String) -> Void,
      cancellationCheck: @escaping @Sendable () -> Bool
    ) async throws {
      guard
        let exportSession = AVAssetExportSession(
          asset: composition,
          // Passthrough cannot apply a pitch-correction audio mix. Render the
          // intermediate when audio processing is required, then transcode it.
          presetName: audioMix == nil
            ? AVAssetExportPresetPassthrough : AVAssetExportPresetHighestQuality
        )
      else {
        throw PreviewError.stageFailed(
          StageFailure(
            stage: .passthroughExport, message: "Failed to create passthrough export session",
            source: source, output: outputURL))
      }

      exportSession.outputURL = outputURL
      exportSession.outputFileType = .mov
      exportSession.shouldOptimizeForNetworkUse = false
      exportSession.allowsParallelizedExport = true

      if let mix = audioMix { exportSession.audioMix = mix }
      // videoComposition is intentionally NOT set: applying it would force re-encoding,
      // defeating the purpose of a passthrough export.

      let progressTracker = ExportProgressTracker()
      progressTracker.recordProgress(0)

      let progressMonitor = Task {
        for await state in exportSession.states(updateInterval: 3) {
          if Task.isCancelled { return }
          switch state {
          case let .exporting(p):
            let v = p.fractionCompleted
            progressTracker.recordProgress(v)
            progressHandler(v, "Passthrough: \(Int(v * 100))%")
            if v >= 0.999 { return }
          default: break
          }
        }
      }
      defer { progressMonitor.cancel() }

      // Stall + cancellation watchdog (S-4)
      nonisolated(unsafe) let sessionRef = exportSession
      let watchdog = ExportWatchdog(
        label: "passthrough", progress: progressTracker,
        isCancellationRequested: cancellationCheck
      ) { _ in
        sessionRef.cancelExport()
      }
      defer { watchdog.invalidate() }

      var exportError: Error?
      do {
        try await Task.detached(priority: .userInitiated) {
          try await sessionRef.export(to: outputURL, as: .mov)
        }.value
      } catch {
        exportError = error
      }
      watchdog.invalidate()

      if let failure = watchdog.failure(
        error: exportError, outputURL: outputURL,
        failedMessage: "Passthrough export failed",
        missingOutputMessage: "Passthrough export produced no output file",
        stage: .passthroughExport, source: source)
      {
        try? FileManager.default.removeItem(at: outputURL)
        throw failure
      }
      progressHandler(1.0, "Passthrough complete")
      logger.debug("Passthrough export finished: \(outputURL.lastPathComponent)")
    }

    // MARK: - FFmpeg process

    static func runFFmpeg(
      binaryPath: String,
      arguments: [String],
      totalDuration: Double,
      progressHandler: @escaping @Sendable (Double, String) -> Void,
      cancellationCheck: @escaping @Sendable () -> Bool,
      failureContext: (stage: FailureStage, source: URL)? = nil
    ) async throws {
      logger.debug("Running ffmpeg: \(([binaryPath] + arguments).joined(separator: " "))")

      let process = Process()
      process.executableURL = URL(fileURLWithPath: binaryPath)
      process.arguments = arguments

      // Pipe stderr for progress parsing; discard stdout. stdin is /dev/null (I-32): an inherited
      // terminal stdin makes ffmpeg, a background job in its own process group, stop on SIGTTIN
      // when it checks for keyboard commands, so a CLI run in a terminal hung until the watchdog.
      let stderrPipe = Pipe()
      process.standardInput = FileHandle.nullDevice
      process.standardOutput = FileHandle.nullDevice
      process.standardError = stderrPipe

      let ffmpegTimeout: TimeInterval = 3600  // 1-hour hard ceiling
      let startTime = Date()
      let progressTracker = ExportProgressTracker()
      progressTracker.recordProgress(0)
      let stallDetected = CancellationToken()
      let processFinished = CancellationToken()
      let callerCancelled = CancellationToken()

      // Reference types so they can be safely captured across concurrency boundaries
      // without triggering Swift 6 Sendable errors (Process and Pipe are not Sendable).
      nonisolated(unsafe) let processRef = process
      nonisolated(unsafe) let pipeRef = stderrPipe

      // Mutable stderr state: only accessed from Foundation's serial readability queue.
      // Wrapped in a class so the @escaping closure can mutate it without a Swift 6
      // "capture of mutable variable" error.
      let stderrState = Mutex<String>("")

      // readabilityHandler fires on Foundation's internal serial queue whenever
      // new data arrives from the ffmpeg process's stderr.
      pipeRef.fileHandleForReading.readabilityHandler = { handle in
        let data = handle.availableData
        // At EOF the handler keeps firing with empty data; detach it to stop the spin.
        guard !data.isEmpty else {
          handle.readabilityHandler = nil
          return
        }
        guard let chunk = String(data: data, encoding: .utf8) else { return }
        let snapshot = stderrState.withLock { buffer in
          buffer = String((buffer + chunk).suffix(8192))
          return buffer
        }
        // Parse every "time=HH:MM:SS.ss" token; keep only the last value.
        // Operate on a snapshot to avoid index-invalidation if the buffer is trimmed below.
        var latestElapsed: Double?
        let pattern = #/time=(\d{2}):(\d{2}):(\d{2})\.(\d{2})/#
        var searchStart = snapshot.startIndex
        while searchStart < snapshot.endIndex,
          let match = snapshot[searchStart...].firstMatch(of: pattern)
        {
          let h = Double(match.1) ?? 0
          let m = Double(match.2) ?? 0
          let s = Double(match.3) ?? 0
          let cs = Double(match.4) ?? 0
          latestElapsed = h * 3600 + m * 60 + s + cs / 100
          searchStart = match.range.upperBound
        }
        guard let elapsed = latestElapsed else { return }
        guard totalDuration.isFinite, totalDuration > 0 else {
          // Unknown length (a transport-stream remux, I-38): any advance of the media time
          // still counts as progress for the stall watchdog.
          progressTracker.recordProgress(elapsed)
          return
        }
        let fraction = min(elapsed / totalDuration, 1.0)
        progressTracker.recordProgress(fraction)
        progressHandler(fraction, "FFmpeg: \(Int(fraction * 100))%")

      }

      // Exit status, delivered by `terminationHandler`. `waitUntilExit()` on a dispatch
      // thread can miss the exit of a short-lived process and block forever (I-27), so the
      // handler is installed before `run()` and resumes whoever is waiting.
      let exitState = Mutex<(status: Int32?, waiter: CheckedContinuation<Int32, Never>?)>(
        (nil, nil))
      processRef.terminationHandler = { finished in
        let status = finished.terminationStatus
        processFinished.cancel()
        let waiter = exitState.withLock { state in
          state.status = status
          defer { state.waiter = nil }
          return state.waiter
        }
        waiter?.resume(returning: status)
      }

      try Task.checkCancellation()
      if cancellationCheck() || callerCancelled.isCancelled { throw PreviewError.cancelled }
      do { try processRef.run() } catch {
        pipeRef.fileHandleForReading.readabilityHandler = nil
        throw error
      }

      // Watchdog: terminates the process on user cancellation or stall.
      //
      // It runs on a dedicated serial dispatch queue rather than in a Swift `Task`:
      // when the cooperative pool is saturated (e.g. by other generations doing
      // synchronous CPU/GPU work), `Task.sleep`-based polling wakes up many seconds
      // late, which delayed killing an uncooperative ffmpeg by 15–20 s instead of ~2 s.
      // All termination state is only touched on `watchdogQueue`.
      let watchdogQueue = DispatchQueue(label: "com.mosaicKit.ffmpeg.watchdog", qos: .userInitiated)
      let terminationRequested = CancellationToken()
      let terminateProcess: @Sendable () -> Void = {
        guard !terminationRequested.isCancelled, !processFinished.isCancelled else { return }
        terminationRequested.cancel()
        processRef.terminate()
        // Escalate if ffmpeg ignores SIGTERM.
        watchdogQueue.asyncAfter(deadline: .now() + 2) {
          if !processFinished.isCancelled, processRef.isRunning {
            kill(processRef.processIdentifier, SIGKILL)
          }
        }
      }
      let watchdog = DispatchSource.makeTimerSource(queue: watchdogQueue)
      watchdog.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
      watchdog.setEventHandler {
        guard !processFinished.isCancelled, !terminationRequested.isCancelled else { return }
        if cancellationCheck() || callerCancelled.isCancelled {
          logger.warning("Cancellation requested, terminating ffmpeg")
          terminateProcess()
          return
        }
        let elapsed = progressTracker.secondsSinceLastProgress
        let total = Date().timeIntervalSince(startTime)
        if elapsed >= 120 || total >= ffmpegTimeout {
          logger.error(
            "FFmpeg stalled or timed out (\(Int(elapsed))s since last progress), terminating")
          stallDetected.cancel()
          terminateProcess()
        }
      }
      watchdog.resume()
      defer {
        watchdog.cancel()
        pipeRef.fileHandleForReading.readabilityHandler = nil
      }

      // Suspend (without blocking a thread) until `terminationHandler` reports the exit.
      let exitCode = await withTaskCancellationHandler {
        await withCheckedContinuation { (continuation: CheckedContinuation<Int32, Never>) in
          let status = exitState.withLock { state -> Int32? in
            if let status = state.status { return status }
            state.waiter = continuation
            return nil
          }
          if let status { continuation.resume(returning: status) }
        }
      } onCancel: {
        callerCancelled.cancel()
        // Terminate immediately instead of waiting for the next watchdog tick.
        watchdogQueue.async { terminateProcess() }
      }

      if exitCode != 0 {
        if stallDetected.isCancelled {
          let stalled = PreviewError.exportStalled(
            elapsedSeconds: Int(progressTracker.secondsSinceLastProgress))
          let tail = ErrorDiagnostics.tail(stderrState.withLock { $0 })
          logger.error("FFmpeg stalled, last output: \(tail ?? "none", privacy: .public)")
          // With a context (a copy for the router) the error carries the stage, the source,
          // the exit code and the stderr tail; the preview encode keeps the bare stall, which
          // the coordinator's retry logic matches.
          if let failureContext {
            throw PreviewError.stageFailed(
              StageFailure(
                stage: failureContext.stage,
                message: "ffmpeg stalled or timed out and was terminated",
                source: failureContext.source, exitCode: exitCode, stderrTail: tail,
                underlyingError: stalled))
          }
          throw PreviewError.exportStalled(
            elapsedSeconds: Int(progressTracker.secondsSinceLastProgress))
        }
        if cancellationCheck() || callerCancelled.isCancelled { throw PreviewError.cancelled }
        throw PreviewError.ffmpegEncodingFailed(
          exitCode: exitCode, output: stderrState.withLock { $0 })
      }

      if cancellationCheck() || callerCancelled.isCancelled { throw PreviewError.cancelled }
      logger.info("FFmpeg process completed successfully (exit 0)")
    }

    // MARK: - Helpers

    private static func resolveTempDirectory(from configured: URL?) throws -> URL {
      if let dir = configured {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
      }
      let base = FileManager.default.temporaryDirectory
        .appendingPathComponent("MosaicKitFFmpeg", isDirectory: true)
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
      try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
      return base
    }
  #endif
}
