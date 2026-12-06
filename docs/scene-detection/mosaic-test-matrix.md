# Scene detection for mosaics: test matrix

> **Superseded in part by [REPORT.md](REPORT.md) (2026-12-06):** add a bins test for S > N; see IMPLEMENTATION-PLAN.md test plan.


Fixtures should be **generated** (ffmpeg `lavfi` colour/testsrc segments joined with `concat`, with a
known list of cut times) so expected shot lists are exact and no private video is needed. Real footage is
used only for the manual checks in section C; describe it by character, never commit names or paths.
Pure allocation tests take a shot list directly (no MLX, run in `swift test`); detector tests need
`xcodebuild test` on macOS 27.

## A. Pure allocation (unit, injected shots)

| # | Shots (s) | N | Expected |
|---|---|---|---|
| A1 | one shot 600 | 90 | identical times to the current `weighted`/`uniform` policy; no markers |
| A2 | 3 shots 540/30/30 | 90 | every shot >= 1; none above 50 %; order preserved; sum = 90 |
| A3 | 20 shots of 5 | 59 | every shot >= 1; extra cells split by sqrt weight; ties in time order |
| A4 | 127 shots ~1 | 78 | 78 groups, one cell each, markers suppressed; header "127 shots, 78 shown" |
| A5 | 480 shots ~5 | 26 | N = 26 cells, merged by shortest first; no zero-length |
| A6 | shots all < minimum | 30 | merged to neighbours; no crash; fallback to S = 1 behaviour if all merge |
| A7 | shot list with gaps (transitions) | 40 | samples only inside shots; gaps never sampled |
| A8 | N = 4, S = 30 | 4 | 4 groups |
| A9 | N = 800 floor/ceiling, S = 3 | 800 | sqrt share; cap honoured |
| A10 | S = 2, one tiny (0.6 s, minimum 0.5) | 40 | tiny shot gets exactly 1; cap does not strand cells |
| A11 | randomised (property): any shots, any N | | sum = N; times strictly increasing; each time inside its shot's inner span; deterministic |

## B. Layouts (render with injected shots)

| # | Layout | Check |
|---|---|---|
| B1 | `.classic` | divider between every pair of consecutive cells of different shots, none inside a shot; badge on first cell only |
| B2 | `.custom` | allocation uses `layout.positions.count` (request 6 -> layout 4); dividers not confused with zone changes |
| B3 | `.fixedGrid` 6x8 | N = 48; S > 48 merges; 4 px gutter divider visible; canvas size unchanged vs off |
| B4 | `.auto` | canvas equals screen size; N within `autoCellBudget` |
| B5 | `.uneven` | allocation works; no gutter dividers; badge only |
| B6 | `forIphone` | single column, horizontal divider |
| B7 | vertical (9:16) and ultrawide sources | markers scale; no clipped badges |
| B8 | markers off (`.none`) | pixels equal to scene-allocated render without markers; allocation still applied |
| B9 | scene option off | output byte-identical to current release; hash and file name unchanged |

## C. Detector (macOS 27, Xcode build; generated and a few real clips)

| # | Source | Expected |
|---|---|---|
| C1 | generated, cuts at known times | detected cuts within ~3 frames of truth |
| C2 | generated, cross-dissolve and fade-to-black | transitions excluded; no sample inside the blend |
| C3 | generated, black leader 2 s | v1 may show a black cell (record), v2 not |
| C4 | real: static single take (e.g. drone) | S = 1, output identical to off |
| C5 | real: music-video style fast cutting | S >> N, merged, no markers |
| C6 | real: long film or recording (> 1 h), 4K | detection time, memory, progress, cancel mid-way |
| C7 | HDR / 10-bit / Dolby Vision | detector runs, frames not wrong |
| C8 | vertical phone clip | works |
| C9 | remote URL and ffmpeg-only container | typed error or documented skip, never silent |
| C10 | sub-2 s shots in fast-timestamp mode | sample does not land in the neighbouring shot (or exact seek applied) |
| C11 | two mosaics of the same file in a batch | detection runs once (cache), batch serialisation documented |

## D. Config, naming, platforms

| # | Check |
|---|---|
| D1 | Codable: configs saved by older versions decode with scenes off; round trip with scenes on; invalid values rejected in `ConfigurationValidation` |
| D2 | `configurationHash` / `{layout}`: off unchanged; on adds suffix; different options give different suffix |
| D3 | skip-if-exists: with scenes on and an existing output, detection is not started |
| D4 | scenes enabled without a registered detector: typed error before any decode |
| D5 | iOS / macCatalyst 26 and macOS 26 build of core without MLX; `MosaicKitScenes` absent there |
| D6 | cancellation during detection: `.cancelled`, not `.failed`; no leaked task |
| D7 | progress: `.detectingScenes` reported before `.countingThumbnails` |
| D8 | animated export with scenes on: rejected or documented |

## E. Measurements to take before fixing constants

Detection time per minute of video at 1080p and 4K; peak memory; share of shots represented for a
sample of films at each density; visual review of sqrt exponent 0.35 / 0.5 / 0.75; marker legibility at
spacing 4 px and at automatic spacing.
