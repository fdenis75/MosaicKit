# MosaicKit — Implementation Plan (simplification + issue fixes)

Status: **proposed, 2026-09-26**. Maintainer decisions are recorded in
[CODEBASE_KNOWLEDGE.md §6.4](CODEBASE_KNOWLEDGE.md#64-maintainer-decisions-2026-09-26). Issue IDs
(`I-n`) refer to the verified issue register in
[CODEBASE_KNOWLEDGE.md §4.2](CODEBASE_KNOWLEDGE.md#42-verified-issue-register).

The [quality plan](QUALITY_PLAN.md) tracks the proposed cleanup, DocC and style checks for 2.1.1 onward.

The plan runs in five waves:

1. **Safety net:** a benchmark and the tests that are missing today.
2. **Simplification** with no behavior change.
3. **High-severity fixes.**
4. **Medium and low fixes.**
5. **Platform and performance work** that is blocked on measurements.

Simplification comes first because it turns several fixes (I-1, I-10, I-20, the preview
watchdogs) into single-place changes.

---

## 1. Rules for every PR in this plan

- **Scope and reading:** one PR per row below, and nothing else in it. Before starting, read the
  knowledge-base sections listed in `CLAUDE.md`, "Start here".
- **Citations:** cite the `I-n` IDs or simplification IDs (`S-n`, §3) in the branch, commit and
  PR.
- **Knowledge base, same PR:**
  - update the §4.2 status and §6.1 roadmap;
  - update the affected Part 2/3 sections and §5.2/§5.6;
  - run `python3 codebase-analysis-docs/assets/doc_check.py`.
- **CI:** it must be green on both platforms (macOS and the iOS Simulator). New tests must
  compile on iOS and keep the suite fast: about 40 s on macOS and about 4 min on iOS today.
- **Performance gate (tagged ⚡ below):** any PR that touches the mosaic or animation pipeline, or
  batch scheduling, needs a before/after run of the benchmark from P-1 on the maintainer's
  machine. A throughput regression beyond noise blocks the merge. This is the lesson from 1.7.0,
  whose bounded source was reverted for being 30–45 % slower.
- **Output-location changes (tagged 📁):** these change where outputs land or what they're called
  (rules card #3–#4). Each gets a **"Behavior changes"** line in the README "Unreleased" section.
- **No test weakening:** never skip or loosen an existing test to get green. One recorded exception: the six end-to-end animated-export tests run nightly instead of on push and pull_request (A-33); they still run, and on every local run.

## 2. Wave 1 — Safety net

| ID | PR | Contents | Why first |
|---|---|---|---|
| P-1 | **Opt-in throughput benchmark** | A `BenchmarkTests` suite enabled only when `MOSAICKIT_BENCHMARK=1` and `MOSAICKIT_LOCALFOLDER=/path/to/videos` are set (the `.enabled(if:)` trait). It runs the mosaic batch at 2–3 fixed configs (for example 5120 px `.m` and 10000 px `.xs`, `custom` layout, HEIF) with concurrency 1 and N. It prints median and per-run wall time, source-seconds/s, input MB/s, output MB and process peak RSS, plus animated-export runs (`.gif`, `.webp`); see decision A-6. No assertions; results go into the PR description. | Every ⚡ PR needs a baseline. The maintainer records the baseline on `main` once. |
| P-2 | **Missing test coverage** | (a) An 8-bit **rotated** fixture: a few seconds of portrait video with a 90° `preferredTransform`, under 1 MB, generated with ffmpeg. It gets a failing-today test that the mosaic cells keep a portrait aspect ratio; mark it `withKnownIssue` until I-1 lands. (b) A tiny **preview end-to-end smoke test**: native export of a short composition from the fixture, run in CI with lifecycle monitoring and retry disabled. Today no preview export runs in CI (rules card #14). (c) **Decode-old-payload tests**: a JSON `MosaicConfiguration` and `PreviewConfiguration` from 1.7.0, pinned as fixtures. | P-2b protects S-4. P-2a proves I-1. P-2c protects S-5 and I-24. |

## 3. Wave 2 — Simplification (no behavior change)

| ID | PR | Contents | Gate | Size |
|---|---|---|---|---|
| S-1 | **Remove unused internal code** (I-25 internal part) | Removals: `MosaicFrameSource.swift` + `makeFrameSource`; the unused private helpers in `MetalMosaicGenerator` (`extractFramesWithVideoToolbox`, its `calculateExtractionTimes`, `formatTimestamp`, `calculateAspectRatio`) and its commented-out blocks; `ThumbnailProcessor.drawMetadata`/`createDeepCopy`/`drawTimestampText`/`formatBitrate`; `LayoutProcessor.getMainScreenSize`/`adjustPortraitLayout`/`adjustLandscapeLayout`; `prioritizeVideos`, `getDuration`, `formatMetadata`; the no-op `catch { throw error }` blocks. Also **I-23**: drop the unused `swift-log` dependency and unify the OSLog subsystem on `com.mosaicKit`. | CI | ~450 lines |
| S-2 | **One mosaic composition path** ⚡ | Extract `composeMosaic(video:config:forIphone:progress:) -> (CGImage, MosaicLayout)`, shared by `generate()` and `generateMosaicImage()`; today about 110 duplicated lines. Extract `exportAnimation(video:asset:layout:config:referenceDate:)`, used by the three animated-export sites. Keep the progress values, statuses and `referenceDate` handling identical. | CI + benchmark | ~150 lines |
| S-3 | **One batch runner per coordinator** ⚡ (+ **I-15**) | Replace the four sliding-window `TaskGroup` loops with one helper. It keeps the `.queued` events, the `batchEpoch` checks before dequeuing and after each completion, the result order and the concurrency formula. `generateMosaicsForFiles` becomes "inspect inside the task, then the same runner". Key mosaic tracked tasks and progress handlers per attempt, as the preview coordinator already does (I-15). | CI + benchmark (batch) | ~250 lines |
| S-4 | **One export watchdog for previews** | A shared `ExportWatchdog` built on a `DispatchSourceTimer` on a dedicated queue, the same approach as #34's ffmpeg fix, plus one outcome mapper (stalled / cancelled / failed / missing output). Used by the native, SJS and passthrough exports. It removes the last cooperative-pool dependency in cancellation (the I-16 follow-up). It must also root-cause **I-26** (the native export stalled once in CI; read the smoke test's progress trail). | CI incl. P-2b | ~100 lines |
| S-5 | **Config models: delegate, don't duplicate** (+ **I-24**, **I-13** docs) | The secondary and deprecated `init`s call the designated `init`. Defaults move to single `static let` constants (`"1080p"` currently appears 3 times; the stale "defaults to 4K" comment goes). Every key added after 1.0 uses `decodeIfPresent ?? default`; the P-2c 1.3.2 test (pre-`gifFps`) must then pass without `withKnownIssue`. Align the README and comments with the **1080p** default (decision D3). | CI incl. P-2c | ~80 lines |
| S-6 | **Deprecate unused public API** (decision D1) | Mark `@available(*, deprecated, message:)`, with removal in the next major version: `ThumbnailProcessor.generateMosaic`, `extractThumbnails`, `extractFramesStream`, `extractThumbnailsUI`, the legacy `createMetadataHeader(metadata:)`; `MetalImageProcessor.generateMosaic` (array path); `generateallcombinations`; `GenerationJobController` (I-14 → won't fix, deprecated); `drawMosaicASCIIArt`; `FFmpegEncodingOptions.forPreview`; the unused `PreviewGeneratorCoordinator` getters. Update the DocC `Architecture.md`, which still shows the array path. | CI | 0 lines now, ~550 at 2.0 |
| S-7 | *(opportunistic)* **Signposts and sampling** ⚡ | Keep signpost intervals only on stage-level functions and drop the redundant `emitEvent` calls (in 76 functions). Share the 20/60/20 sampling distribution between `ThumbnailProcessor` and the preview generator, keeping the preview's duration rules (rules card #9). | CI + benchmark | ~150 lines |

## 4. Wave 3 — High-severity fixes

| ID | PR | Contents | Gate |
|---|---|---|---|
| F-1 | **I-1 Rotated sources** ⚡ | Apply `preferredTransform` to `naturalSize` in `VideoMetadataExtractor` (use the absolute transformed size, as `buildVideoComposition` does). Cell aspect then matches the rotated frames. The header "Resolution" now shows display dimensions: note it in the changelog. The P-2a test must pass without `withKnownIssue`. | CI + benchmark |
| F-2 | **I-2 + I-3 ffmpeg arguments** | Aspect-preserving scale: `force_original_aspect_ratio=decrease:force_divisible_by=2`, with W/H swapped for portrait. Drop the forced `-r 30` and keep the source rate. Use `yuv420p10le` for libx265 and keep `p010le` only for VideoToolbox; this resolves Q13 without needing a 10-bit build. Add unit tests on the generated argument arrays for 16:9, 21:9 and portrait sources (macOS only). | CI |

## 5. Wave 4 — Medium and low fixes

| ID | PR | Contents | Gate |
|---|---|---|---|
| F-3 | **I-12 + I-11 deterministic names** 📁 | Remove the run timestamp from the default preview file name and offer it as an opt-in `{time}` token (D2). `{aspectRatio}` renders as `16-9` (D5). Add tests: the same config and input give the same name, and skip-if-exists now matches. | CI |
| F-4 | **I-4 Destination-aware publication** 📁 | `OutputTransaction` picks a strategy from `URLResourceValues.volumeIsLocal` (D6). **Local:** atomic no-clobber `renamex_np(…, RENAME_EXCL)`, falling back to the current path on `ENOTSUP`. **Remote (SMB/NFS):** stage in the local temp directory, copy under a hidden temporary name on the destination, then rename; non-atomic is acceptable. **Always:** delete the placeholder when the rename fails, and treat zero-byte outputs as "not done" in skip-if-exists. The strategy is injectable, so tests can force "remote". iCloud stays out of scope until Q14 is measured. Includes a manual SMB checklist in the PR. | CI + manual SMB run |
| F-5 | **I-20 Streaming animated export** ⚡ | `AnimatedGifGenerator` accepts an async sequence of frames. ImageIO frames are added to the `CGImageDestination` as they arrive; WebP frames go through the encoder's incremental `addImage`. `extractFramesForGif` yields frames instead of returning `[CGImage]`. Peak memory stops scaling with frame count × resolution. Record peak memory in the benchmark. | CI + benchmark |
| F-6 | **I-22 Fail fast on undecodable sources** | During inspection, read the video format description (codec, profile/bit depth). On iOS, H.264 High 10 fails with a new, clear `VideoError` before any extraction. The message names the codec and suggests re-encoding. Covered by a synthetic unit test on the detection function. | CI |
| F-7 | **I-8 + I-9 Layout options** | Deprecate `.dynamic` (D4): it still decodes, because persisted raw values must stay, and it is laid out as `custom`, with a one-time log warning. Fix `.auto` so it uses pixels consistently and floors the count at 4. | CI |
| F-8 | **Low-severity bundle** | I-5/I-6/I-7: one quality → preset resolver using ranges, shared by the exporters and `PreviewExportDescription`, with `renderSize` always passed to the writer. I-10: render `.colorPalette` swatches (done once S-2 exists). I-17: discovery reports per-file failures instead of failing the scan. I-18: validate the ColorDNA height and log overlay failures. I-19: steer docs and examples to `VideoInput(from:)`. | CI (⚡ for I-10) |

## 6. Wave 5 — Blocked on measurements (plan later)

| Item | Blocked on | Notes |
|---|---|---|
| Resumable preview export (OS 27, §4.9) | Q16; S-4 (shared watchdog) | Opt-in, with a stable per-job temp directory. |
| iCloud destinations (F-4 follow-up) | Q14 | Implemented in 2.5.0 (`.coordinated`, `NSFileCoordinator`) ahead of the measurement; **unmeasured**. **Opt-in since 2.5.1 (I-83):** `coordinatedPublication`, default `false`; without it an iCloud folder is published as in 2.4. Run the manual protocol (knowledge base §F12, with the option on) before relying on it or making it the default. |
| AVIF output | Q17 | New `OutputFormat` / `AnimatedFormat` cases behind availability checks. |
| Throughput exploration: zero-copy CVPixelBuffer → Metal, encoding off the generator actor, VideoToolbox constant quality for SJS | Q11 (Instruments) | Each is ⚡, one experiment per PR, compared against the P-1 baseline. |

## 7. Order and dependencies

```mermaid
flowchart LR
  P1[P-1 benchmark] --> S2 & S3 & S7 & F1 & F5
  P2[P-2 tests] --> S4 & S5 & F1
  S1[S-1 dead code] --> S2
  S2[S-2 compose path] --> F1[F-1 rotation]
  S2 --> F5[F-5 streaming anim]
  S2 --> F8[F-8 incl. I-10]
  S3[S-3 batch runner]
  S4[S-4 watchdog] --> W5[Wave 5 resumable]
  S5[S-5 config] --> F3[F-3 names]
  S6[S-6 deprecations]
  F2[F-2 ffmpeg args]
  F4[F-4 publication]
  F6[F-6 fail fast]
  F7[F-7 layouts]
```

**Suggested sequence:**

1. P-1, P-2, S-1: can run in parallel.
2. S-2, then F-1.
3. F-2: independent; can go early because it is High severity and small.
4. S-3, S-4, S-5, S-6.
5. F-3, F-4, F-5, F-6, F-7, F-8.

**Releases:**

- **1.8.0** after waves 1–3: deprecations; F-1 and F-2 fixes. **Released 2026-10-13.** One small source-level break shipped and is documented as a behavior change: `MosaicGeneratorCoordinator.activeTasks` became read-only in S-3 (accepted by the maintainer).
- **1.9.0**: planned for after wave 4 with the 📁 naming and publication changes. It **ships early (2026-10-14) with F-3, F-6 and F-7 only** (F-3 is the 📁 naming change, called out in the changelog); F-4 (publication), F-5 and F-8 move to a later release.
- **1.9.1** (2026-10-14): patch with F-8a and F-8b (I-5, I-6, I-7, I-18, I-19); F-8c and F-8d, F-4 and F-5 are still open.
- **1.10.0** (2026-10-15): F-8c and F-8d (I-10, I-17) plus the faster CI; additive API only. F-4 and F-5 are still open.
- **1.11.0** (2026-10-15): the fixed-grid layout (G-1 to G-6, `LayoutType.fixedGrid`); additive API plus one source break (the new enum case in exhaustive `switch`es). G-7, F-4 and F-5 are still open.
- **1.12.0** (2026-10-16): the uneven-tiles layout (U-1 to U-3, `LayoutType.uneven`); additive API plus one source break (the new enum case in exhaustive `switch`es). U-4, U-5, G-7, F-4 and F-5 are still open.
- **1.13.0** (2026-10-18): header option `HeaderConfig.filePathShowsFileNameOnly` and monotonic `.creatingMosaic` progress (I-28, I-29, #81); additive API, no source break.
- **1.14.0** (2026-10-24): public thumbnail extraction on `MetalMosaicGenerator` (`extractThumbnails`, `extractThumbnailImages`, `exportThumbnails`, `ThumbnailExtractionOptions`; #83); additive API, no output-naming change.
- **1.15.0** (2026-10-25): remote download links as sources (I-30, #85): MIME override for extensionless remote URLs, `VideoInput.outputBaseName`, `validateOutputLocation(for:)`, remote file size; 📁 names change only for extensionless remote URLs.
- **1.15.1** (2026-11-02): test-only patch (#88): all test file/folder/ffmpeg inputs read through `TestEnvironment` (`MOSAICKIT_LOCALVIDEO1…4`, `LOCALFOLDER`, `LOCALPLAYLIST`, `OUTPUTFOLDER`, `FFMPEG_PATH`); no library change.
- **1.15.2** (2026-11-07): sandboxed output when the output directory doesn't exist yet (I-31, #91), plus the #88 test clean-up (#90); no API change.
- **1.16.0** (2026-11-16): remote read metering (`RemoteReadLedger`, `RemoteSourceInfo`; #92, notes #93); additive API.
- **1.16.1** (2026-11-16): iOS build fix for the remote read metering (#94).
- **1.16.2** (2026-11-21): `.ffmpeg` export no longer hangs when run from a terminal (I-32, #95).
- **1.17.0** (2026-11-21): opt-in low-data reads, `MosaicConfiguration.reduceSourceReads` (R-1, I-33, #96), and `MosaicConfiguration.minimal()`; additive API, no output name change.
- **1.18.0** (2026-11-25): MPEG-TS sources without a known extension: container sniffing and a clear `VideoError.unsupportedCodec` for HEVC/AV1/MPEG-4 Part 2 in TS (T-1, I-38, #98); no API or config change, no output name change.
- **1.19.0** (2026-11-25): opt-in ffmpeg remux of HEVC/AV1/MPEG-4 Part 2 transport streams on macOS, `TransportStreamRemuxer` (T-2, I-38, #99); additive API, no output name change.
- **2.0.0** (2026-11-28, PR #101): major release. Opt-in macOS `FFmpegFallback` (native / remuxed / ffmpeg routes) replaces `TransportStreamRemuxer` (T-3, I-38); everything deprecated in S-6 is removed, including `GenerationJobController`, and `LayoutType.dynamic` (S-8). Source breaks; 📁 output paths change once only for configs that used `.dynamic`. See `MIGRATING-TO-2.0.md`. Layout and header issues I-39 to I-43 are planned after it.
- **2.0.1** (2026-11-28): `classic`, `custom` and `auto` layouts made coherent (L-1; I-39, I-40, I-41): counts never drop with duration, density or width, cells are at least 50 px, `auto` honors width and density; `LayoutType.iphone` deprecated (I-42). No API removed, no output name change; mosaics and animations look different. No benchmark run. See `MIGRATING-TO-2.0.1.md`.
- **2.0.2** (2026-11-30): frame labels sized from their thumbnail and drawn in the corner their position names.
- **2.0.3** (2026-12-01): mesh-gradient movie-color background, movie colors on by default (I-47, I-48), `postID` removed (source-breaking, #105); ffmpeg cache limit and expiry (I-44, I-49, #106). `MIGRATING-TO-2.0.3.md`.
- **2.0.4** (2026-12-01): `.auto` fills the screen with a letterboxed grid of readable frames (L-2, I-50); no API change; `.auto` output names carry the screen size. No benchmark run. See `MIGRATING-TO-2.0.4.md`.
- **2.0.5** (2026-12-01): default width 2000 px everywhere; default file name `<name>_mosaic_<batch timestamp>`; `.auto` hash without width and aspect (📁); a pushed version tag publishes the release (`release.yml`).
- **2.0.6** (2026-12-02): default preview file name `<name>_preview_<batch timestamp>`, as for mosaics (📁; reverses I-12 for the default name).
- **2.0.7** (2026-12-03): `.auto` rows follow the real cell width and the base frame width comes from the screen (L-3, I-51); no API change. See `MIGRATING-TO-2.0.7.md`.
- **2.0.8** (2026-12-03): new `AspectRatio.standardVertical` (3:4). See `MIGRATING-TO-2.0.8.md`.
- **2.0.9** (2026-12-04, PR #118): `.auto` counts from width, density and duration (I-52); `.classic` the same, `.custom` back to the 1.19 grids (I-53); automatic spacing by default (I-54). See `MIGRATING-TO-2.0.9.md`.
- **2.0.10** (2026-12-05): `MosaicKitWebP` moved from `webp.swift`/`libwebp-ios` to `libwebp-Xcode` 1.6.0; still WebP color swap fixed (I-55). Release encode speed unchanged; Debug much slower. See `MIGRATING-TO-2.0.10.md`.

## 8. Tracking

Every PR updates its row here (status) and the matching §4.2 / §6.1 entries in
`CODEBASE_KNOWLEDGE.md`.

| ID | Status | PR |
|---|---|---|
| P-1 | done; baseline recorded 2026-09-30 (§8.1) | #39 |
| P-2 | done (found I-26) | #40 |
| S-1 | done | #38. The [quality plan](QUALITY_PLAN.md) follows up on I-25 with unused private helpers and a Metal kernel. |
| S-2 | done; benchmark gate passed (§8.1) | #41 |
| S-3 | done; A/B/A benchmark gate passed (§8.1) | #42 |
| S-4 | done; I-26 still open (see A-26) | #43 |
| S-5 | done | #45 |
| S-6 | done | #48 |
| S-7 | optional | |
| Resumable preview export (§4.9) | released in 2.0.11 (I-56, I-57); real-device resume unverified | |
| F-1 | done; A/B/A benchmark gate passed (§8.1) | #50 |
| F-2 | done (I-2, I-3; Q13 answered; found and fixed I-27) | #49 |
| F-3 | done (I-11, I-12) | #54 |
| F-4 | done in code (2.5.0; I-4, D6): `OutputStrategy`; **gate pending: the manual SMB run (and the iCloud one) is not done**, see O-5 and the F12 protocol in the knowledge base. Since 2.5.1 (I-83) the iCloud strategy is opt-in (`coordinatedPublication`, default `false`) | PR pending |
| F-5 | planned | |
| F-6 | done (I-22) | #56 |
| F-7 | done (I-8, I-9) | #55 |
| F-8 | in progress, split into small PRs: **F-8a done** (I-18, I-19; #59), **F-8b done** (I-5/6/7; #60), **F-8c done** (I-17; #63), **F-8d done** (I-10, ⚡ gate passed, §8.1; #64). F-8 is complete | #59, #60, #63, #64 |
| G-0 | fixed grid: spec and decisions | done (#66; all of O1-O18 agreed 2026-10-15) | #66 |
| G-1 | fixed grid: model, validation, hash | done | #68 |
| G-2 | fixed grid: `.adaptCanvas` layout ⚡ | done; A/B/A gate in §8.1 | #69 |
| G-3 | fixed grid: sampling, header cap, overlays ⚡ | done; A/B/A gate in §8.1; the header-height helper moved to G-4 | #70 |
| G-4 | fixed grid: letterbox and stretch | done (CI only; the header-height helper `metadataHeaderHeight` landed here) | #71 |
| G-5 | fixed grid: crop ⚡ | done; A/B/A gate in §8.1 | #72 |
| G-6 | fixed grid: docs and examples | done (CI only; README, DocC, `Examples/FixedGridPreviewExample.swift`, MIGRATING-TO-1.11.md) | |
| G-7 | fixed grid: saliency-aware crop (optional) | planned | |
| U-0 | uneven tiles: spec and decisions | done (#67; all of Q-U1…Q-U11 agreed 2026-10-15; release train moves to 1.12.0 because 1.11.0 shipped the fixed grid) | #67 |
| U-1 | uneven tiles: packer core (internal) | done (CI only) | #77 |
| U-2 | uneven tiles: `LayoutType.uneven`, spans capped at 2 | done (CI only) | #78 |
| U-3 | uneven tiles: per-size frame extraction ⚡ | done; A/B/A gate in §8.1 | |
| U-4 | uneven tiles: options (optional) | planned | |
| U-5 | uneven tiles: hero emphasis and fallback variant (optional) | planned | |
| R-1 | low-data reads: `reduceSourceReads` (range loader + keyframe snapping), I-33 ⚡ | done (#96, released in 1.17.0); A/B/A gate passed 2026-11-21 (flag off: every median within ±4 % of the closer `main` run; §8.1); byte measurements in KB §F2 | |
| T-1 | MPEG-TS sources: container sniffing + clear unsupported-codec error, I-38 | done (#98, released in 1.18.0); no hot-path change: sources with a known extension do no extra I/O | |
| T-2 | MPEG-TS: opt-in ffmpeg remux for HEVC/AV1 TS (`TransportStreamRemuxer`, macOS), I-38 | done (#99, released in 1.19.0); no hot-path change: only TS sources are probed | |
| T-3 | opt-in macOS `FFmpegFallback` replaces `TransportStreamRemuxer`, I-38 | done, 2.0.0 (PR #101); with the fallback off, sources open as in 1.19.0; mosaic and animation A/B/A within noise (see PR #101) | |
| S-8 | remove the S-6 deprecated API and `LayoutType.dynamic` | done, 2.0.0 (PR #101); removes unused code paths; mosaic and animation A/B/A within noise (see PR #101) | |
| L-1 | layout issues I-39, I-40, I-41; deprecate `.iphone` (I-42) | done, 2.0.1 (branch `claude/i-39-layout-fixes`); tests `LayoutCoherenceTests`; no benchmark run: frame counts change by design (`custom` median 1.15×), per-frame pipeline unchanged | |
| L-2 | screen-sized `auto` layout, I-50 | done, 2.0.4 (branch `feat/auto-screen-grid`); tests `AutoLayoutTests`; no benchmark run: only `.auto` frame counts change | |
| L-3 | `.auto` rows from real cell width, screen-based base width, I-51 | done, 2.0.7 (branch `fix/auto-grid-cells`, PR #115); tests `AutoLayoutTests`, `AutoScreenSimulationTests`; no benchmark run: only `.auto` frame counts change | |
| L-4 | `.auto` counts from width, density and duration; centered grid, I-52 | done, 2.0.9 (PR #118); tests `AutoLayoutTests`; visual comparison by the maintainer; no benchmark run: only `.auto` counts change | |
| L-5 | `.classic` counts; `.custom` 1.19 grids fitted to the aspect, I-53 | done, 2.0.9 (PR #118); tests `ClassicCustomTests`; visual comparison by the maintainer; no benchmark run: only layout geometry and counts change | |
| L-6 | automatic spacing, I-54 | done, 2.0.9 (PR #118); `.fixedGrid`/`.uneven` not covered; tests `ClassicCustomTests` | |
| H-1 | header bitrate unit, I-43 | planned after 2.0 | |
| SC-1 | scene-aware mosaics and previews, core only (`Sources/Scenes/`, plan `docs/superpowers/plans/2026-12-06-scene-aware-mosaics-previews.md`), I-58 to I-61 ⚡ | tasks 1 to 10 on branch `feature/scene-aware-2.1` for 2.1.0; scenes-off A/B/A gate in §8.1; not tagged or released | |
| SC-2 | scene sidecar and cache-only lookup (`SceneSidecar`, `SceneAnalyzer.cachedAnalysis`) | task 11 on the same branch | |
| SC-3 | detectors (classical P2a, Core ML P2b), MPGenCore and CLI (P3), apps (P4, P5), polish (P6) | planned, each its own plan | |
| O-1 | 📁 reliable outputs 2.3.0, phase 1a: one path resolver `OutputPathResolver` for mosaic, preview, animation and thumbnails; absolute folder template honored (I-63), format extension appended (I-64), preview `{name}` honors `fullPathInName` (I-65), `{date}`/`{time}` read the run date and `{time}` joins the preview folder tokens (I-66), `..` and 255-byte names reported (I-71) | done on the branch (commits `6ab35d7`, `98eed19`), unreleased; tests `OutputPathCharacterizationTests`, `OutputPathCorrectionTests`; README "Behavior change" and `MIGRATING-TO-2.3.0.md`; no benchmark run: the frame, composition and encode pipeline is unchanged; the new costs are per-video pre-decode checks (a `stat`, plus a directory listing for `.skip`/`.fail` with default names) and one name-only plan per batch | |
| O-2 | reliable outputs 2.3.0, phase 1b: `ExistingOutputPolicy` (skip default, overwrite, uniqueSuffix, fail), `overwrite` kept as derived persisted key, resume by name pattern, zero-byte files count as absent (I-4 partly), `OutputTransaction` publication modes, thumbnail policy (I-69), `OutputNaming.isGeneratedOutput` (I-70), I-67 | done on the branch (commits `bc77cfa`, `6275a2f`, `0288569`), unreleased; tests `ExistingOutputPolicyTests`; found in review and fixed: I-72 (a lost `.uniqueSuffix` race gave `name_2_2`); no benchmark run: the frame, composition and encode pipeline is unchanged; the new costs are per-video pre-decode checks (a `stat`, plus a directory listing for `.skip`/`.fail` with default names) and one name-only plan per batch | |
| O-3 | reliable outputs 2.3.0, phase 1c: `planOutputs(for:)` and `OutputPlan` on both configs, `OutputDisposition` on results, `MosaicError.outputCollision` in both coordinators, `generateReportingOutcome` (I-68) | done on the branch (same commits), unreleased; tests `OutputPlanTests`; destination-aware publication (I-4, F-4) stays open | |
| O-4 | 📁 reliable outputs 2.4.0 "Nommage", phase 2: shared naming tokens (`{parent}` `{relativeDir}` `{sourceExt}` `{sourceId}` `{sourceResolution}` `{index}` `{year}` `{month}` `{day}` `{date:<pattern>}` `{frames}` `{quality}` `{configId}`, `{time}` in the mosaic file name, `{name}`/`{scenes}` in the mosaic folder template; I-73); `sourceRoot`, `mirrorSourceTree`, `OutputFolderLayout` and the `directoryTemplateIgnored`/`sourceRootUnavailable` warnings (I-74); `NameSanitization` (I-75); animation default name `<name>_<gifSize>_<fps>fps_<timestamp>` with `animationFilenameTemplate`, `animationOutputDirectoryTemplate` and `animationLoopCount`, plus the `MosaicKitWebPEncoding` loop-count requirement (📁 I-76); `configId`, `constraints`, `outputDirectory` alias (I-77); `OutputManifest`, `writeManifest` and `ExistingOutputPolicy.skipIfUnchanged` (I-78) | done on the branch (commits `a24e633`, `9c5749f`), unreleased, PR pending; tests `NamingPhase2Tests` (52 tests, six suites), `WebPEncoderTests`; `MIGRATING-TO-2.4.0.md`; no benchmark run: the frame, composition and encode pipeline is unchanged (new costs: token values and, with `.skipIfUnchanged`, one manifest read per existing file, before decoding); caveats documented in §F12: `{frames}` is the requested count, `.skipIfUnchanged` regenerates in place, loop-count semantics differ between players, `configId` can change between releases | |
| O-5 | reliable outputs 2.5.0 "Publication et métadonnées", phase 3 (five commits plus a review-fix commit): destination-aware publication `OutputStrategy` with `.localAtomic` (`renamex_np` → `link(2)` → `fopen("wx")`), `.remoteStaged` and `.coordinated`, `commitAsync(isCancelled:)` (F-4, I-4, D6); `OutputMaintenance.removeStaleStaging` and the coordinator batch sweep, `staleStagingMaxAge` (I-79); preflight, `minimumFreeSpace`, `outputNotWritable` / `insufficientDiskSpace`, plan warnings (I-80); opt-in `OutputFileMetadata` (I-81); `OutputLocation` bookmarks (I-82) | done on the branch, unreleased, PR pending; tests `OutputStrategyTests`, `OutputMaintenanceTests`, `OutputPreflightTests`, `OutputFileMetadataTests`, `OutputLocationTests`; `MIGRATING-TO-2.5.0.md`; **no benchmark run:** the frame, composition and encode pipeline is unchanged; per video the commit path adds a preflight (off the generator actor) and a destination probe cached for 60 s. **Not measured: the SMB path and the iCloud path** (Q14; manual protocol in the knowledge base §F12; the F-4 gate "manual SMB run" is open). Behavior changes: 500 MiB preview floor for every export mode, ffmpeg low-space error type and figure, automatic staging sweep at batch start, `validateOutputLocation` checks writability and space, the scene sidecar is written through `OutputTransaction`. The sandbox grant of `OutputLocation` is covered only by a manual protocol | |
| O-6 | reliable outputs 2.5.1, iCloud publication opt-in (I-83, maintainer decision 2026-12-16, follow-up of O-5 and F-4): `coordinatedPublication: Bool = false` on `MosaicConfiguration` and `PreviewConfiguration` (`decodeIfPresent`, always encoded, not in `configId` or the hash); `OutputStrategy.choose(_:allowCoordinated:)` gives an iCloud or CloudStorage folder `.localAtomic` (the 2.4 behavior) unless the option is on, then `.coordinated`; `allowCoordinated` is threaded through `OutputTransaction`, `AnimatedGifGenerator.save`/`saveAsync`, `SceneSidecarStore` and `OutputManifestStore`; thumbnail export, with no configuration, always publishes locally; the SMB path is unchanged. Behavior change from 2.5.0 (`MIGRATING-TO-2.5.1.md`) | done on the branch (commit 43044d2), unreleased, PR pending; tests `OutputStrategyTests` (`decisionTable`, `coordinatedIsOptIn`), `OutputLocationTests`; **no benchmark run:** no frame, composition or encode code changed. The iCloud path stays unmeasured (Q14): run the manual protocol with the option on before making it the default | |
| O-7 | reliable outputs 2.5.2, public batch pinning (I-84, request from Tessera): `pinnedForBatch(_:runDate:)` / `pinnedForBatch(sources:runDate:)` on `MosaicConfiguration` and `PreviewConfiguration` set `runDate` and `batchRanks` for a caller that generates video by video; `withBatch` keeps a pinned order; additive (`MIGRATING-TO-2.5.2.md`) | done on branch `feat/I-84-public-batch-pinning`, unreleased, no PR; test `BatchPinningTests`; no benchmark (no frame, composition or encode code changed) | |

### 8.1 Benchmark baseline

Recorded by the maintainer on 2026-09-30 from `baseline/pre-s2-2026-09-26` (`main@60d1731`), with
the P-1 command and default settings (3 timed runs after one warm-up, concurrency `1` and
`auto`). Every ⚡ PR repeats the run **on the same machine and the same 10 videos** and pastes
both tables into its description. Runs on different days vary more than runs within one session:
the S-2 after-run below makes identical calls but moved mosaic-10000-XS/auto by −14 %. So a
single before/after pair only rules out large regressions. For a PR that really changes a hot
path, run baseline and PR back to back in one session (A, B, A) and compare the medians of the
same session; treat differences within about ±5 % as noise.

Input: 10 videos, 15.6 min of source, 1677 MB.

| Scenario | Concurrency | Median (s) | Runs (s) | Source s/s | Input MB/s | Output MB | Peak RSS (MB) |
|---|---|---|---|---|---|---|---|
| mosaic-5120-M | 1 | 7.09 | 7.08, 7.09, 7.10 | 131.7 | 236.6 | 3.3 | 572 |
| mosaic-5120-M | auto | 4.30 | 4.36, 4.29, 4.30 | 217.0 | 390.1 | 3.3 | 1335 |
| mosaic-10000-XS | 1 | 23.61 | 25.05, 22.83, 23.61 | 39.5 | 71.0 | 13.0 | 1742 |
| mosaic-10000-XS | auto | 18.24 | 18.59, 18.24, 17.52 | 51.2 | 91.9 | 13.0 | 1904 |
| anim-gif-small | 1 | 10.59 | 10.59, 10.34, 10.62 | 88.2 | 158.4 | 45.9 | 1904 |
| anim-gif-small | auto | 7.92 | 8.05, 7.92, 7.80 | 117.8 | 211.7 | 45.9 | 1904 |
| anim-webp-small | 1 | 22.32 | 22.32, 21.97, 22.59 | 41.8 | 75.1 | 7.6 | 1904 |
| anim-webp-small | auto | 19.80 | 19.80, 19.82, 19.63 | 47.1 | 84.7 | 7.6 | 1904 |

Peak RSS is the process peak so far, so it only grows down the table; compare it row by row
with the same row of the other run.

**S-2 after-run** (2026-09-30, same machine and videos, PR #41). No regression beyond noise;
the refactor changes no work, so these deltas show day-to-day variance.

| Scenario | Concurrency | Baseline median (s) | S-2 median (s) | Change | S-2 runs (s) |
|---|---|---|---|---|---|
| mosaic-5120-M | 1 | 7.09 | 7.12 | +0.4 % | 7.00, 7.12, 7.13 |
| mosaic-5120-M | auto | 4.30 | 4.42 | +2.8 % | 4.42, 4.41, 4.46 |
| mosaic-10000-XS | 1 | 23.61 | 22.36 | −5.3 % | 22.36, 22.00, 22.37 |
| mosaic-10000-XS | auto | 18.24 | 15.73 | −13.8 % | 16.45, 15.73, 15.61 |
| anim-gif-small | 1 | 10.59 | 10.71 | +1.1 % | 10.73, 10.61, 10.71 |
| anim-gif-small | auto | 7.92 | 7.77 | −1.9 % | 7.85, 7.72, 7.77 |
| anim-webp-small | 1 | 22.32 | 21.92 | −1.8 % | 21.92, 21.92, 22.14 |
| anim-webp-small | auto | 19.80 | 19.51 | −1.5 % | 19.51, 19.52, 19.45 |

**S-3 A/B/A run** (2026-09-30, same machine, one session, 4 videos / 6.2 min of source /
671 MB; A = `main@f9c0405`, B = PR #42). Medians in seconds; peak RSS in MB (process maximum,
so it only grows down each table).

| Scenario | Concurrency | A1 | B | A2 | B vs mean(A) | Peak RSS A1 / B / A2 |
|---|---|---|---|---|---|---|
| mosaic-5120-M | 1 | 2.87 | 2.85 | 2.85 | −0.3 % | 567 / 566 / 569 |
| mosaic-5120-M | auto | 1.94 | 1.94 | 1.98 | −1.0 % | 1078 / 1247 / 1010 |
| mosaic-10000-XS | 1 | 9.45 | 8.73 | 8.86 | −4.6 % | 1713 / 1679 / 1457 |
| mosaic-10000-XS | auto | 6.66 | 6.11 | 6.81 | −9.3 % | 1790 / 2179 / 1882 |
| anim-gif-small | 1 | 4.16 | 4.18 | 4.14 | +0.7 % | 1790 / 2179 / 1882 |
| anim-gif-small | auto | 3.41 | 3.23 | 3.25 | −3.0 % | 1790 / 2179 / 1882 |
| anim-webp-small | 1 | 8.49 | 8.72 | 8.71 | +1.4 % | 1790 / 2179 / 1882 |
| anim-webp-small | auto | 7.99 | 7.97 | 8.27 | −2.0 % | 1790 / 2179 / 1882 |

Throughput: no row regresses (worst +1.4 % against the mean of A, +2.7 % against the faster
A). Peak RSS: B was higher in both `auto` mosaic rows (+16–23 %) in its single run. S-3 does
not change how many jobs run at once or what they hold, and identical code has moved about
20 % in these rows before, so this is recorded to recheck on the next ⚡ run rather than
treated as a regression.

**F-1 A/B/A run** (2026-10-13, same machine, one session; 4 files / 735 MB in
`/Users/francois/Dev/testvids`, two DJI clips each present twice, none rotated; A = `main@cd1cf36`,
B = `claude/f1-rotated-sources-i1`). This is a different, smaller set than the baseline above, so
compare only within this table. Medians in seconds; peak RSS in MB.

| Scenario | Concurrency | A1 | B | A2 | B vs mean(A) | Peak RSS A1 / B / A2 |
|---|---|---|---|---|---|---|
| mosaic-5120-M | 1 | 3.23 | 3.17 | 3.26 | −2.3 % | 589 / 588 / 588 |
| mosaic-5120-M | auto | 1.38 | 1.40 | 1.39 | +1.1 % | 1298 / 1297 / 1291 |
| mosaic-10000-XS | 1 | 8.80 | 8.78 | 8.94 | −1.0 % | 2358 / 2366 / 2400 |
| mosaic-10000-XS | auto | 6.44 | 5.73 | 5.74 | −5.9 % | 3382 / 3541 / 3282 |
| anim-gif-small | 1 | 4.81 | 4.90 | 4.60 | +4.1 % | 3382 / 3541 / 3282 |
| anim-gif-small | auto | 3.06 | 3.01 | 2.97 | −0.2 % | 3382 / 3541 / 3282 |
| anim-webp-small | 1 | 11.07 | 11.23 | 10.99 | +1.8 % | 3382 / 3541 / 3282 |
| anim-webp-small | auto | 9.38 | 9.61 | 9.38 | +2.5 % | 3382 / 3541 / 3282 |

No row regresses beyond noise (A1 and A2 differ by up to 4.5 % on the same code). The fix only
adds one `load(.preferredTransform)` per inspection, and none of these clips is rotated.

**F-8d A/B/A** (2026-10-15, same machine, one session, `release` build; 3 files / 870 MB in
`/Users/francois/Dev/testvids`, all unrotated DJI clips; the folder was restored that day, so
this set differs from the earlier tables; A = `main@cf23e73`, B = `claude/f8d-color-palette-swatches-i10`).
Five back-to-back runs, order A1 B A2 B2 A3. Medians in seconds; peak RSS in MB.

| Scenario | Conc. | A1 | B | A2 | B2 | A3 | mean(B) vs mean(A) | Peak RSS A1 / B / A2 / B2 / A3 |
|---|---|---|---|---|---|---|---|---|
| mosaic-5120-M | 1 | 2.83 | 2.84 | 2.80 | 2.83 | 2.77 | +1.2 % | 588 / 585 / 587 / 587 / 588 |
| mosaic-5120-M | auto | 1.20 | 1.20 | 1.18 | 1.20 | 1.18 | +1.1 % | 1047 / 1023 / 1066 / 1040 / 1073 |
| mosaic-10000-XS | 1 | 7.44 | 7.44 | 7.63 | 7.37 | 7.50 | -1.6 % | 2251 / 2227 / 2146 / 2259 / 2153 |
| mosaic-10000-XS | auto | 5.13 | 5.78 | 5.55 | 5.31 | 5.22 | +4.6 % | 3331 / 3099 / 2853 / 3180 / 3235 |
| anim-gif-small | 1 | 3.86 | 4.04 | 3.90 | 3.81 | 3.94 | +0.6 % | (process maximum) |
| anim-gif-small | auto | 2.65 | 2.66 | 2.68 | 2.68 | 2.65 | +0.4 % | (process maximum) |
| anim-webp-small | 1 | 9.05 | 9.19 | 8.92 | 9.05 | 8.96 | +1.6 % | (process maximum) |
| anim-webp-small | auto | 7.80 | 7.71 | 7.71 | 7.73 | 7.78 | -0.6 % | (process maximum) |

No regression beyond noise. The one borderline row (`mosaic-10000-XS`, auto) had a first B of
5.78 against A runs of 5.13 and 5.55; two more legs gave B2 5.31 (inside the A range 5.13-5.55) and
A3 5.22, so the first B was an outlier. The benchmark config has no `.colorPalette` field, so the
palette step does not run in it; the default path only gains one function call.

**G-2 A/B/A** (2026-10-15, same machine, one session, `release` build; the same 3 files / 870 MB in
`/Users/francois/Dev/testvids` as the F-8d run; A = `main@29b40c9`, B = the G-1 + G-2 branch; each
side built in its own git worktree). Five back-to-back runs, order A1 B A2 B2 A3. Medians in
seconds; peak RSS in MB.

| Scenario | Conc. | A1 | B | A2 | B2 | A3 | mean(B) vs mean(A) | Peak RSS A1 / B / A2 / B2 / A3 |
|---|---|---|---|---|---|---|---|---|
| mosaic-5120-M | 1 | 2.80 | 2.74 | 2.72 | 2.68 | 2.72 | -1.3 % | 587 / 586 / 587 / 588 / 587 |
| mosaic-5120-M | auto | 1.23 | 1.12 | 1.11 | 1.15 | 1.13 | -1.9 % | 1060 / 1078 / 1083 / 1078 / 1087 |
| mosaic-10000-XS | 1 | 7.56 | 7.20 | 7.19 | 7.16 | 7.18 | -1.8 % | 1977 / 2261 / 2155 / 2258 / 2240 |
| mosaic-10000-XS | auto | 5.52 | 5.18 | 5.41 | 4.97 | 5.00 | -4.4 % | 2983 / 3026 / 2972 / 3498 / 3262 |
| anim-gif-small | 1 | 3.88 | 4.01 | 4.08 | 4.17 | 4.13 | +1.5 % | (process maximum) |
| anim-gif-small | auto | 2.63 | 2.59 | 2.62 | 2.63 | 2.66 | -1.0 % | (process maximum) |
| anim-webp-small | 1 | 9.11 | 8.96 | 9.16 | 9.11 | 9.07 | -0.9 % | (process maximum) |
| anim-webp-small | auto | 7.63 | 7.54 | 7.67 | 7.67 | 7.59 | -0.3 % | (process maximum) |

No regression beyond noise: every row is within -4.4 % and +1.5 % of the mean of A. The existing
scenarios do not use a grid, so this measures the cost of the refactor (`makeLayout`,
`effectiveLayoutType`) on the paths that already shipped. A grid scenario is recorded in G-3.

**G-3 A/B/A** (2026-10-15, same machine, `release` build, same 3 files; A = G-2 branch `32dc0f3`, B = G-3
branch `7a414bc`; each leg in its own worktree, 3 runs per scenario, medians in seconds; the machine
was about 2.5× slower than during the G-2 run, so only compare within this table):

| Scenario | Conc. | A1 | B | A2 | B vs mean(A) |
|---|---|---|---|---|---|
| mosaic-5120-M | 1 | 7.30 | 8.38 | 7.49 | +13.3 % (see below) |
| mosaic-5120-M | auto | 3.73 | 3.76 | 3.65 | +1.9 % |
| mosaic-10000-XS | 1 | 24.92 | 25.93 | 24.36 | +5.2 % |
| mosaic-10000-XS | auto | 19.40 | 18.27 | 19.41 | -5.9 % |
| anim-gif-small | 1 | 9.82 | 9.41 | 9.84 | -4.3 % |
| anim-gif-small | auto | 8.10 | 7.57 | 8.35 | -8.0 % |
| anim-webp-small | 1 | 27.77 | 29.68 | 29.28 | +4.0 % |
| anim-webp-small | auto | 27.51 | 27.41 | 27.59 | -0.5 % |

Peak RSS is unchanged (5120-M 578 / 577 / 577 MB at concurrency 1; 10000-XS 2297 / 1988 / 2284 MB).
The one outlier, 5120-M at concurrency 1, did not reproduce in a back-to-back 5-run re-check (A 8.28 s,
B 5.41 s; the machine had drifted), and the same scenario at auto concurrency is flat, so it is read as
system noise. G-3 changes nothing for non-grid layouts except the sampling-policy argument, which defaults
to the old weighted policy.

Grid scenarios (opt-in, `MOSAICKIT_BENCHMARK_GRID=1`, one run of B, no baseline since A has no grids):

| Scenario | Conc. | Median | Source s/s | Input MB/s | Output MB |
|---|---|---|---|---|---|
| mosaic-grid-6x10 | 1 | 6.95 | 60.5 | 125.2 | 1.6 |
| mosaic-grid-6x10 | auto | 3.08 | 136.3 | 282.0 | 1.6 |
| mosaic-grid-20x20 | 1 | 16.27 | 25.8 | 53.5 | 9.9 |
| mosaic-grid-20x20 | auto | 10.22 | 41.1 | 85.2 | 9.9 |

**G-5 A/B/A** (2026-10-15, same machine, `release` build, same 3 files; A = `origin/main@637bf9d`, B = the G-5
branch `92d4cc8`; each leg in its own worktree, 3 runs per scenario, medians in seconds):

| Scenario | Conc. | A1 | B | A2 | B vs mean(A) |
|---|---|---|---|---|---|
| mosaic-5120-M | 1 | 2.79 | 2.79 | 2.73 | +1.1 % |
| mosaic-5120-M | auto | 1.17 | 1.22 | 1.15 | +5.2 % (one high B run: 1.34, 1.22, 1.20) |
| mosaic-10000-XS | 1 | 7.31 | 7.42 | 7.20 | +2.3 % |
| mosaic-10000-XS | auto | 5.16 | 5.60 | 5.03 | +9.9 % (B runs 7.47, 5.42, 5.60: one outlier) |
| anim-gif-small | 1 | 3.89 | 3.89 | 4.06 | -2.1 % |
| anim-gif-small | auto | 2.65 | 2.64 | 2.60 | +0.6 % |
| anim-webp-small | 1 | 8.85 | 8.92 | 8.99 | 0.0 % |
| anim-webp-small | auto | 7.82 | 7.75 | 7.76 | -0.5 % |

All concurrency-1 rows, which carry the gate, are within ±2.3 %. Two auto-concurrency rows are above
5 % because of one slow B run each (the later grid run on B drifted the same way at auto concurrency,
so scheduling noise is the likely cause); a small real effect is not excluded. G-5 adds work to the
per-frame path only when a crop is requested (`crop` is `nil` for every other layout), so non-grid
scenarios run the old code. Peak RSS is flat (whole-process max 3.41 / 3.09 / 3.25 GB).

Grid scenarios (opt-in, one run of B, medians in seconds, 6×10 at width 5120 in a 16:9 canvas, cells about 1.07:1):

| Scenario | Conc. 1 | Auto | Output MB |
|---|---|---|---|
| mosaic-grid-6x10 (adaptCanvas) | 2.61 | 1.20 | 1.6 |
| mosaic-grid-6x10-letterbox | 2.72 | 1.23 | 1.7 |
| mosaic-grid-6x10-crop | 2.94 | 1.23 | 2.2 |
| mosaic-grid-20x20 (adaptCanvas, width 10000) | 5.91 | 2.88 | 9.9 |

Crop costs about 8 % over letterbox (13 % over adaptCanvas) at concurrency 1, from the larger decode box
and the per-frame crop, and nothing measurable at auto concurrency. Crop output is larger because the
covering frames have no bars.

**U-3 B/A/B** (2026-10-16, same machine, `release` build, same 3 files / 870 MB; A = `origin/main@7ae67c0`
(U-2 merged), B = the U-3 branch `5ae6970`; each leg in its own worktree, 3 runs per scenario, medians
in seconds; the machine was busier than in earlier sessions):

| Scenario | Conc. | B1 | A | B2 | mean(B) vs A |
|---|---|---|---|---|---|
| mosaic-5120-M | 1 | 2.91 | 2.87 | 2.86 | +0.5 % |
| mosaic-5120-M | auto | 1.22 | 1.53 | 1.19 | −21 % (A runs 1.45, 1.79, 1.53: noise) |
| mosaic-10000-XS | 1 | 9.31 | 8.61 | 7.52 | −2.2 % (B1 runs 7.56, 10.11, 9.31) |
| mosaic-10000-XS | auto | 6.54 | 6.14 | 6.20 | +3.7 % |
| anim-gif-small | 1 | 4.07 | 4.09 | 4.13 | +0.2 % |
| anim-gif-small | auto | 2.86 | 2.68 | 2.68 | +3.4 % (one B1 run at 3.40) |
| anim-webp-small | 1 | 9.33 | 9.29 | 9.35 | +0.5 % |
| anim-webp-small | auto | 8.01 | 7.90 | 7.93 | +0.9 % |

Existing layouts run the old code: a layout whose cells differ by at most 2.05× gets one group and one
inline feeder, exactly as before. All rows are within ±5 % except the noisy 5120-M auto row (in B's
favour). Two earlier rounds of intermediate U-3 versions against `main@dba9866` (before U-2) agreed on
every row except 10000-XS auto (A 5.70–5.71 vs B 6.05–6.68), which this round against `main` with U-2
(6.14) does not reproduce; treated as drift.

Uneven against custom, same leg (opt-in `MOSAICKIT_BENCHMARK_UNEVEN=1`; spec gate: uneven 5120-M median
≤ 1.15 × custom):

| Leg | 5120-M conc. 1 | 5120-M auto | 10000-XS conc. 1 | 10000-XS auto |
|---|---|---|---|---|
| sequential groups (first version) | 3.36 / 2.88 = 1.17 | 1.46 / 1.21 = 1.21 | 8.23 / 8.65 = 0.95 | 5.21 / 6.60 = 0.79 |
| parallel feeders, round 2 (B) | 3.02 / 2.92 = 1.03 | 1.39 / 1.28 = 1.09 | 7.60 / 7.65 = 0.99 | 5.86 / 6.05 = 0.97 |
| parallel feeders, round 2 (B') | 3.03 / 2.86 = 1.06 | 1.42 / 1.32 = 1.08 | 7.63 / 7.61 = 1.00 | 5.94 / 6.68 = 0.89 |
| final, B2 above | 3.03 / 2.86 = 1.06 | 1.45 / 1.19 = 1.22 | 8.25 / 7.52 = 1.10 | 5.91 / 6.20 = 0.95 |

Decoding the size groups one after the other missed the gate at 5120-M (1.17–1.21); running one feeder
per group in parallel passes it at concurrency 1 (1.03–1.06) and on average at auto (1.08–1.22, mean
1.13). Uneven writes slightly larger files (2.2 vs 2.0 MB at 5120-M). Peak RSS is a process maximum, so
it cannot be split per scenario; the uneven rows never raised it above the custom 10000-XS rows before
them. Visual check (spec §11 quality gate): the same unit tile of an uneven M mosaic of a 2.7K drone
clip, decoded at its own size and at the 3×3 hero size then shrunk by the GPU, is not visibly different
at 2× zoom on this footage; the hero-size version's PNG is 3.7 % larger (more high-frequency content).

## 9. Decision log (autonomous work)

The maintainer asked for autonomous progress while unavailable (2026-09-26), with every decision
logged and classified:

- **Two-way:** can be reverted cleanly, for example with `git revert` or a follow-up PR, with no
  lasting effect.
- **One-way:** hard or impossible to undo once shipped, for example a published API removal, a
  change to where existing outputs land, or anything users may already depend on.

One-way decisions are avoided where possible. When one is unavoidable, it is called out in the
PR title.

| # | Date | Context | Decision | Type | Rationale |
|---|---|---|---|---|---|
| A-1 | 2026-09-26 | Start of P-1/S-1 | Merge #37 (docs only; CI green; review findings fixed) before opening P-1/S-1, so they can update `CLAUDE.md`, the knowledge base and this plan on `main` | Two-way (revert commit) | Avoids stacked PRs and merge conflicts in the same doc lines |
| A-2 | 2026-09-26 | S-1 | Also unwrap the two no-op `do { } catch { throw error }` blocks in `MetalMosaicGenerator` in S-1 (dedent only), instead of leaving them to S-2 | Two-way | Mechanical, whitespace-only diff (`git diff -w` shows only the removed lines); keeps S-2 focused on the real merge |
| A-3 | 2026-09-26 | S-1 / I-23 | Remove `swift-log` from `Package.swift` without hand-editing `Package.resolved`; SwiftPM re-resolves on the manifest change and drops the stale pin | Two-way | Lockfiles are regenerated by tooling, never by hand; an extra pin cannot break resolution |
| A-4 | 2026-09-26 | S-1 / I-23 | Unify the OSLog subsystem on `com.mosaicKit` (the preview files used `com.mosaickit`) | Two-way | Console filters on `com.mosaickit` stop matching preview logs; note it in the changelog |
| A-5 | 2026-09-26 | S-1 | Delete `MosaicFrameSource.swift` rather than keeping it for reference; the 1.7.0 design stays in git history and in knowledge base §2.6 | Two-way (git history) | Internal type, never compiled into a code path since the revert |
| A-6 | 2026-09-26 | P-1 | Report source-seconds/s and input MB/s instead of frames/s | Two-way | Frame counts aren't exposed by `MosaicGenerationResult`; adding them would change public API for a test-only need |
| A-7 | 2026-09-26 | P-1 | Fixed scenarios, one discarded warm-up run, median of N; peak memory is process-wide `ru_maxrss` | Two-way | Stable, comparable numbers across PRs; the per-scenario memory figure is only meaningful with `--filter BenchmarkTests` |
| A-8 | 2026-09-26 | S-1 review | Keep the swift-log removal despite the Codex P1 comment asking to retain it | Two-way | The comment cited the stale pre-#37 `AGENTS.md` rule; the code never imported `Logging` (I-23) |
| A-9 | 2026-09-26 | P-1/S-1 | Merge #39 and #38 myself once CI is green on both platforms and every review thread is addressed (merge commits) | Two-way (revert commits) | Keeps the plan moving while the maintainer is away; nothing is released or tagged |
| A-10 | 2026-09-27 | Baseline | Maintainer asked for a static branch to benchmark later: `baseline/pre-s2-2026-09-26` at `main@60d1731` (includes P-1 and S-1; S-1 changes no executed code). It is never updated. Every ⚡ PR compares against it until a newer baseline is recorded | Two-way (branch can be deleted) | Lets the benchmark baseline be run days later on the exact pre-S-2 code |
| A-11 | 2026-09-27 | P-2c | The 1.7.0 payloads are hand-built from the `encode(to:)` implementations (the config models are unchanged from 1.7.0 through 1.7.4). No Swift toolchain here to generate them; CI is the check | Two-way | Same shape the encoder writes; non-default values exercise every field |
| A-12 | 2026-09-27 | P-2c | Add "legacy-minimal" payloads containing only the keys each decoder requires today | Two-way | Makes any newly required key (I-24) fail CI immediately |
| A-13 | 2026-09-27 | P-2b | The smoke test uses `AVAssetExportPresetMediumQuality` (H.264), 10 s target, no audio | Two-way | Fast and supported on the iOS Simulator; HEVC export there is slow software encoding |
| A-14 | 2026-09-27 | P-2a | The I-1 test checks inspected dimensions and the resulting classic-layout cells inside `withKnownIssue`, plus a passing check that extracted frames are portrait | Two-way | Pins the root cause and the symptom; F-1 must remove the wrapper, because a known issue that stops reproducing fails the test |
| A-15 | 2026-09-27 | P-2c | Add a pinned 1.3.2 `MosaicConfiguration` payload (last release before `gifFps`), shaped from the 1.3.2 models; it fails to decode today, so its test is wrapped in `withKnownIssue` for I-24 (review finding on #40) | Two-way | Proves I-24 on a real release shape; S-5 must remove the wrapper, because a known issue that stops reproducing fails the test |
| A-16 | 2026-09-27 | P-2b | The native smoke test stalled once in 4 macOS runs of identical code. Keep the test as is (no retry, no quarantine, no longer timeout); make it report the timestamped progress trail on failure, and register the stall as I-26 for S-4 | Two-way | Hiding the stall would remove the only signal of a possible real hang; the trail turns the next occurrence into a diagnosis |
| A-17 | 2026-09-30 | S-2 | Two shared helpers instead of one `composeMosaic`: `planMosaic` (validation, `.countingThumbnails`/`.computingLayout`, layout, aspect-snapped config) and `composeMosaic` (header, stream, Metal, ColorDNA, watermark), because `generate()` branches to `.gifOnly` between the two. `exportAnimation` takes the destination URL (every site already computes it for its existence check) and always passes `config.overwrite` (the backfill site used a literal `false`, but it only runs when `config.overwrite` is false). Side effect: `generateMosaicImage` now also logs the debug "Generation plan" line | Two-way | Same calls in the same order, so no output or progress change; ~76 fewer lines |
| A-18 | 2026-09-30 | S-2 | Add `MosaicCompositionPathTests`: `generate` and `generateMosaicImage` must give the same mosaic size, and `generateMosaicImage` must end with `.completed` | Two-way | `generateMosaicImage` had no test; this is the net for the shared path |
| A-19 | 2026-09-30 | S-2 | ⚡ PRs are not merged on green CI alone (A-9): they wait for the maintainer's after-run of the benchmark on the baseline machine | Two-way | The performance gate needs the maintainer's machine; CI cannot measure throughput |
| A-20 | 2026-09-30 | S-2 | Benchmark gate passed: no median regressed beyond noise (worst +2.8 %, mosaic-5120-M/auto, 0.12 s over 10 videos; S-2 changes no work). Future hot-path PRs use back-to-back A/B/A runs in one session and a ±5 % noise band, because day-to-day variance reached 14 % | Two-way | Different-day runs of identical code moved one scenario by −14 %, so a ±3 % band across sessions would be meaningless |
| A-21 | 2026-09-30 | S-3 | One private generic `runBatch` inside each coordinator (not one helper shared across both actors). Each keeps its own limit rule (mosaic: a non-zero limit applies before the next dequeue; preview: `effectiveConcurrencyLimit` re-read before each dequeue and while waiting), priorities (`.medium`; preview composition `.utility`), `.queued` events and epoch checks. The child-task bodies move unchanged into `job` closures. Only logs and signposts change wording | Two-way | The coordinators differ in limit semantics and result types; one runner per actor keeps each exactly as it was and avoids cross-actor isolation plumbing |
| A-22 | 2026-09-30 | S-3 / I-15 | Mosaic coordinator tracks tasks, handlers and sources per attempt. The public stored `activeTasks` becomes a read-only computed view keyed by video ID (one of the attempts when several run on one video) | Two-way | Actor properties can't be written from outside the actor, so every existing external use (reads) keeps working |
| A-23 | 2026-09-30 | S-3 | Add `BatchRunnerTests`: a fake `MosaicGeneratorProtocol` generator that only sleeps checks the mosaic runner (limit, `.queued`, results, `cancelAllGenerations`) and I-15 in milliseconds; a composition-only preview batch checks the preview runner. The generator-level `setProgressHandler(for:)` stays keyed by video (noted in the I-15 row) | Two-way | The existing batch suites need a media folder and are skipped in CI, so the runners had no CI coverage |
| A-24 | 2026-09-30 | S-3 | A/B/A benchmark gate passed (B within ±5 % of both A runs; worst +1.4 % against their mean). Merge. B's higher peak RSS in the two `auto` mosaic rows (one run, +16–23 %) is recorded in §8.1 and rechecked on the next ⚡ PR's run, not treated as a regression | Two-way | Throughput is the gate; S-3 does not change concurrency or per-job memory, and RSS peaks already varied about 20 % on identical code |
| A-25 | 2026-09-30 | S-4 | One `ExportWatchdog` class (own file) for native, SJS and passthrough: a `DispatchSourceTimer` on a dedicated queue polling every 0.5 s (was a `Task` polling every 1 s), stop action as a closure (`cancelExport()` or cancelling the SJS task), and one outcome mapper (stall → cancellation → export error → missing output). Timeouts, messages and cleanup are unchanged. Two deliberate differences: a `CancellationError` from native/passthrough export now reports `.cancelled` instead of `encodingFailed` (it already did for SJS; rule: cancelled work is never `.failed`), and the stall log includes the last progress value. The ffmpeg process watchdog keeps its own timer (SIGTERM→SIGKILL escalation) | Two-way | Removes the last cooperative-pool dependency in export cancellation; three copies of the stall/cancel logic become one tested class |
| A-26 | 2026-09-30 | S-4 / I-26 | S-4 does not claim to fix I-26. The stall reappeared once locally (first run after a fresh build, trail lost) and not in 24 reruns; I-26 stays open with the new evidence. Also left out of this PR: `Package.resolved` still pins `swift-log`, which S-1 removed from `Package.swift`; SwiftPM drops the pin on every local build, so it needs its own one-line PR (done in #44, the S-4 cleanup) | Two-way | Keeps the PR to its plan row and the issue register honest |
| A-27 | 2026-09-30 | S-5 / I-24 | Decoding fallbacks live in one private `MissingKeyDefault` enum (not public `static let`s, which would add API; public default arguments cannot reference internal constants). Keys found to be post-1.0 from the release tags: `overlay` 1.1.0; `gifMode`, `gifSize`, `animatedFormat` 1.1.11; `overwrite` 1.1.16; `gifFps` 1.4.0; `createOutputSubdirectory` 1.6.0. Nested types (layout, visual, overlay parts) have not changed shape since they were introduced, so they stay strict. Add a pinned `mosaic-config-1.0.0.json` (the oldest shape) | Two-way | Proves every post-1.0 key on a real release shape; one place to add future keys |
| A-28 | 2026-09-30 | S-5 | The secondary and deprecated initializers of both configuration types delegate to the designated one, each keeping its own values (2500 px/q0.3 preset, `.small` GIFs, `.gif` for the deprecated `forIphone` init). The README 1.6.2 "default is 4K" bullet gets an inline correction rather than a rewrite, since it is release history. `ConfigurationInitializerTests` pins every initializer's values and would crash if delegation recursed | Two-way | Removes about 60 duplicated assignment lines without changing any value |
| A-29 | 2026-09-30 | I-26 | `ExportStressTests` reproduces the stall under macOS background scheduling (0 of 640 at normal priority; 6 and 7 of 60 under `taskpolicy -b`; 0 of 60 once the process leaves it) and under a background QoS clamp (7 of 60, which a process cannot lift), matching the maintainer's observation with backgrounded apps. *Correction (same PR):* this does **not** explain the CI stall: CI run 36742667122 stalled at exactly 60 % with darwin background scheduling off. So `leaveBackground()` in the smoke test is a partial measure, and the test now logs main-thread QoS, VM and thermal state to attribute the next CI stall. I-26 stays open. The library never changes its host's scheduling. The harness is committed as the opt-in `ExportStressTests` | Two-way | Records the proven mechanism without claiming a CI fix the data refuted |
| A-30 | 2026-09-30 | I-26 | Keep `allowsParallelizedExport = true`: turning it off did not change the stall rate under background scheduling (7 vs 6 of 60) | Two-way | It was the main suspect before the measurements |
| A-31 | 2026-09-30 | I-26 | Maintainer chose option 2 of 3 (leave as is / known issue on VMs / enable retry). CI logs show the runner is a VM at utility QoS; a utility cap alone gives 0 of 60 stalls locally, so the VM is the cause. `PreviewExportSmokeTests` records `exportStalled` as `withKnownIssue(isIntermittent: true)` only when `kern.hv_vmm_present` reports a VM; real Macs and every other error still fail | Two-way | Keeps the test strict on real hardware; the trade-off is that CI no longer catches a real stall regression on its own |
| A-32 | 2026-09-30 | S-6 | Scope of the deprecations: all five public types in `GenerationJobs.swift`, not only the controller (they exist only to serve it; removing them together at 2.0 is coherent). `generateallcombinations` is deprecated on `MetalMosaicGenerator` **and** as the `MosaicGeneratorProtocol` requirement, since the protocol goes with it at 2.0; conformers (the `BatchRunnerTests` fake) get no warning. "The unused `PreviewGeneratorCoordinator` getters" are `getConcurrencyLimit()` and `getActiveGenerationCount()`; `getPerformanceMetrics()` stays, like the mosaic generator's protocol requirement. `LibraryError` is not deprecated (outside the plan row; I-25 keeps it open), and `VideoError` stays because F-6 will throw it. Each message names a replacement and says "Removed in MosaicKit 2.0". DocC `Architecture.md` now shows `generateMosaicStream` instead of the array path; the job types move to a "Deprecated" topic group | Two-way | Deprecation changes no behavior and can be reverted by deleting the attributes; the removal at 2.0 is the one-way step, decided then |
| A-33 | 2026-10-14 | CI | Maintainer decision: the six end-to-end animated-export tests in `AnimatedGifGeneratorTests` run only in the nightly `Swift` run (and on demand), not on push or pull_request, and not on `main` pushes. Also: the HEIC integration test uses density `.xxl`, and the two diagnostic iOS steps are removed. macOS keeps running them (seconds). | Two-way (remove the env var from `swift.yml`) | They were 273 s of the 343 s iOS test run (172 s for one software HEIC encode), about 80 % of the check, and rarely relevant to a change. The fast synthetic-frame encoder tests still run on every PR. Risk: an animated-export regression is found up to a day late, so changes to animated export must run `gh workflow run Swift --ref <branch>` first (CLAUDE.md, Testing). |
| A-34 | 2026-10-15 | U-0 | Interpret "sizes 1 to x" as integer linear spans of a source-aspect unit cell (spec A-U1) | Two-way until shipped (the raw value persists after) | Only integer spans keep the source aspect exactly and tile a grid |
| A-35 | 2026-10-15 | U-0 | Bento skyline (A1) first; justified rows (B) kept as a fallback variant (spec A-U2) | Two-way | A1 measured quality and 100 % exact coverage; B only wins on canvas aspect |
| A-36 | 2026-10-15 | U-0 | New layout type `.uneven` instead of an option on `.custom` (spec A-U3) | One-way once shipped (raw value) | `.custom` output must not change (rule 4) |
| A-37 | 2026-10-15 | U-1 | `UnevenTilePacker` defines the seed-score terms the spec leaves open: quota miss = missed larger tiles / requested; thirds deviation = max \|share − 1/3\| over the column and row thirds of larger-tile cells; imbalance = (\|left − right\| + \|top − bottom\|) / (2 × larger-tile cells); adjacent pairs = larger-tile pairs sharing an edge / larger tiles. When the 120 px unit floor binds, the packer aims at the cells of the widest allowed lattice (the count falls, the aspect is kept); when the height limit binds it keeps the count and the aspect misses. Both set `Plan.capped`. It reproduces the spec's §4.2 M example and §8 case 4 (22 × 7, 106 tiles) tile for tile; four golden layouts are pinned. Release build on the maintainer's Mac: 0.06 ms at N = 107, 0.43 ms at N = 800, 0.85 ms at N = 5000 | Two-way until released (then frozen, Q-U7) | The spec's measurements came from a prototype that had no caps; aiming at reachable cells keeps the canvas aspect when columns are capped |
| A-38 | 2026-10-16 | U-2 | `calculateLayout` names every `LayoutType` case except the deprecated `.dynamic`, which stays in a `default:` (naming it would add a deprecation warning; `resolved(_:logger:)` maps it to `.custom` before the switch). The largest span is read from the density *factor* (< 0.625 → 2, < 1.5 → 3, < 3.5 → 4, else 5), so custom densities get the nearest level. The reserve passed to `.uneven` is `fixedGridReservedHeight`, extended to cover a fixed header taller than its 0.10·W + 32 estimate instead of a new `validate()` rule (spec §8 case 13); for `.fixedGrid` this only changes plans that previously exceeded the texture limit and threw | Two-way | Keeps the switch warning-free while no other case can fall through to `.custom`; reserving the real header height accepts configurations a validation rule would reject |
| A-39 | 2026-10-16 | U-3 | Per-size extraction only splits a layout whose largest cell is more than 2.05× the smallest (in practice only `.uneven`); `.custom` (ratio ≤ 2.0), `.classic`, `.iphone`, `.auto` and `.fixedGrid` keep exactly one generator, so their pixels and their hot path do not change (the spec allowed applying it to `.custom` too). Groups decode in parallel, one feeder task each with its own 8-frame labeling window (decoding them one after the other missed the 1.15× gate at 5120-M); frames still carry their global index | Two-way | A 2× shrink is what `.custom` already ships; leaving the shared path untouched for existing layouts makes their ⚡ gate a no-op by construction |
| A-40 | 2026-12-06 | SC-1 | New `generateReportingScenes` returning `PreviewOutcome` next to `generate`, instead of changing `generate`'s return type | One-way (public API added) | Keeps 2.0 callers compiling; the plan flagged it as the open choice for the maintainer |
| A-41 | 2026-12-06 | SC-1 | New enum cases (`.detectingScenes`, `.sceneDetectionFailed`) ship in 2.1.0 with `MIGRATING-TO-2.1.0.md` rather than a 3.0 | One-way | Exhaustive switches break at compile time with a clear fix; the plan fixed the version |
| A-42 | 2026-12-06 | SC-1 | Scenes off is held byte-identical to 2.0.11 by golden tests (names, `configurationHash`, Codable payloads) and a benchmark gate | Two-way | Existing libraries must not look "not generated" (rules card #4) |

#### R-1 A/B/A (2026-11-21, `reduceSourceReads` off)

Same machine, one session, the ten `*_medium.mp4` benchmark videos (459 MB), 3 timed runs.
Medians in seconds; A1 and A2 are `main@3b44ad5`, B is `feat/low-data-reads`.

| Scenario | Conc. | A1 | B | A2 |
|---|---|---:|---:|---:|
| mosaic-5120-M | 1 | 14.24 | 13.09 | 13.25 |
| mosaic-5120-M | auto | 8.31 | 7.82 | 7.82 |
| mosaic-10000-XS | 1 | 36.41 | 33.74 | 35.13 |
| mosaic-10000-XS | auto | 25.94 | 24.54 | 25.49 |
| anim-gif-small | 1 | 22.03 | 17.55 | 17.59 |
| anim-gif-small | auto | 11.58 | 11.35 | 11.24 |
| anim-webp-small | 1 | 35.09 | 31.88 | 31.75 |
| anim-webp-small | auto | 36.15 | 25.56 | 25.86 |

A1 was the cold first run (outliers of 930 s and 362 s in the WebP rows); B and A2 agree within
4 %. In all three runs `382582_medium` failed `mosaic-10000-XS` with "Frame extraction failed"
(I-37).
