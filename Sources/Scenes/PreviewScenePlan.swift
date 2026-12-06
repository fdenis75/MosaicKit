import AVFoundation
import Foundation

/// One continuous piece of the source that goes into a scene-aware preview, in source seconds.
struct PreviewExtract: Sendable, Equatable {
    /// Index of the shot among the analysis `.shot` segments, in time order, before cleaning.
    var shotIndex: Int
    var start: Double
    var duration: Double
}

/// What the preview adapter decided for one video.
struct PreviewSceneResolution: Sendable, Equatable {
    /// Empty when the legacy extracts apply (`report.outcome == .noCuts`).
    var extracts: [PreviewExtract]
    var report: SceneReport
    /// Fingerprint of the analysed video, for the sidecar.
    var fingerprint: String = ""
}

/// Turns a `ShotPlan` into preview extracts and markers. Pure apart from `resolve`, which asks a provider.
enum PreviewScenePlan {
    /// Shots shorter than this get no extract (unless `SceneOptions.minimumShotDuration` says otherwise).
    static let minimumShot = 0.75
    /// Largest distance kept from each end of a shot.
    static let inset = 0.25
    /// A shot slot is one continuous extract only up to this length.
    static let maximumContiguous = 5.0
    /// Audio fades at each join between extracts, in seconds.
    static let audioRamp = 0.03

    /// Legacy count and slot are kept: a shot holding `k` samples gets one extract of `k x slot` seconds
    /// when that is at most `maximumContiguous` and fits the shot's usable range, else `k` separate
    /// extracts of `slot` seconds (shortened to fit) centred in `k` equal parts of the range.
    static func extracts(plan: ShotPlan, slotDuration: Double, count: Int) -> [PreviewExtract] {
        guard plan.outcome == .applied, slotDuration > 0, slotDuration.isFinite else { return [] }
        var result: [PreviewExtract] = []
        var samples = 0
        for slot in plan.slots {
            let k = min(slot.sampleCount, count - samples)
            guard k > 0, slot.duration > 0 else { continue }
            samples += k
            let whole = Double(k) * slotDuration
            if whole <= maximumContiguous, whole <= slot.duration {
                let start = slot.start + (slot.duration - whole) / 2
                result.append(PreviewExtract(shotIndex: slot.shotIndex, start: start, duration: whole))
            } else {
                let width = slot.duration / Double(k)
                let length = min(slotDuration, width)
                for i in 0..<k {
                    let centre = slot.start + (Double(i) + 0.5) * width
                    result.append(PreviewExtract(shotIndex: slot.shotIndex, start: centre - length / 2, duration: length))
                }
            }
        }
        return result
    }

    /// One marker per run of extracts of the same shot, on the output timeline. `sourceDuration` is the
    /// source time the run covers in extracts (gaps between separate extracts of a shot are not counted).
    static func markers(extracts: [PreviewExtract], playbackSpeed: Double) -> [PreviewSceneMarker] {
        guard playbackSpeed.isFinite, playbackSpeed > 0 else { return [] }
        var markers: [PreviewSceneMarker] = []
        var outputTime = 0.0
        var lastShot: Int?
        for extract in extracts {
            let output = extract.duration / playbackSpeed
            if lastShot == extract.shotIndex, var marker = markers.last {
                marker.outputDuration += output
                marker.sourceDuration += extract.duration
                markers[markers.count - 1] = marker
            } else {
                markers.append(PreviewSceneMarker(
                    shotIndex: extract.shotIndex, outputStart: outputTime, outputDuration: output,
                    sourceStart: extract.start, sourceDuration: extract.duration))
            }
            lastShot = extract.shotIndex
            outputTime += output
        }
        return markers
    }

    /// The text of the shot pill, beside the timestamp pill. `shotIndex` counts from 0.
    static func shotPillText(shotIndex: Int, total: Int) -> String {
        "shot \(shotIndex + 1)/\(max(total, shotIndex + 1))"
    }

    /// Detection takes the first 5 % of the progress bar, the share the legacy "calculating" step used.
    static func detectionProgress(_ fraction: Double) -> Double {
        guard fraction.isFinite else { return 0 }
        return 0.05 * min(max(fraction, 0), 1)
    }

    /// Plans a preview from scene analysis. `nil` means scenes do not apply and the legacy plan stands:
    /// scenes off, or a source shorter than the analyzer's minimum (that skip is made here, before any
    /// provider call). A `.noCuts` outcome returns a report with no extracts: the legacy plan stands too.
    static func resolve(
        provider: any SceneAnalysisProviding,
        source: SceneSource,
        options: SceneOptions,
        count: Int,
        slotDuration: Double
    ) async throws -> PreviewSceneResolution? {
        guard options.mode == .on, source.duration >= SceneAnalyzer.minimumDetectableDuration else { return nil }
        let result = try await provider.analysisResult(for: source)
        let plan = ShotPlanner.plan(
            analysis: result.analysis, slotCount: count,
            minimumShot: options.minimumShotDuration ?? minimumShot, inset: inset)
        let report = SceneReport(
            outcome: plan.outcome, detector: result.analysis.detector,
            shotsTotal: plan.shotsTotal, shotsShown: plan.shotsShown, cacheHit: result.cacheHit)
        return PreviewSceneResolution(
            extracts: extracts(plan: plan, slotDuration: slotDuration, count: count), report: report,
            fingerprint: result.analysis.fingerprint)
    }

    /// The default analyzer: shots are kept in `~/Library/Caches/MosaicKit/Scenes`.
    static func defaultProvider(progress: @escaping @Sendable (Double) -> Void) -> any SceneAnalysisProviding {
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return SceneAnalyzer(
            cache: DiskSceneCache(root: root.appendingPathComponent("MosaicKit/Scenes", isDirectory: true)),
            progress: progress)
    }

    /// The fades at the joins between extracts: out ends at the join, in begins at it. Times are on the
    /// output timeline. Nothing for a single extract.
    static func joinRamps(outputRanges: [CMTimeRange]) -> [(range: CMTimeRange, fadeIn: Bool)] {
        guard outputRanges.count > 1 else { return [] }
        var ramps: [(range: CMTimeRange, fadeIn: Bool)] = []
        for i in 1..<outputRanges.count {
            let previous = outputRanges[i - 1], current = outputRanges[i]
            let length = min(audioRamp, previous.duration.seconds / 2, current.duration.seconds / 2)
            guard length > 0 else { continue }
            let span = CMTime(seconds: length, preferredTimescale: 600)
            ramps.append((CMTimeRange(start: CMTimeSubtract(current.start, span), duration: span), false))
            ramps.append((CMTimeRange(start: current.start, duration: span), true))
        }
        return ramps
    }
}
