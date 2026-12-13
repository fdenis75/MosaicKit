# PRD: Mosaic documents, "one extraction, many mosaics"

| | |
|---|---|
| Status | **Draft v0.3** (2026-12-13), for refinement. v0.2: similarity dedupe scenario (F-10…F-10c). v0.3: decisions on Q-1, Q-2, Q-3, Q-5, Q-10, Q-11, Q-12 |
| Owner | MosaicKit maintainer |
| Repos | MosaicKit (format, engine, API); **`mosaickit-viewer`**, an independent companion app to MosaicKit in its own repository (viewing, export, UTType owner, QuickLook); Tessera / MPGen2 (creation UI) |
| Background | [`ANALYSIS_MOSAIC_DOCUMENT_FORMAT.md`](ANALYSIS_MOSAIC_DOCUMENT_FORMAT.md) |
| Extension | **`.mosaic`** (decided, Q-1; `.mos` was rejected: it is the Leaf raw photo extension) |

---

## 1. Problem

A mosaic is fixed at creation: its density, layout, aspect and size. When the result is too dense,
too sparse or the wrong shape for the screen, the user must regenerate it, which decodes the video
again. That costs time, needs the source to be reachable (NAS, external disk, remote URL), and gives
nothing reusable.

## 2. Goal

Decode a video **once** into a compact **mosaic document**. Any number of mosaics can then be
composed from that document, instantly and without the source, sized for the screen they are
shown on, and exported as ordinary images.

### Success metrics

| Metric | Target |
|---|---|
| Re-layout time (density/layout/aspect change), 300 tiles, M1, warm cache | < 250 ms |
| First display after opening a document | < 500 ms (embedded preview shown at once) |
| Document size, 512 frames, 2 h 1080p film | ≤ 10 MB (median), ≤ 15 MB (p95) |
| Creation time vs. an S-density mosaic of the same video | ≤ 1.3× |
| Visual difference, document mosaic vs. video mosaic (same settings) | Frames within half a stored step in time; no tile upscaled by more than 10 % on a 6K canvas |
| Recipients without the app | See the default mosaic (if S-0 passes) |

## 3. Non-goals (v1)

- Animated GIF/HEICS/WebP and preview videos from a document (they need the video).
- Editing frames, reordering tiles, annotations.
- Adding frames to an existing document without the source (impossible). Re-extraction with the
  source is P2.
- HDR frames (stored tone-mapped to SDR).
- Windows/Android/web viewers (the JPEG prefix covers "see it anywhere").

## 4. Users and stories

- **U1, the librarian** (Tessera user with a large video library): "I make documents for my whole
  library overnight, then browse them on my laptop and phone, where the NAS is unreachable."
- **U2, the sharer**: "I send one file; the recipient sees a mosaic even without the app; with the
  app, they can make it denser."
- **U3, the perfectionist**: "The mosaic is almost right; I want two more rows, a 9:16 version for
  my phone, and to export exactly what I see."

| # | Story | Priority |
|---|---|---|
| S1 | As U1, I create a document for one video or a batch, with a capacity (standard 512 / full 1024). | P0 |
| S2 | As U3, I open a document and see a mosaic that fills the window, laid out for its size. | P0 |
| S3 | As U3, I change density with a segmented control and see the result immediately. | P0 |
| S4 | As U3, I change layout (Auto, Classic, Custom, Uneven, Grid) and aspect (Fit, 16:9 … 3:4). | P0 (Auto, Classic, Grid), P1 (Custom, Uneven) |
| S5 | As U3, I export what I see as HEIC/JPEG/PNG at the shown size or ×2. | P0 |
| S6 | As U2, I see the mosaic in Finder icons, QuickLook (space bar) and Files. | P0 |
| S7 | As U2, a recipient without the app opens the file as an image. | P1 (depends on S-0) |
| S8 | As U3, toggling the header and timestamps re-renders without re-reading frames. | P1 |
| S9 | As U3, the document reopens with my last density/layout/aspect. | P1 |
| S10 | As U3, I click a tile to see its time, and open the source there if it is reachable. | P2 |
| S11 | As U1, I re-extract a document at a higher capacity when the source is reachable. | P2 |
| S12 | As U3, QuickLook shows a live, resizable mosaic with a density control. | P2 |

## 5. Requirements: the file format (MosaicKit)

| ID | Requirement |
|---|---|
| F-1 | The file is a **baseline JPEG** (the default mosaic) followed by a **store-only ZIP** whose offsets account for the JPEG prefix. Fallback if S-0 fails: plain store-only ZIP with the JPEG as an entry. |
| F-2 | ZIP entries are stored (no compression), 64-byte aligned, with CRC-32. `manifest.json` is the first entry. No ZIP64 in v1 (documents stay under 4 GB by construction). |
| F-3 | `manifest.json` is a versioned Codable schema (`formatVersion: 1`), every non-identity key decoded with `decodeIfPresent` + default, raw values never renamed. Unknown future keys are ignored. A higher **major** version is rejected with a typed error. |
| F-4 | Frames are HEIC, 8-bit 4:2:0, display-oriented, in sRGB or Display P3, in **tiers**: 64 @ 1024 px, then 128 @ 724, 256 @ 512, 512 @ 362, 1024 @ 256 (cumulative counts, long side). Never larger than the source's display size. |
| F-5 | Frame times form a nested uniform grid, cell-centered over 5–95 % of the duration. Each tier holds the frames of the coarser grid not already stored. |
| F-6 | Capacities: `standard` = 512 (T0–T3, default), `full` = 1024 (T0–T4), `compact` = 128 (T0–T1). |
| F-7 | Per-tier HEIC quality defaults: 0.6, 0.6, 0.55, 0.5, 0.5. Configurable. |
| F-8 | The manifest stores raw source metadata (title, file name, duration, display size, frame rate, codec, bitrate, file size) and never pre-formatted strings. |
| F-9 | The source path or bookmark is stored **only on opt-in** (`includeSourceReference`, default `false`). |
| F-10 | **Similarity dedupe (Level 1).** Duplicate frames (keyframe snapping, black frames, static shots) are found in two stages with Apple APIs: a pHash candidate (vImage downscale + vDSP DCT, Hamming distance), then a pixel check (vDSP PSNR/SSIM at 64×64, threshold PSNR ≥ 40 dB or SSIM ≥ 0.98, tunable). A hash alone is not enough (analysis §4.5). Policy (Q-10, decided): re-sample within the time slot; alias only when the whole slot is static. Runs after decoding; the extraction hot path is unchanged. |
| F-10b | Frames point to **blobs** (`frames[].blob` → `blobs[]`), so several frames can share one stored image. Each blob declares its `encoding` (`heic` in v1), so a later inter-frame encoding needs no major version. |
| F-10c | **Experiment, off by default (Level 2):** cluster similar frames (Vision feature prints), encode each cluster as a short HEVC chain (VideoToolbox, P-frames, ≤ 8 frames), decode with `VTDecompressionSession`. Ships only if S-0 measures ≥ 20 % saving on a representative corpus; the fixture measured 3–7 %. |
| F-11 | Optional: letterbox crop rect, dominant palette colors, scene cuts (from `ShotPlanner` when scenes are on). |
| F-12 | `presentation` (last viewer state) can be rewritten without rewriting frames (rewrite manifest + central directory only, via `OutputTransaction`). |
| F-13 | Embedded preview: sRGB JPEG, quality 0.8, long side 2560 px, an `.auto`-style mosaic at M density on a 16:9 canvas, with header. |

## 6. Requirements: MosaicKit API

| ID | Requirement |
|---|---|
| A-1 | `MetalMosaicGenerator.createMosaicDocument(for: VideoInput, options: MosaicDocumentOptions, to: URL) async throws -> MosaicDocumentResult`. Published through `OutputTransaction` (rules card #1); progress through the existing handler; cancellable per frame; strict (an undecodable frame fails the job, rules card #10). |
| A-2 | `MosaicDocumentOptions` (Codable, Sendable): `capacity`, `tierQualities`, `accurate: Bool?` (`nil` = automatic: accurate when `duration / capacity < 2 s`), `includeSourceReference`, `includeScenes`, `preview: MosaicConfiguration?`. Validated in `ConfigurationValidation.swift` (rules card #8). |
| A-3 | `MosaicDocument` (Sendable): opens a URL (memory-mapped), exposes the manifest, `capacity`, `availableDensities(for canvas:)`, and lazy frame access decoded at a requested maximum size. |
| A-4 | `MetalMosaicGenerator.generateMosaicImage(from: MosaicDocument, config: MosaicConfiguration, canvas: MosaicCanvas) async throws -> CGImage`, using the same layout, palette, overlay and Metal composition code as the video path. |
| A-5 | **Public canvas**: `MosaicCanvas(pixelWidth:pixelHeight:scale:)`, used by `.auto` instead of the largest screen when given. Also usable by the video path (it makes `pinnedScreen` public in spirit). Not part of `configurationHash` (rules card #4). |
| A-6 | **Frame selection**: for a mosaic of n tiles, take the smallest tier set holding ≥ n frames and choose, for each ideal time of the mosaic's sampling policy, the nearest unused stored frame (order-preserving). When n exceeds the capacity, the call fails with a typed error; `availableDensities` lets UIs avoid that. |
| A-7 | The video path stays byte-for-byte unchanged (golden tests), and its throughput is not regressed (benchmark gate ⚡ if `ThumbnailProcessor` is touched). |
| A-8 | `MosaicDocument.typeIdentifier` / `fileExtension` constants; MosaicKit does not export the UTType (the app does). |
| A-9 | Batch: `MosaicGeneratorCoordinator` gains a document mode (same concurrency and `batchEpoch` cancellation). P1. |
| A-10 | iOS: everything compiles and runs on iOS 26 (no `Process`, no AppKit outside guards). |

## 7. Requirements: viewer app (`mosaickit-viewer`, Q-2, Q-12)

| ID | Requirement |
|---|---|
| V-1 | `DocumentGroup(viewing:)` (macOS + iOS), opening the exported UTType. |
| V-2 | Shows the embedded preview at once, then the rendered mosaic for the window's pixel size. |
| V-3 | Toolbar: density segmented control (disabled beyond capacity, with an explanation), layout menu, aspect menu (Fit default), overlay toggles, Export, Info. |
| V-4 | Re-layout on resize, debounced (~150 ms). Decoded-frame cache keyed by (frame, size), with a memory cap. |
| V-5 | Export: HEIC/JPEG/PNG, shown size or ×2, `fileExporter`; share sheet on iOS. The export is exactly what is displayed. |
| V-6 | Info panel: source metadata, capacity, creation date, MosaicKit version. |
| V-7 | Creation: in Tessera, "Create mosaic document" next to "Create mosaic", for one video or a batch. Tessera declares the type in `UTImportedTypeDeclarations` (the viewer exports it) and offers "Open in viewer". The viewer can open documents without Tessera installed. |
| V-10 | `mosaickit-viewer` lives in its own repository and is independent of Tessera: no shared code or project with MPGen2. It depends only on MosaicKit, pulled by URL at a tagged version (like Tessera), so a MosaicKit change ships as: merge, tag, bump the viewer. Proposed bundle identifier `com.mosaickit.viewer`; display name "MosaicKit Viewer" (proposal). |
| V-9 | The viewer is a standalone app: it links MosaicKit, needs no source video, and has no library, batch or extraction UI in v1 (creation stays in Tessera; re-extraction S11 may add it later). |
| V-8 | Accessibility: VoiceOver labels on controls; keyboard shortcuts for density (⌘+ / ⌘−). |

## 8. Requirements: system integration

| ID | Requirement |
|---|---|
| I-1 | `UTExportedTypeDeclarations` **in the viewer app**: identifier `com.mosaickit.mosaic-document` (proposal), extension `mosaic`, MIME `application/x-mosaickit-document`, conformance **`public.jpeg`** (hence `public.image`, `public.data`, `public.content`) (Q-5). |
| I-2 | `CFBundleDocumentTypes`: role Viewer (Editor if S9 ships), rank Owner. |
| I-3 | QuickLook **Thumbnail extension** (`QLThumbnailProvider`): decodes the JPEG prefix at the requested size. P0. |
| I-4 | QuickLook **Preview extension**, data-based (`QLPreviewProvider` returning the JPEG). P0 unless S-0 makes it redundant. |
| I-5 | View-based QuickLook preview with live re-layout. P2. |
| I-6 | Spotlight import extension (title, duration, source name). P2. |

## 9. Milestones

| Milestone | Content | Exit criteria |
|---|---|---|
| **S-0 Spike** (1–2 days) | (a) Encode real films with Apple's HEIC encoder at the tier sizes; measure bytes and decode time. (b) Build a `.mosaic` JPEG+ZIP file with a test UTType conforming to `public.jpeg` (decided, Q-5); check that Finder icons and QuickLook render it with no extension, and which of Preview, Photos, Mail, Messages, AirDrop, iCloud Drive and a web upload keep or strip the payload. Record the results as known limitations. (c) Time decoding and composing 300 tiles. (d) On a corpus (film, TV series, talk/lecture, screen recording, sports), measure the Level 1 dedupe rate and the Level 2 inter-frame saving with VideoToolbox, and check whether ImageIO HEICS sequences use inter prediction. | Numbers recorded in the analysis doc; Q-11 go/no-go measured; QuickLook extension scope (I-3/I-4) confirmed |
| **M1 Format + writer** | Store-only ZIP reader/writer, manifest schema, tiered extraction, `createMosaicDocument`, golden tests (manifest decoding back-compat, round trip) | Document of the test fixture created on macOS and iOS CI |
| **M2 Compose from document** | `MosaicCanvas`, `MosaicDocument`, frame selector, `generateMosaicImage(from:)` | Same layouts as the video path; selection tests; video path golden tests unchanged; benchmark gate if needed |
| **M3 Viewer + QuickLook** (`mosaickit-viewer` repository) + creation in Tessera | Viewer app, export, exported UTType, thumbnail (and if needed preview) extensions; "Create mosaic document" in Tessera | Stories S1–S6 pass on macOS and iOS |
| **M4 Polish** | Presentation state, batch creation, overlays toggles, similarity dedupe (F-10), letterbox crop | S7–S9; dedupe tests: synthetic duplicates found, different shots never merged |
| **Later** | Re-extraction, live QuickLook, Spotlight, atlas tiers, HDR, inter-frame chains (F-10c, if S-0 justifies it) | S10–S12 |

Release: MosaicKit minor version (new public API, no behavior change), with a
`MIGRATING-TO-<version>.md` note for Tessera.

## 10. Open questions and decisions

| ID | Question | Proposal |
|---|---|---|
| Q-1 | Extension and identifier? `.mos` is taken (Leaf raw). | **Decided: `.mosaic`.** Identifier `com.mosaickit.mosaic-document` (proposal) |
| Q-2 | Viewer: inside Tessera, or a separate small app? Who owns the UTType? | **Decided: a separate app**, which owns (exports) the UTType and the QuickLook extensions; Tessera imports the type and creates documents |
| Q-3 | Default capacity: 512 (S density on screens up to 6K) or 1024? | **Decided: 512** (`full` 1024 stays an option) |
| Q-4 | Sampling: uniform only, or also emulate `.weighted` by picking stored frames near weighted times? | Store uniform; the selector honours each layout's policy (weighted for Custom/Classic) |
| Q-5 | Conform to `public.jpeg`? Risk: apps treat it as a JPEG and strip the payload on re-save. | **Decided: conform to `public.jpeg`.** S-0 documents which apps strip the payload |
| Q-6 | Should the preview JPEG be updated when the user exports or saves a presentation? | Yes on "Save as default view" (explicit), never implicitly |
| Q-7 | Store the source reference by default in Tessera (library use) even though the API default is off? | Yes in Tessera, behind a setting |
| Q-8 | Fix I-43 (bitrate units) before M2 so exported headers are right? | Yes |
| Q-9 | Scenes: when scenes are on, store shot-based frames instead of the uniform grid? | v1 stores uniform frames + cut times; scene-aware selection later |
| Q-10 | A duplicate frame: alias it (store once, keep both times) or re-sample a distinct frame in its time slot? | **Decided: re-sample; alias only when the whole slot is static** |
| Q-11 | Inter-frame chains (F-10c): worth a second codec path? | **Decided: only if S-0 shows ≥ 20 % saving on the corpus** |
| Q-12 | Where does the viewer app's code live: a new repository, or a separate target in MPGen2 sharing code with Tessera? What is its name? | **Decided: `mosaickit-viewer`, an independent companion app to MosaicKit in its own repository** (V-10) |

## 11. Risks

| Risk | Mitigation |
|---|---|
| Payload stripped by apps that re-encode JPEGs | Recipients still get the mosaic; document it; fallback format B |
| Users expect XXS on a 6K screen with a 512 document | Disabled segments with explanation; `full` capacity; re-extraction (P2) |
| Creation is slower than one mosaic | It replaces many; batch overnight; `accurate` only when needed |
| Viewer memory with 1024 frames | Decode at needed size; LRU cache with cap |
| Format lock-in mistakes | `formatVersion`, `decodeIfPresent`, golden payloads from v1 on |
| Privacy (frames + path in a shareable file) | Reference opt-in; mention in the Export/Share UI |
