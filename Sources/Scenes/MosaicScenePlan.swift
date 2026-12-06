import Foundation

/// Turns a `ShotPlan` into mosaic sample times. Pure apart from `resolve`, which asks the provider.
enum MosaicScenePlan {
    /// The most a sample keeps away from the start and end of a shot, in seconds.
    static let inset = 0.25

    /// What scene analysis decided for one mosaic.
    struct Resolution: Sendable, Equatable {
        /// One time per cell, strictly increasing; empty when the legacy sampling applies.
        var times: [Double]
        /// Index of the shot each cell shows, aligned with `times`; empty when `times` is.
        var shotIndexByCell: [Int]
        /// `nil` when analysis was skipped (source shorter than 5 s).
        var report: SceneReport?
        /// Fingerprint of the analysed video, for the sidecar; empty when `report` is `nil`.
        var fingerprint: String = ""

        static let legacy = Resolution(times: [], shotIndexByCell: [], report: nil)
    }

    /// `max(0.5 s, 3 / fps)`, or the caller's own minimum.
    static func minimumShot(options: SceneOptions, fps: Double?) -> Double {
        if let minimum = options.minimumShotDuration { return minimum }
        guard let fps, fps.isFinite, fps > 0 else { return 0.5 }
        return max(0.5, 3 / fps)
    }

    /// `k` samples of a shot sit at the centres of `k` equal slices of its inset span, in time order.
    /// Empty for a legacy plan or one that does not fill exactly `cellCount` cells.
    static func times(plan: ShotPlan, cellCount: Int) -> [Double] {
        guard plan.outcome == .applied, !plan.slots.isEmpty,
              plan.slots.reduce(0, { $0 + $1.sampleCount }) == cellCount else { return [] }
        var result: [Double] = []
        result.reserveCapacity(cellCount)
        for slot in plan.slots {
            for j in 0..<slot.sampleCount {
                result.append(slot.start + slot.duration * (Double(j) + 0.5) / Double(slot.sampleCount))
            }
        }
        return result
    }

    /// The shot each cell shows, aligned with `times(plan:cellCount:)`.
    static func cellShotIndex(plan: ShotPlan) -> [Int] {
        plan.slots.flatMap { Array(repeating: $0.shotIndex, count: $0.sampleCount) }
    }

    /// Asks the provider for the video's shots and plans `cellCount` cells over them. A source under
    /// 5 s skips the provider. Errors come out as thrown, for `SceneErrorMapping` to classify.
    static func resolve(
        provider: any SceneAnalysisProviding,
        source: SceneSource,
        options: SceneOptions,
        cellCount: Int
    ) async throws -> Resolution {
        guard source.duration >= SceneAnalyzer.minimumDetectableDuration else { return .legacy }
        let result = try await provider.analysisResult(for: source)
        let plan = ShotPlanner.plan(
            analysis: result.analysis, slotCount: cellCount,
            minimumShot: minimumShot(options: options, fps: source.fps), inset: inset)
        let times = times(plan: plan, cellCount: cellCount)
        let applied = !times.isEmpty
        let report = SceneReport(
            outcome: applied ? .applied : .noCuts, detector: result.analysis.detector,
            shotsTotal: plan.shotsTotal, shotsShown: applied ? plan.shotsShown : 0, cacheHit: result.cacheHit)
        return Resolution(times: times, shotIndexByCell: applied ? cellShotIndex(plan: plan) : [], report: report,
                          fingerprint: result.analysis.fingerprint)
    }
}
