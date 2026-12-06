# Scene detection in Tessera: integration plan

> **Superseded in part by [REPORT.md](REPORT.md) (2026-12-06):** written for MLX. Now: Core ML plus classical, CLI stays swift build, macOS-direct model bundled, Mac App Store classical only, iOS later; borders are optional (default divider + badge); cache about 70 to 90 B per segment; chunked checkpoints dropped for v1.


Status: research, 2026-12-06. Branch `research/scene-detection`. Nothing here is implemented. The detector (OmniShotCutMLX) is treated as a black box with three properties: a cost per minute of video, a progress value, and cancellation. Which detector to use is another document's question. Companion: `predictability.md` (how to make the long stage predictable).

Sources read: `EXPERIMENT-SCENES.md`, Tessera `CLAUDE.md`, `docs/state-machines.md`, `docs/background-pause-resume-spec.md`, `AppState+Generation/Queue`, `RunPhase`, `JobPhase`, `GenerationDraft`, `MosaicProcessor`, the CLI layout, `bundle.sh`, the entitlements files.

## 0. The question the user is asking

"What do my videos actually contain, and which moments should the mosaic or preview spend its thumbnails on?" What reads as an insight, in order of value:

1. A mosaic or preview that follows the content: one cell (or a share of cells) per shot instead of an even time grid. This is the experiment, and it is the headline.
2. A number the user can act on: "42 scenes, 6.1 cuts/min, longest shot 4:12". Cuts per minute is a cheap proxy for pace and tells a talking head from an action clip.
3. The ability to find things: sort or filter the library by scene count, and see the shots as a strip.
4. Trust: when the detector is wrong (a fade split in two, a long take merged), the user can fix it in a few clicks, and the output says what it used.

The product consequence: analysis is a thing the app does to a video and remembers (a library property), not a flag that silently changes one run's sampling. Mosaic and preview then consume the remembered result. That separation is also what makes the long runtime predictable.

## 1. Product shape

### 1.1 Architecture in one picture

```
Library file --> [Analysis phase, own progress/ETA/cancel] --> SceneAnalysis (cached JSON)
                                                                   |
                      Mosaic run  <--- reads cached analysis ------+------> Preview run
                      (never detects by itself)
```

Generation never calls the detector. It receives a precomputed `SceneAnalysis` per file (or none). This replaces the experiment's behaviour, where detection runs hidden inside `planMosaic` / `previewSource`, with no progress, serialised by a shared actor.

### 1.2 Where the option lives

| Place | What | Why |
|---|---|---|
| Recipe, Advanced, new "Scenes" section | `Sample by scene` (Off / On), `Colour borders by scene` (Off / On), and the per-minute-of-scene rate shown as the existing density control, relabelled | Per-run choice, stored in the draft. Opt-in, default Off |
| Recipe, Easy templates | One or two named templates ("One cell per scene", "Scene preview") that set `sceneMode = .auto`. No toggle on the other templates | Easy mode is template-first. A template is the discoverable, low-risk entry point |
| Library (per file, context menu and a toolbar action) | `Analyse scenes`, `Re-analyse`, `Clear analysis` on the selection | Lets the user pay the cost overnight, ahead of any recipe. Per-library, cached |
| Library list | Column or chip: `42 scenes` once analysed, a spinner while running, nothing otherwise | Makes the cache visible and rewards analysing |
| Settings, "Scene detection" | Enable (installs the model), cache size and Clear, "Don't analyse on battery", model version | Feature-level switch. Off until the user turns it on, so non-users never pay disk or a download |

Per-run versus per-library: the **decision to use** scenes is per run (draft). The **result** of analysis is per library file (cache). A run with `sceneMode = .auto` on a file with no cached analysis triggers the analysis phase first (section 2 of `predictability.md`).

### 1.3 Configuration model

MosaicKit (core, no MLX):

```swift
public struct SceneAnalysis: Codable, Sendable, Equatable {
    public var detector: SceneDetectorID      // "omnishotcut-mlx", plus a weights hash
    public var algorithmVersion: Int
    public var duration: Double
    public var scenes: [Scene]                // start, duration; shots only
    public var coverage: [ClosedRange<Double>]// what was analysed (== full file when complete)
}
public enum SceneSampling: Codable, Sendable { case off; case precomputed(SceneAnalysis) }
public protocol SceneDetector: Sendable {
    var id: SceneDetectorID { get }
    func analyse(_ url: URL, progress: @Sendable (SceneProgress) -> Void) async throws -> SceneAnalysis
}
```

- `sceneSampling` on `MosaicConfiguration` and `PreviewConfiguration`, `decodeIfPresent`, default `.off`, validated, included in `configurationHash` and the output name (analysis identity, not the whole scene list).
- `MosaicKitScenes` registers a `SceneDetector` (the `MosaicKitWebP.register()` pattern). Core defines the protocol and the consumption side only, so core stays free of MLX and keeps iOS, Catalyst and its build time.
- A scene-less run through core is identical to today.

Tessera: `GenerationDraft` gains `sceneMode: SceneMode` (`off`, `auto` meaning use if available/analysable, `require`) and `sceneBorders: Bool`. `GenerationDraft` is `Codable` for pause snapshots (background spec section 1), so new fields must decode when absent (optional or `decodeIfPresent` default), or old snapshots and saved recipes break. `GenerationDraft.swift` has uncommitted local changes in the main checkout: implement on a fresh branch from the user's chosen base, not on top of that file's current state.

### 1.4 CLI

`tessera-cli` (`LocalPackages/MPGen/Sources/mpgen/Commands`, today: mosaic, preview, animation, templates):

- `mosaic` / `preview`: `--scenes off|auto|require` (default `off`), `--scene-cache <dir>`, `--borders`. `auto` analyses missing files first, falls back per file with a printed warning. `require` fails the file if no analysis.
- New `scenes analyse <inputs>` (progress and ETA on the terminal, `--json` lines for scripting), `scenes list <video> [--json|--csv]`, `scenes clear-cache`.
- CLI shares the app's cache directory logic (`SceneCache` in MPGenCore). The CLI is not sandboxed; the app is, so on macOS App Store builds the container path differs. The direct-download app and CLI can share `~/Library/Application Support/Tessera/SceneCache`.
- The CLI is the right first consumer: it exercises analysis, cache and estimation on long files with no UI, and its `--json` progress lines are the raw data for calibrating the estimator.

### 1.5 Platform scope

- **macOS only for v1.** MLX needs Metal and a macOS 27 build (the experiment sets the whole package to `.macOS("27.0")`). iPhone has no background GPU (memory: iOS background probe), so any analysis would be foreground-only and would pause on every app switch; the weights (106 MB fp16) and thermal budget on a phone are also unproven. Revisit iOS after macOS ships (section 4, phase 6). Until then, iOS and Catalyst never link the scenes product (`platformFilter`/`destinationFilters` in `project.yml`), and a scenes-enabled draft can't be created there.
- Open to verify: why the experiment needed `.macOS("27.0")` for the whole package. SwiftPM platforms are per package, not per product, so if MLX's own range allows macOS 14, a separate small package (or `MosaicKitScenes` as its own repo/sub-package depending on MosaicKit by tag) avoids raising core's minimum. If the raise is real, keep it out of core.
- If Tessera still deploys to macOS 26, the scenes code must be behind `#available(macOS 27, *)` and tested on a 26 machine (a statically linked package built for 27 can load but crash on missing symbols).

### 1.6 App Store sandbox, offline, size

Facts: `TesseraMacAppStore.entitlements` has app-sandbox, app-scope bookmarks and user-selected read-write. No `network.client`. So the App Store build cannot download from Hugging Face as the experiment does. The direct-download build is unsandboxed and can.

| Option | Direct build | App Store build | Cost |
|---|---|---|---|
| Bundle weights in the app | works | works | +106 MB for everyone, including users who never enable it. Quantisation could roughly halve it (detector question) |
| Download on enable, to Application Support, SHA-256 pinned | works | needs `com.apple.security.network.client` and a review note | One-time network use. Offline afterwards |
| Background Assets (Apple-hosted asset pack) | n/a | works, no HF dependency | Packaging work; confirm macOS support and review rules before committing |

Recommendation: ship the direct build first with download-on-enable and a pinned hash (plus `MPGEN_SCENE_WEIGHTS=<dir>` for offline CLI). For the App Store build, prefer Background Assets so there is no third-party host or network entitlement, and fall back to bundling if that proves hard. Either way the feature is invisible until enabled, shows "Model not installed" with a size and an Install button, and works offline once installed. Check the weights' licence (MIT per the experiment note, unverified for weights). Privacy: no user data leaves the Mac; a download of the weights is the only network use, and must be named in App Review notes if added.

### 1.7 State in AppState: explicit machines, no Bool flags

Follows `docs/state-machines.md` principles: one enum per concern, pure reducer in MPGenCore, derived Bools as computed properties, transition table in the doc comment, tests with `swift test`.

1. `SceneModelState` (feature level): `notInstalled`, `installing(fraction)`, `ready(version)`, `failed(reason)`, `unavailable(reason)` (wrong OS, iOS).
2. `SceneAnalysisPhase` (one per analysis run, owned by a `SceneAnalysisRunner` modelled on `GenerationRunner`, with run IDs so a stale task can't write, like `LibraryScanState`):
   `idle` / `planning` / `calibrating(file)` / `analysing(file index, total, fraction, eta)` / `paused(reason, resumable)` / `cancelling` / `finished(summary)` / `failed(reason)`. Transition table in the doc comment (spec in `predictability.md`).
3. Per file: `SceneFileState`: `unknown`, `queued`, `analysing(fraction)`, `analysed(SceneAnalysis)`, `partial(coverage)`, `failed(SceneFailure)`, `skipped`. This is what the library column reads. It mirrors `JobPhase`'s shape (`JobPhase.running(stage:fraction:)`, `failed`, `cancelled` as interruption, not failure).
4. `RunPhase` gains a stage rather than a new parallel Bool: a batch or queue item is `analysing` then `generating`. `RunPhase` today is `idle | batch(kind) | inline | queue(item)`; add `stage: RunStage` to the batch and queue cases (or a sibling `RunStage` stored with it), so `isRunning` stays true across both stages and `canStart` still requires `.idle`. The analysis phase for a run is a sub-machine of the run, and the run's cancel cancels it. Do not set a new `isAnalysing` Bool.
5. `JobPhase.running(stage: String, fraction:)` carries "Analysing scenes" as the stage label for the per-file row. The analysis fraction must not be mixed into the generation fraction (section 3.4 of `predictability.md`).
6. Fallbacks and failures are typed (`SceneFailure`, mapped to `ProcessingFailure` messages) and recorded in `RunFailureLog`-style per-run records, not just `statusMessage`.

### 1.8 Results and cache

Cache key, designed for "the same video, renamed or moved, still hits":

- File fingerprint = byte size + modification date + SHA-256 of the first and last 1 MiB. No path (sandbox bookmarks and renames change paths; paths are also private). A changed mtime or size invalidates.
- Detector key = `detector id + weights hash + algorithmVersion + decode stride`. Any change creates a new entry; the old one is left until the user clears the cache or an LRU sweep removes it.
- Value: `SceneAnalysis` JSON, schema-versioned (unreadable versions are discarded silently, as the pause snapshot does), written atomically, plus `coverage` so a partial analysis can resume.
- Size: about 20 bytes per scene. A film with 2000 shots is about 40 KB. Even 10,000 analysed files stays under 100 MB with metadata. No size pressure, so a simple cap (for example 200 MB or 1 year unused) is plenty.
- Location (macOS): `Application Support/Tessera/SceneCache` (inside the container for the sandboxed build), not Caches: recomputation can cost an hour, so the OS must not purge it. Mark it excluded from backup. Scene edits (section 3) live beside it, never overwritten by re-analysis unless the user asks.
- Reuse: a mosaic and a preview of the same video read the same entry. The experiment's note asked for "detect once": this is the mechanism. MosaicKit's own `SceneAnalysis` value type is also its in-memory cache for non-Tessera users.
- Invalidation triggers: fingerprint change, detector or weights change, user "Re-analyse", Clear cache.

## 2. Predictability

See `predictability.md`. Summary of the product decisions it makes: analysis is a separate phase before generation, with its own progress and an ETA shown as a range first and a point later; batches analyse first (cache hits are free), then generate; the user gets a confirmation with an honest estimate above a threshold; every failure falls back per file, named in the result.

## 3. Results UX (proportionate)

v1 (ships with the app feature):
- Library: scene count chip, "analysed" state, context menu items above. Optional sort by scene count.
- Mosaic/preview output: the existing border colours by scene, a small legend in the results inspector ("Scene 3 of 12, 00:41-01:07"), and an honest provenance line: "Sampled by scene (42 scenes)" or "Even sampling (scene detection unavailable: model not installed)". Output name and metadata include it.
- Read-only scene strip for one video: a timeline of thumbnails per scene with start and duration. This is the main "insight" surface and doubles as the trust surface.
- Stats row from the same data: scene count, cuts per minute, shortest and longest shot.

v1.1 (only if v1 shows demand):
- Correction: split at the playhead, merge with the next scene, delete a scene. Stored as `SceneEdits` (a delta list on the analysis identity), so re-analysis doesn't destroy them and "Reset to detected" exists. This is the minimum that lets a user fix the sampling without a heavy editor.
- Export scene list (CSV, JSON; CLI already does it). Chapter markers or EDL are possible later, not proportionate now.

Not planned: sensitivity sliders (the detector decides), per-frame editing, scene-based animations (out of scope).

## 4. Sequencing

| # | Phase | Scope | Effort | Ships on its own? |
|---|---|---|---|---|
| 0 | Spike and gate | Measure throughput on a matrix (resolution, codec, fps, duration), memory peak, cancel latency, whether chunked or strided analysis keeps accuracy. Gate: a two-hour film must analyse in a time users accept (target to agree: under about 30 min on an M-class Mac) | S | no (decides go/no-go) |
| 1 | MosaicKit | `SceneAnalysis`, `SceneDetector` protocol, `sceneSampling` config (decodeIfPresent, hash, output name), consumption in `planMosaic` and the preview path from a precomputed analysis only, typed errors and status; remove hidden detection; `MosaicKitScenes` product registering the OmniShotCut detector with chunking, progress, cancel, checkpoints; pin OmniShotCut by tag; `MIGRATING-TO-<v>.md`, minor bump, knowledge-base entry, benchmark | L | yes, as a minor release; Tessera ignores it until phase 2 |
| 2 | MPGenCore | `SceneFingerprint`, `SceneCache`, `SceneAnalysisPhase` reducer, `SceneAnalysisRunner`, `ThroughputStore`, `ETAEstimator`, batch planner (dedupe, cache hits), fallback policy, processors take an analysis map, `RunPhase` stage | M | yes (pure, no UI) |
| 3 | CLI | `scenes analyse/list/clear-cache`, `--scenes`, JSON progress; packaging change (see 4.1) | M, packaging L | yes, and it is the dogfood and calibration vehicle |
| 4 | macOS app | `SceneModelState`, Settings, install flow, analysis phase UI and confirmation, Recipe section and templates, library chip and menu, provenance in results, read-only strip | L | yes, direct-download first, behind an "Experimental" Settings switch |
| 5 | Polish | Scene edits (merge/split/delete), CSV/JSON export, App Store weights delivery (Background Assets), localisation (`localizer`), design-token review | M | yes |
| 6 | iOS | Foreground-only analysis, thermal handling, model size decision | L | deferred; decide after macOS data |

### 4.1 Build, release and CI implications

- **MosaicKit release order** follows CLAUDE.md: merge and tag in MosaicKit, bump `project.yml` with `mosaickit-bump`, adapt MPGenCore and the CLI, then the apps. `MosaicKitScenes` is added as a third product (`packages: MosaicKit`, products `MosaicKit`, `MosaicKitWebP`, `MosaicKitScenes`), linked by the macOS slice of the app target only.
- **MLX needs Xcode to build its metallib.** `swift build` yields a binary that dies at the first kernel. Tessera's `bundle.sh` and `install.sh` use `swift build` for `tessera-cli`, so a scenes-enabled CLI cannot be produced that way. Options, in order of preference:
  1. Make the CLI an Xcode target in `project.yml` (a tool target) and embed it into `Contents/Helpers/` with a copy phase, plus `mlx-swift_Cmlx.bundle`, `MosaicKit_MosaicKit.bundle` and the other `.bundle`s, all signed. Avoids a nested `xcodebuild` inside the app's build phase (derived-data and lock hazards). Medium to large.
  2. Keep the SwiftPM CLI scene-free and have `tessera-cli scenes ...` print "install the app" or exec the app's helper. Cheap, but splits behaviour.
  3. `install.sh` calls `xcodebuild` and copies bundles; the app's "Bundle tessera-cli" phase does the same. Fragile as a nested build.
  Decide in phase 0; it shapes phase 3's effort.
- **CI:** GitHub Actions workflows are disabled (memory: tested locally), so the plan is local gates: `swift test` for MPGenCore and the pure MosaicKit suites; `xcodebuild test` on a macOS 27 machine for anything that launches MLX; `tessera-build-check` before push. If CI returns, the MLX tests need a macOS 27 runner with a GPU.
- **Versioning:** minor bump in MosaicKit; `configurationHash` change means existing outputs are not reused, which is right only when scenes are on. With `.off` the hash must stay byte-identical to today's (pinned payload test).
- **App Store:** binary size (if weights bundled), entitlements (`network.client` only if downloading), review notes, and App Review for an on-device ML feature are the checks. Export compliance unchanged.

### 4.2 Tests

- MosaicKit: allocation tests (exist), `SceneSampling` Codable round trip against pinned payloads, hash stability with `.off`, a fake `SceneDetector` for deterministic progress, cancel and failure, minimum thumbnails per shot, clamp 4...800.
- MPGenCore (`swift test`): fingerprint (rename hits, mtime miss, head/tail change), cache (schema bump discards, partial coverage, atomic write), `SceneAnalysisPhase` reducer table (every event by state, stale run ID ignored), `ETAEstimator` against synthetic throughput traces (error bounds in `predictability.md`), planner dedupe across queue jobs, fallback messages.
- Detector integration: `xcodebuild test` on macOS 27 on a short fixture, one real run on a long file for the calibration report, no fixture names in the repo.
- App: no app test target exists (`testTargets: []`), so UI states are verified by hand; keep logic in MPGenCore to keep it testable.

### 4.3 Risks

| Risk | Mitigation |
|---|---|
| Detector too slow on long or 4K files | Phase 0 gate; stride or chunking; refuse above a stated cost unless confirmed |
| Chunked analysis changes boundaries | Overlap and merge; compare against whole-file results in phase 0 |
| macOS 27-only raises core's minimum | Separate package or product isolation; verify |
| CLI packaging | Decide the option in phase 0 |
| MLX and Metal contention with mosaic rendering | Serialise analysis and generation (no overlap) |
| `GenerationDraft` / snapshot compatibility | Optional fields, version check, tests on old payloads |
| Weights delivery rejected or large | Background Assets, or bundle; direct build first |
| Users expect it to be perfect | Provenance line, scene strip, edits in v1.1 |

## 5. Open questions

1. Does the detector support strided decoding (for example 8 fps instead of every frame) or ranged analysis? Either one changes cost from "per source frame" to a bounded number, and ranged analysis enables chunking, partial results and pause/resume.
2. Why was `.macOS("27.0")` needed for the whole package?
3. Minimum thumbnails per shot: one per shot, or proportional share (experiment leaves very short shots empty)? Product default suggestion: at least one per shot of at least 1 s, merged cells below that.
4. Does Tessera still deploy to macOS 26?
5. Is the MAS build in scope for the first release of this feature?
