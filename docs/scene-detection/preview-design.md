# Scene detection for previews: design

> **Superseded in part by [REPORT.md](REPORT.md) (2026-12-06):** minimum shot is 0.75 s [A]; transitions are not sampled and not absorbed (no 'extend the previous shot'); S > N uses the same bins rule as mosaics; failure policy is a typed library error with auto handled by the apps.


Status: research, not implemented. Scope: PREVIEW videos only (mosaics and animated exports are out of scope; detection is opt-in).
Branch `research/scene-detection`, from `experiment/scene-detection`. Read with `EXPERIMENT-SCENES.md`.

Legend: **[M]** measured here, **[C]** computed from the code's formulas, **[A]** assumed or not yet verified (needs the probe listed in the test matrix).

## 1. Summary

The question a person asks of a preview is "show me what is in this video, so that I can decide whether to watch it". For a file with cuts, the best answer is: **every distinct shot appears, in order, long enough to be recognised, and I can tell when the shot changes.** Time-based sampling gives neither guarantee: it misses short shots and spends time on the long ones.

Recommendation in one paragraph: scene detection should change **where extracts are placed, not how many there are or how long they run**. Keep the existing density, target duration, minimum extract duration and speed rules (`calculateExtractParameters`) as the budget; use the shots only to decide which shots get a slot and where in the shot the extract starts. Drop the experiment's per-minute rates and the 4...800 clamp for previews. With zero or one usable shot, the output is the legacy output. Mark shot changes with the information MosaicKit already carries (the timestamp pill, shown at shot changes only) and return a marker list in the result for apps to draw ticks; keep hard cuts in the video. No new composition style, no transitions in v1.

## 2. What the experiment does, and why its numbers fail for previews

Experiment: `count = clamp(rate(density) x minutes of shots, 4...800)`, shares by shot duration (largest remainder), one extract per sample centred and clamped to the shot, `extractDuration` and speed from `calculateExtractParameters(count:)`.

Numbers at the defaults (target 60 s, density M, base count 16, count adjustment 4 ln(d), or 8 ln(d) above 30 min) [C]:

| Source | Legacy count / extract | Experiment count / extract | Problem |
|---|---|---|---|
| 87 s, 1 shot | 34 / 1.8 s | 4 / 15 s | A video with no cut becomes 4 long blocks: a different, worse preview exactly when detection finds nothing |
| 10 min, 120 shots | 42 / 1.4 s | 20 / 3 s | Fewer, longer extracts: most shots (about 100 of 120) get nothing |
| 2 h film, 1500 shots | 87 / 0.69 s | 240 / 0.25 s | 0.25 s is below what a viewer can read (about 6 frames at 24 fps), and the video is nearly a strobe. The count is up to 800 at XXS (0.075 s, 2 frames) |

Faults, one by one:

1. **The rate is tied to how long the shots last, not to what the viewer can absorb.** A preview's budget is its target duration. Rate x minutes makes the output length depend on the source length, but the budget does not change. Allocation must start from T (target duration).
2. **The clamp hides the problem.** `max(...,4)` forces 4 extracts for a video with no cut; `min(...,800)` allows 800 extracts into 60 s.
3. **Proportional allocation starves short shots**, which are the ones detection is meant to reveal (the EXPERIMENT notes already say so). Time proportional to duration reproduces time-based sampling, with cuts as decoration.
4. **Extract trimming to the shot silently shortens the output**: `length = min(extractDuration, shot.duration)` and nothing reclaims the difference (a source of many shots shorter than the slot ends well under the target).
5. **Centring ignores boundary error.** Detectors place cuts within a few frames; dissolves have no exact cut. An extract that starts at the shot's first frame often shows the end of the previous shot, so it looks like a "cut at the wrong place".
6. **Speed from the new count.** A count above the legacy one pushes `extractDuration` below `minimumExtractDuration` and triggers speed-up (playbackSpeed != 1), which disables resumable export and forces an audio mix.
7. Detection reads `video.url`, not the prepared asset. For a source remuxed by `SourceRouter` this would read the wrong file or fail [A: check `SourceRouter.prepare` for when the asset is not the original URL].

## 3. Recommended behaviour

### 3.1 The model: slots, not rates

Let `N` = the legacy count `config.extractCount(forVideoDuration:)` and `s = T / N` the legacy slot (so density keeps its meaning and the user's controls still work). Scene mode makes these changes:

1. **Clean the shots.** Merge a shot shorter than `0.4 s` into its neighbour (flashes, glitches, the middle of a dissolve). Merge shots with gaps (detector "transitions" are not shots) by extending the previous shot to the next shot's start, so time is partitioned and every second belongs to a shot. If fewer than 2 shots remain, use the legacy path and report it (see 3.5).
2. **Decide how many slots each shot gets**:
   - If `shots <= N`: every shot gets at least 1 slot. The remaining `N - shots` slots go to the shots by weight `sqrt(duration)` (largest remainder). A square root, not duration: a 10-minute shot is not 100 times as informative as a 6-second one, but it is more informative.
   - If `shots > N`: choose `N` shots. Cut the timeline into `N` equal bins, take from each bin the longest shot (ties: the earliest), never the same shot twice. Longest-per-bin keeps temporal coverage (a preview of a film should cover the whole film) and prefers shots that last long enough to mean something. Do not pick the first `N` or random shots.
3. **Place the extract in the shot.** Inset by `margin = min(0.25 s, 10 % of the shot)` on both sides, then take the middle of equal slices of the inset range (the experiment's rule, which is right once the margin exists). A shot shorter than the slot plays its inset whole (minimum 0.5 s of source, otherwise the shot is dropped); the time it did not use goes back to the pool, to the shots with room, one slot at a time (at most two passes, so the total reaches `T` within about 10 %).
4. **Merge slots of one shot.** When a shot got `k >= 2` slots and `k x s <= 5 s`, play one contiguous extract of `k x s`. Otherwise `k` extracts of `s`, evenly spread. Reason: two extracts of one shot look like a cut to the viewer, which is a false scene change. With the merge, "a cut seen" mostly equals "a real shot change". Open question 3 covers the 5 s limit.
5. **Speed.** Scene mode does not add speed. It uses the legacy `calculateExtractParameters(forVideoDuration:)` result unchanged. When `shots > N` it drops shots, never speeds up to fit them. Speed stays uniform (`playbackSpeed` is a scalar in the generator and a checkpoint condition in `ResumablePreviewExports.isEligible`); per-extract speeds are out.

Resulting extract lengths: always `>= minimumExtractDuration` when it is set (as today), 0.5 s absolute floor in source time, and no more than the legacy slot unless merged.

### 3.2 Limits table (proposed defaults)

| Parameter | Value | Reason |
|---|---|---|
| Shot merge threshold | 0.4 s | Below 10 frames at 25 fps, nobody recognises content; mostly flashes, dissolves and false positives [A] |
| Absolute minimum extract (source time) | 0.5 s | About 12 frames at 24 fps, the shortest clip people can identify; the legacy default `minimumExtractDuration = nil` allows less (0.69 s at 2 h, 0.075 s possible at 800), so scene mode adds a floor but never lowers the user's own |
| Boundary inset | `min(0.25 s, 10 % of the shot)` | Detector error of several frames, dissolve overlap |
| Max contiguous extract after merging | 5 s | Longer is not a "preview" of that shot; pick up variety instead |
| Shots per preview | at most `N` (legacy count, 4...~90 in practice) | Density keeps its meaning; no 800 |
| Weight of a long shot | `sqrt(duration)` | See 3.1 |

### 3.3 Target duration versus shot count

- Output length is `T` within about 10 %, or less only when the source is shorter than `T` (`validateDuration` rejects that today: keep it as is) or when the shots cannot absorb `T` (a 60 s preview of a source with 3 shots of 4 s each: the preview is 12 s and says so, never loops).
- `shots > N`: shots are dropped (3.1). The shortfall is reported as `shotsOmitted` in the result (see 3.6), so an app can tell "this film has 340 shots, 51 are in the preview".
- `N` is small (density XXL: 4 slots) and shots are many: 4 shots represent a 2-hour film. Acceptable, because the user asked for a sparse preview. The honest control is `density`, not a hidden rate.
- A future "one extract per shot" mode (`shots > N` raises N up to a cap, as the experiment did) is an explicit second option and needs `minimumExtractDuration`; do not make it implicit. See open question 1.

### 3.4 Audio

- Cuts inside speech or music are abrupt in the legacy path as well. Scene mode adds one thing: a 30 ms linear volume ramp at the head and tail of every audio segment (`AVMutableAudioMixInputParameters.setVolumeRamp`), to remove clicks. At 0.7 s extracts it is 8 % of the clip; at 5 s it is not audible. Both ends of a **merged** extract only (a shot boundary), never inside it [A: not yet verified that an audio mix with ramps only, with playbackSpeed 1, is accepted by a resumable export; the mix is `nil` today in that case].
- Insert audio and video from the same time range, as today. Do not take audio from a different place in the shot than the video (an "audio-continuity" idea that would give speech across extracts): it desynchronises the lips.
- The first extract keeps its audio from the start, so it shows a preview's first words, not a fade-in from silence (ramp at the tail only for the first extract, at the head only for the last one).
- No speech-aware snapping in v1 (cutting at sentence ends is attractive, but it needs an extra analysis pass; see open question 6).
- `includeAudio: false` is untouched.

### 3.5 What happens when detection has nothing to say

| Situation | Behaviour |
|---|---|
| Detection off (default) | Legacy path, byte-identical |
| 0 or 1 usable shot after cleaning | Legacy path (same extracts as with detection off), result says `sceneDetection: .noCuts` |
| Detector error, unsupported OS, unreadable source | Legacy path, result says `.unavailable(reason)`; the status line shows a warning. Never a silent fall back (the experiment only logged). Provide `required` so a CLI can fail instead of falling back (open question 4) |
| Cancelled | `PreviewError.cancelled`; detection is part of the tracked task |

### 3.6 Signalling a scene change to the viewer

Evaluation, in order of cost:

| Option | What it needs in MosaicKit | Costs | Verdict |
|---|---|---|---|
| **Hard cuts only** | nothing | The viewer cannot tell a real cut from a jump within a shot, but with the merge rule in 3.1 (4) they mostly coincide | **Default.** Keep |
| **Shot pill** (timestamp overlay shown at shot changes only, text like `12/87 01:23:45`) | Existing `PreviewOverlayCue` and `showTimestampOverlay`; today one cue per extract of up to 1 s. In scene mode: one cue per shot, showing the shot number and source time | `AVVideoCompositionCoreAnimationTool`, so native or sjs export only, and the existing note that it stalls under background scheduling applies. Burned in, so it is part of the checkpoint key already (`showTimestampOverlay`) | **v1, opt-in with the existing flag.** No new flag |
| **Marker list in the result** (`PreviewSceneMarker`: shot index, output start, output duration, source start, source duration) | A `Sendable` struct added to `PreviewGenerationResult`/`PreviewCompositionResult`; filled while composing (the loop already knows `compositionStart` and `segmentOutputDuration`) | Free; nothing in the file changes | **v1.** This is what makes the other options possible: the app draws ticks on its own progress bar, a list of chapters, "jump to next shot" |
| **Sidecar JSON** (`<name>.shots.json` next to the preview) | Serialise the markers | A new output file: `overwrite`, cleanup, sandbox write access, naming | Later, behind a flag. The marker list in the result is enough for the apps |
| **Chapters in the file** (QuickTime chapter track; MP4 `chpl`) | AVFoundation can read chapters; writing them needs `AVAssetWriter` (track association `.chapterList`), not `AVAssetExportSession`. `.ffmpeg` mode can pass an ffmetadata file | New export path, a second pass or a different exporter, incompatible with resumable (native session) [A] | Not v1. Possible in `.ffmpeg` mode only, as an extension of `FFmpegEncoder` |
| **Dip to black / flash frame** at real shot boundaries (3-4 frames) | A video composition with one instruction per segment and `setOpacityRamp` on a single track over the black background [A]; the compositor is the built-in one | Forces a video composition when none exists today (identity geometry returns `nil`), changes the look for everyone, costs 0.1-0.15 s of every slot at 0.7 s slots | Optional style in phase 2 (`.sceneBreak = .none | .dip | .flash`). Not default |
| **Crossfade** | Two video tracks and two audio tracks overlapping, opacity ramps, `AVVideoCompositionInstruction` per overlap | Overlap eats the slot (0.25 s of 0.7 s); misrepresents the cut (a dissolve hides it, so it works against the purpose); needs a second track and so changes everything about composition; audio crossfades; sjs/ffmpeg exports then see two tracks | **Rejected** |
| **Progress bar with shot ticks burned in** | A `CALayer` bar with keyframed width, added to the existing animation tool | Same fragility as the pill, more layers, and one more thing to localise and style; the app can draw it better live from the marker list | Rejected for the file, supported through the markers |

Does it need a new composition style or transition? **No for v1.** The pill and the markers need only data the loop already has. A dip or a flash needs a per-segment video composition and is isolated from the rest; plan it as an additive phase.

### 3.7 Interactions with resumable export

`ResumablePreviewExports.isEligible`: native mode, not passthrough, `playbackSpeed == 1`, flag on. The `key(...)` covers the source identity, the preset, the format, `includeAudio`, `showTimestampOverlay`, the render size, the OS version and every composition segment (source start, source duration, target start, target duration).

- Scene mode, by the rules above, adds no speed-up, so it **keeps eligibility** (the experiment did not: the new count could push the extract below `minimumExtractDuration` and set a speed).
- Different shots detected on the resume produce different segments, so a different key: the checkpoint is not reused. Safe, but then the interrupted export is lost. Detection must therefore be **deterministic per file or cached**. Cache the shot list, keyed on path, size and modification date (the same identity `key(...)` uses), in the same root (`resumableExportDirectory`/`defaultDirectory`), swept by the same age and size rule (a shot list is a few kilobytes). A resume then uses the same shots without running the detector again, which also avoids paying detection time twice [A: whether OmniShotCut's output is bit-stable between runs and across OS builds is unknown; the cache makes it irrelevant for resume].
- The shot pill is burned in. The label text is not in the key (only `showTimestampOverlay` is). Bump `formatVersion` when the label format changes, and note that the pill content derives from the segments.
- Dip or flash: would add a custom video composition that the checkpoint code never saw [A]. Keep it out of the resumable path until tested (`isEligible` can return `false` for it).
- An audio mix with fade ramps and no time scaling: `audioMix` is `nil` today when speed is 1, and resumable exports have not been exercised with a mix [A]. Test before enabling (matrix row R4).

## 4. The cases, one by one

"Legacy" = the time-based sampling with detection off.

| # | Case | Expected behaviour | Notes |
|---|---|---|---|
| 1 | No cut (single shot: a drone take, a lecture, a webcam) | Legacy path, identical output; result says `.noCuts` | Measured: 5 of the first 13 local clips (drone and consumer files, 50-106 s) give 0 cuts with ffmpeg's `scene` filter at 0.15 and 0.3 [M]; a detector that finds one shot must change nothing, so that detection is free to leave on |
| 2 | Constant cuts (every second, a montage or music video) | `shots >> N`; pick `N` shots by the bins rule; extract 0.7-1.9 s per slot; never speed up | Each extract starts one inset after the cut, so a 1 s shot is played for about 0.5-0.75 s. Some shots are skipped by design. `N` stays 4...~90 |
| 3 | Short video (under 5 s) | Detection is not run when `duration < 2 x minimumExtract` or `duration < 5 s` (legacy path) | The legacy `validateDuration` still decides. Spending an ML model load on a 4 s clip is waste |
| 4 | Very long video (hours) | Detect, cache the result by file identity; `shots > N` typically; bins by `N` | Detection time scales with decoded frames (all frames at source rate, per EXPERIMENT note 5): 4K two-hour files may take minutes [A, unmeasured]. Show progress (`PreviewGenerationStatus.analyzing` with a fraction) and a cancel check per chunk. Offer `maximumDetectionDuration` (open question 5) |
| 5 | One huge shot plus many tiny ones (a 40 min interview with 30 b-roll inserts of 2 s) | Huge shot gets the bulk by `sqrt` weights, but not all of `T`: each tiny shot keeps a slot; merge rule makes the huge shot's slots one or two contiguous extracts of up to 5 s | With proportional allocation (the experiment) the 30 inserts would get under 1 % of the time and mostly disappear |
| 6 | Fades and dissolves (film, wedding video) | Detector reports a "transition" segment (not a shot, excluded) or a soft cut. Time is partitioned (3.1 step 1): transition time is absorbed by the neighbouring shots and the inset (0.25 s) keeps extracts off it | A 2 s dissolve is longer than the inset: the first and last second of each shot may still show a blend. Accept, and measure how often (matrix row D4) |
| 7 | Black frames (leader, between chapters, black as a transition) | Not removed by scene detection. A black shot is a shot: it gets a slot, and it is the least informative one | v1: drop shots whose mean luma is below a threshold from the candidate set when other shots are available [A: needs a cheap luma probe on a mid-shot frame; the thumbnail generator already decodes frames]. Open question 7 |
| 8 | Target duration shorter than the number of shots (60 s for 800 shots) | Case 2 behaviour; `shotsOmitted` in the result | Never speed beyond the legacy rule to include more |
| 9 | Shots shorter than the minimum extract | Played whole if at least 0.5 s of source after the inset; otherwise merged into their neighbour in step 1 or dropped | Never extend into the next shot: that shows a cut that is not marked |
| 10 | Audio | Same time range as the video; 30 ms ramps at shot boundaries; no speed-up | 3.4 |
| 11 | Vertical, rotated or non-square sources | No change: composition keeps `preferredTransform`; detection reads frames through the same decoder, so orientation is not an input | Verify that OmniShotCut resizes without cropping (portrait frames) [A] |
| 12 | HDR or 10-bit (HEVC Dolby Vision, HLG) | Detection result independent of range; composition untouched; the export already handles it | Check that MLX frame reading tone-maps rather than clips, as clipped highlights can create false cuts [A] |
| 13 | Variable frame rate, phone clips | Timestamps in seconds from the detector; `CMTime` at timescale 600 as the code does today | VFR detectors reporting frame indices will drift; confirm that `start` is a time, not a frame [A] |
| 14 | Source needs the ffmpeg fallback (MKV, WebM, AVI) | The detector cannot read it through AVFoundation. Run it on the prepared copy if the route produced one, otherwise unavailable; the legacy extraction path (`FFmpegExtracts.make`) is then used with legacy timestamps | v1: unavailable, reported. Phase 2: detect on the remuxed file, feed `extractTimestamps` the scene timestamps (`labelStarts` already exist for the pill) |
| 15 | Remote URL | Unavailable (as the experiment) | |
| 16 | Corrupt or truncated file | `validateVideo` fails first, unchanged | |
| 17 | Cancellation during detection | Cancels cleanly; no checkpoint | The shared detector actor serialises batches: a cancelled job must not hold the queue |
| 18 | Batch of many files | Detection serialised, composition and export in parallel with the next file's detection | Document the throughput limit; the coordinator's concurrency stays on exports |
| 19 | Duplicate run on the same file (mosaic then preview) | Detection cache hits | The cache is shared across features, which is why it lives outside the preview code |
| 20 | `maximumPlaybackSpeed` set by the user | Used as before for the legacy slot, uniform | The scene allocation can then give `k` slots to a shot at speed `v`: each slot still covers `s x v` of source time. Merge limit applies to output time |

## 5. Conflicts with existing behaviour

- **Hash and output names.** `PreviewConfiguration.hash(into:)` ignores `showTimestampOverlay`, `enableResumableExport` and the rest, and the default filename is `<name>_preview_<date>.<ext>`: nothing in the name distinguishes outputs. The mosaic `configurationHash` is a separate type of path component and is not touched by this work. For previews: add `sceneDetection` to `hash(into:)` (same file name logic, same outputs differ), add a `{scenes}` token to `filenameTemplate` and `outputDirectoryTemplate` (`scenes`/`noscenes`), leave the default name unchanged (changing it breaks `overwrite == false` users and the CLI's contract). `Codable`: `decodeIfPresent` with default `.off`, so pinned payloads stay valid.
- **`validateDuration`.** Called from `validateVideo` for every source and from the ffmpeg route. It uses `extractDuration x extractCount`, which stays correct, because scene mode keeps the legacy count (3.1). The experiment's count would have made the check wrong. Add one rule: scene mode does not relax it.
- **Export modes.** `.native`, `.sjs`, `.ffmpeg` all take the same `AVMutableComposition`, so extracts and pills work in all of them, with the existing limits (the pill does not apply to `.ffmpeg` per its doc comment: the marker list still does). Resumable stays native-only.
- **Platforms.** MosaicKit supports iOS 26 and macOS 26; OmniShotCutMLX needs macOS 27 (the experiment sets `.macOS("27.0")` and breaks the others). The detector must therefore be an optional product (`MosaicKitScenes`) registered like `MosaicKitWebP`; core declares `SceneDetector` and the configuration flag. On iOS, macCatalyst, macOS 26 and when the product is absent, a request reports `.unavailable`/`required` fails, never crashes. Resumable code already uses `#if compiler(>=6.4)` plus `#available(macOS 27, iOS 27, *)`: reuse that pattern.
- **Sandbox and offline.** Weights download (106 MB) on first use. A preview run must not start a download without the caller allowing it: expose `SceneDetector.isReady`, and let the app prepare the model ahead (a distinct status, not `analyzing`).
- **`previewSource` shape.** The scene branch sits between `validateVideo` and the legacy timestamps: keep it as a function `ShotPlan.make(shots:legacyCount:slot:minimum:) -> [(start, duration, shotIndex)]`, pure, with no AVFoundation and no MLX, tested in the normal suite (this is where the test matrix lives). `SceneSampling` stays only as the adapter around the detector.

## 6. Decisions to take (open questions)

1. **Count semantics.** Keep legacy `N` (recommended) or let N follow the number of shots up to a cap as the experiment did, as a second mode ("one extract per shot")? The second is closer to "I want to see every shot" but conflicts with `maximumPlaybackSpeed` and the target duration.
2. **Weights.** `sqrt(duration)` is a guess. Candidates: `log(1 + duration)`, or equal weights then duration only for the surplus. To decide with a few real films, judged by eye.
3. **Merge limit** of 5 s and the insets: need review on real content, since they decide how the preview feels.
4. **Failure policy.** `auto` (fall back and report) versus `required` (throw) as a two-case enum rather than a Bool, so `Codable` does not need to change later.
5. **Detection cost cap.** Skip or truncate detection above some duration or pixel count (for example 2 h at 4K)? A cap is cheap to add; a preview that takes 10 minutes before the first progress is not.
6. **Speech-aware cut points** (do not cut mid-word): out of scope, but it decides whether audio is acceptable. Consider a later `audioContinuity` option.
7. **Black or near-black shots**: drop them before allocation by default?
8. **Chapters** for `.ffmpeg` mode only: worth doing, or leave to the app via markers?
9. **Detector tuning**: what OmniShotCut does on dissolves, what threshold means "shot", and whether it exposes confidence (a confidence per cut would improve merging of weak cuts).
10. **Default on or off in Tessera's UI** (the library default is off, per the EXPERIMENT note).

## 7. Phasing

1. Core types: `sceneDetection` config (`off`/`auto`/`required`), `SceneDetector` protocol, `ShotPlan` pure planner and its tests, marker list in the result, result `sceneDetection` status, cache of shot lists by file identity. No MLX.
2. `MosaicKitScenes` product and OmniShotCut adapter; progress and cancellation; weights handling.
3. Shot pill; audio ramps; `{scenes}` template token; CLI flags.
4. Optional: dip/flash style; ffmpeg-route detection; chapters in `.ffmpeg` mode.

## 8. What was measured and what was assumed

- Measured [M]: ffmpeg `select='gt(scene,T)'` on 5 local clips (all drone/consumer, 50-106 s, 4K H.264/HEVC): 0 cuts at 0.15 and 0.3, so the common local clip is one shot. The remaining 8 clips were not scanned (the run was stopped because a 4K software decode took minutes). That is ffmpeg's frame-difference score, not OmniShotCut: it says nothing about OmniShotCut's accuracy.
- Computed [C]: the count and extract numbers in section 2 from `extractCount`, `calculateExtractParameters` and the experiment's `count(for:)`.
- Read in code: composition loop (`composeVideoSegments`: one video track, one audio track, `scaleTimeRange` per segment, optional `AVVideoComposition` and Core Animation overlay), `isEligible` and `key` of resumable export, `validateDuration`, the density table.
- Assumed [A]: everything marked [A]. Nothing was built or run with MLX, no composition probe was made (dip, ramps, chapters, resumable with an audio mix).
