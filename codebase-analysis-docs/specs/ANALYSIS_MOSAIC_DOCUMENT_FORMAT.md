# Analysis: a re-layoutable mosaic document (`.mos`, working name)

Status: exploration, 2026-12-13. The companion PRD is
[`PRD_MOSAIC_DOCUMENT_FORMAT.md`](PRD_MOSAIC_DOCUMENT_FORMAT.md).
Decisions taken since (PRD §10): extension `.mosaic`, an independent viewer app
(`mosaickit-viewer`, its own repository), capacity 512,
conformance to `public.jpeg`. This analysis is kept as written; the PRD is authoritative.

**Idea.** Decode a video once. Store enough frames, at enough resolutions, in one file, so that a
viewer can compose any mosaic (density, layout, aspect, canvas size) without the source video.
One extraction gives many mosaics.

---

## 1. What MosaicKit already gives us

| Need | What exists | Gap |
|---|---|---|
| Decode N frames, oriented, scaled | `MetalMosaicGenerator.extractThumbnails` / `exportThumbnails`, `ThumbnailExtractionOptions` (`count` ≤ 10 000, `maximumSize`, `.uniform` / `.weighted`, `accurate`) | Only one size per call. No tiered (multi-size) extraction. |
| Screen-sized mosaic | `LayoutType.auto` and `autoTargetCount` (screen size, density, duration) | The screen is the **largest connected screen** (`AutoScreen.resolve`). `pinnedScreen` is internal, so a caller can't pass a window or canvas size. |
| Compose from frames | Metal composition, `MosaicPalette`, `OverlayProcessor` | Composition is fed by the video frame stream (`ThumbnailProcessor.processedFramesStream`). There is no public "compose from these images" entry point. |
| Header overlay | `VideoInput` (title, duration, size, fps, file size, `VideoMetadata.codec/bitrate`) | Must be persisted in the document, because the source may be gone. |
| Scenes | `ShotPlanner`, `.scenes.json` sidecar | Optional; could be embedded. |
| Atomic writes | `OutputTransaction` | Reusable as is (rules card #1). |

Conclusion: the engine is ~70 % there. The new parts are a **container format**, a **tiered
extractor**, a **frame selector** (choose n of N stored frames), a **public canvas parameter**, and
a **compose-from-document** entry point.

---

## 2. The central fact: count × tile area is constant

`autoTargetCount` fills a screen. When density goes up, the count goes up and the tiles get
smaller. Computed from the real formula (16:9 source):

| Screen | Duration | XXL | M | S | XXS |
|---|---|---|---|---|---|
| iPhone 1179×2556 @3 | 30 min | 11 tiles, 713 px | 42, 356 px | 84, 252 px | 168, 178 px |
| MacBook Air 2940×1912 @2 | 30 min | 24, 650 px | 94, 325 px | 189, 230 px | 378, 162 px |
| 5K 5120×2880 @2 | 30 min | 41, 800 px | 164, 400 px | 328, 282 px | 655, 200 px |
| 6K 6016×3384 @2 | 10 min | 39, 960 px | 157, 480 px | 314, 339 px | 627, 240 px |
| 6K 6016×3384 @2 | 2 h | 45, 897 px | 269, 366 px | 359, 317 px | 1000 (cap), 183 px |

(Tile widths are in pixels. Counts: 7 to 1000; tile widths: 120 to 960 px.)

So `count × width²` is about the screen area: ~26 M on a 5K, ~36 M on a 6K. **A few frames are
needed large; many frames are needed small.** Storing every frame at the largest size wastes
~4–8× the bytes. This drives the main design choice: a **resolution pyramid**.

---

## 3. Caveats (ranked)

1. **Sampling compatibility.** Today each mosaic samples its own timestamps: `.weighted` 20/60/20
   for `custom`/`classic`, `.uniform` for `auto`/`fixedGrid`, `ShotPlanner` with scenes on. A
   document stores one fixed set. A mosaic built from it picks the stored frames **nearest** to
   its ideal times. With N ≥ 2n stored frames the error is at most half a stored step (e.g. ~5 s
   in a 90-min film with 512 frames). It is invisible in practice, but the result is **not
   byte-identical** to a mosaic made from the video. The PRD makes this explicit.
2. **A ceiling on density.** You can't show more frames than were stored. With 512 frames, XS/XXS
   on a 5K/6K screen for long videos (500–1000 tiles) is out of reach. The viewer must disable
   those steps, or offer "re-extract more" when the source is reachable.
3. **Resolution ceiling.** A mosaic exported larger than the stored tiles allow is soft. This
   bounds "export as shown" to roughly a 6K canvas. Print-size exports need the source.
4. **Keyframe snapping.** Fast extraction snaps to the nearest keyframe within 1 s. With 512 frames
   on a short clip (GOP 2–10 s), many requests land on the same keyframe: duplicates. Use
   `accurate: true` when `duration / capacity` is below about 2 s, or deduplicate and store fewer
   frames. This costs throughput.
5. **Creation cost.** Extracting 512–1024 frames is about the cost of an S/XS mosaic, plus
   encoding 512+ small HEICs (hardware HEVC, est. 3–8 s). It must run off the generator actor
   (rules card #6), be cancellable per frame (#5), and pass the benchmark gate if it touches
   the shared extraction path.
6. **Memory in the viewer.** 1024 frames decoded at full tier size is ~1 GB. Decode lazily at the
   size the current layout needs (`CGImageSourceCreateThumbnailAtIndex` with
   `kCGImageSourceThumbnailMaxPixelSize`) and cache by (frame, size).
7. **Header and labels need metadata.** Title, duration, codec, bitrate, resolution and file size
   are stored in the manifest. Note: the header bitrate unit bug I-43 would be frozen into
   exported images. Fix I-43 first, or format the header at render time (preferred: store raw
   numbers, never pre-formatted strings).
8. **Privacy.** A document holds hundreds of frames of a video, plus possibly its path. Store the
   source path or bookmark only when the creator opts in. If the file is also a valid JPEG (see
   §5), uploading it to a web form uploads the whole frame payload too.
9. **HDR and color.** HDR sources would need 10-bit HEIC with HLG/PQ. v1: store 8-bit Display P3
   or sRGB (tone-mapped), as mosaics do today.
10. **Rotation and anamorphic sources.** Store display-oriented frames (I-1 is already handled by
    extraction) and the display aspect ratio in the manifest.
11. **Versioning.** The manifest is a persisted schema: version it from day one, decode with
    `decodeIfPresent` plus defaults (rules card #2), never rename raw values (#3).
12. **Name conflict.** `.mos` is already the **Leaf / Mamiya raw photo** extension, and macOS
    knows it as a camera RAW type. Don't use it. Candidates: `.mosaic`, `.vmosaic`, `.tessera`,
    `.mkdoc` (see PRD open question Q-1).
13. **Feature parity.** Animated GIF/WebP and previews (highlight reels) need the video. They are
    out of scope for documents.

---

## 4. Reducing file size without losing quality

### 4.1 Pyramid tiers (biggest win)

Store nested sets of frames. Each tier **doubles the count** and **shrinks the long side by √2**,
so every tier costs about the same pixel budget:

| Tier | Frames (cumulative) | Long side | n·w² |
|---|---|---|---|
| T0 | 64 | 1024 px | 67 M |
| T1 | 128 | 724 px | 67 M |
| T2 | 256 | 512 px | 67 M |
| T3 | 512 | 362 px | 67 M |
| T4 (optional) | 1024 | 256 px | 67 M |

The tiers are a nested uniform grid. The 1024 (or 512) times are cell-centered over 5–95 % of the
video, and T0 is every 16th of those (every 8th with a 512-frame capacity), and so on. For a
mosaic of n frames, the selector uses the smallest set of tiers with at least n frames. With
√2 steps, the tiles a 6K screen needs are never more than ~4 % bigger than the stored frames.
With 2× steps (×4 count) the worst case would be ~46 % upscaling, so the √2 steps are worth the
extra tier.

Higher tiers reuse lower-tier frames: a mosaic of 300 tiles uses the 256 frames of T0–T2 at their
own sizes plus 44 frames from T3. Large frames are downscaled; nothing is upscaled more than a few
per cent.

### 4.2 Codec: measured on the test fixture

Frames from `test_video.mp4` (720p H.264), mean bytes per frame at **equal quality** (PSNR
≥ 40 dB), measured with libheif/x265, libavif, libjpeg, libwebp on Linux:

| Long side | JPEG | HEIC | AVIF | WebP |
|---|---|---|---|---|
| 1024 px | 38 KB | **18 KB** | 20 KB | 24 KB |
| 256 px | 8.5 KB | **4.6 KB** | 5.0 KB | 5.0 KB |

HEIC is ~2× smaller than JPEG for large frames and ~1.8× for small ones. AVIF is close, but
ImageIO's AVIF *encoding* support needs checking on all targets. WebP would pull `libwebp` into
core (rules card #12). **Choose HEIC.** It is hardware-encoded and decoded on every macOS/iOS 26
device and already one of MosaicKit's output formats. Apple's encoder differs from x265, and
real films have more detail than the fixture, so treat these numbers as a lower bound (×1.5–2.5).

### 4.3 Size estimate

| Capacity | Fixture estimate | Real film (×2) | Flat alternative (all at 1024 px, HEIC) |
|---|---|---|---|
| 512 frames (T0–T3) | ~5 MB | ~8–10 MB | ~9–25 MB |
| 1024 frames (T0–T4) | ~8 MB | ~13–16 MB | ~18–50 MB |

Plus the embedded preview JPEG (~0.5–1.5 MB). A 512-frame document is about the size of **two
5K JPEG mosaics**.

### 4.4 Other levers

- **Quality per tier.** Small tiles hide artifacts, so use quality 0.6 for T0 and 0.5 for T3–T4.
- **Chroma 4:2:0, 8-bit.** This is already the default.
- **Crop letterbox bars** before encoding (detect black borders once, store the crop rect). This
  saves 10–25 % on scope films.
- **Deduplicate** identical frames (black, static titles, keyframe snapping). A hash alone is not
  enough; see §4.5.
- **Inter-frame coding of similar frames**: measured in §4.5. It gains little on the fixture and
  stays an experiment.
- **Atlas per tier** (all T4 frames tiled in one HEIC grid image) would save the ~0.4 KB of
  container overhead per item, which is ~8 % at 256 px. Optional, for v2.

### 4.5 Scenario: store similar image data once (Apple APIs)

Goal: use the similarity between frames, with Apple frameworks (Accelerate, Vision,
VideoToolbox, ImageIO, Core Image), so that image data shared by several frames is stored once.
There are three levels, from exact duplicates to shared content.

#### Level 1: duplicate frames stored once (recommended, P1)

Two frames that look the same are stored as one blob. The manifest points both frame entries to
it (`"blob": "frames/t2/0131.heic"`).

Detection must have two stages. A perceptual hash alone is not reliable. On 64 frames of the
fixture (512 px), a difference-hash (dHash) distance ≤ 4 flagged 10 pairs, but only 4–5 of them
were real duplicates (PSNR 42–52 dB). The others were different shots (PSNR 14–32 dB).

1. **Candidates (cheap):** a 64-bit pHash per frame. Downscale to 32×32 grayscale with
   **vImage** (`vImageScale_Planar8` after `vImageConvert_ARGB8888toPlanar8`), take a 2-D DCT
   with **vDSP** (`vDSP.DCT`), and keep the signs of the 8×8 low frequencies. Compare by
   Hamming distance (popcount). Compare only with frames in a window and with frames of the
   same cluster (below), not all n² pairs.
2. **Verification (exact):** on 64×64 RGB copies, compute MSE/PSNR with **vDSP**
   (`vDSP.distanceSquared`), or SSIM built from vDSP means and variances. Keep as a duplicate
   only above a threshold (proposal: PSNR ≥ 40 dB or SSIM ≥ 0.98 at 64×64, then a check at the
   tier size). The GPU alternative: `CIColorAbsoluteDifference` + `CIAreaAverage` (Core Image),
   or a Metal kernel next to the existing ones.

Policy choice (PRD Q-10). A mosaic that shows the same image twice looks like a bug, so a
duplicate can be handled two ways:
- **Alias**: store once, keep both times. The selector avoids putting both in one mosaic.
- **Re-sample** (preferred): replace the duplicate with a frame from elsewhere in its time slot
  (±½ step), so every stored frame is distinct. File size is the same, and mosaics get better.
  Alias only when the whole slot is static (slides, still camera, black).

Expected gain depends on the content. On the fixture it is ~7 % (4–5 of 64 frames). For
static-camera footage, screen recordings, slides, surveillance and talks it can reach 30–70 %;
for films with frames ~10 s apart it is small. Cost: about 1 ms per frame on the CPU, far below
the decode cost, and it runs after extraction, so the extraction hot path is not touched.

#### Level 2: shared content between similar frames (experiment, behind S-0)

Similar but different frames (shot / reverse shot in a dialogue, the same set or the same
presenter) share most of their pixels. An inter-frame codec stores the difference only:

1. **Cluster** frames by appearance: **Vision** `GenerateImageFeaturePrintRequest` (feature
   prints and their `distance(to:)`), or the pHash above for a cheaper version.
2. **Order** each cluster as a chain of nearest neighbours.
3. **Encode** each chain (≤ 8 frames) as a short HEVC sequence with **VideoToolbox**
   (`VTCompressionSession`: P-frames only, `AllowFrameReordering = false`, a key frame per
   chain), stored as one ZIP entry. An ImageIO HEICS image sequence is the other candidate; check
   in S-0 whether ImageIO uses inter-frame prediction for it.
4. **Decode** with `VTDecompressionSession`. Random access to the k-th frame of a chain costs up
   to k decodes, so decoded chains are cached.

Measured with x265 on the fixture (64 frames, 512 px, equal CRF):

| Encoding | CRF 26 | CRF 30 |
|---|---|---|
| Each frame on its own (as HEIC) | 1148 KB, 46.2 dB | 831 KB, 43.0 dB |
| Time order, chains of 8 | 1112 KB, 46.5 dB | 789 KB, 43.6 dB |
| Similarity order, chains of 8 | 1115 KB, 46.5 dB | 792 KB, 43.6 dB |
| Similarity order, chains of 16 | 1093 KB, 46.3 dB | 774 KB, 43.4 dB |

That is **only 3–7 % smaller**. Frames 1.4 s apart already share little, because of camera
motion, lighting changes and new shots; frames ~10 s apart in a film share even less. The cost is
high: a second codec path, slower random access, no use from the QuickLook extensions, and a
format variant to support forever. **Not worth it unless S-0 measures ≥ 20 % on a representative
corpus** (talk shows, lectures, screen recordings). Keep the manifest ready for it anyway
(`"encoding": "heic"` per blob) so it can be added without a major version.

#### Level 3: block-level dedupe (rejected)

Cut frames into 64×64 blocks and store identical blocks once. Lossy-decoded blocks are almost
never bit-identical, and near-identical blocks would need re-encoding with visible seams. The one
real case (letterbox bars) is better handled by the crop rect (§4.4).

---

## 5. The container: options

| Option | Pros | Cons |
|---|---|---|
| A. Package (directory bundle, `com.apple.package`) | Trivial to write; Finder shows it as one file | Breaks in email, web upload, some cloud drives; needs zipping to share |
| B. Store-only ZIP (like `.usdz`, `.sketch`, iWork) | One flat file; `unzip -l` for debugging; random access; 64-byte-aligned entries allow zero-copy `mmap` | Needs a small ZIP reader/writer (no public Foundation API; store-only plus CRC-32 is ~300 lines, no dependency) |
| C. Custom binary (header, index, blobs) | Simplest and fastest | Opaque to every tool |
| D. Multi-image HEIF (primary image = mosaic, other items = frames) | Finder and QuickLook show the mosaic with no extension | Custom metadata only through XMP/EXIF; tiers and manifest awkward; other apps re-saving the file silently drop the frames |
| **E. JPEG prefix + store-only ZIP payload** (precedent: Google *Motion Photo* appends an MP4 after a JPEG) | **The file is a valid JPEG** (the default mosaic) and a valid ZIP (offsets include the prefix). Any image viewer, web page or recipient without the app sees the mosaic. QuickLook may work with no extension if the type conforms to an image type | Tools that re-encode JPEGs (messengers, some uploaders) strip the payload; the privacy point in §3.8; ~1 MB of preview always paid |

**Recommendation: E, falling back to B.** It costs the same code as B (plus writing the JPEG
first), it degrades gracefully when shared, and it answers "embed a standard JPEG" by
construction. Whether to declare the UTType as conforming to `public.jpeg` / `public.image` is a
spike question (PRD S-0): it decides whether Finder and QuickLook need our extensions at all.

### 5.1 Layout of the file

```
[ JPEG: default mosaic, sRGB, quality 0.8, long side 2560 px ]   ← file starts here; viewers stop at EOI
[ ZIP local entries, stored (no compression), 64-byte aligned ]
    manifest.json            ← first entry; schema-versioned, Codable
    frames/t0/0000.heic …    ← tier 0
    frames/t1/…  …  frames/t4/…
    scenes.json              (optional)
[ ZIP central directory + end record ]                             ← readers start here
```

The preview's offset and length are also in the manifest, so the reader never parses the JPEG.

### 5.2 Manifest (sketch)

```json
{
  "format": "com.mosaickit.document", "formatVersion": 1,
  "generator": { "name": "MosaicKit", "version": "2.1.0" },
  "createdAt": "2026-12-13T10:00:00Z",
  "source": { "title": "…", "fileName": "…", "duration": 5423.4, "displayWidth": 1920,
              "displayHeight": 1080, "frameRate": 23.976, "codec": "hvc1",
              "bitrate": 8000000, "fileSize": 5400000000, "reference": null },
  "sampling": { "policy": "uniform", "range": [0.05, 0.95], "accurate": true },
  "crop": null,
  "tiers": [ { "index": 0, "longSide": 1024, "quality": 0.6 }, … ],
  "frames": [ { "id": 0, "time": 271.17, "tier": 0, "blob": "frames/t0/0000.heic",
                "width": 1024, "height": 576, "phash": "c3a1…" }, … ],
  "blobs": [ { "entry": "frames/t0/0000.heic", "encoding": "heic" }, … ],
  "palette": { "dominant": ["#1a2b3c", …] },
  "preview": { "offset": 0, "length": 812345, "configuration": { … MosaicConfiguration … } },
  "presentation": null
}
```

- Raw numbers only (no formatted strings), so the header is formatted at render time.
- `presentation` holds the viewer's last state (density, layout, aspect), so a document reopens as
  it was left. Writing it rewrites only the manifest and the central directory, not the frames.

---

## 6. Custom Mac file format: what it takes

1. **UTType**, exported by the app that owns the format (`UTExportedTypeDeclarations` in
   Info.plist), with identifier `com.<owner>.mosaic-document`, the extension, the MIME type
   `application/x-mosaickit-document`, and conformance: `public.data`, `public.content`, plus
   `public.jpeg` or `public.image` if S-0 confirms it is safe.
2. **Document type** (`CFBundleDocumentTypes`) with role *Viewer* (or *Editor* if `presentation`
   is saved), rank *Owner*.
3. In Swift: `extension UTType { static let mosaicDocument = UTType(exportedAs: "…") }`.
   MosaicKit (a package) can't export a type; the app does. MosaicKit only takes the identifier
   string as a constant.
4. **QuickLook** (§8) and optionally **Spotlight** (a `CSImportExtension` to index the title,
   duration and source file name).
5. **Custom icon**: the document icon from the asset catalog; Finder shows the thumbnail
   extension's output anyway.

---

## 7. Minimalist viewer app

SwiftUI, one multiplatform target (macOS 26 + iOS 26), `DocumentGroup(viewing:)` over a
read-only `FileDocument` (or `ReferenceFileDocument` if `presentation` is saved).

```
┌──────────────────────────────────────────────────────────────────┐
│ ◀▶  Density [XXL XL L M S XS XXS]  Layout [Auto ▾]  Aspect [Fit ▾] │  ⤓ Export  ⓘ
├──────────────────────────────────────────────────────────────────┤
│                                                                  │
│            mosaic, rendered at the window's pixel size           │
│        (re-laid out on resize, debounced ~150 ms)                │
│                                                                  │
└──────────────────────────────────────────────────────────────────┘
```

- **Density**: a segmented control. Steps beyond the stored capacity are disabled, with a
  tooltip ("needs more frames").
- **Layout**: Auto (default), Classic, Custom, Uneven, Grid (rows × columns stepper).
- **Aspect**: Fit window (default) / 16:9 / 4:3 / 1:1 / 21:9 / 9:16 / 3:4. On iPhone,
  "Fit" gives a portrait mosaic by construction.
- **Overlays**: header and timestamps toggles in a popover.
- **Export**: HEIC / JPEG / PNG, at the shown size (or ×2), through `fileExporter`. Share sheet
  on iOS.
- **Tile tap**: shows the timestamp; "Open source at this time" if the reference resolves.
- **Performance target**: re-layout under 250 ms for 300 tiles on an M1. Decode once per (frame,
  size), cache, compose on Metal.

Host: either a new tiny app or a "Viewer" scene inside Tessera (MPGen2). Tessera already creates
mosaics, so it is the natural *creator* and type owner (PRD Q-2).

---

## 8. QuickLook

macOS 26 / iOS 26 use app extensions (old `.qlgenerator` plug-ins are gone).

| Extension | API | What it does | Cost |
|---|---|---|---|
| Thumbnail | `QLThumbnailProvider` → `QLThumbnailReply(imageFileURL:)` or a drawing block | Reads the manifest's preview offset and decodes the JPEG prefix at the requested size (ImageIO thumbnail API) | ~60 lines; fast; no MosaicKit needed |
| Preview, data-based | `QLPreviewProvider` → `QLPreviewReply(dataOfContentType: .jpeg …)` | Returns the embedded JPEG | ~40 lines |
| Preview, view-based (v2) | `QLPreviewingController` with a SwiftUI/AppKit view | Live re-layout to the QuickLook panel size, with a density slider | Links MosaicKit + Metal in an extension; watch the memory limit |

If S-0 shows that conforming to `public.jpeg` makes Finder and QuickLook render the JPEG prefix
natively, the v1 extensions are optional. Ship the thumbnail extension anyway; it is cheap and
works whatever the conformance.

---

## 9. Frame internal format and resolution: summary

- **Codec**: HEIC, 8-bit 4:2:0, Display P3 or sRGB; quality 0.6 (T0) down to 0.5 (T4).
- **Resolution**: tiers of 1024 → 724 → 512 → 362 → 256 px (long side), 64 → 1024 frames.
  Never above the source's display size (a 720p source caps T0 at 720 px).
- **Capacity**: default 512 frames (T0–T3), enough for S density on any screen up to 6K
  (the user's "S count" intuition matches). Option of 1024 (T0–T4) for XS/XXS on large screens.
- **Preview**: baseline JPEG, sRGB, quality 0.8, long side 2560 px, the default `.auto`-style
  mosaic at M density for a 16:9 canvas, with header.

---

## 10. Open questions for the PRD

See PRD §10.
