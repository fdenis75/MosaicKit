import Foundation
import AVFoundation
import Testing
@testable import MosaicKit

// MARK: - Result

private struct PreviewComboResult: Sendable {
  let comboIndex: Int
  let comboName: String
  let videoFilename: String
  let phase: Int
  let elapsed: TimeInterval
  let outputURL: URL?
  let errorDescription: String?
  var succeeded: Bool { errorDescription == nil }
}

// MARK: - Progress reporter

private actor PreviewProgressReporter {
  private let total: Int
  private var completed = 0

  init(total: Int) { self.total = total }

  func record(_ result: PreviewComboResult) {
    completed += 1
    if result.succeeded {
      print(
        String(
          format: "[%5d/%5d] ✅ P%d %-22@ %-56@ %.1fs",
          completed, total, result.phase,
          result.videoFilename as NSString,
          result.comboName as NSString,
          result.elapsed))
    } else {
      print(
        String(
          format: "[%5d/%5d] ❌ P%d %-22@ %-56@ %@",
          completed, total, result.phase,
          result.videoFilename as NSString,
          result.comboName as NSString,
          result.errorDescription ?? "unknown"))
    }
    fflush(stdout)
  }
}

// MARK: - Combination config descriptor

private struct PreviewComboConfig: Sendable {
  let index: Int
  let targetDuration: TimeInterval
  let density: DensityConfig
  let includeAudio: Bool
  let nativePreset: nativeExportPreset
  let minimumExtractDuration: TimeInterval
  let maximumPlaybackSpeed: Double
  let maxRes: ExportMaxResolution?
  // MARK: Short name

  var shortName: String {
    let dur = "\(Int(targetDuration))s"
    let dens = density.name.lowercased()
    let audio = includeAudio ? "aud" : "noaud"
    let preset = nativePreset.displayString.replacingOccurrences(of: " ", with: "_")
    let exportTag = "nat_\(preset)"
    let minD = "min\(numStr(minimumExtractDuration))s"
    let maxS = "max\(numStr(maximumPlaybackSpeed))x"
    return String(
      format: "%04d_%@_%@_%@_%@_%@_%@",
      index, dur, dens, audio, exportTag, minD, maxS)
  }

  private func numStr(_ v: Double) -> String {
    var s = String(format: "%.2f", v)
    while s.hasSuffix("0") { s.removeLast() }
    if s.hasSuffix(".") { s.removeLast() }
    return s.replacingOccurrences(of: ".", with: "p")
  }

  // MARK: Config builder

  /// Build a `PreviewConfiguration` that writes output directly to `outputDirectory`
  /// (no "movieprev" subfolder) and skips files that already exist.
  func makeConfig(outputDirectory: URL) -> PreviewConfiguration {
    var config = PreviewConfiguration(
      targetDuration: targetDuration,
      minimumExtractDuration: minimumExtractDuration,
      maximumPlaybackSpeed: maximumPlaybackSpeed,
      density: density,
      format: .mp4,
      includeAudio: includeAudio,
      outputDirectory: outputDirectory,
      fullPathInName: false,
      compressionQuality: 0.8,
      exportMode: .native,
      exportPresetName: nativePreset,
      sjSExportPresetName: nil
    )
    config.outputDirectoryTemplate = "{root}"
    config.overwrite = false
    config.exportMaxResolution = maxRes
    return config
  }
}

// MARK: - Combination matrix builder

private extension PreviewComboConfig {

  /// One 30-second SD preview per native preset, with audio and XL density.
  static func makeAll() -> [PreviewComboConfig] {
    nativeExportPreset.allCases.enumerated().map { index, preset in
      PreviewComboConfig(
        index: index + 1, targetDuration: 30, density: .xl, includeAudio: true,
        nativePreset: preset,
        minimumExtractDuration: 2, maximumPlaybackSpeed: 1, maxRes: .SD
      )
    }
  }
}

// MARK: - Timing / failure report

private func previewTimingSummary(results: [PreviewComboResult], label: String) -> String {
  let ok = results.filter(\.succeeded)
  let bar = String(repeating: "═", count: 72)
  var out = "Preview Combination Test — \(label)\n\(bar)\n\n"

  out +=
    "Runs    : \(results.count) total  |  \(ok.count) succeeded  |  \(results.count - ok.count) failed\n"
  out += "Export  : native\n"

  guard !ok.isEmpty else { out += "\nNo successful runs.\n"; return out }

  out += String(format: "Wall    : %.0f s\n\n", ok.map(\.elapsed).reduce(0, +))

  // Per-video breakdown
  var vBuckets: [String: [TimeInterval]] = [:]
  for r in ok { vBuckets[r.videoFilename, default: []].append(r.elapsed) }
  out += "PER-VIDEO\n" + String(repeating: "─", count: 52) + "\n"
  for vid in vBuckets.keys.sorted() {
    let ts = vBuckets[vid]!
    let mean = ts.reduce(0, +) / Double(ts.count)
    out += String(
      format: "  %-24@  n=%4d  mean=%6.1fs  min=%5.1fs  max=%6.1fs\n",
      vid as NSString, ts.count, mean, ts.min()!, ts.max()!)
  }
  out += "\n"

  let times = ok.map(\.elapsed)
  out += String(
    format: "Native export: n=%d  mean=%.1fs  min=%.1fs  max=%.1fs\n\n",
    times.count, times.reduce(0, +) / Double(times.count), times.min()!, times.max()!)

  // Slowest 10
  let slowest = ok.sorted { $0.elapsed > $1.elapsed }.prefix(10)
  out += "SLOWEST 10\n" + String(repeating: "─", count: 52) + "\n"
  for r in slowest {
    out += String(
      format: "  %6.1fs  %-22@ %@\n", r.elapsed, r.videoFilename as NSString, r.comboName)
  }
  out += "\n"

  // Failures
  let failed = results.filter { !$0.succeeded }
  if !failed.isEmpty {
    out += "FAILED (\(failed.count))\n" + String(repeating: "─", count: 52) + "\n"
    for r in failed {
      out += "  P\(r.phase) [\(r.videoFilename)] \(r.comboName)\n"
      out += "  → \(r.errorDescription ?? "unknown error")\n\n"
    }
  }

  return out
}

// MARK: - Suite

/// Native preview export matrix, one configuration per native preset.
///
/// Runs three ordered phases against the real video files `MOSAICKIT_LOCALVIDEO1…4`.
/// All output is saved to `<MOSAICKIT_OUTPUTFOLDER or temp>/PreviewCombinations/<timestamp>/` and is
/// **not deleted** after the test completes.
///
/// ## Phases
/// - **Phase 1**: `MOSAICKIT_LOCALVIDEO1` — all combos, sequential
/// - **Phase 2**: `MOSAICKIT_LOCALVIDEO1` → `MOSAICKIT_LOCALVIDEO2` — all combos each, sequential
/// - **Phase 3**: `MOSAICKIT_LOCALVIDEO1…4` — 4 files concurrent
///
/// ## Run
/// ```bash
/// MOSAICKIT_PREVIEW_COMBO_RUN=1 MOSAICKIT_LOCALVIDEO1=/path/a.mp4 swift test --filter PreviewCombinationTests
/// ```
///
/// The test is silently skipped when `MOSAICKIT_PREVIEW_COMBO_RUN` is not set so it does not block CI.
@Suite("Preview Combination Tests", .serialized)
struct PreviewCombinationTests {

  // MARK: Constants

  /// Timestamp determined once at suite start; all three phases write to the same directory.
  private static let runTimestamp: String = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
    return f.string(from: Date())
  }()

  private static let runOutputDirectory: URL =
    ((try? TestEnvironment.outputFolder(named: "PreviewCombinations"))
    ?? FileManager.default.temporaryDirectory)
    .appendingPathComponent(runTimestamp)

  private static var isEnabled: Bool {
    TestEnvironment.flag("MOSAICKIT_PREVIEW_COMBO_RUN")
  }

  /// All parameter combinations — built once at suite load.
  private static let allCombos: [PreviewComboConfig] = PreviewComboConfig.makeAll()

  // MARK: Helpers

  /// The `MOSAICKIT_LOCALVIDEO<n>` files for the given 1-based slots, or `nil` (after
  /// printing why) when one of them is unset or missing.
  private func requireVideos(_ slots: [Int]) -> [URL]? {
    let urls = slots.compactMap(TestEnvironment.localVideo)
    guard urls.count == slots.count else {
      let keys = slots.map { TestEnvironment.localVideoKeys[$0 - 1] }.joined(separator: ", ")
      print("⏭️  Skipped: set \(keys) to existing video files")
      return nil
    }
    return urls
  }

  private func ensureOutputDirectory() throws {
    try FileManager.default.createDirectory(
      at: Self.runOutputDirectory,
      withIntermediateDirectories: true
    )
  }

  private func printHeader(phase: Int, videos: [String], combosPerVideo: Int) {
    let bar = String(repeating: "─", count: 72)
    print(
      """

      🎬 Phase \(phase) — \(videos.joined(separator: " → "))
      \(bar)
        Combinations per video : \(combosPerVideo)
        Total runs             : \(combosPerVideo * videos.count)
        Output                 : \(Self.runOutputDirectory.path)
      \(bar)
      """)
  }

  // MARK: - Phase 1 ── LOCALVIDEO1, all combos, sequential

  @Test("Phase 1 – LOCALVIDEO1, combinations sequential")
  func phase1_singleVideo() async throws {
    guard Self.isEnabled else {
      print(
        """

        ⚠️  PreviewCombinationTests skipped — MOSAICKIT_PREVIEW_COMBO_RUN is not set.
            Run with:
              MOSAICKIT_PREVIEW_COMBO_RUN=1 MOSAICKIT_LOCALVIDEO1=/path/to/video.mp4 swift test --filter PreviewCombinationTests

        """)
      return
    }

    try ensureOutputDirectory()

    let combos = Self.allCombos
    let outputDir = Self.runOutputDirectory
    guard let urls = requireVideos([1]) else { return }
    let video = await VideoInput(url: urls[0])
    let reporter = PreviewProgressReporter(total: combos.count)

    printHeader(phase: 1, videos: [urls[0].lastPathComponent], combosPerVideo: combos.count)
    print(
      String(
        format: "  Video info: %@  %.0fs  %dx%d\n",
        video.title, video.duration ?? 0,
        Int(video.width ?? 0), Int(video.height ?? 0)))

    var results: [PreviewComboResult] = []
    results.reserveCapacity(combos.count)
    let generator = PreviewVideoGenerator()

    for combo in combos {
      let config = combo.makeConfig(outputDirectory: outputDir)
      let start = Date()
      do {
        let outputURL = try await generator.generate(for: video, config: config)
        let r = PreviewComboResult(
          comboIndex: combo.index, comboName: combo.shortName,
          videoFilename: urls[0].lastPathComponent, phase: 1,
          elapsed: Date().timeIntervalSince(start),
          outputURL: outputURL, errorDescription: nil)
        results.append(r)
        await reporter.record(r)
      } catch {
        let r = PreviewComboResult(
          comboIndex: combo.index, comboName: combo.shortName,
          videoFilename: urls[0].lastPathComponent, phase: 1,
          elapsed: Date().timeIntervalSince(start),
          outputURL: nil, errorDescription: error.localizedDescription)
        results.append(r)
        await reporter.record(r)
      }
    }

    let succeeded = results.filter(\.succeeded).count
    print("\n── Phase 1 complete: \(succeeded)/\(results.count) succeeded ──\n")

    let summary = previewTimingSummary(
      results: results, label: "Phase 1 — \(urls[0].lastPathComponent)")
    let reportURL = outputDir.appendingPathComponent("phase1_report.txt")
    try summary.write(to: reportURL, atomically: true, encoding: .utf8)
    print(summary)
    print("📄 Report: \(reportURL.path)\n")

    #expect(succeeded > 0, "Phase 1: expected at least one successful preview generation")
  }

  // MARK: - Phase 2 ── LOCALVIDEO1 → LOCALVIDEO2, sequential

  @Test("Phase 2 – LOCALVIDEO1 then LOCALVIDEO2, sequential")
  func phase2_sequentialVideos() async throws {
    guard Self.isEnabled else { return }

    try ensureOutputDirectory()

    let combos = Self.allCombos
    let outputDir = Self.runOutputDirectory
    guard let urls = requireVideos([1, 2]) else { return }
    let filenames = urls.map(\.lastPathComponent)
    let reporter = PreviewProgressReporter(total: combos.count * filenames.count)

    printHeader(phase: 2, videos: filenames, combosPerVideo: combos.count)

    var allResults: [PreviewComboResult] = []
    allResults.reserveCapacity(combos.count * filenames.count)

    for (filename, fileURL) in zip(filenames, urls) {
      let video = await VideoInput(url: fileURL)
      let generator = PreviewVideoGenerator()

      print(
        String(
          format: "\n  ▶  %@  %.0fs  %dx%d",
          filename, video.duration ?? 0,
          Int(video.width ?? 0), Int(video.height ?? 0)))

      for combo in combos {
        let config = combo.makeConfig(outputDirectory: outputDir)
        let start = Date()
        do {
          let outputURL = try await generator.generate(for: video, config: config)
          let r = PreviewComboResult(
            comboIndex: combo.index, comboName: combo.shortName,
            videoFilename: filename, phase: 2,
            elapsed: Date().timeIntervalSince(start),
            outputURL: outputURL, errorDescription: nil)
          allResults.append(r)
          await reporter.record(r)
        } catch {
          let r = PreviewComboResult(
            comboIndex: combo.index, comboName: combo.shortName,
            videoFilename: filename, phase: 2,
            elapsed: Date().timeIntervalSince(start),
            outputURL: nil, errorDescription: error.localizedDescription)
          allResults.append(r)
          await reporter.record(r)
        }
      }
    }

    let succeeded = allResults.filter(\.succeeded).count
    print("\n── Phase 2 complete: \(succeeded)/\(allResults.count) succeeded ──\n")

    let summary = previewTimingSummary(
      results: allResults, label: "Phase 2 — \(filenames.joined(separator: " + "))")
    let reportURL = outputDir.appendingPathComponent("phase2_report.txt")
    try summary.write(to: reportURL, atomically: true, encoding: .utf8)
    print(summary)
    print("📄 Report: \(reportURL.path)\n")

    #expect(succeeded > 0, "Phase 2: expected at least one successful preview generation")
  }

  // MARK: - Phase 3 ── LOCALVIDEO1…4, concurrent

  @Test("Phase 3 – LOCALVIDEO1…4 concurrent")
  func phase3_concurrentVideos() async throws {
    guard Self.isEnabled else { return }

    try ensureOutputDirectory()

    let combos = Self.allCombos
    let outputDir = Self.runOutputDirectory
    guard let urls = requireVideos([1, 2, 3, 4]) else { return }
    let filenames = urls.map(\.lastPathComponent)
    let reporter = PreviewProgressReporter(total: combos.count * filenames.count)

    printHeader(phase: 3, videos: filenames, combosPerVideo: combos.count)

    // Load all four VideoInputs sequentially (metadata reads are fast)
    var videos: [(filename: String, input: VideoInput)] = []
    for (filename, fileURL) in zip(filenames, urls) {
      let input = await VideoInput(url: fileURL)
      videos.append((filename, input))
      print(
        String(
          format: "  ↳ %@  %.0fs  %dx%d",
          filename, input.duration ?? 0,
          Int(input.width ?? 0), Int(input.height ?? 0)))
    }
    print("")

    // Four tasks run concurrently; each task processes its video's combos sequentially
    let allResults: [PreviewComboResult] = await withTaskGroup(of: [PreviewComboResult].self) {
      group in

      for (filename, video) in videos {
        group.addTask {
          var taskResults: [PreviewComboResult] = []
          taskResults.reserveCapacity(combos.count)
          let generator = PreviewVideoGenerator()

          for combo in combos {
            let config = combo.makeConfig(outputDirectory: outputDir)
            let start = Date()
            do {
              let outputURL = try await generator.generate(for: video, config: config)
              let r = PreviewComboResult(
                comboIndex: combo.index, comboName: combo.shortName,
                videoFilename: filename, phase: 3,
                elapsed: Date().timeIntervalSince(start),
                outputURL: outputURL, errorDescription: nil)
              taskResults.append(r)
              await reporter.record(r)
            } catch {
              let r = PreviewComboResult(
                comboIndex: combo.index, comboName: combo.shortName,
                videoFilename: filename, phase: 3,
                elapsed: Date().timeIntervalSince(start),
                outputURL: nil, errorDescription: error.localizedDescription)
              taskResults.append(r)
              await reporter.record(r)
            }
          }

          return taskResults
        }
      }

      var collected: [PreviewComboResult] = []
      for await batch in group { collected.append(contentsOf: batch) }
      return collected
    }

    let succeeded = allResults.filter(\.succeeded).count
    print("\n── Phase 3 complete: \(succeeded)/\(allResults.count) succeeded ──\n")

    let summary = previewTimingSummary(
      results: allResults, label: "Phase 3 — Concurrent (4 videos)")
    let reportURL = outputDir.appendingPathComponent("phase3_report.txt")
    try summary.write(to: reportURL, atomically: true, encoding: .utf8)
    print(summary)
    print("📄 Report: \(reportURL.path)\n")

    #expect(succeeded > 0, "Phase 3: expected at least one successful preview generation")
  }
}
