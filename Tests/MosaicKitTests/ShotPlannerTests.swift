import Foundation
import Testing
@testable import MosaicKit

struct ShotPlannerTests {
    /// Contiguous shots with the given durations, separated by `gap` seconds of the given transition kind.
    private func analysis(shots: [Double], gap: Double = 0, gapKind: SceneSegment.Kind = .dissolve) -> SceneAnalysis {
        var segments: [SceneSegment] = []
        var t = 0.0
        for (i, d) in shots.enumerated() {
            if i > 0, gap > 0 {
                segments.append(SceneSegment(kind: gapKind, start: t, duration: gap, boundaryBefore: .transition))
                t += gap
            }
            segments.append(SceneSegment(kind: .shot, start: t, duration: d,
                                         boundaryBefore: i == 0 ? .start : .hardCut))
            t += d
        }
        return make(segments: segments, duration: t)
    }

    private func make(segments: [SceneSegment], duration: Double) -> SceneAnalysis {
        SceneAnalysis(fingerprint: "f",
                      detector: SceneDetectorIdentity(id: "test", version: "1", algorithmVersion: 1),
                      capabilities: SceneCapabilities(),
                      duration: duration, segments: segments,
                      createdAt: Date(timeIntervalSince1970: 0), detectionSeconds: 0)
    }

    private func plan(_ a: SceneAnalysis, n: Int, minimum: Double = 0.5, inset: Double = 0.25) -> ShotPlan {
        ShotPlanner.plan(analysis: a, slotCount: n, minimumShot: minimum, inset: inset)
    }

    private func samples(_ p: ShotPlan) -> [Int] { p.slots.map(\.sampleCount) }

    @Test func oneShotYieldsNoCuts() {
        let p = plan(analysis(shots: [60]), n: 12)
        #expect(p.outcome == .noCuts)
        #expect(p.slots.isEmpty)
        #expect(p.shotsTotal == 1)
    }

    @Test func emptyAnalysisYieldsNoCuts() {
        let p = plan(make(segments: [], duration: 60), n: 12)
        #expect(p.outcome == .noCuts)
        #expect(p.slots.isEmpty)
        #expect(p.shotsTotal == 0)
        #expect(p.shotsShown == 0)
    }

    @Test func fewerShotsThanSlotsGivesEachAtLeastOne() {
        let p = plan(analysis(shots: [10, 10, 10]), n: 12)
        #expect(p.outcome == .applied)
        #expect(p.slots.count == 3)
        #expect(p.slots.allSatisfy { $0.sampleCount >= 1 })
        #expect(samples(p).reduce(0, +) == 12)
        #expect(p.shotsShown == 3)
    }

    @Test func spareSlotsShareBySqrtDuration() {
        // Shots of 4, 16 and 36 s, N = 12: one slot each, then 9 spare slots shared by
        // sqrt(duration) = 2 : 4 : 6, i.e. ideal 1.5 / 3 / 4.5. Floors take 8, the last slot goes to
        // the largest remainder; the first and third tie at 0.5 and the earlier shot in time wins.
        // Result 1+2, 1+3, 1+4 = 3 / 4 / 5 (cap is 6, not reached).
        let p = plan(analysis(shots: [4, 16, 36]), n: 12)
        #expect(samples(p) == [3, 4, 5])
    }

    @Test func capIsHalfWhenThreeOrMoreShots() {
        let p = plan(analysis(shots: [1, 1, 600]), n: 20)
        #expect(samples(p).reduce(0, +) == 20)
        #expect(p.slots[2].sampleCount <= 10)
        #expect(p.slots[2].sampleCount == 10)
    }

    @Test func noCapBelowThreeShots() {
        let p = plan(analysis(shots: [1, 600]), n: 20)
        #expect(samples(p).reduce(0, +) == 20)
        #expect(p.slots[1].sampleCount > 10)
    }

    @Test func shotsShorterThanMinimumAreMergedIntoNeighbourOrDropped() {
        // A short shot that touches the previous shot is merged into it.
        let merged = make(segments: [
            SceneSegment(kind: .shot, start: 0, duration: 10, boundaryBefore: .start),
            SceneSegment(kind: .shot, start: 10, duration: 0.2, boundaryBefore: .hardCut),
            SceneSegment(kind: .shot, start: 10.2, duration: 10, boundaryBefore: .hardCut),
        ], duration: 20.2)
        let m = plan(merged, n: 4, inset: 0)
        #expect(m.slots.count == 2)
        #expect(abs(m.slots[0].duration - 10.2) < 0.001)
        #expect(abs(m.slots[1].start - 10.2) < 0.001)

        // A short shot cut off by transitions on both sides has no neighbour to merge into: dropped.
        let dropped = make(segments: [
            SceneSegment(kind: .shot, start: 0, duration: 10, boundaryBefore: .start),
            SceneSegment(kind: .dissolve, start: 10, duration: 1, boundaryBefore: .transition),
            SceneSegment(kind: .shot, start: 11, duration: 0.2, boundaryBefore: .transition),
            SceneSegment(kind: .dissolve, start: 11.2, duration: 1, boundaryBefore: .transition),
            SceneSegment(kind: .shot, start: 12.2, duration: 10, boundaryBefore: .transition),
        ], duration: 22.2)
        let d = plan(dropped, n: 4, inset: 0)
        #expect(d.slots.count == 2)
        #expect(d.shotsTotal == 3)
        #expect(d.slots[0].shotIndex == 0)
        #expect(d.slots[1].shotIndex == 2)
    }

    @Test func shortShotMergesIntoNextWhenOnlyTheNextTouches() {
        let a = make(segments: [
            SceneSegment(kind: .shot, start: 0, duration: 10, boundaryBefore: .start),
            SceneSegment(kind: .dissolve, start: 10, duration: 1, boundaryBefore: .transition),
            SceneSegment(kind: .shot, start: 11, duration: 0.2, boundaryBefore: .transition),
            SceneSegment(kind: .shot, start: 11.2, duration: 10, boundaryBefore: .hardCut),
        ], duration: 21.2)
        let p = plan(a, n: 4, inset: 0)
        #expect(p.slots.count == 2)
        #expect(abs(p.slots[1].start - 11) < 0.001)
        #expect(abs(p.slots[1].duration - 10.2) < 0.001)
    }

    @Test func transitionsAreNeverSampled() {
        // Shots 0...10 and 11...21 around a dissolve 10...11.
        let p = plan(analysis(shots: [10, 10], gap: 1), n: 8)
        #expect(p.slots.count == 2)
        for slot in p.slots {
            #expect(slot.start + slot.duration <= 10 || slot.start >= 11)
        }
        // The dissolve's time is not added to a neighbour: the first shot ends at 10 minus its inset.
        #expect(abs(p.slots[0].start + p.slots[0].duration - 9.75) < 0.001)
        #expect(abs(p.slots[1].start - 11.25) < 0.001)
    }

    @Test func moreShotsThanSlotsUsesEqualTimeBins() {
        let shots = (0..<990).map { 2.0 + Double($0 % 7) * 0.5 }
        let a = analysis(shots: shots)
        let p = plan(a, n: 100)
        #expect(p.outcome == .applied)
        #expect(samples(p).reduce(0, +) == 100)
        #expect(p.slots.count == 100)
        for (x, y) in zip(p.slots, p.slots.dropFirst()) { #expect(x.start < y.start) }

        // One slot per bin, and the shot picked in each bin is the longest one whose midpoint is in it.
        let width = a.duration / 100
        let source = a.segments.enumerated().map { (i: $0.offset, s: $0.element) }
        for (bin, slot) in p.slots.enumerated() {
            let inBin = source.filter { Int(($0.s.start + $0.s.duration / 2) / width) == bin }
            let longest = inBin.map(\.s.duration).max()!
            let chosen = source[slot.shotIndex].s
            #expect(chosen.duration == longest)
            #expect(Int((chosen.start + chosen.duration / 2) / width) == bin)
        }
    }

    @Test func binsKeepTimeOrderAndNeverEmptyAShotlessBin() {
        // Forty 1.5 s shots at the start, a 10 min hole, forty more at the end: eight bins have no
        // shot midpoint. The two selected shots take all N slots through the spare rule.
        var segments: [SceneSegment] = []
        for i in 0..<40 {
            segments.append(SceneSegment(kind: .shot, start: Double(i) * 1.5, duration: 1.5,
                                         boundaryBefore: i == 0 ? .start : .hardCut))
        }
        for i in 0..<40 {
            segments.append(SceneSegment(kind: .shot, start: 660 + Double(i) * 1.5, duration: 1.5,
                                         boundaryBefore: .jump))
        }
        let p = plan(make(segments: segments, duration: 720), n: 10)
        #expect(p.outcome == .applied)
        #expect(p.slots.count == 2)
        #expect(samples(p).reduce(0, +) == 10)
        #expect(p.slots[0].start < p.slots[1].start)
    }

    @Test func insetIsMinOfQuarterSecondAndTenPercent() {
        // A 0.4 s shot (minimum lowered to 0.1): inset 0.04 on each side.
        let short = plan(analysis(shots: [0.4, 0.4]), n: 2, minimum: 0.1)
        #expect(abs(short.slots[0].start - 0.04) < 1e-9)
        #expect(abs(short.slots[0].duration - 0.32) < 1e-9)
        // A 10 s shot: inset 0.25.
        let long = plan(analysis(shots: [10, 10]), n: 2)
        #expect(abs(long.slots[0].start - 0.25) < 1e-9)
        #expect(abs(long.slots[0].duration - 9.5) < 1e-9)
    }

    @Test func planIsDeterministic() {
        let a = analysis(shots: [4, 16, 36, 9, 25], gap: 0.5)
        #expect(plan(a, n: 17) == plan(a, n: 17))
        // Equal shots: the extra slots go to the earlier shots.
        let tie = plan(analysis(shots: [10, 10, 10, 10]), n: 6)
        #expect(samples(tie) == [2, 2, 1, 1])
    }

    @Test func filmShapedAnalysisPlansInOrder() {
        // 988 shots, median around 3.2 s, about 72 minutes, generated, no real file.
        var state: UInt64 = 0x9E3779B97F4A7C15
        func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
        let shots = (0..<988).map { _ in 0.8 + pow(next(), 1.6) * 12 }
        let a = analysis(shots: shots, gap: 0.04, gapKind: .otherTransition)
        let p = plan(a, n: 100)
        #expect(p.outcome == .applied)
        #expect(p.shotsTotal == 988)
        #expect(samples(p).reduce(0, +) == 100)
        #expect(p.slots.count == 100)
        #expect(p.shotsShown == 100)
        for (x, y) in zip(p.slots, p.slots.dropFirst()) {
            #expect(x.start + x.duration <= y.start)
            #expect(x.shotIndex < y.shotIndex)
        }
        #expect(p.slots.allSatisfy { $0.duration > 0 && $0.start >= 0 && $0.start + $0.duration <= a.duration })
    }
}
