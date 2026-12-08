import Foundation

/// Where one shot is sampled: a time range inside the shot and how many samples it receives.
public struct ShotSlot: Sendable, Equatable {
    /// Index of the shot among the `.shot` segments of the analysis, in time order.
    public var shotIndex: Int
    /// Start of the usable range in seconds, already inset from the shot's start.
    public var start: Double
    /// Length of the usable range in seconds, already inset on both sides.
    public var duration: Double
    /// Number of samples (mosaic cells or preview extracts) taken from this shot, at least 1.
    public var sampleCount: Int

    public init(shotIndex: Int, start: Double, duration: Double, sampleCount: Int) {
        self.shotIndex = shotIndex
        self.start = start
        self.duration = duration
        self.sampleCount = sampleCount
    }
}

/// The result of planning: slots in time order, or nothing when the legacy plan applies.
public struct ShotPlan: Sendable, Equatable {
    public var slots: [ShotSlot]
    /// Shots (`.shot` segments) in the analysis, before any cleaning.
    public var shotsTotal: Int
    /// Shots that received at least one sample; 0 when the outcome is `.noCuts`.
    public var shotsShown: Int
    public var outcome: SceneReport.Outcome

    public init(slots: [ShotSlot], shotsTotal: Int, shotsShown: Int, outcome: SceneReport.Outcome) {
        self.slots = slots
        self.shotsTotal = shotsTotal
        self.shotsShown = shotsShown
        self.outcome = outcome
    }
}

/// Turns a scene analysis into sampling slots. Pure: no I/O, no clock, deterministic.
public enum ShotPlanner {
    private struct Shot {
        var index: Int
        var start: Double
        var end: Double
        var duration: Double { end - start }
    }

    /// Two shots touch when no transition or gap sits between them (1 ms tolerance, the stored precision).
    private static let touchTolerance = 0.0015

    /// - Parameters:
    ///   - slotCount: N, the number of samples to place (mosaic cells or preview extracts).
    ///   - minimumShot: shots shorter than this are merged into a touching neighbour or dropped.
    ///   - inset: largest distance kept from each end of a shot; the effective inset is
    ///     `min(inset, 10 %` of the shot`)`.
    ///   - analysis: Scene analysis containing the candidate shot segments.
    public static func plan(analysis: SceneAnalysis, slotCount: Int, minimumShot: Double, inset: Double) -> ShotPlan {
        let rawShots = analysis.segments.filter { $0.kind == .shot }
        let total = rawShots.count

        func legacy() -> ShotPlan { ShotPlan(slots: [], shotsTotal: total, shotsShown: 0, outcome: .noCuts) }

        guard slotCount > 0 else { return legacy() }
        let cleaned = clean(rawShots, minimumShot: minimumShot)
        guard cleaned.count >= 2 else { return legacy() }

        let selected = cleaned.count > slotCount
            ? binned(cleaned, slotCount: slotCount, duration: max(analysis.duration, cleaned.last?.end ?? 0))
            : cleaned

        let cap: Int? = selected.count >= 3 ? max(1, slotCount / 2) : nil
        let counts = allocate(weights: selected.map { $0.duration.squareRoot() }, total: slotCount, cap: cap)

        let slots = zip(selected, counts).map { shot, count -> ShotSlot in
            let edge = min(max(inset, 0), shot.duration * 0.1)
            return ShotSlot(shotIndex: shot.index, start: shot.start + edge,
                            duration: shot.duration - 2 * edge, sampleCount: count)
        }
        return ShotPlan(slots: slots, shotsTotal: total, shotsShown: slots.count, outcome: .applied)
    }

    // MARK: Steps

    /// Drops zero-length shots and merges each shot shorter than `minimumShot` into the touching previous
    /// shot, else the touching next shot; a short shot with no touching neighbour is dropped. Time of a
    /// transition is never given to a neighbour.
    private static func clean(_ segments: [SceneSegment], minimumShot: Double) -> [Shot] {
        let shots = segments.enumerated().map {
            Shot(index: $0.offset, start: $0.element.start, end: $0.element.start + $0.element.duration)
        }.filter { $0.duration > 0 }

        // Forward: fold a short shot into the touching previous one.
        var forward: [Shot] = []
        for shot in shots {
            if shot.duration < minimumShot, var last = forward.last, abs(last.end - shot.start) <= touchTolerance {
                last.end = shot.end
                forward[forward.count - 1] = last
            } else {
                forward.append(shot)
            }
        }

        // Backward: fold a still-short shot into the touching next one; drop it otherwise.
        var result: [Shot] = []
        for shot in forward.reversed() {
            if shot.duration < minimumShot, var next = result.last, abs(shot.end - next.start) <= touchTolerance {
                next.start = shot.start
                result[result.count - 1] = next
                continue
            }
            result.append(shot)
        }
        return result.reversed().filter { $0.duration >= minimumShot }
    }

    /// S > N: N equal time bins; a shot belongs to the bin holding its midpoint; the longest shot of each
    /// bin is kept (the earlier one on a tie). Bins holding no midpoint contribute nothing.
    private static func binned(_ shots: [Shot], slotCount: Int, duration: Double) -> [Shot] {
        guard duration > 0 else { return Array(shots.prefix(slotCount)) }
        let width = duration / Double(slotCount)
        var best: [Int: Shot] = [:]
        for shot in shots {
            let mid = (shot.start + shot.end) / 2
            let bin = min(slotCount - 1, max(0, Int(mid / width)))
            if let current = best[bin], current.duration >= shot.duration { continue }
            best[bin] = shot
        }
        return best.keys.sorted().compactMap { best[$0] }
    }

    /// One sample per shot, then the spare ones shared by weight with the largest-remainder method
    /// (ties go to the earlier shot). A shot never exceeds `cap`; what it cannot take is shared among the
    /// others. The counts always add up to `total` (callers guarantee `weights.count <= total`).
    private static func allocate(weights: [Double], total: Int, cap: Int?) -> [Int] {
        let n = weights.count
        var counts = [Int](repeating: 1, count: n)
        var spare = total - n
        while spare > 0 {
            let open = (0..<n).filter { cap == nil || counts[$0] < cap! }
            guard !open.isEmpty else { break }
            let weightSum = open.reduce(0.0) { $0 + weights[$1] }
            var share: [Int: Int] = [:]
            var fractions: [(index: Int, fraction: Int)] = []
            var given = 0
            for i in open {
                let ideal = weightSum > 0 ? Double(spare) * weights[i] / weightSum : Double(spare) / Double(open.count)
                let rounded = (ideal * 1e9).rounded() / 1e9
                let whole = Int(rounded.rounded(.down))
                share[i] = whole
                given += whole
                fractions.append((i, Int(((rounded - Double(whole)) * 1e9).rounded())))
            }
            fractions.sort { $0.fraction != $1.fraction ? $0.fraction > $1.fraction : $0.index < $1.index }
            for entry in fractions.prefix(max(0, spare - given)) { share[entry.index, default: 0] += 1 }

            var used = 0
            for i in open {
                let room = cap.map { $0 - counts[i] } ?? Int.max
                let add = min(share[i] ?? 0, room)
                counts[i] += add
                used += add
            }
            if used == 0 { break }
            spare -= used
        }
        return counts
    }
}
