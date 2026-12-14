# S-0 spike results (2026-12-13, M-series Mac, macOS 27.2, release build)

Raw data: `spike-results/spike-s0.md` and `spike-s0.json` (harness `Tests/MosaicKitTests/SpikeS0Tests.swift`).

## Corpus

| File | Content | Length | Display | Source | Sampling at 512 frames |
|---|---|---|---|---|---|
| 35m.mp4 | Nature reel, ~10 slow shots looping ~4× | 35.7 min | 2560×1440 | H.264 8-bit | fast (4.2 s apart) |
| 6m-vertical.mp4 | Phone clip, portrait | 6.0 min | 405×720 | H.264 8-bit | accurate (0.7 s) |
| Fujifilm X-T6 review | Talk / review (YouTube) | 13.2 min | 1620×1080 | **HEVC 10-bit**, BT.709 | accurate (1.55 s) |
| vid1.mp4 | Sports (biathlon broadcast) | 32.6 min | 1280×720 | H.264 8-bit | fast (3.8 s) |
| vid2.mp4 | TV documentary (motor racing) | 27.9 min | 1024×576 | H.264 8-bit | fast (3.3 s) |

**Missing:** a feature film (2 h, 1080p+, letterboxed) and a screen recording.

## (a) Size and codec

Mean KB per frame, PSNR against the uncompressed decode:

| Tier | Long side | HEIC q0.5 | HEIC q0.6 | JPEG at about the same PSNR as HEIC q0.5 |
|---|---|---|---|---|
| T0 | 1024 | 27–49 KB (36–44 dB) | 36–75 KB (38–47 dB) | 1.6–2.0× the HEIC bytes |
| T3 | 362 | 7–13 KB (33–38 dB) | 9–21 KB | 1.4–1.5× |
| T4 | 256 | 4–8 KB (31–37 dB) | 5–13 KB | about 1.4× |

- **HEIC is 1.4–2× smaller than JPEG at equal quality.** The gap is smaller for the small tiers. Choosing HEIC is confirmed.
- **Standard document (512 frames), PRD qualities (0.6/0.6/0.55/0.5):** 5.3–14.1 MB, median 10.2 MB.
- **Same documents at q0.5 for every tier:** 4.6–10.4 MB, median 8.5 MB.
- **Full document (1024 frames):** 7.4–18.2 MB.
- **The embedded preview adds about 1 MB.**
- **q0.6 overspends on clean sources:** the 10-bit review reaches 47 dB at T0. q0.5 still gives 36–44 dB at T0.
- **Recommendation:** use q0.5 for all tiers. That gives about 9.5 MB median including the preview, which meets ≤ 10 MB median and ≤ 15 MB p95.

**Multi-image HEIF (one file per tier) instead of one HEIC per frame.** 64 frames at 512 px, q0.5, measured on the fixture and on vid1:

| | Encode time | Size | Random-access decode |
|---|---|---|---|
| 64 single HEIC files | 30.5 ms per frame | 774 / 1266 KB | 3–5 ms |
| One 64-image HEIF | **2.8 ms per frame** | 710 / 1202 KB (−5–8 %) | 7–10 ms (`CGImageSourceCreateImageAtIndex`) |

Each single-file encode costs about 30 ms whatever the image size (362–1024 px all take 30–37 ms), so the cost is per file. One HEIF per tier is **10× faster to write** and 5–8 % smaller. **Recommendation:** store each tier (or chunks of about 64 frames) as one multi-image HEIF ZIP entry. A blob then points to (`entry`, `index`), which F-10b's indirection already allows.

## Creation time

T0–T3 extraction only, compared with an S-density Classic mosaic at 5120 px of the same file (same build, back to back):

| File | Extraction T0–T3 | S mosaic | Ratio |
|---|---|---|---|
| 35m | 5.5 s | 3.3 s | 1.7× |
| vid1 | 3.4 s | 2.5 s | 1.4× |
| vid2 | 2.9 s | 2.0 s | 1.5× |
| Fujifilm (accurate) | 9.5 s | 3.2 s | 3.0× |
| 6m-vertical (accurate) | 4.6 s | 0.8 s | 5.8× |

Encoding comes on top:
- 512 single HEICs: 16.5 s serial, 4.8 s in parallel.
- Multi-image HEIF: about 1.5 s.

**The ≤ 1.3× target is not reachable.** A realistic target is about 2× in fast mode with multi-image HEIF. In accurate mode it is 3–6×, which is the price of distinct frames on short videos.

## Keyframe collisions (validates A-2's 2 s rule)

Fast mode, distinct returned times out of the requested times:
- **512 frames:** all distinct in every fast-mode video (3.3–4.2 s apart).
- **1024 frames:** vid1 928 / 1024 (1.9 s apart) and vid2 843 / 1024 (1.6 s apart).

Collisions start below about 2 s spacing, so the automatic `accurate` threshold is right.

**10-bit HEVC in accurate mode:** 13 of 1024 frame requests failed with "Cannot Decode" (−11821 / −12911). Under A-1's strict rule the whole job would fail. Check whether the video path fails the same way, and decide between strict failure and a retry at the nearest decodable time.

## (c) Decode and compose 300 tiles (6016 px canvas, Classic, 289–310 cells)

| | Measured | Target |
|---|---|---|
| HEIC decode, per frame | 3–5 ms (T1–T4), 14–22 ms (T0) | |
| 300 frames, cold, parallel task group | 1.3–2.2 s (decoding barely runs in parallel) | first display < 500 ms, via the preview |
| `generateMosaicStream`, default style (shadow + mesh background) | **2.5–7.1 s** | re-layout < 250 ms |
| Same, no shadow and no mesh | 1.1–3.6 s | |

The current Metal renderer is a batch renderer. It copies each `CGImage` into a texture, commits in 20-frame buffers and reads the full canvas back into a `CGImage`. It is 5–30× too slow for interactive re-layout. The 10-bit source is the slowest, probably because its frames are 16-bit (not verified).

**Consequence for A-4 / V-4:** the viewer needs a texture-resident path. Frames stay as `MTLTexture` at their stored size, one GPU pass draws the screen-sized drawable, and nothing is read back. A `CGImage` is made only for export. This is the largest risk found; PR 6 must profile and design it. Make sure stored frames are 8-bit (F-4) before encoding, too.

## (d) Duplicates (Level 1)

Standard capacity, pHash Hamming ≤ 10 in a ±4 window, confirmed by PSNR ≥ 40 dB at 64×64:

| File | Hash candidates | Confirmed duplicates | Same returned time |
|---|---|---|---|
| 35m (looping nature) | 1297 | 29 (5.7 %) | 0 |
| 6m-vertical | 1891 | 91 (18 %) | 0 |
| Fujifilm talk | 437 | 2 | 0 |
| vid1 sports | 216 | 0 | 0 |
| vid2 documentary | 139 | 0 | 0 |

- **A Hamming distance ≤ 10 is far too loose as a candidate filter.** The pixel check is what decides. Tune the threshold to about 4–6 in PR 10.
- **Level 1 rates:** 0–18 %, highest on the static phone clip.
- **Level 2** (VideoToolbox chains) was not measured. Level 1 already finds few near-identical frames, and multi-image HEIF items are not inter-predicted: their size gain matches container overhead only. So the ≥ 20 % bar for Q-11 looks out of reach. **Recommendation:** drop F-10c from v1.

## (b) File and system integration (partial)

- `spike/make_mosaic.swift` writes a 2560×1440 baseline JPEG followed by a store-only ZIP with 64-byte-aligned entries and absolute offsets. The fixture file is 1.98 MB.
- `file` identifies it as a JPEG, `sips` reads 2560×1440, and `unzip -t` passes with no "extra bytes" warning.
- **Test UTType:** `com.mosaickit.spike-mosaic-document`, conforming to `public.jpeg`, exported by `spike/MosaicSpike.app` (ad-hoc signed, registered with `lsregister`). It resolves for `.mosaic`, and LaunchServices flags it "untrusted" because the app is outside /Applications.
- **QuickLook thumbnail** (`qlmanage -t`): rendered from the JPEG prefix by the system image generator, with no extension.
- **Hand checks (2026-12-14, by the maintainer):**

| # | Test | Result |
|---|---|---|
| 1 | Finder | Icon view: **generic icon**. Gallery view: mosaic thumbnail. Kind: "Mosaic document (spike)". |
| 2 | QuickLook panel | Mosaic shown at full resolution. |
| 3 | Double-click | The stub app (a command-line binary with no UI, run once) crashed Finder on first launch, then would not start; a double-click looks like a launch, then nothing happens. This is a defect of the stub, not of the format. A real app needs a proper bundle (`NSApplication`, signing). |
| 4 | Preview | **Does not open the `.mosaic` file, silently** (Open With → Preview: no window, no error message). The same bytes renamed `.jpg` open, and File → Export… as JPEG with no edits writes a byte-identical copy (`cmp`), so the payload is kept. After a rotation, Preview re-encodes the image (1440×2560, ~1.1 MB) and **strips the payload** (no ZIP found), both on save and on export. |
| 5 | Photos | **Refuses the `.mosaic` file** at import ("Impossible d'importer l'élément… format de fichier inconnu", reason "Erreur inconnue"). The `.jpg` copy imports, and **Export Unmodified Original** gives a byte-identical file (`cmp`), payload kept. |
| 6 | Mail (macOS, self-sent, image size "Actual Size") | Sender: the `.mosaic` shows as a generic "MOSAIC" document icon, the `.jpg` inline. Receiver: **both inline**. Both saved attachments are **byte-identical** (`cmp`), payload kept. |
| 7 | Messages (macOS → iPhone, self-sent) | Before sending: file bubbles "Image · 2 Mo". After sending: "Image · 274 ko". Saved on the iPhone and AirDropped back, the files arrive as **`.jpeg`** (extension lost) and **without the payload**: one is 1280×720, 274 KB (the recompressed copy Messages sends), the other 2560×1440, 934 KB, re-encoded. **Messages strips the payload and the extension.** (Files saved on the sending Mac are the local originals and prove nothing.) |
| 8 | AirDrop (Mac → iPhone → Mac) | Both `.mosaic` and `.jpg` come back **byte-identical**, extension kept, payload kept. |
| 9 | iCloud Drive (Mac → iPhone Files → Mac) | Round trip **byte-identical**, payload kept. On the iPhone (no app declaring the type there), Files shows the `.mosaic` as generic **"données" (data), 2 Mo**, with no thumbnail or preview; the `.jpg` opens normally. The conformance to `public.jpeg` only exists on devices with the owning app installed. |
| 10 | Web upload | **Skipped** (not done during the spike; to test before relying on S7 for web sharing). |

  Reading: QuickLook (thumbnail in gallery view, preview panel) renders the JPEG prefix with no extension, so I-4 (preview extension) is not needed. Icon view did not show the thumbnail, so **keep I-3 (thumbnail extension) at P0**, unless icon view only showed a stale cached icon.

- **Open:** whether Finder icon view shows the thumbnail after a QuickLook cache reset with "Show icon preview" on (#1); web upload (#10).

### Conclusion for (b)

- **QuickLook works with no extension** where the owning app is installed (gallery thumbnail, preview panel at full resolution). I-4 (preview extension) is not needed. Keep I-3 (thumbnail extension) until icon view is confirmed.
- **Conformance to `public.jpeg` does not make other apps accept `.mosaic`.** Preview fails silently and Photos refuses the import. On a device without the owning app (the iPhone here), the file is plain "data".
- **Under a `.jpg` name the file is an ordinary image everywhere**, and it keeps its payload until something re-encodes it.
- **Transport:**
  - **Keep the payload:** Mail (Actual Size), AirDrop, iCloud Drive, Preview export without edits, and Photos "Export Unmodified Original".
  - **Strip it:** Messages, which also drops the extension and sends 1280×720 at 274 KB, and Preview after an edit.
- **Consequence for the PRD:**
  - Keep F-1 (JPEG + ZIP) and the `public.jpeg` conformance; both cost nothing and give QuickLook.
  - **S7 is false as written.** A recipient without the app does *not* see the mosaic in a `.mosaic` file.
  - The viewer's share and export UI should offer two choices: **"Share image"**, a plain `.jpg` with no payload (smaller, and no frames leave, which also helps privacy); and **"Share document"** (`.mosaic`, for people with the app). (Photos, Mail, Messages, AirDrop, iCloud Drive, web upload).

  Reading for #4: conforming to `public.jpeg` does not make Preview open the custom extension. Preview's document types list concrete image types and appear not to accept a third-party subtype. The viewer app must handle open and export itself; recipients without it need the file renamed `.jpg`.

## Grid note (F-5)

A grid that is both nested and cell-centered can't be built exactly: a coarse cell center falls between two fine cell centers. The spike used tier k = indices with `i % stride == 0`, which shifts coarse frames by up to (stride − 1)/2 fine steps. F-5 should say which rule applies.

## Changes proposed for the PRD

| Item | Proposal |
|---|---|
| F-4, F-10b | One multi-image HEIF per tier (or per ~64 frames); blob = (entry, index) |
| F-7 | q0.5 for every tier |
| Size metric (Q-16) | Keep ≤ 10 MB median / ≤ 15 MB p95 (measured 8.5 MB median at q0.5, plus ~1 MB preview) |
| Creation metric | ≤ 2× an S mosaic in fast mode; accurate mode reported, not gated |
| Re-layout metric, A-4, V-4 | Texture-resident render path for the viewer; the batch renderer stays for export |
| A-1 | Decide what happens to undecodable frames in accurate mode (10-bit HEVC) |
| F-10c, Q-11 | No-go for v1 |
| F-5 | Define the nested-grid rule |
