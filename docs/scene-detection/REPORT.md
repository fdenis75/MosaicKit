# Scene detection for mosaics and previews: consolidated report

Status: research, nothing implemented. Written from seven sub-reports in this folder plus a reconciliation pass.
Labels: **[M]** measured (one M1 Pro, single runs), **[code]** checked in the worktree, **[C]** computed, **[A]** assumed.
Opt-in everywhere; animations are out of scope. Where this report differs from another document in this folder, this report wins.

## 1. Question and answer

An end user wants a mosaic or preview that shows *what is in the video*: every shot represented once, in order, with the
cuts visible. Today's sampling is even in time, so a long take hogs the output and short shots vanish.

Answer: one shared shot model, planned by one pure function, rendered by two adapters.

## 2. Reconciled design

1. One pure `ShotPlanner` in core, two adapters: mosaic (times for cells) and preview (extracts).
2. Scenes never change the count N. N is `layout.positions.count` for mosaics and the legacy `extractCount` for previews.
   The experiment's per-minute rate table and the 4...800 clamp are dropped.
3. Shared rules: clean the shots; when shots S <= N, one slot per shot and the rest shared by `sqrt(duration)` (largest
   remainder, ties in time order); cap 0.5 per shot when S >= 3; inset `min(0.25 s, 10 %)`; report "N shots (M shown)".
4. When S > N, split the timeline into N equal bins, put a shot in the bin holding its midpoint, keep the longest shot per
   bin, share spare slots by the sqrt rule. (Replaces the mosaic study's agglomerative merge.)
5. Transitions (dissolve, fade, wipe) are never sampled and never absorbed into a neighbour.
6. Differences: minimum shot length (mosaic `max(0.5 s, 3/fps)`, preview 0.75 s [A]); placement (mosaic: k samples at slice
   centres; preview: one contiguous extract up to 5 s when k x slot fits); marking (mosaic: gutter divider + badge + header;
   preview: existing pill + marker list + 30 ms audio ramps). Preview never adds speed-up, so resumable export stays eligible.
7. One `SceneAnalysis` value feeds both features (see SPEC-SceneAnalysis.md); each applies its own cleaning after the cache.
8. Detector: OmniShotCut through its **Core ML** port in an opt-in `MosaicKitScenes` product; a dependency-free classical
   hard-cut detector in core as fallback. MLX is dropped.
9. A `SceneAnalyzer` actor with a persistent cache, single-flight per fingerprint. Configs hold only options; the library
   throws a typed error when scenes are on and fail. "Auto" is the apps' job: catch, then re-run with scenes off.
10. Naming: mosaic `layoutToken` gets `+sc` only when on (off stays byte-identical); preview names unchanged, `{scenes}` is a
    template token only; detector identity never appears in names. Scenes with animated export is rejected for v1.

One shot (or none) must give output identical to today's.

## 3. Why Core ML, not MLX [M]/[code]

| | MLX (experiment) | Core ML port |
|---|---|---|
| Build | needs Xcode metallib; `swift build` binaries die at first kernel | `swift build` works |
| Platforms | forced `.macOS("27.0")`, no workable iOS | macOS 14 / iOS 17 |
| Peak memory | 1.4 to 1.9 GB (Debug build, indicative) | 176 to 234 MB |
| CLI packaging | `install.sh`/`bundle.sh` cannot ship it | unchanged |
| Accuracy | 7/7 on a synthetic clip with cuts, dissolves, fade, wipe | same output |

The macOS 27 pin came from experiment commit 9ed49ac [code]; neither MLX, Core ML nor core needs it. Revert it.
Core AI [code]: the Xcode 27.2 SDK has a `CoreAI` framework (`AIModelAsset`, `AIModel`, `InferenceFunction`, typed arrays,
pixel and Metal buffers). Its API is macOS/iOS 27 only, so it cannot be the sole path (macOS 26 and the classical fallback
stay), and no converter or Core ML bridge is visible in the interfaces. Core ML stays for v1 because the ready port is a Core ML
model; Core AI can be added later as another detector behind the same protocol (spike S8).
No Apple API detects shots in the Xcode 27.2 SDK [M] (Vision, AVFoundation, Core Image, Photos; OS 27 MediaIntelligence only
gives key frames and quality highlights).

## 4. Detection cost and predictability

Decode-bound [M]: wall seconds per video second: 720p 0.024, 1080p 0.04, 1440p 0.03, 4K 0.1, plus about 1 s model load.
A 35 min 1440p file took 61 s. Classical is slower, not faster: 299 s on the same file, 18 s on 87 s of 4K [M]; its value is
availability (iOS, macOS 26, Mac App Store), not speed. Sparse sampling is slower than one sequential decode [M].
Computed [C]: 2 h 1440p about 3.6 min (model), 2 h 4K about 12 min.

Edited-film run [M], one file, 72 min 1080p H.264 at 25 fps, M1 Pro, fp16 on the Neural Engine, single run:

| | Core ML model | ffmpeg `scene` > 0.3 |
|---|---|---|
| Wall time | 61 s (0.014 s per video second) | 85 s |
| Peak memory | 164 MB | 130 MB |
| Boundaries | 986 | 625 |

The model finds 98 % of ffmpeg's cuts within 0.2 s (612 of 625) and about 370 more that ffmpeg misses. It reports 793 hard
cuts, 128 sudden jumps and 65 transitions (39 dissolves, 11 wipes, 5 fades, 2 pushes, 2 slides, 1 doorway), so 988 shots.
Shot length: median 3.2 s, 10th to 90th percentile 1.0 to 8.4 s, longest 50 s. There are no labels, so this is agreement and
speed only, not accuracy: the extra boundaries, the 128 sudden jumps and 11 padding segments still need a visual check (S1).
1080p costs less than the 0.04 s per video second above, so the estimates here are conservative.

That is 8 to 42x real time, so heavy machinery is not justified. v1 keeps:
- a separate analysis phase with its own progress and cancel, then generation (never one blended bar);
- the cache and an "Analyse only" action;
- typed fallbacks, always shown to the user;
- an ETA shown as a range (0.8 to 1.5 x the prior `duration x k`) until 10 % progress, then live;
- a confirm step only when the upper-bound estimate exceeds 10 min (5 min on battery) [A].

v1 drops chunked checkpoints, partial coverage, thermal auto-pause, a persisted throughput store, a self-benchmark and the
analyse/generate hybrid. Skip-if-exists runs before detection [code: `MetalMosaicGenerator` lines 126 to 160, `planMosaic`
at 161], so a cached output never pays for detection. The Core ML package has no progress callback: fork or upstream one.

## 5. Platform and delivery

| Target | v1 |
|---|---|
| Core and CLI | classical; plus the model when its directory is present (`MPGEN_SCENE_MODEL` or a default directory). CLI stays `swift build` |
| Direct-download Mac app | model bundled (about 103 MB) plus classical; behind an Experimental switch first |
| Mac App Store | classical only (no network entitlement; weights would have to ship in the app) |
| iOS | later phase. Classical in the foreground; the model needs the GPU for its frame scaler, so foreground only |

Background Assets on macOS needs checking; On-Demand Resources is not a macOS mechanism [A] (the detector note said otherwise).

## 6. Findings that change earlier documents

- Experiment sampling is wrong for previews [C]: no cut gives 4 extracts of 15 s instead of 34 of 1.8 s; a 2 h film gets 240
  extracts of 0.25 s instead of 87 of 0.69 s; proportional sharing starves short shots (79 % of shots get no cell on a 1 h
  video with 5 s shots).
- The experiment reads `video.url`, not the prepared asset, swallows detection errors and falls back silently [code].
  v1 passes `asset.url`, treats the ffmpeg route as `unsupportedSource`, and raises typed errors.
- New status and error cases break exhaustive switches in Tessera: needs a MIGRATING note; version **2.1.0**.
- Tessera's "20 bytes per scene" cache estimate was wrong: about 70 to 90 B per segment, 2000 shots about 150 to 180 KB.
- ffmpeg found 0 cuts on 5 aerial clips of 50 to 106 s [M]: unsurprising for single takes, and no evidence about edited films.

## 7. Spikes before committing (gates are [A] until you agree)

| # | Question | Gate |
|---|---|---|
| S1 | Accuracy: model vs classical vs ffmpeg on about 30 min of hand-labelled edited footage (dissolves, fades, flashes, sport, screen recording, animation) | model recall >= 95 % and precision >= 90 % within 3 frames; classical >= 90 % / 85 % on cuts |
| S2 | False splits on single-take clips | at most 2 % of >= 30 clips return more than one shot (protects "one shot = legacy output") |
| S3 | The 4K file AVFoundation refuses but ffmpeg decodes | pre-existing; need only a typed `decodingFailed` |
| S4 | Revert the platform pin, drop MLX, build core for macOS and iOS Simulator, run `swift test` | passes **Passed [M]:** core builds without MLX and without the macOS 27 pin on macOS (13.6 s) and the iOS Simulator; `swift test` ran 465 tests, with one failure, the resumable-export stall (`exportStalled(120)`) seen before under machine load, not re-run alone |
| S5 | Core ML package: weights licence, strict concurrency, URL input, progress hook, cancel latency, sandbox compile, resource bundle for the CLI | all workable |
| S6 | Cost matrix: HDR/10-bit, ProRes, 60 fps, VFR, vertical, a second Mac, two concurrent files | 2 h 4K <= 15 min, cancel <= 2 s, median ETA error <= 20 % after 10 % progress |
| S7 | Visual review on 10 films: sqrt exponent 0.35/0.5/0.75, bins vs merge, marker legibility | owner sign-off |
| S8 | Core AI (`CoreAI` in the Xcode 27.2 SDK; API is macOS/iOS 27 only): can it load the converted model, and is it faster or lighter than Core ML on the 1080p and 4K files? | clearly better, else keep Core ML; it would be one more `SceneDetector` behind `#available` |

Go when S4 passes and at least one detector meets its S1/S2 gate. If neither does, ship phase 1 alone (planner, injectable
shots, EDL/chapter input).

## 8. Decisions

Decided here: one planner, two adapters; N fixed (an `everyShot` mode deferred); sqrt, cap 0.5, one slot per shot (tunable in
S7); bins for S > N; transitions unsampled; Core ML plus classical; library `off|on` with typed errors; analyzer plus cache
with options-only configs; path-free fingerprint; naming as in section 2; animation rejected in v1; default marking divider +
badge (border optional); S = 1 adds nothing, not even a header; preview keeps legacy count, slot and speed (no dip, flash or
crossfade); skip detection below 5 s; UI says "scenes", the API says "shots"; no Easy-mode template in v1; scene edits and
exports in phase 6.

Needs the product owner (recommended answer first):
1. Mac App Store build ships classical hard-cut detection only in v1? **Yes.**
2. iOS gets scenes in a later phase, after macOS and the CLI? **Yes.**
3. Direct-download app bundles the model (about 103 MB) instead of downloading on enable? **Yes.**
4. Footage: about 30 min of edited material you own, described by character only and never committed, for S1/S2.

Defaults set by this report that you may override [A]: confirm threshold 10 min; about 12 min for a 2 h 4K film.

## 9. Not known

Real edited-footage accuracy; dissolve/HDR behaviour; iOS and Neural Engine behaviour; whether the model's extra "Wipes" and
segments on several single-take clips are false positives; TransNet V2 as an alternative (third-party port unchecked);
PySceneDetect licence; MLX in Release; whether `-hwaccel videotoolbox` helps ffmpeg (it silently failed).

Documents: [mosaic design](mosaic-design.md), [preview design](preview-design.md), [detector options](detector-options.md),
[Tessera integration](tessera-integration.md), [predictability](predictability.md), [plan](IMPLEMENTATION-PLAN.md),
[spec](SPEC-SceneAnalysis.md).
