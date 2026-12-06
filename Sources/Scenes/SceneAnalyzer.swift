import Foundation

/// The video a detector scans. Carries no decoder: detectors open the file themselves.
public struct SceneSource: Sendable, Equatable {
    public var url: URL
    /// Track duration in seconds.
    public var duration: Double
    public var fps: Double
    public var pixelSize: CGSize

    public init(url: URL, duration: Double, fps: Double, pixelSize: CGSize) {
        self.url = url
        self.duration = duration
        self.fps = fps
        self.pixelSize = pixelSize
    }
}

/// Finds the shots of a video. Core has no implementation: detectors live in other targets and register themselves.
public protocol SceneDetector: Sendable {
    var identity: SceneDetectorIdentity { get }
    /// What this detector can tell apart. Default: nothing beyond hard cuts.
    var capabilities: SceneCapabilities { get }
    /// `true` for a Core ML detector. The registry prefers a ready model over a classical detector.
    var isModelBased: Bool { get }
    /// `false` while a model is missing or still loading; the registry then skips this detector.
    var isReady: Bool { get }
    func detect(_ source: SceneSource, progress: @Sendable (Double) -> Void) async throws -> [SceneSegment]
}

public extension SceneDetector {
    var capabilities: SceneCapabilities { SceneCapabilities() }
    var isModelBased: Bool { false }
    var isReady: Bool { true }
}

/// What a provider returns, with whether the cache answered.
public struct SceneAnalysisResult: Sendable, Equatable {
    public var analysis: SceneAnalysis
    public var cacheHit: Bool

    public init(analysis: SceneAnalysis, cacheHit: Bool) {
        self.analysis = analysis
        self.cacheHit = cacheHit
    }
}

/// Anything that can supply a `SceneAnalysis` for a source: the analyzer, or a fixed list in tests and tools.
public protocol SceneAnalysisProviding: Sendable {
    func analysis(for source: SceneSource) async throws -> SceneAnalysis
    /// Same, plus `cacheHit` for `SceneReport`. Default: calls `analysis(for:)`, no hit.
    func analysisResult(for source: SceneSource) async throws -> SceneAnalysisResult
}

public extension SceneAnalysisProviding {
    func analysisResult(for source: SceneSource) async throws -> SceneAnalysisResult {
        SceneAnalysisResult(analysis: try await analysis(for: source), cacheHit: false)
    }
}

/// Detectors that exist in this process.
public final class SceneDetectorRegistry: @unchecked Sendable {
    public static let shared = SceneDetectorRegistry()

    private let lock = NSLock()
    private var detectors: [any SceneDetector] = []

    public init() {}

    /// A detector with the same `identity.id` replaces the earlier one.
    public func register(_ d: any SceneDetector) {
        lock.lock()
        defer { lock.unlock() }
        detectors.removeAll { $0.identity.id == d.identity.id }
        detectors.append(d)
    }

    /// The model detector if one is registered and ready, else the first ready classical one.
    public func preferred() -> (any SceneDetector)? {
        lock.lock()
        let snapshot = detectors
        lock.unlock()
        let ready = snapshot.filter { $0.isReady }
        return ready.first { $0.isModelBased } ?? ready.first
    }
}

/// Returns the shots it was given. For tests, tools and apps that bring their own analysis.
public struct FixedShotsProvider: SceneAnalysisProviding {
    public static let identity = SceneDetectorIdentity(id: "fixed", version: "1", algorithmVersion: 1)

    private let segments: [SceneSegment]
    private let duration: Double

    public init(segments: [SceneSegment], duration: Double) {
        self.segments = segments
        self.duration = duration
    }

    public func analysis(for source: SceneSource) async throws -> SceneAnalysis {
        SceneAnalysis(
            fingerprint: "fixed",
            detector: Self.identity,
            capabilities: SceneCapabilities(),
            duration: duration,
            segments: segments,
            createdAt: Date(timeIntervalSince1970: 0),
            detectionSeconds: 0)
    }
}

/// Never lets a reported progress go backwards or above 1.
private final class MonotonicProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var last = 0.0
    private let sink: (@Sendable (Double) -> Void)?

    init(_ sink: (@Sendable (Double) -> Void)?) { self.sink = sink }

    func report(_ value: Double) {
        guard let sink, value.isFinite else { return }
        lock.lock()
        let clamped = min(max(value, last), 1)
        let changed = clamped > last
        last = clamped
        lock.unlock()
        if changed { sink(clamped) }
    }
}

/// Scans videos once: cache first, one detection per video at a time, never a silent fallback.
public actor SceneAnalyzer: SceneAnalysisProviding {
    /// Videos shorter than this are one shot; no detector runs.
    public static let minimumDetectableDuration = 5.0

    /// Where shots are kept unless a caller passes its own cache: `~/Library/Caches/MosaicKit/Scenes`.
    public static var defaultCacheRoot: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("MosaicKit/Scenes", isDirectory: true)
    }
    private static let shortSourceIdentity = SceneDetectorIdentity(id: "none", version: "1", algorithmVersion: 1)

    private struct InFlight {
        let id: UUID
        let task: Task<SceneAnalysis, Error>
        var waiters: Int
    }

    private let cache: any SceneAnalysisCache
    private let detectors: SceneDetectorRegistry
    private let progress: (@Sendable (Double) -> Void)?
    private var inFlight: [String: InFlight] = [:]

    public init(
        cache: any SceneAnalysisCache,
        detectors: SceneDetectorRegistry = .shared,
        progress: (@Sendable (Double) -> Void)? = nil
    ) {
        self.cache = cache
        self.detectors = detectors
        self.progress = progress
        // A disk cache is trimmed once per analyzer, off the caller's thread.
        if let disk = cache as? DiskSceneCache {
            Task.detached(priority: .utility) { disk.sweep() }
        }
    }

    public func analysis(for source: SceneSource) async throws -> SceneAnalysis {
        try await analysisResult(for: source).analysis
    }

    public func analysisResult(for source: SceneSource) async throws -> SceneAnalysisResult {
        try Task.checkCancellation()
        let monotonic = MonotonicProgress(progress)

        if source.duration < Self.minimumDetectableDuration {
            monotonic.report(1)
            return SceneAnalysisResult(analysis: singleShot(for: source), cacheHit: false)
        }

        guard let detector = detectors.preferred() else { throw SceneDetectionError.noDetectorAvailable }
        let fingerprint = try SceneFingerprint.make(url: source.url, trackDuration: source.duration)
        let key = DiskSceneCache.key(fingerprint: fingerprint, detector: detector.identity)

        if let cached = cache.load(key: key) {
            monotonic.report(1)
            return SceneAnalysisResult(analysis: cached, cacheHit: true)
        }

        // Join the detection already running for this video, or start it.
        let entryID: UUID
        let task: Task<SceneAnalysis, Error>
        if var existing = inFlight[key] {
            existing.waiters += 1
            inFlight[key] = existing
            entryID = existing.id
            task = existing.task
        } else {
            entryID = UUID()
            let cache = self.cache
            task = Task.detached { [weak self] in
                let started = Date()
                do {
                    let segments = try await detector.detect(source) { monotonic.report($0) }
                    try Task.checkCancellation()
                    let analysis = try Self.makeAnalysis(
                        segments: segments, source: source, fingerprint: fingerprint,
                        detector: detector, started: started)
                    cache.store(analysis, key: key)
                    monotonic.report(1)
                    await self?.finish(key: key, id: entryID)
                    return analysis
                } catch {
                    await self?.finish(key: key, id: entryID)
                    if error is CancellationError || Task.isCancelled { throw CancellationError() }
                    throw error
                }
            }
            inFlight[key] = InFlight(id: entryID, task: task, waiters: 1)
        }

        let analysis = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            Task { await self.release(key: key, id: entryID) }
        }
        try Task.checkCancellation()
        return SceneAnalysisResult(analysis: analysis, cacheHit: false)
    }

    /// The analysis the cache holds for this video, or `nil`. Never runs a detector, so an app can show
    /// "scanned" without starting a scan. `nil` too for a source under 5 s, with no detector registered,
    /// or one that cannot be fingerprinted.
    public func cachedAnalysis(for source: SceneSource) -> SceneAnalysis? {
        guard source.duration >= Self.minimumDetectableDuration,
              let detector = detectors.preferred(),
              let fingerprint = try? SceneFingerprint.make(url: source.url, trackDuration: source.duration)
        else { return nil }
        return cache.load(key: DiskSceneCache.key(fingerprint: fingerprint, detector: detector.identity))
    }

    private func finish(key: String, id: UUID) {
        if inFlight[key]?.id == id { inFlight[key] = nil }
    }

    /// One waiter gave up; the detection stops when the last one has.
    private func release(key: String, id: UUID) {
        guard var entry = inFlight[key], entry.id == id else { return }
        entry.waiters -= 1
        if entry.waiters <= 0 {
            inFlight[key] = nil
            entry.task.cancel()
        } else {
            inFlight[key] = entry
        }
    }

    private func singleShot(for source: SceneSource) -> SceneAnalysis {
        let detector = detectors.preferred()
        return SceneAnalysis(
            fingerprint: (try? SceneFingerprint.make(url: source.url, trackDuration: source.duration)) ?? "",
            detector: detector?.identity ?? Self.shortSourceIdentity,
            capabilities: detector?.capabilities ?? SceneCapabilities(),
            duration: source.duration,
            segments: [SceneSegment(kind: .shot, start: 0, duration: source.duration, boundaryBefore: .start)],
            createdAt: Date(),
            detectionSeconds: 0)
    }

    private static func makeAnalysis(
        segments: [SceneSegment], source: SceneSource, fingerprint: String,
        detector: any SceneDetector, started: Date
    ) throws -> SceneAnalysis {
        for s in segments where !(s.start.isFinite && s.duration.isFinite && s.start >= 0 && s.duration >= 0) {
            throw SceneDetectionError.invalidAnalysis
        }
        return SceneAnalysis(
            fingerprint: fingerprint,
            detector: detector.identity,
            capabilities: detector.capabilities,
            duration: source.duration,
            segments: segments.sorted { $0.start < $1.start },
            createdAt: Date(),
            detectionSeconds: Date().timeIntervalSince(started))
    }
}
