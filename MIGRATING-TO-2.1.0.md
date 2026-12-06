# Migrating to MosaicKit 2.1.0

One opt-in feature, scene-aware sampling, and **three source breaks for code that switches exhaustively** over
MosaicKit enums. With scenes off (the default) every output, name and `configurationHash` is the same as in 2.0.11.

## Source breaks: new cases

Add a case, or a `default:`, to every exhaustive `switch` over these:

| Type | New case |
|------|----------|
| `MosaicGenerationStatus` | `.detectingScenes` |
| `PreviewGenerationStatus` | `.detectingScenes` |
| `MosaicError` | `.sceneDetectionFailed(SceneDetectionError)` |
| `PreviewError` | `.sceneDetectionFailed(SceneDetectionError)` |

`.detectingScenes` is reported only when scenes are on. The raw values of the existing status cases are unchanged.
`SceneDetectionError` is `.noDetectorAvailable`, `.modelUnavailable`, `.unsupportedSource`, `.decodingFailed` or
`.invalidAnalysis`, each with a plain-language `errorDescription` through the two errors above.

## Scene-aware sampling

Set `scenes` on a configuration to choose *where* frames come from. The number of cells and extracts never changes
(mosaic: `layout.positions.count`; preview: the legacy `extractCount`).

```swift
var mosaic = MosaicConfiguration.default
mosaic.scenes = SceneOptions(mode: .on)          // default: .off
mosaic.sceneMarking = [.divider, .badge]          // default; .border is also available

var preview = PreviewConfiguration.default
preview.scenes = SceneOptions(mode: .on, minimumShotDuration: 1.0)
```

| Field | Type | Default | Notes |
|-------|------|---------|-------|
| `MosaicConfiguration.scenes` | `SceneOptions` | `.off` | |
| `MosaicConfiguration.sceneMarking` | `SceneMarking` | `[.divider, .badge]` | Read only when scenes are on. `.uneven` layouts draw no divider. Not part of names. |
| `PreviewConfiguration.scenes` | `SceneOptions` | `.off` | |
| `SceneOptions.mode` | `.off` / `.on` | `.off` | An unknown stored value decodes as `.off`. |
| `SceneOptions.minimumShotDuration` | `Double?` | `nil` | Seconds, validated 0.1...10. `nil` means 0.5 s or 3 frames for a mosaic, 0.75 s for a preview. |
| `SceneOptions.writeSidecar` | `Bool` | `true` | Write `<output name>.scenes.json` next to each output. Not part of names or `configurationHash`. |

All fields are decoded with `decodeIfPresent`: a 2.0.11 payload decodes with scenes off. `validate()` throws `invalidConfiguration` for a `minimumShotDuration` outside
0.1...10 s and for scenes combined with an animated export (not supported in 2.1).

A video shorter than 5 s, a video with one shot, and a video with no cut give exactly the scenes-off output; the
report says `.noCuts`.

### File names

- Mosaic: the layout token gets `+sc` when scenes are on, or `+sc-<4 hex>` when `minimumShotDuration` is set (a stable
  SHA-256 of the options). `configurationHash` includes the options only when scenes are on.
- Preview: the default file name does not change. Add `{scenes}` to `filenameTemplate` to resolve to `scenes` or
  `noscenes` (the mosaic template has the same token).
- The detector id and version never appear in names.

### What a run returns

- `PreviewVideoGenerator.generateReportingScenes(for:config:progressHandler:)` returns
  `PreviewOutcome { url, scenes: SceneReport?, markers: [PreviewSceneMarker] }`. `generate(for:config:progressHandler:)`
  is unchanged and still returns `URL`.
- `SceneReport` holds the outcome (`.applied` or `.noCuts`), the detector identity, `shotsTotal`, `shotsShown` and
  `cacheHit`.
- A preview shows `shot i/N` beside the timestamp pill, and its audio gets 30 ms ramps at the joins. A mosaic header
  shows `N shots (M shown)`; dividers sit only where the shot changes between neighbouring cells, and a badge with the
  shot number marks the first cell of each shot.

### Detectors, caches and providers

MosaicKit 2.1 ships no detector. With scenes on and none registered, a run fails with
`.sceneDetectionFailed(.noDetectorAvailable)`; it never falls back to legacy sampling silently. Cancellation is
reported as cancelled, not as an error.

```swift
SceneDetectorRegistry.shared.register(MyDetector())    // a SceneDetector; a ready Core ML one wins over a classical one

let previews = PreviewVideoGenerator(sceneCache: DiskSceneCache(root: appSupportScenesFolder))
let mosaics = try MetalMosaicGenerator(sceneCache: DiskSceneCache(root: appSupportScenesFolder))
// or: try MetalMosaicGenerator(sceneCacheRoot: appSupportScenesFolder)
```

- `SceneAnalyzer` (an actor) caches analyses and shares one detection between concurrent callers. The default cache is
  `SceneAnalyzer.defaultCacheRoot` (`~/Library/Caches/MosaicKit/Scenes`). Apps pass their own folder (for example Application Support, excluded from
  backup) so a scanned video is never scanned again.
- The cache key is a SHA-256 of the file fingerprint, detector id and version, algorithm version and schema version.
  The fingerprint is byte size, modification time, track duration and a hash of the first and last 64 KiB, with no
  path: a moved or renamed file is a hit, an edited file is a miss. A folder is trimmed at 200 MB or 365 days when an
  analyzer starts.
- Tests and tools can supply shots without a detector through `FixedShotsProvider`. `MetalMosaicGenerator` takes a cache with `init(sceneCache:)` or `init(sceneCacheRoot:)`, as the preview generator does; a
  whole provider can only be injected through an internal initializer.
- Scenes need a plain file source: an ffmpeg-converted or non-file source throws `.sceneDetectionFailed(.unsupportedSource)`.

### Sidecar

With scenes on and `writeSidecar` true, a run writes `<output name>.scenes.json` after the output is saved: the
`SceneReport`, the `PreviewSceneMarker`s (preview) or per-cell shot indexes (mosaic), the detector identity and the
analysis fingerprint. `SceneSidecarStore.read(forOutput:)` reads it back without the video or the cache. A failure to
write it is logged and never fails the generation. The sidecar is never an input to planning; only the cache is.
`SceneAnalyzer.cachedAnalysis(for:)` answers from the cache alone and never runs a detector, so an app can show
"scanned" without work.
