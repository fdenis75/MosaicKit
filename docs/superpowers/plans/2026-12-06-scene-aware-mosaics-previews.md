# Scene-aware mosaics and previews: MosaicKit 2.1.0 core, implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship MosaicKit 2.1.0 with opt-in scene analysis that decides *where* mosaic cells and preview extracts come from, with no detector dependency in core.

**Architecture:** One pure `ShotPlanner` turns a cached `SceneAnalysis` into slots; a mosaic adapter and a preview adapter turn slots into times or extracts. A `SceneAnalyzer` actor (cache, single-flight) gets shots from a `SceneDetector` found in a registry, or from an injected provider. Scenes off must be byte-identical to 2.0.11.

**Tech Stack:** Swift 6 strict concurrency, Swift Testing, Metal/CoreGraphics (mosaic), AVFoundation (preview). No new package dependencies.

**Spec:** `docs/scene-detection/REPORT.md` (wins on conflicts), `SPEC-SceneAnalysis.md` (types), `mosaic-design.md`, `preview-design.md`, `mosaic-test-matrix.md`, `preview-test-matrix.md`. Out of this plan, each its own later plan: P2a classical detector, P2b Core ML product (`MosaicKitScenes`), P3 MPGenCore + CLI, P4 macOS app, P5 iOS, P6 polish, spike S8 (Core AI).

## Global Constraints

- Scenes are opt-in; `SceneOptions.mode` default `.off`; one shot or none gives output identical to today's.
- N never changes: mosaic N = `layout.positions.count`, preview N = legacy `extractCount`. The experiment's rate table and 4...800 clamp are deleted.
- Allocation: one slot per shot when S <= N; spare slots shared by `sqrt(duration)` (largest remainder, ties in time order); cap 0.5 of N per shot when S >= 3; inset `min(0.25 s, 10 %)` of a shot. S > N: N equal time bins, shot belongs to the bin holding its midpoint, longest shot per bin, spare slots by the sqrt rule. Transitions (dissolve, fade, wipe) are never sampled or absorbed.
- Minimum shot: mosaic `max(0.5 s, 3/fps)`, preview 0.75 s; `minimumShotDuration` validated 0.1...10 s. Skip detection below 5 s.
- Config fields are added with `decodeIfPresent` and a default (rules card #2) with pinned-payload Codable tests; validation lives in `ConfigurationValidation.swift` (rule #8); cancellation maps to `.cancelled`, never an error (rule #5); long work off the main actor (rule #7).
- Naming: mosaic `layoutToken` gets `+sc` (or `+sc-<4hex>` from a stable SHA-256 of the options) only when on; `configurationHash` includes options only when on; preview default name unchanged; `{scenes}` is a template token resolving to `scenes` / `noscenes`; detector id or version never appears in names.
- Scenes with animated export is rejected in v1; `.uneven` layout drops the divider (effective marking reported).
- Cache: key = SHA-256 of `fingerprint | detector.id | detector.version | algorithmVersion | schemaVersion`; fingerprint = byte size + mtime (ms) + track duration (ms) + SHA-256 of first and last 64 KiB, no path; file `<root>/v1/<aa>/<key>.json`, atomic write, times rounded to 1 ms; sweep at analyzer init at 200 MB / 365 days.
- Persistence, so a scanned video is never rescanned: (1) the central analysis cache above holds the shots, keyed by fingerprint and detector only, so it survives moves, deleted outputs and any change of mosaic or preview settings; its root is `SceneAnalyzer`'s `cache` (library default `~/Library/Caches/MosaicKit/Scenes`, apps pass their own, Tessera passes Application Support excluded from backup); (2) an optional sidecar `<output name>.scenes.json` next to each output, holding the `SceneReport`, the `PreviewSceneMarker`s (preview) or per-cell shot indexes (mosaic), the detector identity and the analysis fingerprint, so the markers and report can be read without the video or the cache. `SceneOptions.writeSidecar: Bool` defaults to `true` when scenes are on; it is excluded from names and `configurationHash`. A sidecar is never an input to planning: only the cache is.
- Version 2.1.0 with `MIGRATING-TO-2.1.0.md` (new status and error cases break exhaustive switches). Update the knowledge base in the same change and run `doc_check.py`.
- Never commit file names or paths of the owner's videos. Benchmark and manual-check files are passed by environment variable only.
- Rex: run every build and test with `rexrun -- <cmd>` in the `build` pane (`swift test`, `xcodebuild`, anything over 10 s), label new panes `<role>:scenes-<task>`, give subagents the block IDs, close panes you created, and clean build artefacts and DerivedData before leaving a worktree. Ask the user worktree-or-branch before creating either.

## Review Focus

- Video shorter than 5 s, or a single detected shot: output must equal scenes-off output (Task 8 and 9 tests).
- Analysis returns zero shots or one shot covering everything (a single take): planner returns the legacy plan, report outcome `.noCuts` (Task 3).
- More shots than cells by 100x (a 72 min film has about 990 shots against about 100 cells): bins keep time order, no cell empty (Task 3).
- Detector missing, throwing, or cancelled while scenes are on: typed error, never a silent fall back; cancel yields `.cancelled` (Task 5 and 8).
- Source moved or renamed between runs, or file edited in place: cache hit on move, miss on edit (Task 4).

## File structure

New, all under `Sources/Scenes/` (core target, no ML imports): `SceneTypes.swift` (segments, analysis, options, marking, report, markers, errors), `ShotPlanner.swift`, `SceneFingerprint.swift`, `SceneCache.swift`, `SceneAnalyzer.swift` (protocols, actor, registry, fixed provider), `MosaicScenePlan.swift` (mosaic adapter), `PreviewScenePlan.swift` (preview adapter), `SceneMarkOverlay.swift` (divider, badge drawing). Modified: `Package.swift`, `MosaicConfiguration.swift`, `PreviewConfiguration.swift`, `ConfigurationValidation.swift`, `MetalMosaicGenerator.swift`, `MosaicGeneratorCoordinator.swift`, `ProcessingError.swift`, `PreviewError.swift`, `PreviewVideoGenerator.swift`, `PreviewGenerationProgress.swift`. Deleted: `SceneSampling.swift`, `SceneBorder.swift`, `SceneSamplingTests.swift`. Tests: one file per new source file in `Tests/MosaicKitTests/`.

---

### Task 1: Remove the experiment

**Files:**
- Modify: `Package.swift:24,31` (drop `OmniShotCutMLX`; restore platforms macOS 26 / iOS 26 / Mac Catalyst 26, i.e. revert the `.macOS("27.0")` pin from commit 9ed49ac; take `Package.resolved` from `origin/main`)
- Modify: `Sources/Processing/MetalMosaicGenerator.swift` (:319-322 `MosaicPlan.sampling/sceneGroups`, :341-362 scene planning, :498/:520/:579-580 `sceneCount`, :746 `SceneBorder.apply`)
- Modify: `Sources/Processing/Preview/PreviewVideoGenerator.swift:505-521`
- Modify: `Sources/Processing/ThumbnailProcessor.swift:558` (comment), `EXPERIMENT-SCENES.md` (mark superseded)
- Delete: `Sources/Processing/SceneSampling.swift`, `Sources/Processing/SceneBorder.swift`, `Tests/MosaicKitTests/SceneSamplingTests.swift`

**Interfaces:** Produces: core builds without MLX, planning paths equal 2.0.11.

- [ ] **Step 1: Record the baseline.** From a clean worktree run `swift test` once and keep the failing test list (known: `doc_check.py` already reports 1 failed check, the resumable-export stall flake is intermittent).
- [ ] **Step 2: Delete the three files and the dependency; restore the platform list.**
- [ ] **Step 3: Remove every call site listed above so `planMosaic` always uses the legacy frame count and `previewSource` always uses `config.extractCount(forVideoDuration:)`.**
- [ ] **Step 4: Verify.** `rexrun -- swift build` (macOS), `rexrun -- xcodebuild -scheme MosaicKit -destination "generic/platform=iOS Simulator" build`, `rexrun -- swift test`. Expected: builds pass, test failures limited to the Step 1 list. This repeats spike S4, which passed.
- [ ] **Step 5: Commit** `refactor(scenes): remove the OmniShotCutMLX experiment and the macOS 27 pin`.

### Task 2: Scene value types

**Files:** Create `Sources/Scenes/SceneTypes.swift`; Test `Tests/MosaicKitTests/SceneTypesTests.swift`

**Interfaces:** Produces, exactly as `SPEC-SceneAnalysis.md`: `SceneSegment` (`Kind`, `Boundary`, `start`, `duration`, `boundaryBefore`, `confidence`), `SceneAnalysis` (`schemaVersion`, `fingerprint`, `detector: SceneDetectorIdentity`, `capabilities: SceneCapabilities`, `duration`, `segments`, `createdAt`, `detectionSeconds`), `SceneOptions` (`mode: Mode`, `minimumShotDuration: Double?`), `SceneMarking` OptionSet (`divider`, `badge`, `border`; default `[.divider, .badge]`; Codable as names), `SceneReport` (`outcome` `.applied/.noCuts`, `detector`, `shotsTotal`, `shotsShown`, `cacheHit`), `PreviewSceneMarker` (`shotIndex`, `outputStart`, `outputDuration`, `sourceStart`, `sourceDuration`), `SceneDetectionError` (`noDetectorAvailable`, `modelUnavailable`, `unsupportedSource`, `decodingFailed`, `invalidAnalysis`). All `Sendable, Codable, Equatable`; `SceneDetectorIdentity` has `id`, `version`, `algorithmVersion`.

- [ ] **Step 1: Write failing tests** `sceneOptionsDecodeFromEmptyObject` (`{}` decodes to mode `.off`, nil minimum), `sceneMarkingEncodesAsNames` (`[.divider,.badge]` encodes to `["divider","badge"]`), `segmentTimesRoundTripAtOneMillisecond`, `unknownKindDecodesAsUnknown`.
- [ ] **Step 2: Run** `rexrun -- swift test --filter SceneTypesTests`; expected FAIL (types missing).
- [ ] **Step 3: Implement the types** with `decodeIfPresent` defaults; `SceneSegment.Kind` custom decode maps unknown raw values to `.unknown`.
- [ ] **Step 4: Run the filter again; expected PASS.**
- [ ] **Step 5: Commit** `feat(scenes): scene analysis value types`.

### Task 3: ShotPlanner (pure)

**Files:** Create `Sources/Scenes/ShotPlanner.swift`; Test `Tests/MosaicKitTests/ShotPlannerTests.swift`

**Interfaces:** Consumes Task 2 types. Produces:
`struct ShotSlot: Sendable, Equatable { shotIndex: Int; start: Double; duration: Double; sampleCount: Int }`,
`struct ShotPlan: Sendable, Equatable { slots: [ShotSlot]; shotsTotal: Int; shotsShown: Int; outcome: SceneReport.Outcome }`,
`enum ShotPlanner { static func plan(analysis: SceneAnalysis, slotCount: Int, minimumShot: Double, inset: Double) -> ShotPlan }`. Slots are in time order and `sum(sampleCount) == slotCount` whenever at least one shot survives cleaning; zero or one surviving shot returns outcome `.noCuts` with no slots (callers use the legacy path).

- [ ] **Step 1: Write failing tests**, with synthetic analyses built by a helper `analysis(shots: [Double])`, each asserting the Global Constraints values: `oneShotYieldsNoCuts`, `emptyAnalysisYieldsNoCuts`, `fewerShotsThanSlotsGivesEachAtLeastOne` (S=3, N=12), `spareSlotsShareBySqrtDuration` (shots 4, 16, 36 s, N=12 gives 2/3/7 with exactly that tie rule documented in the test), `capIsHalfWhenThreeOrMoreShots` (shots 1 s, 1 s, 600 s, N=20: the long shot gets at most 10), `noCapBelowThreeShots`, `shotsShorterThanMinimumAreMergedIntoNeighbourOrDropped`, `transitionsAreNeverSampled` (dissolve segment between shots stays out of every slot, and its time is not added to a neighbour), `moreShotsThanSlotsUsesEqualTimeBins` (990 shots, N=100: 100 slots, strictly increasing start, one per bin, each the longest in its bin), `binsKeepTimeOrderAndNeverEmptyAShotlessBin` (a 10 min gap with no midpoint leaves the bin to the spare rule, no crash), `insetIsMinOfQuarterSecondAndTenPercent` (0.4 s shot inset 0.04; 10 s shot inset 0.25), `planIsDeterministic` (same input twice equal; tie order by time).
- [ ] **Step 2: Run** `rexrun -- swift test --filter ShotPlannerTests`; expected FAIL.
- [ ] **Step 3: Implement `ShotPlanner.plan`** in four private steps (clean, cap, allocate by largest remainder, bin when S > N); no allocation beyond arrays, no Foundation date or file use.
- [ ] **Step 4: Run; expected PASS.** Also add a 72-minute-shaped case with 988 shots, median 3.2 s, N=100 as `filmShapedAnalysisPlansInOrder` (generated in the test, no real file).
- [ ] **Step 5: Commit** `feat(scenes): pure shot planner`.

### Task 4: Fingerprint and cache

**Files:** Create `Sources/Scenes/SceneFingerprint.swift`, `Sources/Scenes/SceneCache.swift`; Test `SceneCacheTests.swift`

**Interfaces:** Produces `enum SceneFingerprint { static func make(url: URL, trackDuration: Double) throws -> String }`, `protocol SceneAnalysisCache: Sendable { func load(key: String) -> SceneAnalysis?; func store(_ a: SceneAnalysis, key: String) }`, `struct DiskSceneCache: SceneAnalysisCache { init(root: URL); static func key(fingerprint:detector:) -> String; func sweep(maxBytes: Int = 200_000_000, maxAgeDays: Int = 365) }`, `struct InMemorySceneCache`.

- [ ] **Step 1: Failing tests:** `fingerprintSurvivesMove` (copy file to another folder, same fingerprint), `fingerprintChangesOnEditInFirstOrLast64KiB`, `fingerprintChangesOnMtime`, `keyChangesWithDetectorVersionAlgorithmAndSchema` (each of the four fields flips the key), `storeThenLoadRoundTrips`, `corruptFileIsDiscardedAndReturnsNil`, `oldSchemaFileIsDiscarded`, `sweepRemovesOldestOverSizeLimit`, `storeIsAtomicNoPartialFileOnFailure`.
- [ ] **Step 2: Run the filter; expected FAIL.**
- [ ] **Step 3: Implement** with `FileHandle` reads of the first and last 64 KiB hashed by CryptoKit SHA-256, sorted-keys `JSONEncoder`, `Data.write(options: .atomic)`, directory layout `v1/<first two hex>/<key>.json`.
- [ ] **Step 4: Run; expected PASS.**
- [ ] **Step 5: Commit** `feat(scenes): path-free fingerprint and disk cache`.

### Task 5: Detector protocol, registry, analyzer

**Files:** Create `Sources/Scenes/SceneAnalyzer.swift`; Test `SceneAnalyzerTests.swift`

**Interfaces:** Consumes Tasks 2 and 4. Produces `struct SceneSource: Sendable { url; duration; fps; pixelSize }`, `protocol SceneDetector: Sendable { var identity: SceneDetectorIdentity { get }; func detect(_ source: SceneSource, progress: @Sendable (Double) -> Void) async throws -> [SceneSegment] }`, `protocol SceneAnalysisProviding: Sendable { func analysis(for source: SceneSource) async throws -> SceneAnalysis }`, `actor SceneAnalyzer: SceneAnalysisProviding { init(cache: any SceneAnalysisCache, detectors: SceneDetectorRegistry = .shared, progress: (@Sendable (Double) -> Void)? = nil) }`, `final class SceneDetectorRegistry { static let shared; func register(_ d: any SceneDetector); func preferred() -> (any SceneDetector)? }` (model if registered and ready, else classical), `struct FixedShotsProvider: SceneAnalysisProviding { init(segments: [SceneSegment], duration: Double) }`.

- [ ] **Step 1: Failing tests** with a stub detector: `cacheHitSkipsDetector` (second call count 0, `cacheHit` true), `singleFlightRunsOneDetectionForConcurrentCalls` (8 concurrent calls, detector invoked once), `noDetectorThrowsNoDetectorAvailable`, `detectorErrorPropagatesTyped` (no fallback), `cancellationThrowsCancellationErrorAndCachesNothing`, `progressIsMonotonicAndEndsAtOne`, `sourceShorterThanFiveSecondsReturnsSingleShotWithoutDetecting`, `fixedShotsProviderReturnsGivenSegments`.
- [ ] **Step 2: Run; expected FAIL.**
- [ ] **Step 3: Implement the actor** with a `[String: Task<SceneAnalysis, Error>]` in-flight table keyed by cache key, removed on completion or cancel; detection runs in that unstructured `Task` off the caller's actor and is cancelled with its last waiter.
- [ ] **Step 4: Run; expected PASS.**
- [ ] **Step 5: Commit** `feat(scenes): analyzer actor with cache, registry and fixed provider`.

### Task 6: Configuration, validation, naming

**Files:** Modify `Sources/Models/MosaicConfiguration.swift` (props after :146; `MissingKeyDefault` :156-164; `CodingKeys` :187; `init(from:)` :195; `encode` :224; `configurationHash` :376; `layoutToken` :393; `generateFilename` :566/:603 token table), `Sources/Models/PreviewConfiguration.swift` (props after :166; `CodingKeys` :210; `init(from:)` :362; `resolveFilenameTemplate` :629), `Sources/Models/ConfigurationValidation.swift` (:17 and :178); Tests `SceneConfigurationTests.swift`

**Interfaces:** Produces `MosaicConfiguration.scenes: SceneOptions` (default `.off`), `MosaicConfiguration.sceneMarking: SceneMarking` (default `[.divider, .badge]`), `PreviewConfiguration.scenes: SceneOptions`; internal `SceneOptions.nameToken: String` (`""` when off, `"+sc"` or `"+sc-<4hex>"` when on).

- [ ] **Step 1: Failing tests:** `oldMosaicPayloadDecodesWithScenesOff` and `oldPreviewPayloadDecodesWithScenesOff` (pinned JSON strings captured from 2.0.11 via `git stash`-free fixtures committed as string literals), `scenesOffNamesAreByteIdenticalToGolden` (layoutToken, configurationHash, mosaic filename and preview filename equal pinned 2.0.11 values for auto, custom, fixedGrid), `scenesOnAddsScToken`, `defaultOptionsOnGiveBareScToken` and `customMinimumGivesHashedToken` (same options same token, different options different token), `previewDefaultNameUnchangedWhenScenesOn`, `scenesTemplateTokenResolves` (`{scenes}` gives `scenes` / `noscenes`, nil token resolves empty), `validationRejectsMinimumShotOutsideTenthToTenSeconds`, `validationRejectsScenesWithAnimatedExport`, `uneven layout drops divider in effective marking`.
- [ ] **Step 2: Run the filter; expected FAIL.**
- [ ] **Step 3: Implement** the fields with `decodeIfPresent` defaults and the throwing checks (`invalidConfiguration` messages naming the field), plus an internal `effectiveSceneMarking` on `MosaicConfiguration`.
- [ ] **Step 4: Run `rexrun -- swift test --filter SceneConfigurationTests`, then the existing `MosaicConfigurationTests` and `PreviewConfigurationTests`; expected PASS.**
- [ ] **Step 5: Commit** `feat(scenes): configuration, validation and naming`.

### Task 7: Errors, statuses, report plumbing

**Files:** Modify `Sources/Processing/ProcessingError.swift:6` (add `MosaicError.sceneDetectionFailed(SceneDetectionError)`), `Sources/Processing/Preview/PreviewError.swift:5` (same case), `Sources/Processing/MosaicGeneratorCoordinator.swift:88` (add `MosaicGenerationStatus.detectingScenes`), `Sources/Models/PreviewGenerationProgress.swift` (status `PreviewGenerationStatus.detectingScenes`); Test `SceneStatusTests.swift`

**Interfaces:** Produces the new cases; `errorDescription` for each in plain language; Codable of the status cases if the enums are Codable today (check, keep stable raw values).

- [ ] **Step 1: Failing tests:** `sceneErrorIsLocalized`, `statusRawValuesOfExistingCasesUnchanged` (pinned list), `cancelledMapsFromCancellationError` (helper `MosaicError`/`PreviewError` mapping used in Tasks 8 and 9).
- [ ] **Step 2: Run; expected FAIL.** **Step 3: Add the cases and descriptions.** **Step 4: Run; expected PASS.**
- [ ] **Step 5: Commit** `feat(scenes): scene error and status cases`.

### Task 8: Mosaic adapter and marking

**Files:** Create `Sources/Scenes/MosaicScenePlan.swift`, `Sources/Scenes/SceneMarkOverlay.swift`; Modify `MetalMosaicGenerator.swift` (`planMosaic` :328, `MosaicPlan` :314, render path near :746, header :602 `makeMetadataHeader`, `saveMosaic` :911); Tests `MosaicSceneTests.swift`

**Interfaces:** Consumes Tasks 3, 5, 6, 7. Produces `enum MosaicScenePlan { static func times(plan: ShotPlan, cellCount: Int) -> [Double]; static func cellShotIndex(plan: ShotPlan) -> [Int] }` (k samples of a shot sit at slice centres of its inset span), `MosaicPlan.sceneReport: SceneReport?`, `SceneMarkOverlay.draw(on: CGContext, cells: [CellFrame], shotIndexByCell: [Int], marking: SceneMarking)` (gutter divider where the shot changes between consecutive cells, small shot-number badge on the first cell of each shot, header line `N shots (M shown)`, nothing when S = 1). Analyzer is injected through a new internal `MosaicGenerator` init parameter `sceneProvider: (any SceneAnalysisProviding)?` used by tests; production resolves `SceneAnalyzer` with the default disk cache. Skip-if-exists stays before detection.

- [ ] **Step 1: Failing tests:** `timesAreStrictlyIncreasingAndInsideShots`, `kSamplesSitAtSliceCentres`, `cellCountNeverChanges` (scenes on vs off produce `layout.positions.count` equal), `oneShotMatchesLegacyTimes` (provider with one segment gives times equal to legacy `calculateExtractionTimes`), `videoUnderFiveSecondsMatchesLegacy`, `scenesOffPlanMakesNoProviderCall`, `existingOutputSkipsDetection` (provider call count 0), `detectorFailureThrowsTypedErrorNotLegacyFallback`, `cancellationReportsCancelled`, `statusSequenceIncludesDetectingScenesFirst`, `markerOverlayDrawsDividersOnlyAtShotChanges` (pixel probe on a rendered 4-cell fixture), `unevenLayoutOmitsDividers`, `headerShowsShotCounts` (text from the formatter function, not OCR).
- [ ] **Step 2: Run the filter; expected FAIL.**
- [ ] **Step 3: Implement the adapter, wire `planMosaic` (explicit sample times through the existing `.explicit` sampling policy, the frame count left to `makeLayout` untouched), and the overlay after cell rendering and before header composite.** Pass `asset.url`, never `video.url`; an ffmpeg-converted or non-file source throws `unsupportedSource`.
- [ ] **Step 4: Run the filter plus `rexrun -- swift test`; expected PASS (one known flaky stall allowed once).**
- [ ] **Step 5: Commit** `feat(scenes): scene-aware mosaic planning and markers`.

### Task 9: Preview adapter and markers

**Files:** Create `Sources/Scenes/PreviewScenePlan.swift`; Modify `PreviewVideoGenerator.swift` (`previewSource` :490, scene branch :505-521, progress :300, timestamp pill :1050, audio composition), `Sources/Models/PreviewGenerationProgress.swift`; Tests `PreviewSceneTests.swift`

**Interfaces:** Produces `enum PreviewScenePlan { static func extracts(plan: ShotPlan, slotDuration: Double, count: Int) -> [PreviewExtract] }` (one contiguous extract of up to 5 s per shot slot when `k x slot` fits, else k separate extracts; legacy count, slot and speed; never adds speed-up so `ResumablePreviewExports.isEligible` stays true), `PreviewVideoGenerator.generateReportingScenes(for:config:progressHandler:) async throws -> PreviewOutcome` with `struct PreviewOutcome { url: URL; scenes: SceneReport?; markers: [PreviewSceneMarker] }` (the existing `generate` keeps returning `URL`, calls the new method and drops the extras), shot pill text `shot i/N` beside the timestamp pill, 30 ms audio ramps at extract joins when scenes are on.

- [ ] **Step 1: Failing tests:** `extractCountEqualsLegacyCount`, `noCutKeepsLegacyExtractsExactly`, `shortShotsBelowThreeQuartersSecondAreNotGivenExtracts`, `markersMatchOutputTimeline` (sum of `outputDuration` equals total, `outputStart` contiguous), `speedUpNeverAdded` and `resumableExportStillEligible` (call `isEligible` with the plan's playback speed 1), `audioRampsPresentOnlyWhenScenesOn` (inspect the composition's audio mix parameters), `progressUsesRealFractionDuringDetection` (replaces fixed 0.05), `cancelDuringDetectionReportsCancelled`, `shotPillTextFormat`.
- [ ] **Step 2: Run; expected FAIL.** **Step 3: Implement the adapter and wire the generator.** **Step 4: Run the filter and the preview suites; expected PASS.**
- [ ] **Step 5: Commit** `feat(scenes): scene-aware preview extracts and markers`.

### Task 10: Docs, migration, version, regression gate

**Files:** Create `MIGRATING-TO-2.1.0.md`, `docs/scene-detection/` stays as study; Modify `README.md`, DocC articles, `codebase-analysis-docs/CODEBASE_KNOWLEDGE.md` (F3 :1302, F8 :1545, 3.14 :1845, 4.1 :1946, 5.2 :2358, new `I-n` rows), `codebase-analysis-docs/IMPLEMENTATION_PLAN.md` (tracking, decision log), version string.

- [ ] **Step 1: Write the migration note** (new `detectingScenes` cases, new error case, config fields, naming, how to inject a provider).
- [ ] **Step 2: Update the knowledge base in the same change**, then `python3 codebase-analysis-docs/assets/doc_check.py`. Expected: no new failed check beyond the pre-existing one from Task 1 Step 1 (fix anchor hashes for edited ranges; if the pre-existing failure is a trivial anchor, fix it too and say so).
- [ ] **Step 3: Run the benchmark** (⚡ target in the repo, input via `MOSAICKIT_LOCALVIDEO1`) with scenes off against the 2.0.11 tag using the `perf-gate` agent; expected no regression beyond noise.
- [ ] **Step 4: Run `rexrun -- swift test` and the iOS Simulator build once; expected green except the known stall.**
- [ ] **Step 5: Commit** `docs(scenes): 2.1.0 migration, knowledge base, README`. Tag and release only on the user's go-ahead (`release-manager`).

### Task 11: Scene sidecar and a read API

**Files:** Create `Sources/Scenes/SceneSidecar.swift`; Modify `SceneTypes.swift` (add `SceneOptions.writeSidecar`), `MetalMosaicGenerator.swift` (`saveMosaic` :911), `PreviewVideoGenerator.swift` (after export); Test `SceneSidecarTests.swift`

**Interfaces:** Consumes Tasks 2, 8, 9. Produces `struct SceneSidecar: Sendable, Codable, Equatable { schemaVersion: Int; fingerprint: String; detector: SceneDetectorIdentity; report: SceneReport; markers: [PreviewSceneMarker]; cellShotIndexes: [Int] }`, `enum SceneSidecarStore { static func url(forOutput: URL) -> URL; static func write(_: SceneSidecar, forOutput: URL) throws; static func read(forOutput: URL) -> SceneSidecar? }`, and `SceneAnalyzer.cachedAnalysis(for: SceneSource) -> SceneAnalysis?` (cache lookup only, never detects) so apps can show "scanned" status without running anything.

- [ ] **Step 1: Failing tests:** `sidecarRoundTrips`, `sidecarSitsNextToOutputWithScenesJsonSuffix`, `missingOrCorruptSidecarReadsNil`, `sidecarNotWrittenWhenScenesOff`, `sidecarNotWrittenWhenOptionDisabled`, `deletingSidecarDoesNotTriggerRescan` (analyzer still hits the cache), `cachedAnalysisNeverCallsDetector`, `writeSidecarExcludedFromNamesAndHash`.
- [ ] **Step 2: Run; expected FAIL.** **Step 3: Implement; write atomically after the output file is saved, failures are logged and never fail the generation.** **Step 4: Run; expected PASS.**
- [ ] **Step 5: Commit** `feat(scenes): sidecar and cache-only lookup`.

## Self-review

- Spec coverage: planner rules (Task 3), cache and fingerprint (4), analyzer, registry, fixed provider (5), config, validation, naming (6), errors and status (7), mosaic adapter, marking, report, skip-if-exists, `asset.url` (8), preview adapter, markers, ramps, resumable eligibility, progress (9), docs, migration, regression gate (10), experiment removal (1). Out by design: detectors (P2a, P2b), Tessera and CLI (P3 to P5), polish (P6).
- Type consistency: `ShotPlan` (3) is what 8 and 9 consume; `SceneAnalysisProviding` (5) is what 8 and 9 inject; `SceneOptions.nameToken` (6) feeds both naming sites.
- Open choice for the user: `PreviewOutcome` and `generateReportingScenes` as a new API next to `generate`, rather than changing `generate`'s return type (keeps 2.0 callers compiling).
- Execution: Tasks 1 and 2 first (one agent), then 3, 4 and 5 in parallel tabs; 11 follows 8 and 9. Tasks 2 to 5 are independent of the generators and can run in parallel panes; 6 depends on 2; 8 and 9 depend on 3 to 7; 10 last.
