# Plan: mosaic documents (`.mosaic`)

Status: proposed, 2026-12-13. Implements [`PRD_MOSAIC_DOCUMENT_FORMAT.md`](PRD_MOSAIC_DOCUMENT_FORMAT.md)
v0.4; background in [`ANALYSIS_MOSAIC_DOCUMENT_FORMAT.md`](ANALYSIS_MOSAIC_DOCUMENT_FORMAT.md).
The PRD is authoritative for requirements; this file only orders the work.

## Principles

- **The video path does not change.** Documents get their own extractor and their own frame
  source. They reuse pure code (sampling times, layout, palette, label drawing) and the
  `(Int, CGImage)` stream that `MetalImageProcessor.renderMosaic` already consumes.
- **Pure first.** Container, manifest, tier grid and selector are pure and tested before any
  AVFoundation or Metal code depends on them.
- **One pull request per row**, each leaving `main` releasable. Public API appears only from PR 5.

## Sequence

| # | Pull request | Contents | Tests and gates | Depends on |
|---|---|---|---|---|
| 0 | **S-0 spike** (scripts, not merged) | (a) Apple HEIC bytes and decode time at the tier sizes on a corpus (film, series, lecture, screen recording, sports). (b) JPEG+ZIP file with a test UTType conforming to `public.jpeg`: Finder icon, QuickLook, Preview, Photos, Mail, Messages, AirDrop, iCloud Drive, web upload. (c) Decode + compose time for 300 tiles on M1. (d) Level 1 dedupe rate; Level 2 saving with VideoToolbox; HEICS inter prediction. | **Done 2026-12-14**: results in the analysis doc §11, PRD v0.5 §13. Web upload not tested; open Q-17…Q-19 | — |
| 1 | **Prerequisites** (no behavior change) | Pixel golden tests of the video path (fixture, Auto/Classic/Custom/Grid/Uneven, small sizes). Fix I-43 (Q-8). Public `MosaicCanvas`; `LayoutProcessor.calculateLayout` and `calculateThumbnailCount` take it instead of reading the screen. Header input as a value (`HeaderMetadata`, built from `VideoInput` or a manifest), with a flag that limits the name to the file name. | Goldens unchanged except the I-43 header text (📁 none; changelog line for I-43); rules-card review; iOS compile | — |
| 2 | **Container** (internal) | Store-only ZIP writer and reader: CRC-32 (table, no dependency), 64-byte alignment through extra-field padding, absolute offsets that include a prefix, memory-mapped reader, typed errors. No ZIP64. | Round trip with and without a JPEG prefix; corrupt and truncated files; `unzip -t` on macOS only (`#if os(macOS)`) | 1 |
| 3 | **Manifest schema** (internal) | `MosaicDocumentManifest`, `formatVersion: 1`, `decodeIfPresent` + defaults for every non-identity key, blob indirection with `encoding`, frames with requested and returned times (F-5b), raw source metadata, optional reference. Major-version check. | Pinned v1 JSON payload in `embeddedAsset/` (never edited); unknown keys ignored; higher major rejected | 1 |
| 4 | **Pure planners** (internal) | Tier grid: nested, cell-centered times over 5–95 %, per capacity. Size-aware selector (A-6). Weighted cap (A-6b). `availableDensities(for:)`. Worst upscale factor for an export size (V-5). | Property tests: no tile under its needed width when a large-enough frame exists; time order kept; uniform error ≤ ½ step; weighted error ≤ 1 step under the cap; the cap value pinned | 1 |
| 5 | **`createMosaicDocument`** (public) | `MosaicDocumentOptions` + validation in `ConfigurationValidation.swift`. `DocumentExtractor`: reuses `calculateExtractionTimes` and the generator setup, extracts the tiers concurrently, converts frames to 8-bit, writes one multi-image HEIF per tier while extracting, stores returned times, no labels, display-oriented, capped at the source size. HEIC encoding in parallel with decoding, off the actor. Per-frame cancellation, strict failure. Writes frames, then composes the preview from them (needs PR 6's internal compose), then JPEG prefix + ZIP through `OutputTransaction`. | Fixture at `compact` capacity on macOS and iOS CI; cancellation test; creation time vs an S mosaic logged | 2, 3, 4 |
| 6 | **`MosaicDocument` + `generateMosaicImage(from:)`** (public) | Open a document (mmap), manifest, `capacity`, `availableDensities`. Frame source: stored frames decoded at their stored size, labelled with the existing label functions, fed to `renderMosaic`. Palette, ColorDNA and header swatches from stored frames. Frame cache with a memory cap. Typed error beyond capacity or the weighted cap. | Same layout plan as the video path for the same count and canvas; label text matches returned times; re-layout time for 300 tiles (target 250 ms warm). **Starts by profiling the current renderer** (S-0: 2.5–7.1 s for 300 tiles on a 6016 px canvas) and, if per-frame texture copies and the canvas readback dominate, adds a texture-resident path for the viewer | 2, 3, 4 (lands with or just before 5) |
| 7 | **Release 2.3.0** | DocC article, README, knowledge base §5.2/§5.6 and a new feature section, `MIGRATING-TO-2.3.0.md`, `MosaicDocument.typeIdentifier` / `fileExtension` constants. | `doc_check.py`; release-notes agent | 5, 6 |
| 8 | **`mosaickit-viewer`** (new repository, M3a) | `DocumentGroup(viewing:)`, embedded preview then live mosaic, toolbar (density with disabled steps and reasons, layout, aspect, overlays), export with soft warning, info panel, exported UTType, thumbnail extension. | Stories S2–S6 on macOS and iOS | 7 |
| 9 | **Tessera** (MPGen2, M3b) | Bump MosaicKit, import the type, "Create mosaic document" for one video and for a batch (coordinator document mode, A-9), "Open in viewer", source-reference setting (Q-7). | S1 | 7 (A-9 may ship in 2.3.x) |
| 10 | **M4** | Presentation state (Editor role, whole-file rewrite, F-12), "Save as default view" refreshing the preview (Q-6), dedupe with bounded re-sampling (F-10), letterbox crop. | S7–S9; dedupe: synthetic duplicates found, distinct shots never merged | 8, 9 |

PRs 2, 3 and 4 are independent and can run in parallel after PR 1. PR 0 can run alongside PR 1;
its results must be in before PR 5 freezes tier qualities and the size target.

## Risks specific to the plan

| Risk | Mitigation |
|---|---|
| PR 1 changes header code and moves a pixel | Goldens land first in the same PR, in their own commit, before the refactor |
| HEIC encoding makes creation slower than 1.3× an S mosaic | Parallel encoding measured in PR 5; tier qualities and `accurate` threshold tunable |
| Fixture is 87 s: 512 frames would be 0.15 s apart and force accurate mode | CI uses `compact` (128); larger capacities run in the local combination tests |
| The weighted cap is lower than users expect for Custom/Classic | `availableDensities` explains it; Auto and Grid use uniform sampling and are not capped |
