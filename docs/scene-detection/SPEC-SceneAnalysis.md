# SPEC: shared scene analysis types (proposal)

Core stays free of ML dependencies. All new config fields use `decodeIfPresent` with a default (rules card #2); pinned-payload
Codable tests are required. Signatures are a design sketch, not final API.

## Detection output

```swift
public struct SceneSegment: Sendable, Codable, Equatable {
    public enum Kind: String, Sendable, Codable { case shot, dissolve, fade, wipe, otherTransition, unknown }
    public enum Boundary: String, Sendable, Codable { case start, hardCut, transition, jump }
    public var kind: Kind
    public var start: Double          // seconds, rounded to 1 ms
    public var duration: Double
    public var boundaryBefore: Boundary
    public var confidence: Double?
}

public struct SceneAnalysis: Sendable, Codable, Equatable {
    public var schemaVersion: Int
    public var fingerprint: String
    public var detector: SceneDetectorIdentity      // id, version, algorithmVersion
    public var capabilities: SceneCapabilities      // detectsTransitions, typedSegments, ...
    public var duration: Double
    public var segments: [SceneSegment]
    public var createdAt: Date
    public var detectionSeconds: Double
}

public struct SceneOptions: Sendable, Codable, Equatable {
    public enum Mode: String, Sendable, Codable { case off, on }
    public var mode: Mode = .off
    public var minimumShotDuration: Double?         // validated 0.1...10 s
}

public struct SceneMarking: OptionSet, Sendable, Codable { divider, badge, border }   // default [.divider, .badge]; persisted as names
```

## Detector and services

```swift
public struct SceneSource: Sendable { var url: URL; var duration: Double; var fps: Double; var pixelSize: CGSize }

public protocol SceneDetector: Sendable {
    var identity: SceneDetectorIdentity { get }
    func detect(_ source: SceneSource, progress: @Sendable (Double) -> Void) async throws -> [SceneSegment]
}
public protocol SceneAnalysisProviding: Sendable { func analysis(for source: SceneSource) async throws -> SceneAnalysis }
public protocol SceneAnalysisCache: Sendable { func load(key: String) -> SceneAnalysis?; func store(_: SceneAnalysis, key: String) }
public actor SceneAnalyzer: SceneAnalysisProviding { /* single-flight per fingerprint, cache, registry */ }
public enum SceneDetectorRegistry { /* model if registered and ready, else classical */ }
```
`SceneAnalyzer` and a fixed-shots provider (tests, chapter or EDL import) both conform to `SceneAnalysisProviding`.
`MosaicKitScenes.register()` follows the `MosaicKitWebP` pattern.

## Planner (pure, no media)

```swift
public struct ShotPlan { var slots: [ShotSlot]; var shotsTotal: Int; var shotsShown: Int }
public enum ShotPlanner {
    static func plan(analysis: SceneAnalysis, slotCount: Int, minimumShot: Double, inset: Double) -> ShotPlan
}
```
Rules in REPORT.md section 2. Mosaic and preview adapters turn a `ShotPlan` into times or extracts.

## Errors and reporting

- `SceneDetectionError`: `noDetectorAvailable`, `modelUnavailable`, `unsupportedSource`, `decodingFailed`, `invalidAnalysis`.
  Cancellation is `CancellationError`, mapped to `.cancelled` by the generators (rules card #5). `MosaicError` and
  `PreviewError` gain a wrapping case.
- `SceneReport`: outcome (`applied`, `noCuts`), detector, `shotsTotal`, `shotsShown`, `cacheHit`.
- `PreviewSceneMarker`: `shotIndex`, `outputStart`, `outputDuration`, `sourceStart`, `sourceDuration`, returned in the preview result.
- Status: `.detectingScenes` for mosaic; preview gets a real fraction instead of the fixed 0.05.

## Configuration

| Type | Field | Default |
|---|---|---|
| `MosaicConfiguration` | `scenes: SceneOptions`, `sceneMarking: SceneMarking` | off, divider + badge |
| `PreviewConfiguration` | `scenes: SceneOptions` | off |

Validation (`ConfigurationValidation`, rules card #8): minimum shot 0.1 to 10 s; reject scenes with animated export in v1;
`.uneven` drops the divider and the effective marking is reported.

## Naming and hash

- Mosaic `layoutToken` gains `+sc` (or `+sc-<4hex>` from a stable SHA-256 of the options) only when on; off is byte-identical.
- `configurationHash` includes the options only when on (rules card #4).
- Preview default name unchanged; `{scenes}` resolves to `scenes` / `noscenes` in explicit templates (nil token resolves to empty).
- Detector id and version never appear in file names.

## Cache

- **Fingerprint:** byte size + mtime (ms) + track duration (ms) + SHA-256 of the first and last 64 KiB. No path, so a moved file hits.
- **Key:** SHA-256 of `fingerprint | detector.id | detector.version | algorithmVersion | schemaVersion`.
- **File:** `<root>/v1/<aa>/<key>.json`, sorted keys, times rounded to 1 ms, atomic write; an unreadable or old-schema file is
  discarded and recomputed.
- **Size:** about 70 to 90 B per segment (2000 shots about 150 to 180 KB). Sweep at analyzer init: 200 MB / 365 days.
- **Location:** overridable. Tessera uses Application Support, excluded from backup.
