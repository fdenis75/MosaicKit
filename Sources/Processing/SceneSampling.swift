import Foundation
import OmniShotCutMLX
import OSLog

/// EXPERIMENT: scene-aware frame and extract sampling with OmniShotCut.
/// Set `MOSAICKIT_NO_SCENES=1` to get the original time-based sampling.
enum SceneSampling {
    struct Scene: Sendable, Equatable {
        let start: Double
        let duration: Double
    }

    private static let logger = Logger(subsystem: "com.mosaicKit", category: "scene-sampling")
    private static let detector = Task { try await OmniShotCut.pretrained() }

    /// The shots (transitions excluded) of a local file; empty when detection is off or fails.
    static func scenes(in url: URL) async throws -> [Scene] {
        guard url.isFileURL, ProcessInfo.processInfo.environment["MOSAICKIT_NO_SCENES"] == nil else { return [] }
        do {
            let segments = try await detector.value.segments(in: url)
            try Task.checkCancellation()
            return segments.filter { $0.kind == .shot && $0.duration > 0 }
                .map { Scene(start: $0.start, duration: $0.duration) }
        } catch {
            try Task.checkCancellation()
            logger.error("Scene detection failed, using time-based sampling: \(String(describing: error), privacy: .public)")
            report("scene detection failed, using time-based sampling: \(error)")
            return []
        }
    }

    /// Thumbnails (or extracts) per minute of scene.
    static func rate(for density: DensityConfig) -> Double {
        switch density.name {
        case "XXL": 0.5
        case "XL": 1
        case "L": 1.5
        case "M": 2
        case "S": 2.5
        case "XS": 3
        case "XXS": 4
        default: min(max(density.factor, 0.5), 4)
        }
    }

    /// `rate × minutes of shots`. Rounded over the whole video, because most shots are a few
    /// seconds long and would each round to zero.
    static func count(for scenes: [Scene], density: DensityConfig) -> Int {
        let seconds = scenes.reduce(0) { $0 + $1.duration }
        return min(max(Int((rate(for: density) * seconds / 60).rounded()), 4), 800)
    }

    /// Shares `count` samples between the scenes by duration (largest remainder, ties spread over
    /// the video) and returns each sample's time and scene, in temporal order.
    static func samples(_ count: Int, in scenes: [Scene]) -> [(time: Double, scene: Scene)] {
        let total = scenes.reduce(0) { $0 + $1.duration }
        guard count > 0, total > 0 else { return [] }
        let quotas = scenes.map { Double(count) * $0.duration / total }
        var shares = quotas.map { Int($0) }
        let order = quotas.indices.sorted { quotas[$0] - Double(shares[$0]) > quotas[$1] - Double(shares[$1]) }
        for index in order.prefix(max(count - shares.reduce(0, +), 0)) { shares[index] += 1 }
        return zip(scenes, shares).flatMap { scene, share in
            (0..<share).map { (scene.start + scene.duration * (Double($0) + 0.5) / Double(share), scene) }
        }
    }

    static func report(_ message: String) {
        FileHandle.standardError.write(Data("[scenes] \(message)\n".utf8))
    }
}
