# Making scene analysis predictable

> **Superseded in part by [REPORT.md](REPORT.md) (2026-12-06):** sized for an unknown cost. Measured 0.03 to 0.1 s per video second, so v1 keeps only a separate analysis phase, cache, typed fallbacks and a range-then-point ETA; checkpoints, thermal pause, throughput store and self-benchmark are dropped.


Status: research, 2026-12-06. Companion to `tessera-integration.md`. The detector is a black box: `cost per minute of video`, `progress`, `cancel`. Everything below is a design to be validated by the phase 0 spike; numeric targets are proposals to measure, not measurements.

Facts used: the experiment note says detection decodes every frame at the source rate, the run is hidden inside generation, and a shared detector actor serialises batches. Tessera already has `GenerationRunner` (run IDs, cancel), `RunPhase`, `JobPhase`, `PauseSnapshotPlan`, a queue, and an iOS background grant that is CPU-only (no background GPU on iPhone; MLX uses Metal).

## 1. Principle

A slow stage is tolerable when the user knows how long, can stop it, and loses nothing when it stops. So:

1. Pull detection out of generation into an analysis phase with its own progress, estimate, cancel and result.
2. Make it resumable (checkpoints) and cached (pay once per video).
3. Estimate from measurement, not from a constant, and say how sure we are.
4. Always have an honest fallback so a failed or skipped analysis never blocks the output.

## 2. Phase structure

For a run with `sceneMode != off`:

```
plan  ->  [confirm if costly]  ->  analyse (files needing it, cache hits skipped)  ->  generate (existing pipeline)
```

- **Plan** (instant): fingerprint each file (`SceneFingerprint`), look up the cache, split into `cached`, `to analyse`, `ineligible` (remote, ffmpeg-converted, unreadable). Read duration, fps, size and codec from the track metadata (VideoScanner already reads some). Compute the estimate (section 3).
- **Confirm**: shown only when the estimate's upper bound exceeds a threshold (proposal: 2 min) or the Mac is on battery or in Low Power Mode. Text: "Scene analysis for 14 videos: about 25 to 35 min (3 already analysed). [Analyse, then generate] [Generate without scenes] [Analyse only]". Below the threshold it just starts, with the phase visible.
- **Analyse**: a distinct stage in the progress UI ("Step 1 of 2: finding scenes, 4 of 14, about 22 min left"), then "Step 2 of 2: creating mosaics". The two fractions are never blended into one bar, because their units and error profiles differ; a combined bar would jump when the estimate is corrected.
- **Generate**: unchanged; reads the cache.

"Analyse only" is a first-class action (Library menu), which is also how overnight batches happen.

### 2.1 Batches and queues

- **Serialise analysis, one file at a time, GPU-exclusive.** Concurrency on one Apple-silicon GPU does not add throughput for a model-bound stage, makes the estimate noisy, and contends with Metal rendering. The experiment's shared actor already serialises; make it a documented design rule.
- **Analyse all first, then generate.** Reasons: one honest ETA for the long part; failures surface before any output is written; no GPU contention between detector and renderer; the user can leave after step 1 knowing step 2 is short and predictable. Cost: the first mosaic appears later. Mitigation: order by cache hits first (they generate immediately in the generate stage anyway), and offer "Skip remaining analysis" which sends the rest to even sampling. A hybrid (generate file 1 while analysing file 2) is a later option only if measured contention is small.
- **Queue:** at `startQueue`, take the union of files across all runnable jobs whose draft has scenes on, dedupe by fingerprint (the same video in three jobs is analysed once), analyse as one pre-phase, then run the jobs. Jobs added during the run get a mini analysis phase at their own start. The existing `runQueue` loop and its run-ID guards are unchanged; analysis is a stage inside the `RunPhase` (queue stays `queue` between items, never idle).
- **Order inside analysis:** shortest first gives the earliest visible progress and the best early throughput sample; the user's order is kept for generation. Keep this configurable in code, not UI.

## 3. Estimating

### 3.1 Model

Cost is frame-bound: `frames = duration x fps`. Per-frame cost has a decode part (depends on resolution, codec, hardware decoder availability) and a model part (probably constant per frame once the detector resizes input; to confirm in phase 0). So throughput is measured in **source frames per second**, per bucket:

```
bucket = (device class, detector key, resolution class {<=720, 1080, 1440, 2160+}, codec class {h264, hevc, prores, other}, fps class {<=30, 60, 120})
ETA = remainingFrames / throughput(bucket)
```

If the detector can stride (analyse at N fps rather than every frame), `frames` becomes `duration x min(fps, N)` and the whole estimate gets simpler and more stable (open question 1 in the integration doc; it is the single biggest lever on predictability).

### 3.2 Sources of throughput, in order of trust

1. **This session's live samples** (EWMA over completed chunks of the current file, section 3.3).
2. **Persisted per-device speed** (`ThroughputStore`, JSON in Application Support): per bucket, EWMA throughput, sample count, spread, last update, detector key. Updated at the end of each analysis, only from samples taken under nominal thermal state and with no other GPU job running (tagged, otherwise discarded). Keyed by device model so a synced setting or a migrated container doesn't lie.
3. **A prior** when the store has no bucket: a one-time self-benchmark when the model is installed ("Tuning speed: about 10 s", analysing a short bundled or synthetic clip at each resolution class) so the very first ETA is not blind. A shipped table by chip family is the fallback if the self-benchmark is too costly; it is only a prior and is shown with a wide range.

### 3.3 Calibrating on the first seconds

The black box only gives progress, so calibration uses progress ticks, not special API (a ranged API would be better, see section 6):

- Calibrating window: until `min(10 s wall time, 3% of frames)` has finished (the first tick after both). Until then show a range from the prior or the persisted value (for example "about 20 to 40 min") and the word "estimating".
- After calibration, the estimate is `remaining / EWMA(throughput)` blended with the prior with weight decaying to zero by about 10% progress (so a quiet intro or black frames at the start can't dominate). Throughput samples are per chunk (1 s of progress or 5 s of wall time, whichever is longer), median-filtered to drop one-off stalls (disk, App Nap).
- The estimate is recomputed per file and for the whole phase. Remaining-phase time = remaining frames of the current file at current throughput + queued files at their bucket throughput (persisted or scaled by the live ratio between live and persisted throughput for the same bucket). The live-to-persisted ratio is the most useful single quantity: it captures thermals, other apps and a slower disk in one number and applies to files in buckets not yet seen.

### 3.4 Estimate versus actual: presenting the error

Expected error shape: poor before calibration (resolution/codec priors can be off by 2x), good by 10% done (target: within about 15% for most files), with drift later from content (dense cuts may cost more if post-processing scales with shots; unknown) and thermal throttling (slows by tens of percent on sustained load).

Rules for display:
- **Range before calibration, point after.** "about 20 to 40 min" becomes "about 28 min left" once 10% is done. Do not show a precise countdown ("27:41"), which signals a precision we don't have.
- **Round coarsely:** nearest minute under 20 min, nearest 5 min above, "less than a minute" under 45 s. Always "about".
- **Update smoothly:** the displayed value changes at most every 5 s, never moves by less than the rounding unit, and never increases by more than a bounded step unless the underlying throughput really dropped (hysteresis). Decreases are free.
- **Say why when it grows:** if the revised estimate exceeds the earlier upper bound, show a one-line reason when known ("Mac is warm, slowing down", "this video is 4K"). If unknown: "Taking longer than expected". Offer the escape hatches in the same place (Pause, Skip this file, Cancel).
- **Be honest about the fallback of wrong:** a first-ever run says "First estimate; later runs will be more accurate".
- **Measure it:** record `estimateAtCalibration`, `actual`, bucket, thermal state per analysis in `ThroughputStore` (local, no telemetry). The CLI `--json` output exposes it, so the estimator's error can be reported across a corpus before the app ships. Acceptance for shipping the app: median absolute error after calibration under 20% and 90th percentile under 40% on the phase 0 matrix; otherwise widen the displayed range instead of hiding it.

## 4. Cancel, pause, resume, partial results

Required of the detector (ask the detector owner): cooperative cancellation with latency under about 2 s, and **chunked output**: analysis proceeds in windows (for example 60 s with a 1 to 2 s overlap) and emits boundaries and a coverage range per window. Chunking also gives uniform progress ticks for the estimator.

- **Cancel:** the tracked-task rules: one `SceneAnalysisRunner` run ID; cancel sets `cancelling`, awaits the unwind (no fire-and-forget), and writes the checkpoint before leaving. A cancelled file is an interruption, not a failure (as `JobPhase.cancelled`). "Cancel" in the analysis phase cancels the phase; "Skip this file" cancels one file (like `cancelFile`) and moves it to fallback.
- **Checkpoints:** after each chunk the partial `SceneAnalysis` (with `coverage`) is written to the cache under the same key, marked `partial`. Resume continues from the first uncovered chunk. The checkpoint is only valid for the same fingerprint and detector key.
- **Pause/resume:** `paused(reason)` is entered by the user, by thermal pressure (section 5), by app termination (flushed on `applicationWillTerminate` best effort), or by a battery rule. State survives relaunch because the cache holds the checkpoint; on launch the app offers "Resume scene analysis (6 of 14 done)", reusing the idea of the iOS restore prompt, not its machinery. Files stay in the library's `partial` state until resumed or cleared.
- **Partial results:** a partial analysis is not used for generation by default, since boundaries after the covered range are unknown. When the user presses "Use what's done" the covered range is used and the rest is sampled evenly, and the output's provenance line says so ("Scenes for the first 34:10 of 52:00; the rest sampled evenly"). Rare and explicit.
- **App Nap and sleep (macOS):** hold `ProcessInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled])` while analysing, and `endActivity` on every exit (paired with the phase, like the iOS grant should be, see PR 8 in `state-machines.md`). Display sleep is fine; system sleep pauses and resumes cleanly from the checkpoint. Window close or quit asks: "Scene analysis is running. Stop and keep progress?".

### 4.1 iOS (deferred) and background

On iOS the continued-processing grant gives CPU time only, and MLX runs on Metal, so analysis can't continue in the background (the same finding as mosaics, memory: iOS background probe). If it is ever done on iOS: foreground only, pause on background with a checkpoint, resume on return, with the existing snapshot UX; never claim background continuation. That is a reason to keep the first release macOS-only.

## 5. Thermal and power

- Poll `ProcessInfo.thermalState` between chunks (and observe `thermalStateDidChangeNotification`). `.fair`: continue, mark samples as throttled for the store. `.serious`: pause automatically at the next chunk boundary, state `paused(.thermal)`, message "Paused to let your Mac cool down. It will resume automatically." and resume at `.fair` or below, with a visible Resume now. `.critical`: pause and don't auto-resume without a user action.
- `isLowPowerModeEnabled` or running on battery (via IOKit power source): the confirm step appears for any analysis, with the default action "Wait until plugged in" for estimates above 10 min; user can override. Setting: "Don't analyse on battery" (default on for portables).
- Fans and noise: no throttling by the app beyond the above; the detector is GPU-bound so we don't cap threads.
- Persisted speed samples under throttling are tagged and not used as the baseline, or the next ETA would be pessimistic forever.

## 6. Fallback and failure

Modes (draft field `sceneMode`):
- `auto`: try; on any failure, skip or cancel, use even sampling for that file and say so.
- `require`: the file fails with the typed reason (CLI default for scripts that asked for it).

What the user sees, always specific:

| Cause | Message (result row and output provenance) |
|---|---|
| Model not installed / download failed | "Scene detection isn't installed. Used even sampling. [Install]" |
| Offline and model missing (store build) | same, plus "needs a one-time download" |
| Remote URL or ffmpeg-converted source | "Scenes are only found in local files the Mac can read directly. Used even sampling." |
| Decode error, corrupt file | "Couldn't read this video's frames for scene detection. Used even sampling." |
| Out of memory / detector error | "Scene detection failed (reason). Used even sampling." |
| User skipped or cancelled | "Scene detection skipped. Used even sampling." |
| Thermal or battery stop, user chose to continue without | "Scene detection stopped early. Used even sampling." |
| Detection finished with 0 or 1 shot | not a failure: "No cuts found (1 scene). Even sampling is equivalent." |

Rules: never silently fall back (the experiment logs and moves on; that changes). The result record stores `sceneSource: .detected(count) | .fallback(reason) | .off`, shown in the inspector and written into output metadata where the format allows. Failures go through the typed errors and the per-run failure log, not only `statusMessage`. A fallback is a warning, not a failed file, so a batch with some fallbacks still counts as complete; the summary lists them ("3 of 14 used even sampling"). One failure never stops the batch.

## 7. Data flow and ownership

- `SceneAnalysisRunner` (MPGenCore) owns tasks and run IDs; it is the only writer of `SceneAnalysisPhase`. The app's `AppState` holds the phase value and reads derived properties, as with `RunPhase`.
- `SceneAnalysisPhase` reducer is pure: events `plan`, `confirm`, `fileStarted`, `progress(fraction, throughputSample)`, `fileFinished`, `fileFailed`, `thermal(state)`, `userPause`, `userResume`, `skipFile`, `cancel`, `finished`. A rejected event returns false and leaves the state, like `RunPhase`.
- Estimator is a separate pure type (`ETAEstimator`) fed by the reducer's samples, so it can be replayed on recorded traces.
- The detector is behind the `SceneDetector` protocol, so tests use a fake with scripted progress, stalls, failures and slowdowns.

## 8. What would change these designs

- If the detector can stride or process ranges cheaply: estimates tighten, chunk checkpoints come almost free, and the confirm threshold can be raised.
- If throughput on typical content is many times real time (for example 10x or better for 1080p), the confirm step and most of the pause machinery can be demoted to "show a progress bar"; keep the cache and the typed fallbacks regardless.
- If it is near real time on long files, scene detection should be limited to an explicit "Analyse" action in the Library and not offered in Easy templates.

## 9. Implementation checklist (in order)

1. Phase 0: measure throughput matrix, memory, cancel latency, chunk accuracy, stride support. Decide thresholds.
2. MosaicKit: protocol with chunked progress and checkpoints; precomputed-only consumption.
3. MPGenCore: reducer, estimator, store, runner, planner, cache; tests with the fake detector and recorded traces.
4. CLI: `scenes analyse --json` first, run it over a corpus, produce an estimate-error report, tune the estimator and thresholds.
5. macOS app UI: confirm sheet, two-step progress, pause/resume, thermal and battery messages, fallback provenance.
6. Re-measure estimate error on the app path before enabling for users.
