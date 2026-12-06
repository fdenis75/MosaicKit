# Scene detection for mosaics: design

> **Superseded in part by [REPORT.md](REPORT.md) (2026-12-06):** S > N uses equal time bins (longest shot per bin), not agglomerative merging; transitions are never sampled or absorbed; inset is min(0.25 s, 10 %); minimum shot is max(0.5 s, 3/fps); naming token is +sc only when on.


Branch `research/scene-detection` (from `experiment/scene-detection`). Scope: mosaics only. Previews and
animations are out of scope. Detection is opt-in. Status: proposal, nothing here is implemented.

Evidence labels: **[measured]** = run in this worktree, **[computed]** = arithmetic or a small simulation
of the rules (script not kept; synthetic shot lengths, log-normal, seed fixed), **[code]** = read in the
source, **[assumed]** = not verified, needs the test matrix.
Nothing was run on real videos or on MLX; no detector output was measured (only the experiment's own
notes are quoted).

## 1. Summary

An end user opening a mosaic asks: "what is in this video, and where?" A time-uniform mosaic answers
badly in two ways: a long static shot fills many cells with the same picture, and a short but distinct
shot is skipped. Scene detection should therefore mean one thing:

> **The mosaic becomes an index of the shots.** Every shot that matters appears at least once, in
> order; long shots get more cells but not proportionally more; a viewer can see where a cut happened
> and when it started.

What it must **not** do: change how big the mosaic is. The cell count stays the layout's and density's
decision (readability contract). Scenes decide only *which times* fill those cells, and how cuts are
shown.

The experiment got three things wrong or arbitrary:

1. **Count.** `rate x minutes` replaces the density count with a number that is wildly different from the
   existing one for short videos [computed]: a 30 s video at M gets 4 cells (existing formula: 59), a
   10 min video at M gets 20 (existing: 89). It only agrees with the existing formula around 1 h.
   It also ties density to duration linearly, where the whole library is logarithmic.
2. **Proportional share.** With real cut rates most shots get zero cells [computed]: a 1 h video with
   5 s average shots and 107 cells leaves 79 % of its shots without any cell; a 3 min video cut every
   second leaves 52 %. The "insight" is then a random subset of shots.
3. **Colored borders** do not scale beyond ~8 shots (palette repeats), carry no meaning (red is not
   "shot 1") and alter thumbnail pixels.

## 2. Recommendations

### 2.1 Count: density decides, scenes redistribute

1. Compute the cell count exactly as today (`calculateThumbnailCount`, layout, `autoCellBudget`,
   `distinctFrameBudget`, 4...800 clamp). Build the layout. Only then allocate shots to the
   `layout.positions.count` cells that exist. (The experiment already does this order; keep it, since
   `.custom` rounds the request to a grid, `.classic` caps by budget, `.auto` plans on the screen.)
2. Remove the per-minute rate table. Density keeps its meaning ("how many cells"). Scenes never create
   a second meaning for XXL...XXS. This also removes the density-name `switch` the notes flagged.
3. Optional later knob, not v1: `coverage: .everyShot` that may grow N up to the 800 / frame-budget cap
   so every shot gets a cell. Default stays "N fixed". Rationale: a user who picked a 6x8 grid or an
   auto screen canvas expects that canvas.

### 2.2 Allocation

Let N = cells, S = shots after cleaning.

**Cleaning (before allocation).**
- Drop transitions (as now). Merge any shot shorter than `minimumShotDuration` into its longer neighbour.
  Default `max(0.5 s, 3 / frameRate)`; below that a cell cannot show a distinct, decodable frame
  (fast timestamps snap to keyframes within ~1 s [code: KB T4 / `makeLayout` warning]).
- Clip the shot list to the source duration; ignore zero or negative lengths (already filtered).
- Do **not** apply the 5...95 % window of the time policies to shots (it would drop the first 5 min
  of a 100 min film). Instead inset each sample inside its shot (2.4).

**S <= N (usual case for long shots).** Every shot gets one cell. The remaining R = N - S cells go to
shots by weight `w = duration^0.5`, largest remainder, ties resolved in time order.
- Why square root: duration^1 (experiment) lets a 10 min shot take 74 % of cells in a 3-shot video;
  with ^0.5 it takes 54 % and the 30 s shots still get several [computed]. Duration^0 (equal share)
  over-feeds 1 s flashes. The exponent is a single named constant, tunable after the matrix.
- Cap: no shot takes more than 50 % of N when S >= 3 (excess redistributed).

**S > N (many shots, the common film or TV case).** Merge until S = N: repeatedly merge the shortest
shot with its shorter neighbour (agglomerative, O(S log S)). Each merged group yields one cell, taken
from its longest member. The result degrades smoothly to roughly uniform sampling when cuts are
constant [computed: 180 s, 1 s shots, N = 78 -> 78/127 shots represented, no group above 1 %].
- Honest limitation: with S >> N most shots are not shown. Say so in the header (see 3.4:
  "412 shots, 107 shown").
- Merging by duration only is a baseline. **v2:** merge by visual similarity (colour histogram of the
  chosen frames) so a 20-cut dialogue between two faces collapses to two cells rather than 20.
  This is the biggest remaining gain in "insight per cell".

**S = 1 (no cut).** Output must be **identical to the non-scene result**: same time policy (`weighted`
or `uniform` as the layout uses today), no markers. Scene mode adds no surprise. The header may say
"1 shot".

### 2.3 Order and layout interaction

Cells stay in temporal order, so reading order = time. The importance of a shot never moves a cell out
of order. (A future `.uneven` could give big tiles to important shots; the packer is positional, see 3.3.)

### 2.4 Sampling inside a shot

For a shot [a, b] with k cells: inner span `[a + 0.1(b-a), b - 0.1(b-a)]`, cell i at the centre of the
i-th of k equal slices of the inner span. A one-cell shot is sampled at its middle. Rationale:
dissolves and fades blur the edges; detector boundaries are a few frames off. For a shot shorter than
1 s use the middle. In fast-timestamp mode a sample can snap up to ~1 s away, possibly into the
neighbouring shot: scene mode should use exact seeking for shots shorter than 2 s [assumed; verify
tolerance in `ThumbnailProcessor`], or accept and document it.

Never choose a frame by inspecting pixels in v1. v2 option: for each cell probe 3 candidate times
and keep the first that is not near-black (luma < ~3 %), which also handles fade-from-black.

## 3. Showing that a scene changed

### 3.1 Options

| Option | Reads well | Cost / limits |
|---|---|---|
| Colored border per shot (experiment) | a few shots | palette repeats, no meaning, changes thumbnail pixels, clashes with rounded corners and the overlay; 100 colors are noise |
| Gutter divider: an accent bar in the spacing between the last cell of one shot and the first of the next | any shot count | needs a gutter (spacing >= 4 px: all layouts have one); no pixel of the frame is touched; works in row-major layouts; fails for `.uneven` |
| Start badge on the first cell of each shot ("#12  00:41:07", reusing the frame-label pill) | any count; gives the user a timestamp to jump to | text on thumbnail; small cells need a minimum size (hide below ~120 px wide) |
| Alternating tone (two tints of the cell background) | any count, no text | shows parity only; weak alone |
| Per-shot rows ("storyboard") | S <= ~20 | ragged rows waste canvas; needs a new layout |
| Timeline strip in the header: one bar, shots as segments, cell positions as ticks | any count | header is only drawn when metadata is on; gives the global picture |

### 3.2 Recommendation

Default marking `.divider` + `.badge` on shot starts; borders available as `.border` for users who want
them; `.none` for allocation only. Markers are suppressed when they would be noise:
- S >= N (every cell is a different shot): dividers everywhere = nothing to read. Use badges only.
- S = 1: nothing.
Proposed public shape (names open): `SceneDetectionOptions { enabled, marking: .none | .divider | .badge | .border,
minimumShotDuration, ... }` on `MosaicConfiguration`, `decodeIfPresent`, default off.

### 3.3 Does it need a new layout?

Not for v1. Each existing layout:

| Layout | What scene mode does | Notes |
|---|---|---|
| `.classic` | allocate, divider in gutters, badge | simplest; uniform cells; best v1 target |
| `.custom` | allocate, divider, badge | three zones of different cell size: a size jump at a zone edge can read as a cut. Dividers must be visibly stronger than zone spacing; keep a distinct colour from zone gaps. Large middle band is positional, not importance |
| `.fixedGrid` | N = rows x cols fixed (already the case); S > N merges; divider in the 4 px gutter (renderer insets cells by `(spacing-4)/2`) | rows x cols may be many fewer than S: use the merge rule |
| `.auto` | plan on the screen canvas, then allocate to the real cell count; divider, badge | `autoCellBudget` can cap N below S; fixed canvas = no extra room for markers |
| `.uneven` | allocation yes; markers: badge only (v1). Gutter dividers do not map to bento tiles | v2: pass desired size per cell to `UnevenTilePacker` so the longest or most novel shot gets large tiles |
| `.iphone` / `forIphone` | single column: horizontal divider, badge | deprecated layout; low priority |

A new layout `.byShot` (one band per shot: label with number, range, duration; cells of that shot in
the band) is **worth prototyping later** for S <= ~20 (a "chapter sheet", the clearest answer to
"what are the scenes?"). Not v1: ragged rows, new layout token, new validation, new tests. A header
timeline strip (3.1) gives most of its benefit on every layout and is the better second step.

### 3.4 Header text

Add "N shots (M shown)" to the existing metadata header when scene mode is on, so merging is never
silent.

## 4. Per-case behaviour

D = duration, N = cells, S = shots after cleaning.

| Case | Expected behaviour | Why / notes |
|---|---|---|
| No cut (S = 1) | Identical to non-scene output; no markers | zero-surprise; detector cost still paid, so skip the detector for D < 5 s |
| Constant cuts (every 1 s) | S >> N: merge down to N, roughly uniform, no dividers, header "412 shots, 107 shown" | degrades to today's behaviour [computed] |
| Very short (< 5 s) | Already rejected ("video too short"); keep. Do not run detection | |
| Short (5...60 s), few cuts | S <= N: one cell per shot plus sqrt share; N still from the log formula (59 at M for 30 s) | experiment gave 4 cells [computed] |
| Very long (hours) | Detection is the cost: progress status, cancellation, cache by file identity; allocation unaffected (N 4...800) | detection time on hours is **not measured**; may need a duration cap or chunked/streamed detection |
| Many shots (S >> N) | merge shortest first, header states shown/total; v2 merge by similarity | 1 h film, 5 s average: 107 of ~480 shots |
| Few shots (S < N) | each shot >= 1 cell, rest by sqrt share, 50 % cap | |
| One huge shot + tiny ones | huge shot capped (<= 50 %, ~54 % with plain sqrt in the 3-shot case); tiny ones kept unless < minimum | proportional gave it 74 % [computed] |
| Dissolve / fade | Detector marks a transition (not a shot): excluded from sampling; inner 10 % inset keeps samples off the blend; gap in time is fine | the shot list does not cover D; allocate over shots only |
| Black frames (fade in/out, black leader) | v1: may produce a black cell; v2: probe candidates, skip near-black; an all-black shot is dropped like a sub-minimum shot | cheap v2 |
| Vertical / any aspect | No change: layout already uses source aspect; detection works on decoded frames; divider/badge sizes scale with cell size | check `.uneven` aspect limits (0.2...5) unchanged |
| HDR / 10-bit | Detector reads its own decode; expect no tone-map issue for cut detection; confirm detector accepts 10-bit and Dolby Vision [assumed]. iOS cannot decode 10-bit H.264 (KB I-22) | |
| Shot shorter than a cell interval | One cell (middle) if >= minimum; else merged into neighbour | |
| Count clamps (N=4 floor, 800 ceiling) | allocation runs on the final N; with N = 4 and S = 30, 4 merged groups; no cell growth | |
| Remote / ffmpeg sources | detection off with a typed error or documented skip (experiment fell back silently) | avoid silent fallback (see 5) |
| Video with a detector failure | typed error, not a silent fallback, because the output name says "scenes" | |

## 5. Conflicts with existing behaviour

- **`configurationHash` and output name (rules card 3, 4).** Output pixels change, so the name must too,
  otherwise skip-if-exists returns the old file. Add a suffix to `layoutToken`, for example `custom+sc`
  for default options, `custom+sc-<4 hex>` when options differ (marking, minimum duration). Never change
  `LayoutType` raw values. Off = no suffix = every existing library is unchanged. `{layout}` template
  token follows `layoutToken`. Animation names derive from the mosaic base name, so they inherit it
  (📁 changelog entry, MIGRATING note). Detector model version is not in the name (open question).
- **Skip-if-exists must run before detection** so already-generated files do not pay minutes of
  detection [assumed: check where the existence check sits relative to `planMosaic`].
- **Layout count adjustments.** Allocation must use `layout.positions.count`, never the requested count
  (`.custom` 6 -> 4 seen in the experiment; `.classic` budget; `.fixedGrid` fixed). Public
  `calculateLayout` stays scene-agnostic.
- **Time policy.** `.weighted` (20/60/20 over 5...95 %) and `.uniform` stay for non-scene runs and for
  S = 1. The experiment's `.explicit` policy is fine internally. Rules card 9 (policy duplicated with
  previews) is moot because previews are out of scope here, but do not add scene logic to
  `PreviewGenerationLogic` in this feature.
- **Animated export** reuses mosaic times: with scene times an animation becomes a shot-ordered
  sequence with irregular gaps. Out of scope; document that animation under scene mode is untested, or
  reject the combination in validation (rules card 8).
- **Packaging / platforms.** Core must keep iOS, macCatalyst and macOS 26 and must not import MLX.
  Define `SceneDetector` and a shot model (`Shot { start, duration }`) in core; a `MosaicKitScenes`
  product (OmniShotCutMLX, macOS 27, built by Xcode only because of the metallib) registers the
  detector, like `MosaicKitWebP`. Enabling the option without a registered detector must throw a typed
  error. Allow callers to **inject a shot list** (`MosaicConfiguration` option or detector closure):
  it makes tests deterministic, lets iOS apps supply their own detector, and lets chapter/EDL data
  drive mosaics.
- **Cheaper detector question.** A hard-cut detector (luma/histogram difference on downscaled frames)
  in core would work on iOS and without 106 MB weights, missing only dissolves. Worth an A/B against
  OmniShotCut before committing to an MLX-only feature [not measured].
- **Strictness (rules card 10).** Mosaics fail on any undecodable frame; scene samples inherit that.
  Detection errors must also fail loudly (typed), not log and fall back.
- **Cancellation (rules card 5).** Detection runs inside the tracked task: needs the cancellation
  handler; the detector actor serialises batches (document the limit).
- **Cost and process.** ⚡ benchmark (detection time added to every run), a progress status such as
  `.detectingScenes`, the sandbox/weights location (App Store build), Codable round-trip tests for the
  new field, KB entry (F3, F4, §3.14, new issue), DocC, MIGRATING note.

## 6. Open questions

1. Is "N fixed, scenes redistribute" right, or should users be able to ask "every shot gets a cell"
   (`coverage: .everyShot`)? Needs a product call.
2. sqrt exponent and the 50 % cap: pick from the matrix on real material; they are constants, not API.
3. Similarity merging (v2): histogram, a small embedding, or the detector's own features?
4. Hard-cut detector in core versus OmniShotCut only (iOS, App Store, weights, build constraints).
5. Detection time and memory on hours-long and 4K sources: unmeasured; need a cap or a progress-based
   abort. Does a mosaic run need detection of the whole file, or can it detect in a lower resolution
   proxy?
6. Is the detector model version part of the file name or only of metadata?
7. Should markers be drawn by the renderer in the layout's spacing (preferred) or composited into the
   thumbnail (experiment)? The first needs the layout to expose shot-boundary adjacency per cell.
8. `.byShot` layout and the header timeline strip: v2 priority order.
9. Minimum shot duration default and the exact-seek rule for sub-2 s shots.
10. Behaviour when the 50 % cap leaves unused cells in a 2-shot video (redistribute to the other shot,
    even if it is tiny?).

## 7. Staged plan

- **v1:** opt-in config + hash suffix; `SceneDetector` protocol and injectable shots; cleaning, merge,
  sqrt allocation, inner-span sampling; `.divider` + `.badge`; `.classic`, `.custom`, `.fixedGrid`,
  `.auto`; typed errors; progress; header text.
- **v2:** similarity merging, black-frame probe, header timeline strip, `.uneven` tile sizing, `.byShot`.

The test matrix is in `mosaic-test-matrix.md`.
