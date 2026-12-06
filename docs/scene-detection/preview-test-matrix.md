# Scene detection for previews: test matrix

> **Superseded in part by [REPORT.md](REPORT.md) (2026-12-06):** add a bins test for S > N and drop the 'extend previous shot' cases; see IMPLEMENTATION-PLAN.md.


Pure planner tests (`ShotPlan`, normal `swift test`, no MLX, no media): rows P. Composition tests need a synthetic clip made with ffmpeg or AVAssetWriter (colour bars with a burned frame counter, hard cuts at known times): rows C. Detector tests (`xcodebuild test`, macOS 27 runner, MLX): rows D. Do not commit media or local paths; build fixtures in the test.

| Id | Layer | Input | Expected |
|---|---|---|---|
| P1 | plan | 0 shots | legacy extracts, status `.noCuts` |
| P2 | plan | 1 shot covering the file | same extracts as legacy (compare arrays) |
| P3 | plan | 5 shots, N = 34 | every shot has at least 1 extract, total output within 10 % of T, order is temporal |
| P4 | plan | 300 shots, N = 42 | 42 distinct shots, one per bin, longest in bin, no speed change |
| P5 | plan | 1 shot of 40 min + 30 shots of 2 s | all 31 present (N large enough) or bins rule (N small); the long shot's extracts at most 5 s contiguous |
| P6 | plan | shots shorter than 0.4 s between two normal shots | merged, none dropped silently, partition covers the file |
| P7 | plan | gaps/transitions between shots | partition without gaps |
| P8 | plan | shot shorter than the slot | played whole minus inset; leftover goes to other shots |
| P9 | plan | `minimumExtractDuration` set, `maximumPlaybackSpeed` nil | speed identical to legacy; extracts at least the minimum |
| P10 | plan | determinism | same input gives the same output (tie-breaks) |
| P11 | plan | extract never crosses a shot boundary (property test over random partitions) | start >= shot.start + inset, end <= shot.end - inset |
| P12 | plan | total of extract durations <= T x 1.1 and >= T x 0.9 when the shots can absorb it | holds |
| P13 | plan | source shorter than 5 s | detection not requested |
| P14 | config | Codable round trip, old payload without `sceneDetection` | decodes to `.off`; `hash` differs when on |
| P15 | config | `{scenes}` token in filename and directory templates | resolves; default name unchanged |
| C1 | compose | synthetic 20 s clip, hard cuts every 2 s, 10 extracts | each extract's frame counter lies inside one shot; markers list matches the composition's segments (output start/duration) |
| C2 | compose | pill on | one cue per shot, text has shot number; none for the second extract of a shot |
| C3 | compose | audio on, ramps | no sample discontinuity above a threshold at boundaries; duration unchanged |
| C4 | compose | identity geometry, pill off | video composition is still `nil` (no cost when nothing is drawn) |
| R1 | resumable | native, speed 1, scene plan | eligible; key stable between two runs with the cached shot list |
| R2 | resumable | cache removed, detector output differs | different key; no stale checkpoint reused; old one swept by age |
| R3 | resumable | pill on, interrupt and resume | output has pills and expected duration (`checkDuration`) |
| R4 | resumable | audio ramps on, interrupt and resume | resumes, or the code excludes it in `isEligible` |
| R5 | resumable | dip style (phase 2) | decide: probe first |
| E1 | export | native, sjs, ffmpeg with the same plan | same durations within a frame, markers identical |
| E2 | export | passthrough preset with scene plan | works (cuts only); pill and dip not applied (documented) |
| D1 | detector | clip with no cut | one shot (or none) and the legacy path |
| D2 | detector | synthetic hard cuts at known times | recall and precision within 3 frames |
| D3 | detector | dissolves of 0.5 s, 2 s | classified as transition or soft cut; no extract in the blend beyond the inset (count frames that mix) |
| D4 | detector | black leader, black between chapters | black shot flagged by the luma probe |
| D5 | detector | portrait (rotated) and HDR/HLG clips | same cuts as the SDR landscape version of the same content |
| D6 | detector | VFR clip | cut times correct to 1 frame |
| D7 | detector | 2 h 4K file | time to complete, memory; progress reported; cancel returns in under 2 s |
| D8 | detector | two files concurrently | serialised, no deadlock, cancel of one does not cancel the other |
| D9 | detector | cache | second detection of the same file returns without running MLX; modified file invalidates |
| D10 | detector | no network, no weights | `.unavailable`, preview still produced (auto), error (required) |
| X1 | platform | iOS 26, macCatalyst, macOS 26 build of core | builds without OmniShotCutMLX; requesting scenes gives `.unavailable` |
| X2 | platform | ffmpeg-route source (MKV) | unavailable in v1, legacy extraction |
