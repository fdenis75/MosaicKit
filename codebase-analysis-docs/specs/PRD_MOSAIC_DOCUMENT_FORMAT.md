# PRD: Mosaic documents, "one extraction, many mosaics"

| | |
|---|---|
| Status | **Draft v0.4** (2026-12-13), for refinement. v0.2: similarity dedupe scenario (F-10…F-10c). v0.3: decisions on Q-1, Q-2, Q-3, Q-5, Q-10, Q-11, Q-12. v0.4: review against the code (§12); size-aware selection (A-6), unlabelled frames with returned times (F-5b), whole-file rewrite (F-12), decisions Q-13…Q-15 |
| Plan | [`PLAN_MOSAIC_DOCUMENT_FORMAT.md`](PLAN_MOSAIC_DOCUMENT_FORMAT.md) |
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
| Visual difference, document mosaic vs. video mosaic (same settings) | Uniform sampling: frames within half a stored step in time. Weighted sampling: within one stored step, guaranteed by the count cap (Q-13). No tile upscaled by more than 10 % on a 6K canvas at ×1, in any layout (size-aware selection, A-6) |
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
| F-5b | Stored frames carry **no burned-in label**. The manifest stores, per frame, the **time the decoder returned** (the video path labels tiles with that time, not the requested one; fast mode snaps up to 1 s), plus the requested grid time. Labels, ColorDNA and palette swatches are computed at compose time from stored frames. |
| F-6 | Capacities: `standard` = 512 (T0–T3, default), `full` = 1024 (T0–T4), `compact` = 128 (T0–T1). |
| F-7 | Per-tier HEIC quality defaults: 0.6, 0.6, 0.55, 0.5, 0.5. Configurable. |
| F-8 | The manifest stores raw source metadata (title, file name, duration, display size, frame rate, codec, bitrate, file size) and never pre-formatted strings. |
| F-9 | The source path or bookmark is stored **only on opt-in** (`includeSourceReference`, default `false`). This also covers pixels: the header of the embedded preview and of exported mosaics shows the **file name only**, never the path (Q-14). |
| F-10 | **Similarity dedupe (Level 1).** Duplicate frames (keyframe snapping, black frames, static shots) are found in two stages with Apple APIs: a pHash candidate (vImage downscale + vDSP DCT, Hamming distance), then a pixel check (vDSP PSNR/SSIM at 64×64, threshold PSNR ≥ 40 dB or SSIM ≥ 0.98, tunable). A hash alone is not enough (analysis §4.5). Policy (Q-10, decided): re-sample within the time slot; alias only when the whole slot is static. Detection runs after decoding and the shared extraction hot path is unchanged, but **re-sampling decodes extra frames from the source** during creation: at most 2 retries per slot, counted in the creation-time metric. |
| F-10b | Frames point to **blobs** (`frames[].blob` → `blobs[]`), so several frames can share one stored image. Each blob declares its `encoding` (`heic` in v1), so a later inter-frame encoding needs no major version. |
| F-10c | **Experiment, off by default (Level 2):** cluster similar frames (Vision feature prints), encode each cluster as a short HEVC chain (VideoToolbox, P-frames, ≤ 8 frames), decode with `VTDecompressionSession`. Ships only if S-0 measures ≥ 20 % saving on a representative corpus; the fixture measured 3–7 %. |
| F-11 | Optional: letterbox crop rect, dominant palette colors, scene cuts (from `ShotPlanner` when scenes are on). |
| F-12 | `presentation` (last viewer state) is saved by **rewriting the whole file** through `OutputTransaction` (staging + rename). v0.3 asked for a manifest + central directory rewrite only; that is impossible with the manifest as the first entry, `OutputTransaction` rewrites the file anyway, and Q-6 (refreshing the JPEG at offset 0) shifts every offset. A 10 MB rewrite takes tens of milliseconds. |
| F-13 | Embedded preview: sRGB JPEG, quality 0.8, long side 2560 px, an `.auto`-style mosaic at M density on a 16:9 canvas, with header (file name only, F-9). It is **composed from the stored frames** by the document path (A-4), so it matches what the viewer shows. |

## 6. Requirements: MosaicKit API

| ID | Requirement |
|---|---|
| A-1 | `MetalMosaicGenerator.createMosaicDocument(for: VideoInput, options: MosaicDocumentOptions, to: URL) async throws -> MosaicDocumentResult`. Published through `OutputTransaction` (rules card #1); progress through the existing handler; cancellable per frame; strict (an undecodable frame fails the job, rules card #10). |
| A-2 | `MosaicDocumentOptions` (Codable, Sendable): `capacity`, `tierQualities`, `accurate: Bool?` (`nil` = automatic: accurate when `duration / capacity < 2 s`), `includeSourceReference`, `includeScenes`, `preview: MosaicConfiguration?`. Validated in `ConfigurationValidation.swift` (rules card #8). |
| A-3 | `MosaicDocument` (Sendable): opens a URL (memory-mapped), exposes the manifest, `capacity`, `availableDensities(for canvas:)`, and lazy frame access decoded at a requested maximum size. |
| A-4 | `MetalMosaicGenerator.generateMosaicImage(from: MosaicDocument, config: MosaicConfiguration, canvas: MosaicCanvas) async throws -> CGImage`, using the same layout, palette, overlay and Metal composition code as the video path. The seam is the `(Int, CGImage)` frame stream that `MetalImageProcessor.renderMosaic` already consumes; the document path feeds it from stored frames and draws labels with the same label functions. |
| A-5 | **Public canvas**: `MosaicCanvas(pixelWidth:pixelHeight:scale:)`, used by `.auto` instead of the largest screen when given. Also usable by the video path (it makes `pinnedScreen` public in spirit). Not part of `configurationHash` (rules card #4). The two global screen reads in `LayoutProcessor` (`calculateLayout`, `calculateThumbnailCount`) must take the canvas, so composing in an extension or headless process never reads `NSScreen`/`UIScreen`. |
| A-6 | **Frame selection, size-aware**: for a mosaic of n tiles, each tile needs a width w (tiles differ in Custom and Uneven). A tile takes only stored frames at least w wide when there are any (else the largest available), then, among those, the frame nearest its ideal time, unused and in time order. For equal tiles this reduces to "smallest tier set holding ≥ n frames, nearest frame". When n exceeds what the document can serve, the call fails with a typed error; `availableDensities` lets UIs avoid that. |
| A-6b | **Weighted cap (Q-13)**: for layouts that sample `.weighted` (Custom, Classic), n is capped so that every zone of the 20/60/20 policy has enough stored frames (about 0.5 N; the exact cap comes from the selector tests). Densities above the cap are disabled like those above the capacity. |
| A-7 | The video path stays byte-for-byte unchanged and its throughput is not regressed (benchmark gate ⚡ if `ThumbnailProcessor` is touched). Today only layout positions have golden tests (fixed grid); **pixel golden tests of the video path are added before any refactor** (plan PR 1). The document extractor is a separate type, so the shared extraction hot path is not touched. |
| A-8 | `MosaicDocument.typeIdentifier` / `fileExtension` constants; MosaicKit does not export the UTType (the app does). |
| A-9 | Batch: `MosaicGeneratorCoordinator` gains a document mode (same concurrency and `batchEpoch` cancellation). P1. |
| A-10 | iOS: everything compiles and runs on iOS 26 (no `Process`, no AppKit outside guards). |

## 7. Requirements: viewer app (`mosaickit-viewer`, Q-2, Q-12)

| ID | Requirement |
|---|---|
| V-1 | `DocumentGroup(viewing:)` (macOS + iOS), opening the exported UTType. |
| V-2 | Shows the embedded preview at once, then the rendered mosaic for the window's pixel size. |
| V-3 | Toolbar: density segmented control (disabled beyond capacity, with an explanation), layout menu, aspect menu (Fit default), overlay toggles, Export, Info. |
| V-4 | Re-layout on resize, debounced (~150 ms). Frames are cached decoded at their **stored size** (a size-keyed cache would miss on every resize) and scaled on the GPU, with a memory cap: all 512 frames are ~375 MB RGBA, too much for iPhone or a QuickLook extension. |
| V-5 | Export: HEIC/JPEG/PNG, shown size or ×2, `fileExporter`; share sheet on iOS. The export is exactly what is displayed. When ×2 would upscale tiles beyond the stored frames (e.g. ×2 on a 5K window), the export goes ahead with a **soft warning** ("some tiles will be soft"), driven by an API that reports the worst upscale factor (Q-15). |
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
| **M3a Viewer** (`mosaickit-viewer` repository) | Viewer app, export, exported UTType, thumbnail extension | Stories S2–S6 pass on macOS and iOS |
| **M3b Creation in Tessera** | Imported type, "Create mosaic document" (one video, batch via A-9), "Open in viewer" | S1 |
| **M3c Preview extension** | Only if S-0 shows QuickLook does not render the JPEG prefix natively | I-4 |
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
| Q-13 | Weighted sampling (Custom, Classic) needs more frames in the middle than a uniform store holds once n is high: cap n, or accept a wider time error? | **Decided: cap the count** (A-6b) |
| Q-14 | What does the header of the embedded preview show when there is no source reference? The video path's header can draw the full path. | **Decided: the file name only** (F-9) |
| Q-15 | ×2 export on a large window upscales tiles past the stored frames: disable it, or warn? | **Decided: soft warning** (V-5) |
| Q-16 | Document size target: keep ≤ 10 MB median, or set it from S-0? The analysis estimate is 8–10 MB with ×1.5–2.5 uncertainty. | Set from S-0 measurements |

## 11. Risks

| Risk | Mitigation |
|---|---|
| Payload stripped by apps that re-encode JPEGs | Recipients still get the mosaic; document it; fallback format B |
| Users expect XXS on a 6K screen with a 512 document | Disabled segments with explanation; `full` capacity; re-extraction (P2) |
| Creation is slower than one mosaic | It replaces many; batch overnight; `accurate` only when needed |
| Viewer memory with 1024 frames | Decode at needed size; LRU cache with cap |
| Format lock-in mistakes | `formatVersion`, `decodeIfPresent`, golden payloads from v1 on |
| Privacy (frames + path in a shareable file) | Reference opt-in; mention in the Export/Share UI |

## 12. Review against the code (v0.4)

Checked on 2026-12-13 against `main` (79aee37). What the code confirms:

- Composition already consumes an `AsyncThrowingStream<(Int, CGImage), Error>`
  (`MetalImageProcessor.renderMosaic`; `generateMosaicStream` is public). Layout code does not use
  AVFoundation, and the sampling math (`calculateExtractionTimes`, `ShotPlanner`) is pure. A
  document is a new frame source, not a second engine.
- There is no ZIP or CRC-32 code in MosaicKit. `OutputTransaction` and `AutoScreen` are internal.

What changed in the PRD as a result:

| Finding | Change |
|---|---|
| Labels are burned into frames during extraction, from the time the decoder *returned* | F-5b: store unlabelled frames and returned times; label at compose time |
| Selection ignored tile size; Custom and Uneven tiles differ in size, so large tiles could get 362 px frames | A-6: size-aware selection |
| Weighted sampling cannot be honoured for high n with a uniform store | A-6b, Q-13: cap |
| Manifest first + "rewrite manifest and central directory only" is impossible; `OutputTransaction` rewrites the file anyway | F-12: whole-file rewrite |
| The header can draw the source path, which the preview would leak even without a source reference | F-9, Q-14: file name only |
| Header palette swatches open the video | F-5b: computed from stored frames |
| Re-sampling duplicates needs extra decodes | F-10: bounded, counted in the creation metric |
| Only layout positions have golden tests | A-7: pixel goldens first |
| Two global screen reads in `LayoutProcessor` | A-5: they take the canvas |
| Size-keyed frame cache misses on every resize | V-4: cache at stored size |
| ×2 export can exceed the stored resolution | V-5, Q-15: soft warning |
| M3 bundled a new repo, an app, two extensions and Tessera work | M3a / M3b / M3c |
