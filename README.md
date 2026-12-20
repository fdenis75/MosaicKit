# MosaicKit

A high-performance Swift package for generating video mosaics with Metal-accelerated image processing. Extract frames from videos and arrange them into beautiful, customizable mosaic layouts with optional metadata headers.

![Platform](https://img.shields.io/badge/platform-macOS%2026%2B%20%7C%20iOS%2026%2B-blue)
![Swift](https://img.shields.io/badge/Swift-6.2-orange)
![License](https://img.shields.io/badge/license-Apache%202.0-green)
  
## Features

- 🚀 **Metal GPU Acceleration** - Hardware-accelerated mosaic generation on macOS, iOS, and macCatalyst
- 🎨 **Multiple Layout Algorithms** - Classic, custom, auto-screen, iPhone-optimized and fixed rows × columns layouts
- ⚙️ **Configurable Density Levels** - From XXL (minimal) to XXS (maximal) frame extraction
- 📦 **Multiple Output Formats** - JPEG, PNG, HEIF, and WebP (via the optional `MosaicKitWebP` product) with configurable compression
- 🔄 **Batch Processing** - Intelligent concurrency management for processing multiple videos
- 🎯 **Hardware-Accelerated Frame Extraction** - Uses VideoToolbox for optimal performance
- 📊 **Overlay Annotations** - Per-frame labels (timestamp, index), customisable metadata headers, watermarks, and Color DNA strips
- 🎬 **Video Preview Generation** - Create short highlight reels from any video, either exported to file or as a live `AVPlayerItem` composition
- 🧭 **Explicit job lifecycle control** - Track work with stable job and attempt IDs, and cancel, pause, or retry individual operations
- 🛡️ **Reliable outputs and validation** - Inputs/configurations are validated early (including a writable folder and free space), and generated files are committed atomically, with a publication strategy per destination (local disk, network share, iCloud) since 2.5.0

## Unreleased

### 2.6.1: header sizing with few thumbnails and on vertical outputs

Read [MIGRATING-TO-2.6.1.md](MIGRATING-TO-2.6.1.md). **Behavior change:** the metadata header of a mosaic with few, large
cells (4 thumbnails) or a vertical output is no longer oversized (text and height) or, in auto mode, a thin strip: the density
minimum is measured against `min(cell, width / 20)` for every layout, a raised header's text is capped at 1.5 times the
width-based size, and an auto header on a vertical output keeps 4 % of the canvas height. No API change.

### 2.6.0: structured errors that keep their cause

Read [MIGRATING-TO-2.6.0.md](MIGRATING-TO-2.6.0.md). **Behavior change:** errors now keep the underlying `NSError` chain and
say where they came from: `StageFailure` and `ErrorDiagnostics` carry the stage, the source, the ffmpeg exit code and the
tail of its stderr. Export and ffmpeg runs (start failure, temporary files, timeout, frame read, passthrough export, encode)
throw `.stageFailed(StageFailure)` on `MosaicError` and `PreviewError` instead of the generic "Export failed", so code that
matches those messages or cases must follow. `SourceRouter.copyStreams` keeps the diagnostics of its last failure, and
`FFmpegFallback.lastCopyDiagnostic(for:)` returns them. `SceneDetectionError` gains `detectorFailed` and `caused(by:)`,
built with `detectorFailed(wrapping:)` and `recordingCause(_:)`; it stays `Codable` and `Equatable`. **API break:** the new
enum cases (`MosaicError.stageFailed`, `PreviewError.stageFailed`, the two `SceneDetectionError` cases) stop an exhaustive
`switch` without `default` from compiling. Saved data does not change.

### 2.5.2: pin a client-driven batch (I-84)

Read [MIGRATING-TO-2.5.2.md](MIGRATING-TO-2.5.2.md). Additive, no break. A caller that generates a batch one video at a
time with `generateMosaic(for:config:)` (or the preview generator) can now call `config.pinnedForBatch(videos, runDate:)`
so every file gets its rank for `{index}` and one shared run date for `{date}`, `{time}`, `{year}`/`{month}`/`{day}` and the
default-name timestamp, as the batch entry points give. Without it nothing changes.

### 2.5.1: iCloud publication is opt-in (I-83)

Read [MIGRATING-TO-2.5.1.md](MIGRATING-TO-2.5.1.md). **Behavior change:** 2.5.0 published into an iCloud Drive or File
Provider folder (`~/Library/CloudStorage`) through `NSFileCoordinator` by default. That path has never been measured on a
real iCloud volume (open question Q14), so 2.5.1 publishes those folders as 2.4 did (the file is staged in the folder,
then renamed) unless you set `coordinatedPublication = true` on `MosaicConfiguration` / `PreviewConfiguration`. The
network-share strategy is unchanged and still automatic. Thumbnail export has no configuration and always publishes
locally. Saved configurations keep decoding (a missing key is `false`); `configId` does not change.

### 2.5.0, "Publication et métadonnées": reliable outputs, phase 3 (I-4, I-79 to I-82)

Read [MIGRATING-TO-2.5.0.md](MIGRATING-TO-2.5.0.md). The frame, composition and encode pipeline is unchanged and no
benchmark was run: per video the commit path adds a preflight and a destination probe cached for 60 seconds. Saved
configurations keep decoding (every new key is optional). **The network-share and iCloud publication paths have not been
measured on real volumes**; a manual test protocol is in the knowledge base (§F12).

- **Behavior change: a preview needs 500 MiB free by default, in every export mode (I-80).** Before, only `.ffmpeg`
  checked its temporary folder. `PreviewConfiguration.minimumFreeSpace` is `nil` (500 MiB), a number of bytes, or `0`
  (off). A shortage throws `PreviewError.insufficientDiskSpace` before any work; this matters on a nearly full iPhone.
  Mosaics check space only when `MosaicConfiguration.minimumFreeSpace` is set.
- **Behavior change: the ffmpeg low-space error is `PreviewError.insufficientDiskSpace`** (it was
  `invalidConfiguration`), and its threshold follows `minimumFreeSpace` instead of a fixed 500 MB.
- **Behavior change: batches sweep stale staging files (I-79).** `generateMosaicsforbatch`, `generateMosaicsForFiles` and
  `generatePreviewsForBatch` delete hidden `.mosaickit-*` files older than `staleStagingMaxAge` (default 24 hours, `nil`
  turns it off, never under 5 minutes) from the folders they write to and from the local staging folder, before they
  start. A file this process is writing, or that another process holds open (macOS), is never touched. The same sweep is
  public: `OutputMaintenance.removeStaleStaging(in:olderThan:recursive:)`.
- **Behavior change: `validateOutputLocation(for:)` also checks writability and space (I-80).** It throws
  `outputNotWritable` / `insufficientDiskSpace`; `planOutputs` reports `OutputWarning.folderNotWritable` and
  `.lowFreeSpace`. The generators run the same check only for outputs they will write, so `.skip` over a read-only folder of
  finished outputs still works.
- **Behavior change: the scene sidecar is written through `OutputTransaction`** (a staged, atomic file, like the
  manifest) instead of `Data.write(.atomic)`.
- **Publication follows the destination (I-4).** A local volume publishes by `rename`, and no-overwrite policies by
  `renamex_np(RENAME_EXCL)` (atomic, no empty file), falling back to `link(2)` and to the exclusive-create claim. A network
  share (SMB, AFP, NFS) is encoded in a local temporary folder, copied in 4 MiB chunks to a hidden name, then renamed. An
  iCloud Drive or File Provider folder is published inside a file coordination, with nothing hidden written in the
  synced folder, **only with `coordinatedPublication = true`** (off by default from 2.5.1; 2.5.0 had it on). The
  other strategies are chosen from the folder.
- **Opt-in file metadata (I-81):** `fileMetadata = OutputFileMetadata(copySourceDates:embedSourceInfo:includeSourcePath:finderTags:)`.
  Source dates, the source's name and `MosaicKit <version>` (XMP and TIFF in HEIC, JPEG, PNG and a GIF's first frame;
  software and description items in preview movies), Finder tags (macOS). Not possible in a WebP or HEICS file; the plan
  warns. It does not change `configId` or any output name.
- **Bookmarked output folders (I-82):** `OutputLocation.bookmarking(url)` on `outputLocation` (and `ffmpegTempLocation`
  for previews) keeps a sandbox grant across launches and follows a renamed or moved folder. The plain URL properties
  still work.
- **Source-break: new enum cases and a new field.** `MosaicError` and `PreviewError` gained `.outputNotWritable(URL)` and
  `.insufficientDiskSpace(URL, availableBytes:, requiredBytes:)`; `OutputWarning` gained `.folderNotWritable`,
  `.lowFreeSpace`, `.sourceDatesUnavailable`, `.sourceInfoNotEmbedded(format:)` and `.finderTagsUnavailable`;
  `PlannedOutput` has a `metadata` property and `OutputManifest.Output` a `metadata` property (an optional key, the
  manifest's `formatVersion` stays 1). Add cases or a `default:` to exhaustive `switch`es.

### 2.4.0, "Nommage": reliable outputs, phase 2 (I-73 to I-78)

Read [MIGRATING-TO-2.4.0.md](MIGRATING-TO-2.4.0.md). Everything is additive and opt-in except the first item: default
mosaic and preview names are unchanged, saved configurations keep decoding, and the frame, composition and encode
pipeline is unchanged.

- **Behavior change (📁): the animation's default file name (I-76).** `small -film_mosaic_<stamp>.gif` is now
  `film_small_10fps_<stamp>.gif` (`<name>_<gifSize>_<fps>fps_<timestamp>[_N].<ext>`), in the mosaic's folder. When the
  mosaic's name came from a `filenameTemplate` the animation is `<mosaic name>_<gifSize>_<fps>fps.<ext>`. The old name
  is reproduced by `animationFilenameTemplate = "{gifSize} -{name}_mosaic_{date:yyyy-MM-dd_HH-mm-ss}"`. Existing
  animations are not renamed; `OutputNaming.isGeneratedOutput` and `.skip` recognize both forms. Look animations up
  with `animatedOutputURL(for:)`.
- **Source-break: three enums gained a case.** `OutputWarning` (`.directoryTemplateIgnored(reason:)`,
  `.sourceRootUnavailable`), `PlannedOutput.Role` (`.manifest`) and `ExistingOutputPolicy` (`.skipIfUnchanged`). Add a
  case or a `default:` to exhaustive `switch`es. A payload that holds `"skipIfUnchanged"` cannot be read by 2.3.x.
- **`createOutputSubdirectory = false` with a folder template now says so (I-74).** `planOutputs` reports
  `OutputWarning.directoryTemplateIgnored`; the folder is the same as before. `outputFolderLayout`
  (`.automatic` default, `.baseFolder`, `.configurationSubfolder`, `.template`) states the rule outright.
- **`MosaicKitWebPEncoding` has a new requirement, with a default (I-76).**
  `encodeAnimatedWebP(frames:frameDelay:loopCount:)`; the default refuses any count but `0` with
  `invalidConfiguration` (at encode time, after the frames are decoded). `DefaultMosaicKitWebPEncoder` writes the count.
- **More tokens in every template (I-73):** `{parent}`, `{relativeDir}`, `{sourceExt}`, `{sourceId}`,
  `{sourceResolution}`, `{index}`, `{year}` `{month}` `{day}`, `{date:<pattern>}` (`{date:yyyyMMdd}`), `{frames}`,
  `{quality}` and `{configId}`; `{time}` in the mosaic file name; `{name}` and `{scenes}` in the mosaic folder template.
  Published in the `*TemplateTokens` lists. `{frames}` is the count the density rule asks for, not always the number of
  cells in the finished layout. `{index}` is the rank in a coordinator batch or in `planOutputs(for:)`.
- **Source tree (I-74):** `sourceRoot` (or the folder a scan started from, recorded on `VideoInput.sourceRoot`) and
  `mirrorSourceTree` copy the source's folders below the output folder; `{relativeDir}` places them in a template.
  `fullPathInName` and `mirrorSourceTree` are mutually exclusive.
- **`nameSanitization` (I-75):** `.strict`, `.standard`, `.minimal`, `.none`. Defaults keep today's names: mosaic
  `.standard`, preview `.strict`.
- **Animation templates and loop count (I-76):** `animationFilenameTemplate`, `animationOutputDirectoryTemplate`,
  `animationLoopCount` (`0` = forever, 0 to 65 535). Players read the loop count differently (a GIF "N" is N plays in
  some, N repeats in others).
- **`configId` and `constraints` (I-77):** `configId` is 8 hex digits for every setting that changes the pixels (also the
  `{configId}` token); it can change when a release adds such a setting. `MosaicConfiguration.constraints` and
  `PreviewConfiguration.constraints` publish the rules of `validate()` as data. `outputDirectory` is an alias of
  `outputdirectory`.
- **Manifest and `.skipIfUnchanged` (I-78):** `writeManifest` writes `<output>.mosaickit.json` beside the output (source,
  `configId`, configuration, kit version, run date). `existingOutputPolicy = .skipIfUnchanged` (needs `writeManifest`)
  keeps a file only when its manifest matches the source and `configId`, and otherwise regenerates it in place.

### 2.3.0, "reliable outputs", phase 1 (I-63 to I-71)

Read [MIGRATING-TO-2.3.0.md](MIGRATING-TO-2.3.0.md).

- **Behavior change: an absolute `outputDirectoryTemplate` is honored (I-63).** A template that starts with `/` and has
  no `{root}` (`/Volumes/Exports/{date}`) now replaces the output folder. It used to land *under* it, in mosaics and
  previews. `{root}` anywhere in the template still wins.
- **Behavior change: a template file name always ends in the format's extension (I-64).** The extension is appended
  unless the name already ends in it (`jpg`/`jpeg` and `heic`/`heif` count as the same): `clip.2020` becomes
  `clip.2020.heic`, and `x.jpg` for a HEIC mosaic becomes `x.jpg.heic`.
- **Behavior change: preview `{name}` honors `fullPathInName` (I-65)**, as mosaics do: the folder path, trimmed to
  200 bytes from the front, goes before the name.
- **Behavior change: reruns skip finished work, by name pattern (I-67).** The default is still `overwrite == false`,
  now `existingOutputPolicy == .skip`. The default file names hold the run timestamp, so `.skip` (and `.fail`) look
  in the resolved folder for an earlier `<name>_mosaic_*` or `<name>_preview_*` of the same video and return it.
  **A preview's folder and name carry no setting, so any earlier preview of the same video in that folder counts as
  done**, whatever its duration or format; mosaics of different settings that share a folder
  (`createOutputSubdirectory = false`, or a template without `{hash}`) count too. Use `.overwrite` to write the file again (with the default names that is a new timestamped file next to the old one).
- **`{date}` and `{time}` read the batch's run date everywhere (I-66)**, so a folder and a file name of one run agree;
  `{time}` is also a preview folder token. (The mosaic file name gets `{time}` in 2.4.0.)
- **`ExistingOutputPolicy` (I-67).** `existingOutputPolicy` on `MosaicConfiguration` and `PreviewConfiguration`:
  `.skip` (default), `.overwrite`, `.uniqueSuffix` (a free `name_N.heic`, claimed exclusively) and `.fail`
  (throws `fileExists` before decoding). `.overwrite` and `.uniqueSuffix` act on the exact name only: with the default
  timestamped names they do not touch an earlier run's file. Previews throw `MosaicError` for `.fail`
  (`fileExists`) and for collisions (`outputCollision`), not `PreviewError`. `overwrite` stays as a derived property and as a saved key;
  `existingOutputPolicy` is always saved and wins when a payload has both.
- **`planOutputs(for:runDate:)` (I-68)** on both configurations returns an `OutputPlan`: where each file goes, what
  will happen to it (`willGenerate`, `willSkip`, `willOverwrite`, `willRename`, `willFail`), videos that collide,
  and warnings. The generators plan with the same code. `OutputDisposition` is on `MosaicGenerationResult`,
  `PreviewGenerationResult`, `PreviewOutcome` and the new `MosaicGenerationOutcome`
  (`generateReportingOutcome(for:config:forIphone:)`). Both coordinators fail the second video of a batch that would
  write the first one's file with `MosaicError.outputCollision(_:firstSource:)`. New error case: exhaustive switches
  over `MosaicError` need it.
- **Thumbnails (I-69):** `ThumbnailExtractionOptions.existingOutputPolicy` (default `.overwrite`: unchanged).
- **`OutputNaming.isGeneratedOutput(_:)` (I-70)** tells MosaicKit's own default-named outputs apart, so a library scan
  can leave them out.
- **Names over 255 bytes (I-71)** fail early in `validateOutputLocation(for:)`, before decoding. `..` segments are an
  `OutputWarning` only.
- **Interrupted publication (I-4, partly):** an empty file at the final path counts as absent, and a failed rename
  removes the claim, so nothing is skipped forever.

The frame, composition and encode pipeline is unchanged; the new work is a per-video check before decoding.

## New in 2.2.1

- **Naming tokens are published** — `MosaicConfiguration.directoryTemplateTokens` / `.filenameTemplateTokens` and the same two lists on `PreviewConfiguration` give apps the tokens each template accepts, as `NamingToken` values (`name`, `placeholder`, `summary`). A test keeps each list equal to what the template resolves.
- **Token docs corrected** — the doc comments and guides no longer list the removed `{service}`/`{creator}` tokens, and now list `{exportMode}` (previews), `{scenes}` and the preview `{time}`. Resolution is unchanged, so no output name moves.

Clients upgrading from 2.2.0 can update their package dependency. See [MIGRATING-TO-2.2.1.md](MIGRATING-TO-2.2.1.md).

## New in 2.2.0

- **Documentation** — both MosaicKit and MosaicKitWebP have DocC catalogs. The Quick Start is checked with the Swift compiler, and the guides clarify WebP registration and how to cancel active generations.
- **Package maintenance** — CI checks formatting, SwiftLint and DocC. The cleanup removes unused private code and preserves the active test matrices.

Clients upgrading from 2.1.1 can update their package dependency. See [MIGRATING-TO-2.2.0.md](MIGRATING-TO-2.2.0.md).

## New in 2.1.1

`PreviewGeneratorCoordinator` can now choose the scene cache folder: `init(concurrencyLimit:sceneCache:)` and
`init(concurrencyLimit:sceneCacheRoot:)`, like `PreviewVideoGenerator` and `MetalMosaicGenerator`. The mosaic
coordinator factories gained the same two parameters. Additive, no breaks: see
[MIGRATING-TO-2.1.1.md](MIGRATING-TO-2.1.1.md).

## New in 2.1.0

Opt-in scene-aware mosaics and previews: `scenes` on `MosaicConfiguration` and `PreviewConfiguration` chooses where
frames come from, with the cell and extract counts unchanged and scenes off identical to 2.0.11. New `.detectingScenes`
status cases and `.sceneDetectionFailed` error cases break exhaustive switches: see
[MIGRATING-TO-2.1.0.md](MIGRATING-TO-2.1.0.md). MosaicKit ships no detector; register one with
`SceneDetectorRegistry.shared`.

## New in 2.0.11

Opt-in resumable preview export on macOS and iOS 27 (`PreviewConfiguration.enableResumableExport`). No API breaks:
see [MIGRATING-TO-2.0.11.md](MIGRATING-TO-2.0.11.md).

## New in 2.0.10

Upgrading? Read [MIGRATING-TO-2.0.10.md](MIGRATING-TO-2.0.10.md): clean your build folder once. No MosaicKit API
changes.

- **New WebP dependency.** `MosaicKitWebP` now builds [libwebp 1.6.0](https://github.com/SDWebImage/libwebp-Xcode)
  from source, replacing `webp.swift` and the `libwebp-ios` binary xcframework.
- **Fixed: swapped colors (I-55).** `encodeStillWebP` wrote red and blue swapped for BGRA images. The encoder now
  converts any input to sRGB RGBA first.
- Debug builds encode WebP much more slowly, because libwebp is compiled unoptimized. Release speed is unchanged.

## New in 2.0.9

Upgrading? Read [MIGRATING-TO-2.0.9.md](MIGRATING-TO-2.0.9.md): `.auto`, `.classic` and `.custom` mosaics change,
and spacing is automatic by default.

- **Behavior change: automatic spacing by default (I-54).** `LayoutConfiguration.spacing` defaults to `-1`
  (`automaticSpacing`): gaps of 2 % of the frame, widened up to 5 % to take up blank space. A value you set is now
  the actual gap. `.fixedGrid` and `.uneven` are unchanged.
- **Behavior change: `.custom` (I-53)** uses the MosaicKit 1.19 grids and counts again, fitted so the finished
  image has exactly the configured aspect.
- **Behavior change: `.classic` (I-53)** counts from width, density and duration, like `.auto`, and picks the grid
  closest to both that count and the aspect.

- **Behavior change: `.auto` thumbnail counts depend on the video's duration (I-52).** A Medium thumbnail of a 30-minute
  video is about `300 × √(screen width / 2500)` wide (100–400; phones are measured in points). Density multiplies the
  count, and duration does so slowly (cube root). Past 30 minutes the densities move one step down.
- **Even, centered grid.** Frames keep the source shape and the grid is centered, with equal margins on opposite sides.
- **Fast timestamps: at most one thumbnail per second of video.** With `useAccurateTimestamps`, only the number of
  distinct frames limits the count, and `.auto` labels show tenths of a second (`00:00:01.4`).

## New in 2.0.8

Upgrading? Read [MIGRATING-TO-2.0.8.md](MIGRATING-TO-2.0.8.md): new 3:4 aspect ratio.

- **New `AspectRatio.standardVertical` (3:4).** Mosaics whose finished shape is closest to 3:4 are now treated as 3:4
  (they were treated as 1:1 or 9:16) when the generator normalizes the aspect ratio.

## New in 2.0.7

Upgrading? Read [MIGRATING-TO-2.0.7.md](MIGRATING-TO-2.0.7.md): `.auto` frame counts and sizes.

- **Behavior change: `.auto` frame counts and sizes (I-51).** Rows now follow the real cell width, so portrait screens no
  longer get mostly blank cells. The minimum frame width is `base / √(density.factor / 2)` points, with `base` = the screen's
  shorter side in points / 5, clamped to 100–300 (was a fixed 200). Phones get more frames and a 5K display fewer. File names
  are unchanged. No API change.

## New in 2.0.6

Upgrading? Read [MIGRATING-TO-2.0.6.md](MIGRATING-TO-2.0.6.md): default preview file name.

- **Default preview file name is `<name>_preview_<yyyy-MM-dd_HH-mm-ss>.<ext>`**, as for mosaics, with one timestamp per
  batch. `overwrite == false` no longer skips an earlier preview unless a `filenameTemplate` gives a stable name.
  See [MIGRATING-TO-2.0.6.md](MIGRATING-TO-2.0.6.md).

## New in 2.0.5

Upgrading? Read [MIGRATING-TO-2.0.5.md](MIGRATING-TO-2.0.5.md): default width, default file names, `.auto` names.

- **Default width is 2000 px** for every `MosaicConfiguration` initializer (it was 5120, 2500 or 4000).
- **Default file name is `<name>_mosaic_<yyyy-MM-dd_HH-mm-ss>.<ext>`.** Every file of a batch shares one
  timestamp. The folder keeps the configuration hash. A `filenameTemplate` is unchanged.
- **`.auto` names drop the ignored width and aspect ratio:** folder `M_auto-5120x2880@2x`.
- **A version tag publishes the GitHub release** (`.github/workflows/release.yml`).

## New in 2.0.4

Upgrading? Read [MIGRATING-TO-2.0.4.md](MIGRATING-TO-2.0.4.md): `.auto` changes.

- **`.auto` fills the screen.** The mosaic has the screen's exact pixel size and as many letterboxed
  frames as stay readable: at least 200 points wide at the default density. `width` and the mosaic
  aspect ratio are ignored (I-50).
- **`.auto` file names carry the screen size** (`…_auto-5120x2880@2x`), so existing `.auto` mosaics are
  generated again.

## New in 2.0.3

Upgrading? Read [MIGRATING-TO-2.0.3.md](MIGRATING-TO-2.0.3.md): this release removes `postID`.

- **The ffmpeg cache holds its size limit and expires.** Files being written now count toward the limit, so parallel jobs
  can't overshoot it together, and preview extracts are covered too. A file unused for 48 hours is deleted, as is a partial
  file left by a killed run. Files being read are never deleted, so the folder can exceed the limit while they are.
- **Behavior change: movie colors are on by default in every initializer.** `MosaicConfiguration()` and
  `MosaicConfiguration(density:)` used to give a solid gray background. Pass `useMovieColorsForBg = false` to keep it.
- **The movie-color background no longer fades to transparent at its edges.** A video with a single
  dominant color no longer gets a fully transparent background.
- **Behavior change: the movie-color background is a mesh gradient** of five dominant colors taken from the
  middle of the video (25 % to 75 %), used as found; very dark and very light tones only when they dominate.
  Header text turns white or black to match unless `overlay.header.textColor` is set. Existing mosaics change
  only when regenerated with `overwrite`. The `DominantColors` dependency is gone.
- **Breaking: `postID` is removed** from `VideoInput` and `VideoSource`, with the `{postID}` filename token.
  Default filenames no longer start with it. See [`MIGRATING-TO-2.0.3.md`](MIGRATING-TO-2.0.3.md).
- **Behavior change: `fullPathInName` also applies to the `{name}` token** of a mosaic `filenameTemplate`.

## New in 2.0.2

- **Behavior change: timestamp and frame labels scale with their thumbnail.** The label text now spans about a quarter of the
  thumbnail's width at every mosaic width (it was too large on narrow mosaics and too small on wide ones).
- **Behavior change: label positions match their names.** `topLeft` and `topRight` labels used to be drawn at the bottom, and
  `bottomLeft` and `bottomRight` at the top.

## New in 2.0.1

- **`classic`, `custom` and `auto` layouts are coherent.** A longer video, higher density or wider mosaic never gives fewer thumbnails,
  cells are at least 50 px wide, `classic` follows the mosaic aspect, and `auto` now honors width and density
  (`auto` changed again in 2.0.4).
  Mosaics made with these layouts look different than with 2.0.0: read [MIGRATING-TO-2.0.1.md](MIGRATING-TO-2.0.1.md).
- **`LayoutType.iphone` is deprecated.**

## New in 2.0.0

- **Other formats through ffmpeg on macOS, opt-in.** `FFmpegFallback.enable(ffmpegBinaryPath:)` makes mosaics, previews and animations
  work for AVI, WMV, FLV, MKV, WebM and similar. AVFoundation stays the default; ffmpeg copies the streams into MP4 when the codec is
  decodable, and otherwise decodes only the frames and extracts needed. It replaces `TransportStreamRemuxer`.
- **Removed:** the API 1.x scheduled for removal (`GenerationJobController`, `generateallcombinations`, the array-based `ThumbnailProcessor`
  helpers and a few others) and `LayoutType.dynamic`.
- Upgrading? Read [MIGRATING-TO-2.0.md](MIGRATING-TO-2.0.md).

### Behavior changes

- 📁 Configurations that used `.dynamic` now decode as `.custom`, so their `configurationHash` and `{layout}` token change and their
  output path moves once.

## New in 1.19.0

Minor release on top of 1.18.0: HEVC transport streams on macOS through an opt-in ffmpeg remux. Additive API (`TransportStreamRemuxer`); defaults are unchanged and output names do not change. Upgrading from 1.18.x? [MIGRATING-TO-1.19.md](MIGRATING-TO-1.19.md) lists what can change for your app.

- **HEVC (and AV1, MPEG-4 Part 2) in MPEG-TS on macOS, opt-in.** Call `TransportStreamRemuxer.enable(ffmpegBinaryPath:)` once at startup. A transport stream AVFoundation can't read is then copied into MP4 by ffmpeg (`-c copy`, no re-encode) in a cache folder, and inspection, mosaics, animations, previews and thumbnails read that file. Output names don't change. A remote source is downloaded in full, once; the cache is reused across runs and capped at 20 GB by default (`clearCache()` empties it). H.264/MPEG-2 TS is never remuxed. Not available on iOS or Mac Catalyst. See [MIGRATING-TO-1.19.md](MIGRATING-TO-1.19.md).

## New in 1.18.0

Minor release on top of 1.17.0: MPEG transport streams (`.ts`) behind download links. No public API or configuration changes, defaults are unchanged, and output names do not change. Upgrading from 1.17.x? [MIGRATING-TO-1.18.md](MIGRATING-TO-1.18.md) lists what can change for your app.

- **MPEG-TS sources without a `.ts` extension.** A source whose path has no known video extension, such as `https://host/download/?fid=…` served as `binary/octet-stream`, or a local file without an extension, is now identified from its first 1 KB (one small range request, cached per URL). A transport stream is opened as `video/mp2t` instead of being forced to MP4, so on macOS H.264 and MPEG-2 TS links make mosaics, also with `reduceSourceReads`. Sources with a known extension aren't read for this.
- **Clear error for transport streams AVFoundation can't read.** On macOS, AVFoundation reads H.264 and MPEG-2 video from a transport stream, but not HEVC, AV1 or MPEG-4 Part 2; on iOS it reads no standalone transport stream at all. Such a source (sniffed, or named `.ts`/`.m2ts`/`.mts`) now fails with `VideoError.unsupportedCodec` naming the transport stream, instead of "Cannot Open" or "Source contains no video track".

## New in 1.17.0

Minor release on top of 1.16.2: opt-in low-data reads for remote mosaics. Nothing is removed or renamed, defaults are unchanged, and output names do not change. Upgrading from 1.16.x? [MIGRATING-TO-1.17.md](MIGRATING-TO-1.17.md) lists what can change for your app.

- **Low-data reads (opt-in).** `MosaicConfiguration.reduceSourceReads` (default `false`) reads as little of the source as possible: an `http`/`https` source is read with small on-demand byte-range requests instead of AVFoundation's loader, which reads about 0.5 MB ahead on every seek, and every frame (mosaic, animation, palette swatches) comes from the nearest keyframe. Measured at 25 Mbit/s: a 10-minute 1080p source goes from 35 MB to 17 MB per mosaic, a 4K source with 4 s keyframe spacing from 215 MB to 20 MB. Tiles can repeat when keyframes are farther apart than the sampled frames. It can't be combined with `useAccurateTimestamps`, isn't part of `configurationHash` (no output names change), and doesn't apply to previews. The server must support byte-range requests. See [MIGRATING-TO-1.17.md](MIGRATING-TO-1.17.md).
- **`MosaicConfiguration.minimal()`** returns a copy with no metadata header, a solid background and no ColorDNA strip.

## New in 1.16.2

Patch release: fixes `.ffmpeg` preview export from a terminal. No public API, configuration or output name changes, so there is no migration note.

- **`.ffmpeg` preview export no longer hangs when run from a terminal (I-32).** ffmpeg inherited the terminal as stdin and was stopped by job control at startup, so CLI runs froze at about 30 % until the stall watchdog failed them. MosaicKit now gives ffmpeg `/dev/null` as stdin and passes `-nostdin`. No API change.

## New in 1.16.1

Patch release: fixes the iOS build of 1.16.0, which failed because `NET_RT_IFLIST2` and `proc_pid_rusage` do not exist in the iOS SDK. Remote read metering now uses those on macOS only; on iOS and Mac Catalyst it sums the 32-bit `getifaddrs` counters (they wrap at 4 GiB) and reports no process disk reads. **Use 1.16.1 instead of 1.16.0 on iOS.** No API change, no migration note.

## New in 1.16.0

Minor release on top of 1.15.2: remote read metering. Nothing is removed or renamed, and output names do not change. Upgrading from 1.15.x? [MIGRATING-TO-1.16.md](MIGRATING-TO-1.16.md) lists what can affect an app.

- **Remote read metering (#92).** When a source is remote (an `http(s)` URL, or a file on an SMB/NFS/AFP/WebDAV volume), MosaicKit logs the bytes received while it was processed, per operation and file and as a batch total, in the `com.mosaicKit` / `remote-io` OSLog category. New public API: `RemoteSourceInfo`, `RemoteReadRecord`, `RemoteReadFileTotal` and `RemoteReadLedger.shared`. The figures come from system counters (see [Remote read metering](#remote-read-metering) for what is exact and what is estimated). `MOSAICKIT_REMOTE_IO=0` disables it.

## New in 1.15.1

Patch release on top of 1.15.0: test-suite housekeeping only. No library code, public API, configuration or output name changes, so there is no migration note.

### Tests

- **Test input paths consolidated.** Tests no longer hard-code paths to local or remote files, and no longer read ad-hoc variables. Every external input comes from one helper, `Tests/MosaicKitTests/TestEnvironment.swift`, whose table is also summarised in `CLAUDE.md` and `AGENTS.md`:
  - `MOSAICKIT_LOCALVIDEO1` … `MOSAICKIT_LOCALVIDEO4`: video files.
  - `MOSAICKIT_LOCALFOLDER`: folder of videos.
  - `MOSAICKIT_LOCALPLAYLIST`: `.m3u8` playlist.
  - `MOSAICKIT_OUTPUTFOLDER`: where tests write outputs (default: a temporary directory).
  - `MOSAICKIT_FFMPEG_PATH`: ffmpeg binary.
- **Renamed variables.** If you run the opt-in suites, update your environment: `MOSAICKIT_TEST_VIDEOS_DIR`, `PREVIEW_FOLDER`, `PREVIEW_CANCELLATION_TEST_DIR` and `MOSAICKIT_STRESS_SOURCE` are now `MOSAICKIT_LOCALFOLDER`; `MOSAIC_TEST_VIDEO` is `MOSAICKIT_LOCALVIDEO1`; `MOSAIC_TARGET_FOLDER` and `MOSAICKIT_PLAYLIST_OUTPUT` are `MOSAICKIT_OUTPUTFOLDER`; `MOSAICKIT_PLAYLIST` is `MOSAICKIT_LOCALPLAYLIST`; `FFMPEG_PATH` is `MOSAICKIT_FFMPEG_PATH`; `PREVIEW_COMBO_RUN`, `PREVIEW_RECURSIVE` and `MOSAIC_TEST_MAX_CONCURRENT` are `MOSAICKIT_PREVIEW_COMBO_RUN`, `MOSAICKIT_PREVIEW_RECURSIVE` and `MOSAICKIT_COMBO_MAX_CONCURRENT`.
- **Benchmark invocation changed.** `MOSAICKIT_BENCHMARK` is now a switch: `MOSAICKIT_BENCHMARK=1 MOSAICKIT_LOCALFOLDER=/path/to/videos swift test -c release --filter BenchmarkTests`. `MOSAICKIT_BENCHMARK_JSON` is replaced by `MOSAICKIT_OUTPUTFOLDER` (writes `Benchmark/benchmark.json`).
- **CI fix.** The playlist end-to-end test ran on CI against a path that only exists on one machine and failed; it is skipped again unless `MOSAICKIT_LOCALPLAYLIST` is set.

## New in 1.15.0

Minor release on top of 1.14.0: remote download links work as video sources. Nothing is removed or renamed, and output names of local files do not change. Upgrading from 1.14.x? [MIGRATING-TO-1.15.md](MIGRATING-TO-1.15.md) lists what can affect an app.

### Fixes and new API

- **Remote download links (I-30, #85).** An `https` source without a file extension, served as `application/octet-stream` (such as `https://host/download/?fid=…`), now opens: MosaicKit tells AVFoundation to read it as MPEG-4. Its file size comes from a one-byte range request, so the `.fileSize` and `.bitrate` header fields are filled. New `VideoInput.outputBaseName` and `validateOutputLocation(for:)` on `MosaicConfiguration` and `PreviewConfiguration`. See [MIGRATING-TO-1.15.md](MIGRATING-TO-1.15.md).

### Behavior changes

- 📁 Outputs of an extensionless remote URL are named from the supplied `title` (path separators become `_`, leading dots are dropped), or `<last path component>-<8 hex of the URL's SHA-256>`, instead of `download` for every link. Local files and remote URLs with a video extension keep their names.
- A remote source with no local output folder (`outputdirectory` / `outputDirectory` unset) now throws `invalidConfiguration` before any I/O, instead of failing while writing.

## New in 1.14.0

Minor release on top of 1.13.0: a public thumbnail extraction API. Nothing is removed or renamed, mosaic output does not change, and output names do not change. Upgrading from 1.13.x? [MIGRATING-TO-1.14.md](MIGRATING-TO-1.14.md) lists what can affect an app.

### New API

- **Thumbnail extraction** — `MetalMosaicGenerator.extractThumbnails(for:options:)` returns `[VideoThumbnail]` (index, decoded time, `CGImage`), `extractThumbnailImages(for:options:)` returns `[CGImage]`, and `exportThumbnails(for:options:to:)` writes one image file per frame to a directory (a new one under the temporary directory by default) and returns a `ThumbnailExport` (#83). `ThumbnailExtractionOptions` sets the count, size box, sampling (`.uniform` or the mosaic's `.weighted`), accuracy, file format and quality. No mosaic is built; no output names change.

### Deprecations

- The deprecated `ThumbnailProcessor` frame helpers (`extractThumbnails`, `extractFramesStream`, `extractThumbnailsUI`) stay deprecated and now point to `MetalMosaicGenerator.extractThumbnails(for:options:)`.

## New in 1.13.0

Minor release on top of 1.12.0: one new header option and a monotonic mosaic progress bar. Nothing is removed or renamed, and output names do not change. Upgrading from 1.12.x? [MIGRATING-TO-1.13.md](MIGRATING-TO-1.13.md) lists what can affect an app.

### New API

- **`HeaderConfig.filePathShowsFileNameOnly`** (I-29, #81) — default `false`. When `true`, the header's `.filePath` row prints `Path: <file name>` instead of the full path. Configurations saved before this option still decode.

### Behavior changes

- **`.creatingMosaic` progress is 0.02 → 0.9 and monotonic** (I-28, #81) — it used to jump from 0 to about 0.745, reach about 0.999, then fall back to 0.9 at `.savingMosaic`. Apps that map progress ranges to phases (for example `progress >= 0.7` as "creating mosaic") need to adjust.

## New in 1.12.0

Minor release on top of 1.11.0: a new layout type, `LayoutType.uneven`, that shows frames at several sizes. Nothing is removed or renamed, other layouts render as before, and output names of existing configurations do not change. One source break: an exhaustive `switch` over `LayoutType` needs an `.uneven` branch. Upgrading from 1.11.x? [MIGRATING-TO-1.12.md](MIGRATING-TO-1.12.md) lists what can affect an app.

### New API

- **`LayoutType.uneven`: tiles in several sizes** (plan U-1 to U-3, #77, #78, #79) — a bento grid where every larger tile is a whole multiple of the smallest (2 × 2, 3 × 3 … unit tiles), so frames are never cropped or distorted and the grid has no holes. The width is exact; the height is as close to `width / aspectRatio` as whole tiles allow. Density sets the frame count as for `.custom` and the largest tile: `XXL`/`XL` 2 ×, `L`/`M` 3 ×, `S`/`XS` 4 ×, `XXS` 5 ×. Each frame is decoded at its own tile size (plan U-3), so small tiles are not shrunk from a large decode. Fewer than 12 frames, or a source aspect outside 0.2…5, use the classic layout; `forIphone` still selects the iPhone layout. Output goes to a new folder (`5120_M_16-9_uneven`); other layouts are unchanged. Source note: `LayoutType` has a new case, so an exhaustive `switch` over it needs an `.uneven` branch (or a `default`); a configuration saved with `"uneven"` does not decode in older MosaicKit versions. Design: `codebase-analysis-docs/specs/SPEC_UNEVEN_TILES_LAYOUT.md`.

### Behavior changes

- **A fixed grid reserves a tall fixed header** (U-2, #78) — with `.adaptCanvas` and `overlay.header.height = .fixed(h)`, the room kept for the header below the 16,384 px texture limit is now at least `h` (it was always `0.10 × width + 32`). Only grids that previously failed at render time because canvas plus header exceeded the limit change: they are planned a little shorter.

### Docs

- **Uneven tiles docs** — README layout sections, DocC `LayoutAlgorithms`, and [MIGRATING-TO-1.12.md](MIGRATING-TO-1.12.md).

### Internal

- **Opt-in benchmark scenarios** for the uneven layout (`MOSAICKIT_BENCHMARK_UNEVEN=1`).

### Known issue

- **Native preview export can stall under macOS background scheduling** (I-26), unchanged. See the `PreviewExporting` article.

## New in 1.11.0

Minor release on top of 1.10.0: a new layout type, `LayoutType.fixedGrid`, and the API to plan it. Nothing is removed or renamed, other layouts render as before, and output names of existing configurations do not change. One source break: an exhaustive `switch` over `LayoutType` needs a `.fixedGrid` branch. Upgrading from 1.10.x? [MIGRATING-TO-1.11.md](MIGRATING-TO-1.11.md) lists what can affect an app.

### New API

- **`LayoutType.fixedGrid`: choose the number of rows and columns** (plan G-1 to G-5, #68–#72) — `LayoutConfiguration.fixedGrid(rows: 4, columns: 6)` lays out exactly `rows × columns` cells, in time order. With the default fit mode (`.adaptCanvas`) the canvas height follows the grid, so every cell has the video's aspect ratio and no frame is distorted, cropped or letterboxed; `MosaicConfiguration.width` is a maximum (the canvas is trimmed to whole cells, and shrunk if the grid would exceed the 16,384 px texture limit). Density is ignored for the frame count. `forIphone` does not override a grid. Requests that cannot work (more than 50 rows or columns, more than 1000 cells, frames under 40 px) fail with a clear `invalidConfiguration` before anything is decoded (`invalidVideo` when the video itself cannot fill the grid: unknown dimensions, or fewer distinct frames than cells); `LayoutProcessor.planFixedGrid` gives the same answer as data, for a live preview. `fit: .letterbox` and `.stretch` (plan G-4) keep the configured aspect ratio instead (the final image, header and ColorDNA strip included, is exactly `width × width/aspect`): `.stretch` needs cells within `aspectTolerance` (2 %) of the video's aspect, `.letterbox` adds bars and needs the picture to fill at least `minimumFill` (50 %) of each cell; a request that does not work fails with up to three grids that would. `fit: .crop` fills every cell instead: each frame is cut to the cell's aspect, keeping the center (zero-copy), and the request fails like letterbox when less than `minimumFill` of the picture would survive. New public types: `GridSpecification`, `GridFitMode`, `FixedGridPlan`, `FixedGridIssue`, `FixedGridNote`; new `LayoutConfiguration.grid` and `LayoutConfiguration.fixedGrid(rows:columns:fit:aspectRatio:spacing:)`; new helpers `LayoutProcessor.planFixedGrid(_:sourceAspectRatio:mosaicAspectRatio:mosaicWidth:spacing:reservedHeight:overlayHeight:)`, `LayoutProcessor.fixedGridCanvasWidth(requestedWidth:mosaicAspectRatio:)` and `ThumbnailProcessor.metadataHeaderHeight(for:width:height:thumbnailHeight:forIphone:headerConfig:)` (the exact header height a fixed-aspect preview needs). Output folders and file names of the other layouts do not change; a grid's hash names the grid (`5120_M_16-9_fixedGrid-4x6-sp4`). Design: `codebase-analysis-docs/specs/SPEC_FIXED_GRID_LAYOUT.md`. Source note: `LayoutType` has a new case, so an exhaustive `switch` over it needs a `.fixedGrid` branch (or a `default`).

### Behavior changes

- **A watermark too tall for the canvas is shrunk** (G-3, #70) — a text or image watermark is still `scale` of the canvas width, but when it would not fit the canvas height with its margin (a very wide, short canvas such as a one-row grid) it is reduced to 80 % of the height instead of overflowing. Every canvas where the watermark already fitted renders unchanged.

### Docs

- **Fixed grid docs** (plan G-6, #74, #75) — README layout sections, DocC `QuickStart` and `LayoutAlgorithms`, a SwiftUI live-preview example (`Examples/FixedGridPreviewExample.swift`) that draws `planFixedGrid`'s cells in a `Canvas`, and [MIGRATING-TO-1.11.md](MIGRATING-TO-1.11.md).

### Internal

- **Repository agents** (#73) — the project's Claude Code agents (`benchmark-gate`, `release-notes`, `kb-doc-keeper`, …) are committed under `.claude/agents/`, and CLAUDE.md/AGENTS.md describe the two-repository workflow.
- **Steadier CI** — the export watchdog test waits 20 s on loaded runners.

### Known issue

- **Native preview export can stall under macOS background scheduling** (I-26), unchanged. See the `PreviewExporting` article.

## New in 1.10.0

Minor release on top of 1.9.1: nothing in the public API is removed or changed, and no output file name changes. Upgrading from 1.9.x? [MIGRATING-TO-1.10.md](MIGRATING-TO-1.10.md) lists the two things that can affect an app.

### New API

- **`discoverVideosReportingFailures(in:recursive:metadataConcurrency:)`** (I-17) — new discovery function that keeps going past files it can't inspect (an `.mkv` AVFoundation can't read, a corrupt file, an undecodable codec on iOS). It returns a `VideoDiscoveryReport` with `videos` (inspected, in filename order) and `failures` (`VideoDiscoveryFailure` with the file `url` and the `error`). `discoverVideos(in:recursive:metadataConcurrency:)` is unchanged: it still throws on the first failing file.

### Behavior changes

- **`MetadataField.colorPalette` now renders** (I-10) — a header with `.colorPalette(swatchCount:)` used to ignore the field. It now draws that many color swatches (at most 32): the average color of frames spread evenly over the video. The extra sampling (a few small frames) runs only when the header has the field, so existing configurations are unaffected. Header height and layout don't change, so mosaics that already listed `.colorPalette` gain the swatches in the header's right corner.

### Internal

- **Faster CI** (#62) — the iOS Simulator check takes about 4 minutes instead of 9.5. The six end-to-end animated-export tests run in a nightly workflow run (and on demand with `gh workflow run Swift --ref <branch>`) instead of on every push and pull request; the fast synthetic-frame encoder tests always run. Two diagnostic CI steps were removed and the HEIC integration test uses fewer frames.

### Known issue

- **Native preview export can stall under macOS background scheduling** (I-26), unchanged. See the `PreviewExporting` article.

## New in 1.9.1

Patch release on top of 1.9.0 (F-8a, F-8b: overlay robustness and preview quality mapping). Nothing in the public API changes. See the "Changes in 1.9.1" section of [MIGRATING-TO-1.9.md](MIGRATING-TO-1.9.md) for who is affected.

### Behavior changes

- **Preview quality maps to export presets by range** (I-5) — with no explicit `exportPresetName` (a config decoded without that key, or set to `nil`), `VideoFormat.exportPreset(quality:)` used to match exact values such as 0.9 and 0.8, so 0.85 or 0.6 silently exported as Passthrough. It now covers the whole range: 0.95+ HEVC highest, 0.85+ HEVC 1080p, 0.75+ H.264 highest, 0.65+ H.264 1080p, 0.55+ medium, 0.45+ low, 0.35+ 540p; only qualities below 0.35 are Passthrough. The exact values that worked before keep their preset. Exports whose quality fell between the old values change.
- **SJS export with no explicit preset** (I-6, I-7) — the codec is chosen by quality range (0.875+ HEVC, 0.625+ H.264 High, 0.375+ Main, below Baseline) instead of exact values, `PreviewExportDescription` reports the same codec, and the writer uses the size the video composition renders (for portrait sources the estimate used landscape bounds, which squeezed the output).
- **A saved `ColorDNAConfig` height below 8 is clamped when decoded** (I-18) — `"height": 0` used to decode as-is, so the strip was silently never drawn; it now decodes as 8 like the initializer. A non-finite height is treated as 8.
- **Skipped overlays are logged** (I-18) — when a Color DNA strip or a watermark is requested but can't be drawn, `MetalMosaicGenerator` logs a warning (subsystem `com.mosaicKit`) and still returns the mosaic without it.

### Docs

- **Docs: prefer `VideoInput(from:)`** (I-19) — the `VideoInput(url:…)` documentation now says it never throws and returns only the values you passed when inspection fails; the README shows `VideoSource(url:title:).inspect()` for a custom title.

## New in 1.9.0

Upgrading from 1.8.x? [MIGRATING-TO-1.9.md](MIGRATING-TO-1.9.md) lists every change that can break an app, who is affected, and how to adapt.

### Behavior changes

- **Preview default file names are deterministic** (I-12, #54) — the default name no longer contains the run timestamp (`_preview_<name>_<config>.<ext>` instead of `…_<yyyy-MM-dd_HH-mm-ss>_.<ext>`), so `overwrite == false` now skips a preview that already exists. Previews saved under the old names are not recognized and are regenerated once. The timestamp is available as the opt-in `{time}` token (`HH-mm-ss`) of `PreviewConfiguration.filenameTemplate`; a template with `{time}` never matches an earlier run.
- **`{aspectRatio}` renders as `16-9`** (I-11, #54) — in `MosaicConfiguration` directory and filename templates the token no longer inserts a colon (`16:9`), which Finder shows as `/` and SMB or exFAT reject. Outputs of users of the token move, and so do animation names derived from the mosaic name.
- **`LayoutType.dynamic` is deprecated and laid out as `.custom`** (I-8, #55) — the old algorithm produced overlapping rows and clipped cells. Configurations that store `"dynamic"` still decode; a one-time warning is logged, and `LayoutType.allCases` no longer lists it. Output for `.dynamic` users changes to the `.custom` layout. Removed in 2.0.
- **`.auto` layout works on small screens** (I-9, #55) — it now measures the screen in pixels throughout (the minimum cell is 160 points), so an iPhone no longer ends with 0 columns and an empty layout; the automatic frame count is at least 4. On a desktop the canvas is now the screen's pixel size (for example 3024 px wide on a 2x display, where it used to be 1512).
- **iOS fails fast on undecodable H.264** (I-22, #56) — inspecting a video whose H.264 profile iOS cannot decode (High 10, High 4:2:2, High 4:4:4) now throws the new `VideoError.unsupportedCodec(URL, String)`, which names the codec and suggests re-encoding, instead of every frame extraction failing later. Every sample description of the track is checked. macOS and Mac Catalyst are unaffected. Code that switches exhaustively over `VideoError` needs a new case.

### Internal

- The Swift workflow is skipped for docs-only changes (#52).
- The 1.8.0 migration guide, [MIGRATING-TO-1.8.md](MIGRATING-TO-1.8.md), was added (#57).

### Known issue

- **Native preview export can stall under macOS background scheduling** (I-26), unchanged from 1.8.0. See the `PreviewExporting` article.

## New in 1.8.0

Upgrading from 1.7.x? [MIGRATING-TO-1.8.md](MIGRATING-TO-1.8.md) lists every change that can break an app, who is affected, and how to adapt.

### Behavior changes

- **Rotated (portrait phone) sources report display dimensions** — inspection now applies `preferredTransform` to `naturalSize` (I-1, #50). `VideoInput.width` / `height` and the header "Resolution" field used to show the stored size (1920×1080 for a phone clip) and now show the displayed size (1080×1920). Mosaic cells for portrait clips are portrait instead of stretching rotated frames into landscape cells. Code that assumed `width > height` for phone footage needs a look.
- **ffmpeg preview export keeps the source frame rate** — HEVC export (`.hevc`, `.hevcVideoToolbox`) no longer forces `-r 30` (I-3, #49), so 24, 25, 50 and 60 fps clips stay as they are.
- **ffmpeg preview export preserves aspect ratio** — `ExportMaxResolution.scaleFilter` now bounds each axis (W/H swapped for portrait sources) and adds `force_original_aspect_ratio=decrease:force_divisible_by=2` (I-2, #49). A 3840×1600 source capped at 1080p now comes out 1920×800 instead of a stretched 1920×1080. The filter string changed, so anything that pins it must be updated.
- **ffmpeg HEVC pixel format** — libx265 now gets `-pix_fmt yuv420p10le`; `p010le` stays for `hevc_videotoolbox` (I-3, #49). Output is unchanged apart from ffmpeg no longer warning about a conversion.
- **A cancelled native or passthrough preview export reports `PreviewError.cancelled`** (S-4, #43) — a `CancellationError` from `AVAssetExportSession` used to surface as `PreviewError.encodingFailed`; it now matches the SJS path. Error handling that treats `.encodingFailed` as a failure and `.cancelled` as a user cancel now sees the cancel correctly.
- **Logging** — the unused `swift-log` dependency is removed, and every component logs under the OSLog subsystem `com.mosaicKit` (#38, #44). Console filters on `com.mosaickit` (lowercase, previously used by the preview components) no longer match.
- **`MosaicGeneratorCoordinator.activeTasks` is read-only** — it was a `public var` and is now a computed view keyed by video ID (S-3, #42). Code that assigned to it no longer compiles. This is a small source-level break.

### Fixes

- **ffmpeg export could hang after ffmpeg exited** (I-27, #49) — a very short ffmpeg run could leave `waitUntilExit()` blocked forever while the stderr handler spun at about 75 % CPU. The exit status now comes from `terminationHandler`, installed before `run()`, and the stderr handler detaches at EOF.
- **Concurrent jobs on the same input no longer clobber each other** (I-15, #42) — cancellation state and task tracking in `MosaicGeneratorCoordinator` are keyed per attempt instead of per video ID, and the coordinator's progress handlers are per attempt too. Cancelling a video cancels every concurrent attempt on it. Known limit: `MetalMosaicGenerator.setProgressHandler(for:)` is still keyed by video, so two concurrent attempts on one video can swap per-stage progress callbacks there.
- **Older saved configurations decode again** (I-24, #45) — `MosaicConfiguration` decodes JSON saved by every release since 1.0.0. Keys added later (`overlay`, `gifMode`, `gifSize`, `animatedFormat`, `overwrite`, `gifFps`, `createOutputSubdirectory`) fall back to the initializer defaults instead of failing the decode.
- **Cancelled ffmpeg exports stop promptly under load** (#34) — the ffmpeg cancellation and kill watchdog no longer depends on the Swift cooperative thread pool. Killing an ffmpeg that ignored SIGTERM could take 16 to 20 s when the pool was saturated.
- **A missing SJS export output reports `.failed` progress** (#43).
- **Export default documented correctly** (I-13, #45) — the default `exportMaxResolution` is `1080p`, as before; the 1.6.2 note that claimed 4K now carries a correction. No behavior change.

### Deprecations (removed in 2.0)

Public API that MosaicKit itself no longer uses now carries `@available(*, deprecated)` with a replacement in its message (S-6, #48). All of it still works unchanged:

- `GenerationJobController` and its job types (`GenerationJobID`, `GenerationAttemptID`, `GenerationJobState`, `GenerationJobSnapshot`), whose cancel and retry are incomplete (I-14) — use `MosaicGeneratorCoordinator` or `PreviewGeneratorCoordinator`.
- `generateallcombinations(for:config:)` (on `MetalMosaicGenerator` and `MosaicGeneratorProtocol`), which ignores most of its configuration — call `generate(for:config:forIphone:)` once per configuration.
- The array-based `ThumbnailProcessor` helpers (`extractThumbnails`, `extractFramesStream`, `extractThumbnailsUI`, `generateMosaic`) and `MetalImageProcessor.generateMosaic(from:…)` — use `MetalMosaicGenerator.generateMosaicImage(for:config:forIphone:)`, or `AVAssetImageGenerator` for raw frames.
- The legacy `ThumbnailProcessor.createMetadataHeader(metadata:…)` — use `createMetadataHeader(for:width:height:thumbnailHeight:backgroundColor:forIphone:headerConfig:swatchColors:)`.
- `MosaicLayout.drawMosaicASCIIArt()` — use `description()`.
- `FFmpegEncodingOptions.forPreview(quality:)` — use `from(quality:format:)`.
- `PreviewGeneratorCoordinator.getConcurrencyLimit()` / `getActiveGenerationCount()` — keep the value you passed to `init(concurrencyLimit:)` or `setConcurrencyLimit(_:)`, and count in-flight work from your progress handlers.

### Internal

- One mosaic composition path (S-2, #41), one batch runner per coordinator (S-3, #42) and one export watchdog shared by the native, SJS and passthrough exports (S-4, #43). S-2 and S-3 each passed their throughput benchmark gate with no row regressed beyond noise; S-4 was gated by CI and the preview export smoke test.
- CI no longer runs the 108-run animated matrix (#36); an opt-in throughput benchmark (`MOSAICKIT_BENCHMARK`, #39) and export stress test were added.

### Known issue

- **Native preview export can stall under macOS background scheduling** (I-26, #46, #47). The cause is understood but not fixed: apps and command-line tools should leave background scheduling before exporting (see `ProcessScheduling.leaveBackground()` in the tests).

## New in 1.7.1 – 1.7.4

- **Mosaic frame extraction reverted to the batched pipeline** (1.7.1–1.7.3, #27, #28, #29) — the pull-based, bounded frame source introduced in 1.7.0 made mosaic generation 30–45 % slower, so extraction is back to batched `AVAssetImageGenerator` requests feeding pipelined 20-frame Metal command buffers. The 1.7.0 "pull-based bounded stream" bullet below no longer describes the current implementation.
- **Non-overwrite output publish works on SMB shares** (1.7.4, #30).

## New in 1.7.0

- **Explicit generation lifecycle** — `GenerationJobController` provides stable job and attempt IDs,
  snapshots, cancellation, queue pause, and retry for application-managed work.
- **Reliable cancellation and retries** — mosaic, preview, animated-image, and FFmpeg pipelines now
  observe cancellation at extraction, GPU, encoding, and cleanup boundaries; failed attempts cannot
  be reported with partial output files.
- **Bounded and faster mosaic processing** — frame extraction uses a pull-based bounded stream *(reverted in 1.7.1–1.7.3, see above)*,
  layout caching includes all relevant inputs, and GPU failures are propagated with diagnostics.
- **Safer preview exports** — staged output commits, ordered batch progress, bounded FFmpeg
  termination diagnostics, audio-mix forwarding, fractional frame rates, and correct portrait
  resolution caps.
- **Validated input and configuration models** — `VideoSource` supports lightweight Codable queue
  entries and explicit `inspect()` metadata loading; invalid geometry, timing, density, compression,
  and encoder combinations fail before processing begins.
- **Reproducible media tests** — CI uses a tracked 87-second 8-bit H.264 (High, 720p, video-only) fixture packaged with the
  test target, and runs hardware-intensive media tests sequentially for stable results.
## New in 1.6.4

- **`BackgroundProcessing` DocC article** — a how-to guide for wrapping mosaic/preview generation in iOS 26's `BGContinuedProcessingTask`, including the `PreviewConfiguration.enableAppLifecycleMonitor` gotcha (its foreground-wait gate stalls a background-task export unless disabled).
- **More precise Metal batch-composite error** — a failing batch command buffer in `MetalImageProcessor` now throws `MetalProcessorError.commandBufferExecutionFailed(context:underlying:)` with the GPU's actual error description, instead of a generic buffer-creation-failure case.

## New in 1.6.3

- **Preview coordinator concurrency limit is now re-read live** — `PreviewGeneratorCoordinator`'s batch loops previously captured `concurrencyLimit` once at batch start; a `setConcurrencyLimit(_:)` call mid-batch now takes effect immediately, matching the mosaic coordinator's existing behaviour.

## New in 1.6.2

- **Fixed max export resolution** — `PreviewConfiguration`'s default `ExportMaxResolution` is now `4K` (was `1080p`) *(correction: the shipped default is still `1080p`, which is the intended value)*, and `nativeExportPreset` gained an `availableResolutions` accessor describing which `ExportMaxResolution` values are valid for each native export preset.

## New in 1.6.1

- **WebP support split into a separate product** — `MosaicKitWebP` is now its own library target so that linking `MosaicKit` alone no longer pulls in the `webp.swift` binary xcframework (which broke SwiftUI Preview's JIT execution for every client). Call `MosaicKitWebP.register()` at startup to enable `.webp` output.

## New in 1.6.0

- **`MosaicConfiguration.createOutputSubdirectory`** (default `true`) — set to `false` to save mosaics directly into the resolved output directory (`outputdirectory`, or the video's own folder) with no extra subdirectory. When `false`, `outputDirectoryTemplate` is ignored.
- **`{time}` output-directory token** — `outputDirectoryTemplate` now supports a `{time}` token (current time as `HH-mm-ss`) alongside the existing `{date}` token.

## New in 1.4.2

- **`PreviewConfiguration.exportDescription`** — new mode-agnostic `PreviewExportDescription` describing the encoding settings that `.native`, `.sjs`, and `.ffmpeg` export modes will actually produce (codec, profile, level, resolution, audio), so UI code can present "what will this export produce?" without branching on `exportMode`.
- **`PreviewConfiguration.showTimestampOverlay`** (default `false`) — burns in a small timestamp pill over each extract showing its source timecode. Honoured by `.native` and `.sjs` (both apply the generated `AVVideoComposition`); has no effect when `exportMode == .ffmpeg`.
- **FFmpeg filenames now include encoding details** — `generateFilename` for `.ffmpeg` exports now encodes codec, CRF/bitrate, and speed preset (e.g. `hevc_crf18_slow_ffmpeg`) instead of just the raw codec name.
- **Breaking: removed `FFmpegEncodingOptions.VideoCodec.av1`** — the `libaom-av1` option was unused/unsupported; encode with `.hevc`, `.h264`, or the VideoToolbox hardware variants instead.
- **Native export resize fix** — no resize occurs beyond what a preset itself forces when the target resolution already matches the preset's output resolution.
- **Unified resolution caps** — `FFmpegEncodingOptions.maxResolution` now uses the shared `ExportMaxResolution` type (previously a separate `MaxResolution` enum).

## New in 1.4.0

- **`gifFps`** — `MosaicConfiguration` now has a `gifFps: Double` property (default `10`) that controls the target frame rate for animated GIF/WebP/HEICS export. It's converted to the `frameDelay` passed to `AnimatedGifGenerator.save(...)` (`frameDelay = 1 / gifFps`).

## New in 1.3.0

- **FFmpeg encoding pipeline for previews** — New `PreviewExportMode.ffmpeg` mode exports via passthrough (no re-encode) to a temp `.mov`, then transcodes with an external `ffmpeg` binary. Configure with `PreviewConfiguration.ffmpegBinaryPath`, `ffmpegTempFolder`, and `ffmpegEncodingOptions` (a new `FFmpegEncodingOptions` model with `VideoCodec`, `AudioCodec`, `SpeedPreset`, and `MaxResolution`). `PreviewExportMode` (`.native` / `.sjs` / `.ffmpeg`) replaces the deprecated `useNativeExport: Bool` flag (a backward-compatible getter/setter is kept).
- **Hardware HEVC/H.264 via VideoToolbox** — `VideoCodec` adds `.hevcVideoToolbox` and `.h264VideoToolbox` for fast hardware-accelerated ffmpeg encoding, with a `SpeedPreset` → `-realtime`/`-q:v` argument mapping and a new `forPreview(quality:)` factory.
- **`PreviewConfiguration.enableAppLifecycleMonitor`** (default `true`) — set to `false` for daemons/XPC services/CLI tools so preview generation never blocks waiting for the app to come to the foreground.
- **`PreviewConfiguration.enableExportRetry`** (default `true`) — set to `false` to propagate export-stall errors immediately instead of retrying up to 3 times.
- **HEVC tagging & export presets** — ffmpeg HEVC output is now tagged `hvc1` for QuickTime/Apple compatibility, and a new `AVAssetExportPresetHEVCHighestQuality` native export preset was added.
- **More robust filename sanitization** — preview filenames now use an alphanumeric-only sanitizer instead of character-set replacement.
- **Rebalanced preview progress** — progress now reflects actual phase durations (Analyzing 0–5%, Composing 5–10%, Encoding 10–100%), fixing a regression where progress jumped backwards at the start of encoding.
- **`scanVideos(in:recursive:)`** — new top-level function that scans a directory for video files and returns a `VideoInput` per file (with metadata pre-extracted), sorted by filename.
- **Breaking: removed `serviceName`/`creatorName`** — these `VideoInput` properties (and the `{service}`/`{creator}` template tokens) have been removed. The default output directory layout is now `{rootDir}/{configHash}/`.
- **Breaking: removed the `MosaicGenerator` wrapper** — `MosaicKit.swift` and `MosaicGeneratorFactory` were unused and have been deleted. Use `MetalMosaicGenerator` directly (see Quick Start below).

## New in 1.2.0

- **Metal on iOS and macCatalyst** — Metal GPU acceleration is now used on all supported platforms. `CoreGraphicsMosaicGenerator` and `CoreGraphicsImageProcessor` have been removed; Metal has been available on iOS since iOS 8 and is fully supported on iOS 26+.
- **`GeneratorPreference.preferCoreGraphics` removed** — Use `.auto` or `.preferMetal` (both select Metal). Existing calls to `.preferCoreGraphics` must be updated.
- **Gradient background bug fixed on iOS** — `MetalImageProcessor.processImagesToMTLTexture` now correctly renders the dominant-colour gradient background on iOS (the iOS code path was previously a no-op).
- **Unified colour algorithm** — `DominantColors` now uses `.euclidean` on all platforms.

## New in 1.1.18

- **`minimumExtractDuration` and `maximumPlaybackSpeed` now default to `nil`** — `PreviewConfiguration`'s default `init` no longer sets a floor on extract duration (was 4 s) or a cap on playback speed (was 1.5×). Both values still accept explicit non-nil values; the `nil` defaults simply let the preview generator run unconstrained unless you opt in. Existing serialised configurations that already carry explicit values are decoded unchanged.

## New in 1.1.16

- **Skip-if-exists (`overwrite`)** — Both `MosaicConfiguration` and `PreviewConfiguration` now accept `overwrite: Bool` (default `false`). When `false`, the generators check for an existing output file *before* extracting any frames and return the existing URL immediately, saving significant CPU and I/O time in incremental batch workflows.
- **Custom output directory templates** — Set `outputDirectoryTemplate` on either configuration to a token string such as `"{root}/{service}/{creator}/{density}"` and the library will resolve it at generation time. When `nil`, the existing default directory logic is unchanged.
- **Custom filename templates** — Set `filenameTemplate` to a token string such as `"{name}_{density}_{width}.{ext}"` to control the output filename. When `nil`, the existing filename logic is unchanged.

All three new options are fully `Codable`/`Sendable` and default to backward-compatible values, so existing code requires no changes.

## New in 1.1.4

- Adaptive metadata headers now size themselves from the actual rendered content instead of relying on thumbnail-row heuristics.
- File paths get their own shrink-to-fit header row, which keeps long source URLs and paths readable.
- Per-frame label typography now scales from the thumbnail’s dominant dimension for more consistent captions across portrait and landscape layouts.
- Preview compositions and exported preview videos now show each extract’s source timestamp in a bottom-left dark pill for the first second of the extract.
- On macOS 26 / iOS 26, preview video composition setup now uses `AVVideoComposition.Configuration` and `AVVideoCompositionCoreAnimationTool.Configuration` instead of the older mutable composition setup.

## Requirements

- macOS 26.0+, iOS 26.0+, or macCatalyst 26.0+
- Xcode 26.0+
- Swift 6.2+
- Metal-capable device (guaranteed on all iOS 26+ and macOS 26+ devices)

## Installation

### Swift Package Manager

Add MosaicKit to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/fdenis75/MosaicKit.git", from: "2.2.1")
]
```

Then add it to your target dependencies:

```swift
targets: [
    .target(
        name: "YourTarget",
        dependencies: ["MosaicKit"]
    )
]
```

### Xcode

1. Go to **File → Add Package Dependencies...**
2. Enter the repository URL
3. Select the version you want to use
4. Click **Add Package**

## Quick Start

### Simple API (Recommended)

```swift
import MosaicKit

// Create a video input from a file URL
let videoURL = URL(fileURLWithPath: "/path/to/video.mp4")
let video = try await VideoInput(from: videoURL)

// Configure mosaic settings
var config = MosaicConfiguration()
config.outputdirectory = URL(fileURLWithPath: "/path/to/output")

// Generate the mosaic
let generator = try MetalMosaicGenerator()
let mosaicURL = try await generator.generate(
    for: video,
    config: config
)

print("Mosaic saved to: \(mosaicURL.path)")
```

### Advanced Usage (Direct Access)

`MetalMosaicGenerator` is also the entry point for finer-grained control:

```swift
import MosaicKit

// Create a video input from a file URL
let videoURL = URL(fileURLWithPath: "/path/to/video.mp4")
let video = try await VideoInput(from: videoURL)

// Configure mosaic settings
var config = MosaicConfiguration()
config.width = 5000
config.density = .m
config.format = .heif
config.outputdirectory = URL(fileURLWithPath: "/path/to/output")

// Generate the mosaic
let generator = try MetalMosaicGenerator()
let mosaicURL = try await generator.generate(
    for: video,
    config: config
)

print("Mosaic saved to: \(mosaicURL.path)")
```

## Configuration Options

### MosaicConfiguration

```swift
public struct MosaicConfiguration {
    var width: Int                           // Output width (default: 2000)
    var density: DensityConfig               // Frame density (default: .m)
    var format: OutputFormat                 // JPEG, PNG, HEIF, or WebP
    var layout: LayoutConfiguration          // Layout settings
    var includeMetadata: Bool                // Add metadata header
    var useAccurateTimestamps: Bool          // Precise frame extraction
    var reduceSourceReads: Bool              // Low-data reads: range loader + keyframe frames (default: false)
    var compressionQuality: Double           // 0.0 to 1.0 (default: 0.4)
    var outputdirectory: URL?                // Root output directory
    var overlay: OverlayConfiguration        // Per-frame labels, header, watermark, Color DNA
    var existingOutputPolicy: ExistingOutputPolicy // .skip (default) | .overwrite | .uniqueSuffix | .fail | .skipIfUnchanged
    var overwrite: Bool                      // Derived: existingOutputPolicy == .overwrite (default: false)
    var createOutputSubdirectory: Bool       // Create a subdirectory before saving (default: true)
    var outputDirectoryTemplate: String?     // Token-based directory path (nil = default)
    var filenameTemplate: String?            // Token-based filename (nil = default)
    var outputFolderLayout: OutputFolderLayout // .automatic (default) | .baseFolder | .configurationSubfolder | .template
    var sourceRoot: URL?                     // Folder the output tree is relative to (nil = the scan's folder)
    var mirrorSourceTree: Bool               // Copy the source's folders below the output folder (default: false)
    var nameSanitization: NameSanitization   // .standard (default for mosaics) | .strict | .minimal | .none
    var writeManifest: Bool                  // Write <output>.mosaickit.json (default: false)
    var staleStagingMaxAge: TimeInterval?    // Batches delete .mosaickit-* staging files older than this (default: 24 h, nil = off)
    var minimumFreeSpace: Int64?             // Bytes the output volume must have (default: nil = only check the folder is writable)
    var fileMetadata: OutputFileMetadata     // Source dates, source info, Finder tags (default: all off)
    var outputLocation: OutputLocation?      // Output folder with a security-scoped bookmark (default: nil)

    // Animated image (GIF/WebP/HEICS) export
    var gifMode: GifCreationMode             // .disabled (default), .withMosaic, or .gifOnly
    var gifSize: GifSize                     // .nochange (default), .large, or .small
    var animatedFormat: AnimatedFormat       // .webp (default), .gif, or .heic
    var gifFps: Double                       // Target frame rate for animated export (default: 10)
    var animationLoopCount: Int              // 0 = forever (default); 0...65535
    var animationFilenameTemplate: String?   // nil: <name>_<gifSize>_<fps>fps_<timestamp>
    var animationOutputDirectoryTemplate: String?  // nil: the mosaic's folder
}
```

### Density Levels

Control the number of frames extracted from your video:

```swift
// Fewer frames (faster processing, smaller file)
config.density = .xxl  // Minimal - ~25% of base calculation
config.density = .xl   // Low - ~50% of base calculation
config.density = .l    // Medium - ~75% of base calculation

// More frames (slower processing, larger file, more detail)
config.density = .m    // High (default) - 100% of base calculation
config.density = .s    // Very high - 200% of base calculation
config.density = .xs   // Super high - 300% of base calculation
config.density = .xxs  // Maximal - 400% of base calculation
```

### Layout Options

Choose from multiple layout algorithms:

```swift
var layout = LayoutConfiguration()

// Aspect ratios
layout.aspectRatio = .widescreen  // 16:9
layout.aspectRatio = .standard    // 4:3
layout.aspectRatio = .square      // 1:1
layout.aspectRatio = .ultrawide   // 21:9
layout.aspectRatio = .vertical    // 9:16 (portrait)
layout.aspectRatio = .standardVertical  // 3:4 (portrait)

// Layout modes
layout.layoutType = .custom       // Three-zone layout with large center thumbnails (default)
layout.layoutType = .auto         // Screen-sized; density and duration set the thumbnail count
layout.layoutType = .classic      // Uniform grid
layout.layoutType = .iphone       // Mobile-optimized vertical scrolling
layout.layoutType = .uneven       // Tiles in several sizes (see "Uneven Tiles Layout" below)

// Exactly 4 rows × 6 columns (see "Fixed Grid Layout" below)
layout = .fixedGrid(rows: 4, columns: 6)

// Visual settings
layout.visual.addBorder = true
layout.visual.borderColor = .white
layout.visual.borderWidth = 2.0
layout.visual.addShadow = true
```

### Output Formats

```swift
// HEIF - Best compression, smaller file size (recommended)
config.format = .heif
config.compressionQuality = 0.4

// JPEG - Good compression, universal compatibility
config.format = .jpeg
config.compressionQuality = 0.8

// PNG - Lossless, larger file size
config.format = .png

// WebP - Web-compatible, encoded by the MosaicKitWebP product (libwebp)
config.format = .webp
config.compressionQuality = 0.8
```

`fileMetadata.embedSourceInfo` (2.5.0) writes the source's name and the tool inside HEIF, JPEG, PNG, GIF (first frame) and
preview movies, but not inside WebP or HEICS files: those are left as they are and `planOutputs` warns.

## Overlay & Annotations

All overlay layers are controlled through `MosaicConfiguration.overlay`, an `OverlayConfiguration` value that groups four independent subsystems. Every property defaults to the original hardcoded behaviour so existing code requires no changes.

```swift
config.overlay = OverlayConfiguration(
    frameLabel: FrameLabelConfig(...),   // label drawn on each thumbnail
    header:     HeaderConfig(...),       // top metadata band
    watermark:  WatermarkConfig(...),    // optional branding layer
    colorDNA:   ColorDNAConfig(...)      // horizontal colour strip
)
```

### Per-Frame Labels

Each thumbnail can display a timestamp, a sequential frame number, or nothing:

```swift
config.overlay.frameLabel = FrameLabelConfig(
    show:            true,
    format:          .timestamp,     // .timestamp | .frameIndex | .none
    position:        .bottomRight,   // .topLeft | .topRight | .bottomLeft | .bottomRight | .center
    textColor:       MosaicColor(red: 1, green: 1, blue: 1),
    backgroundStyle: .pill           // .pill | .none | .fullWidth
)
```

### Metadata Header

The top band that appears when `includeMetadata` is `true` is fully configurable:

```swift
config.overlay.header = HeaderConfig(
    fields: [
        .title, .duration, .fileSize, .resolution,
        .codec, .bitrate, .frameRate, .filePath,
        .colorPalette(swatchCount: 8),          // row of colour swatches
        .custom(label: "Director", value: "Jane Doe")
    ],
    height:          .fixed(80),     // .auto (fit content) | .fixed(Int)
    textColor:       nil,            // nil → platform default
    backgroundColor: nil,            // nil → semi-transparent dark default
    filePathShowsFileNameOnly: false // true → "Path: clip.mov" instead of the full path
)
```

### Watermark

Stamp text or an image onto the assembled mosaic:

```swift
// Text watermark
config.overlay.watermark = WatermarkConfig(
    content:  .text("© Studio 2025"),
    position: .bottomRight,          // any WatermarkPosition corner or .center
    opacity:  0.35,                  // 0.0–1.0
    scale:    0.12                   // fraction of mosaic width
)

// Image watermark
config.overlay.watermark = WatermarkConfig(
    content:  .image(URL(fileURLWithPath: "/path/to/logo.png")),
    position: .topLeft,
    opacity:  0.5,
    scale:    0.08
)
```

### Color DNA Strip

A thin horizontal band where each column shows the dominant colour of one frame — a classic MovieBarcode-style visualisation:

```swift
config.overlay.colorDNA = ColorDNAConfig(
    show:     true,
    height:   24,                    // pixels (minimum 8)
    position: .bottom,               // .top | .bottom
    style:    .barcode               // .barcode (hard columns) | .gradient (smooth)
)
```

### Full Annotation Example

```swift
var config = MosaicConfiguration(
    width: 5120,
    density: .m,
    format: .heif,
    includeMetadata: true
)
config.outputdirectory = outputDir

config.overlay = OverlayConfiguration(
    frameLabel: FrameLabelConfig(
        show: true,
        format: .timestamp,
        position: .bottomRight,
        textColor: MosaicColor(red: 1, green: 1, blue: 1),
        backgroundStyle: .pill
    ),
    header: HeaderConfig(
        fields: [.title, .duration, .resolution, .codec, .colorPalette(swatchCount: 8)],
        height: .fixed(80)
    ),
    watermark: WatermarkConfig(
        content: .text("© My Studio"),
        position: .bottomRight,
        opacity: 0.35,
        scale: 0.10
    ),
    colorDNA: ColorDNAConfig(
        show: true,
        height: 24,
        position: .bottom,
        style: .gradient
    )
)

let mosaicURL = try await generator.generate(for: video, config: config)
```

## Output Path Control

### Existing files (`existingOutputPolicy`)

`existingOutputPolicy` says what a generator does when the output file already exists. It decides **before**
extracting a single frame:

| Policy | Existing file |
|---|---|
| `.skip` (default) | Left alone; its URL is returned and `disposition == .skipped` |
| `.overwrite` | Replaced atomically (the file at the exact name this run would write) |
| `.uniqueSuffix` | A new file is written under a free `name_N.ext` (`name_2.ext`, …) |
| `.fail` | `MosaicError.fileExists` is thrown |

```swift
// Process a large library incrementally — already-generated mosaics are skipped automatically
var config = MosaicConfiguration()
config.existingOutputPolicy = .skip        // default — safe to omit

// Write again even when an earlier file is present (a stable `filenameTemplate` name is replaced)
config.existingOutputPolicy = .overwrite   // same as config.overwrite = true
```

**With the default names, `.overwrite` and `.uniqueSuffix` only act on the exact name.** That name holds the run's
timestamp, so a rerun does not find the earlier run's file: `.overwrite` writes a new file next to it
(`planOutputs` shows `.willGenerate`, not `.willOverwrite`), and a `_N` suffix appears only for an exact-name clash,
such as a `filenameTemplate` name or two same-named videos in one batch. To replace on a rerun, use a
`filenameTemplate` without `{date}`/`{time}`; only `.skip`, `.fail` and `.skipIfUnchanged` look for earlier runs by pattern.

`overwrite: Bool` still works: `true` selects `.overwrite`, `false` selects `.skip`. The same property exists on
`PreviewConfiguration`, and on `ThumbnailExtractionOptions` (default `.overwrite`).

The default file names hold the run's timestamp, so `.skip` and `.fail` look in the output folder for an earlier
`<name>_mosaic_<timestamp>.<ext>` (previews: `_preview_`) of the same video, and use the newest. A `filenameTemplate`
is looked up by its exact name. Two caveats: a preview's name carries no setting, so any earlier preview of the same
video in the folder counts as done; and mosaics of different settings that share a folder
(`createOutputSubdirectory = false`) count too.

### Skip only what is unchanged (`.skipIfUnchanged`, 2.4.0)

```swift
config.writeManifest = true                      // writes <output file name>.mosaickit.json beside the output
config.existingOutputPolicy = .skipIfUnchanged  // validate() throws without writeManifest
```

The manifest records the source (path, size, duration, resolution), the configuration's `configId`, the full
configuration, the MosaicKit version, the run date and the output files. `.skipIfUnchanged` finds an earlier output
like `.skip` does and keeps it only when its manifest names the same source and the same `configId`; otherwise it
regenerates **in place** (the file, and its manifest, are replaced under their own names, so a default name's earlier
timestamp does not leave a stale file beside the new one). A file with no readable manifest counts as changed, and a
failed manifest write is only logged, so the next run regenerates. `configId` can change when a release adds a setting
that changes the pixels: after an upgrade the first run can regenerate everything. Read a manifest with
`OutputManifestStore.read(forOutput:)`. A plan lists it as `PlannedOutput.Role.manifest`.

### Publication, free space, file metadata and bookmarks (2.5.0)

```swift
config.minimumFreeSpace = 2 * 1_073_741_824          // throws .insufficientDiskSpace before any decoding (previews: 500 MiB by default)
config.fileMetadata = OutputFileMetadata(copySourceDates: true, embedSourceInfo: true, finderTags: ["MosaicKit"])
config.outputLocation = try OutputLocation.bookmarking(chosenFolder)   // save it with the configuration; the grant survives a relaunch
OutputMaintenance.removeStaleStaging(in: folder)     // batches already do this every run (staleStagingMaxAge)
```

- **Where the staging file lives depends on the folder.** Local volume: in the output folder. Network share or iCloud
  folder: in `<temporary directory>/MosaicKitStaging`, then copied or coordinated into place. A crash can leave a
  `.mosaickit-*` file in either place; batches sweep both. The SMB and iCloud paths are not measured on real volumes yet.
- **`.skip`, `.overwrite`, `.uniqueSuffix` and `.fail` keep their meaning.** `fileExists` still means a lost race.
- **File metadata** is written inside the file when the encoder allows it (HEIC, JPEG, PNG, GIF first frame, preview
  movies) and, for dates and Finder tags, on the published file. A skipped output is left as it is. The full path is
  written only with `includeSourcePath`.
- **A failed preflight names the folder:** `MosaicError.outputNotWritable(folder)` or
  `.insufficientDiskSpace(folder, availableBytes:, requiredBytes:)`, the same for previews with `PreviewError`.

### Plan before you run (`planOutputs`)

`planOutputs(for:runDate:)` reports where the files will go and what will happen to each, without decoding anything:

```swift
let plan = config.planOutputs(for: videos)
for entry in plan.entries {
    print(entry.primary.url, entry.primary.state)   // .willGenerate, .willSkip, .willOverwrite, .willRename, .willFail
}
print(plan.collisions)   // videos that would write the same file
print(plan.warnings)     // absolute folder template, extension added, `..`, names over 255 bytes,
                         // a folder template that is not used, a mirror with no source root,
                         // a folder that is not writable or low on space, metadata that cannot be applied (2.5.0)
```

Pass the same `runDate` to every call of one run. A batch coordinator fails the second video that would write the
first one's file with `MosaicError.outputCollision`. `OutputNaming.isGeneratedOutput(_:)` recognizes the default
names MosaicKit writes, so a scan can skip them.

### Disabling the output subdirectory

By default, `MosaicConfiguration` creates a subdirectory inside the output directory before saving
a mosaic — either the resolved `outputDirectoryTemplate`, or a `{configurationHash}` folder when no
template is set. Set `createOutputSubdirectory = false` to save mosaics directly into the output
directory instead, with no extra subdirectory (`outputDirectoryTemplate` is ignored when this is
`false`; since 2.4.0 `planOutputs` says so with `OutputWarning.directoryTemplateIgnored`):

```swift
config.createOutputSubdirectory = false
```

`outputFolderLayout` (2.4.0) says where the folder comes from outright: `.automatic` (default, the rule above),
`.baseFolder`, `.configurationSubfolder` (mosaics only) or `.template` (the template, whatever
`createOutputSubdirectory` says; it needs an `outputDirectoryTemplate`).

### Mirror the source's folders (2.4.0)

```swift
config.mirrorSourceTree = true     // <output>/<resolved folder>/Show/Season_1/film_mosaic_….heic
config.sourceRoot = libraryFolder  // optional: a scan (scanVideos, discoverVideos) records it on each VideoInput
```

The tree below the root is appended to the output folder, unless the folder template already has `{relativeDir}`.
A remote source, a source outside the root or no root leaves the folder alone and `planOutputs` warns
`.sourceRootUnavailable`. It cannot be combined with `fullPathInName`.

`nameSanitization` chooses how `{name}`, `{parent}`, `{relativeDir}`, the default names and the `fullPathInName` path are
made safe: `.strict` (letters and digits only; the preview default), `.standard` (the usual symbols and spaces; the
mosaic default), `.minimal` (only what APFS, SMB and exFAT refuse) or `.none` (only `/`). The literal text of a template
is never changed.

### Custom output directory template

Set `outputDirectoryTemplate` to a token string. Tokens are resolved at generation time; unknown tokens are left as-is. Ignored when `createOutputSubdirectory` is `false` (unless `outputFolderLayout = .template`; `planOutputs` warns `directoryTemplateIgnored` when a template has no effect).

Apps can read the supported tokens at run time, for example to fill a token picker. Each list holds `NamingToken` values with a `name`, a `placeholder` (`{density}`) and a one-line `summary`:

```swift
MosaicConfiguration.directoryTemplateTokens   // outputDirectoryTemplate
MosaicConfiguration.filenameTemplateTokens    // filenameTemplate
PreviewConfiguration.directoryTemplateTokens
PreviewConfiguration.filenameTemplateTokens
```

```swift
// Group output by density under the root
config.outputDirectoryTemplate = "{root}/{density}"

// Flat structure with a date- and time-based subfolder
config.outputDirectoryTemplate = "{root}/{date}/{time}"
```

**Available tokens — `MosaicConfiguration`**

| Token | Value |
|---|---|
| `{root}` | `outputdirectory` when set, otherwise the video's parent directory |
| `{hash}` | Full configuration hash (`{width}_{density}_{aspectRatio}_{layout}`) |
| `{width}` | Output width in pixels |
| `{density}` | Density name (e.g. `XL`, `M`) |
| `{aspectRatio}` | Aspect ratio with `-` for `:` (e.g. `16-9`) |
| `{layout}` | Layout token (e.g. `custom`, `fixedGrid-4x6`, `auto-3024x1964@2x`; `+sc` for scene mosaics) |
| `{date}` | The run's date in `yyyy-MM-dd` format |
| `{time}` | The run's time in `HH-mm-ss` format |
| `{name}` | The video's name, sanitized (2.4.0) |
| `{scenes}` | `"scenes"` or `"noscenes"` (2.4.0) |

Plus the [source and run tokens](#source-and-run-tokens-240) below.

**Available tokens — `PreviewConfiguration`**

| Token | Value |
|---|---|
| `{root}` | `outputDirectory` when set, otherwise the video's parent directory |
| `{duration}` | Formatted target duration (e.g. `60s`, `2m`, `1m30s`) |
| `{density}` | Density name |
| `{format}` | Format raw value (e.g. `mp4`) |
| `{exportMode}` | Export mode display name (`Apple Native`, `Custom AvFoundation Export`, `FFmpeg`) |
| `{date}` | The run's date in `yyyy-MM-dd` format |
| `{time}` | The run's time in `HH-mm-ss` format (2.3.0) |
| `{name}` | The video's name, sanitized (2.4.0) |

Plus the [source and run tokens](#source-and-run-tokens-240) below.

A folder template that starts with `/` and has no `{root}` is absolute: it replaces the output folder (2.3.0).

### Custom filename template

Set `filenameTemplate` to a token string. The format's extension is appended unless the resolved name already ends in it (`jpg`/`jpeg` and `heic`/`heif` count as the same), so `clip.2020` becomes `clip.2020.heic` (2.3.0).

```swift
// Mosaic: include density
config.filenameTemplate = "{name}_{density}.{ext}"

// Preview: include duration and audio flag
previewConfig.filenameTemplate = "{name}_prev_{duration}_{audio}.{ext}"
```

**Available tokens — `MosaicConfiguration`**

| Token | Value |
|---|---|
| `{name}` | Original filename without extension (sanitized); preceded by the folder path when `fullPathInName` is set |
| `{ext}` | Output format extension (`heic`, `jpg`, `png`, `webp`) |
| `{width}` | Output width |
| `{density}` | Density name |
| `{aspectRatio}` | Aspect ratio with `-` for `:` |
| `{layout}` | Layout token |
| `{hash}` | Full configuration hash |
| `{scenes}` | `"scenes"` or `"noscenes"` |
| `{date}` | `yyyy-MM-dd` |
| `{time}` | `HH-mm-ss` (2.4.0) |

Plus the [source and run tokens](#source-and-run-tokens-240) below.

**Available tokens — `PreviewConfiguration`**

| Token | Value |
|---|---|
| `{name}` | Original filename without extension; preceded by the folder path when `fullPathInName` is set (2.3.0) |
| `{ext}` | Format file extension |
| `{duration}` | Formatted target duration |
| `{density}` | Density name |
| `{format}` | Format raw value |
| `{exportMode}` | Export mode display name |
| `{audio}` | `"audio"` or `"noaudio"` |
| `{scenes}` | `"scenes"` or `"noscenes"` |
| `{date}` | `yyyy-MM-dd` |
| `{time}` | `HH-mm-ss` (the run timestamp) |

Plus the [source and run tokens](#source-and-run-tokens-240) below.

### Source and run tokens (2.4.0)

Every folder and file name template of a mosaic, an animation and a preview reads these:

| Token | Value |
|---|---|
| `{parent}` | The name of the video's own folder, sanitized; empty for a remote source |
| `{relativeDir}` | The folders below the source root (`Show/Season_1` in a folder template, `Show_Season_1` in a file name); empty without a root |
| `{sourceExt}` | The source's extension, lowercased |
| `{sourceId}` | 8 hex digits of a hash of the source's address: stable while the file stays where it is |
| `{sourceResolution}` | `1920x1080`; empty when unknown |
| `{index}` | The video's rank in its batch, at least three digits (`007`); `001` for a lone video |
| `{year}` `{month}` `{day}` | The run date's parts |
| `{date:<pattern>}` | The run date with a `DateFormatter` pattern (`{date:yyyyMMdd}`); a `/` makes folders in a folder template and `-` in a file name |
| `{frames}` | The frame count the density rule asks for (a preview: the extract count); not always the number of cells in the finished layout; empty when the duration (a mosaic: or the size) is unknown |
| `{quality}` | The compression quality in percent (`40`) |
| `{configId}` | 8 hex digits that follow every setting that changes the pixels (`config.configId`); can change between releases |

An empty value drops its segment from a folder template and adds nothing to a file name.

### Animation names and loop count (2.4.0)

By default the animation goes in the mosaic's folder as `<name>_<gifSize>_<fps>fps_<timestamp>[_N].<ext>` (before
2.4.0: `small -<mosaic name>.<ext>`). Two templates and a loop count control it:

```swift
config.gifMode = .withMosaic
config.animationFilenameTemplate = "{name}_{fps}fps.{ext}"          // tokens of a mosaic file name, plus {fps} {gifSize} {animatedFormat}
config.animationOutputDirectoryTemplate = "{root}/animations"        // default: the mosaic's folder
config.animationLoopCount = 3                                        // 0 (default) loops forever
// The pre-2.4.0 name:
config.animationFilenameTemplate = "{gifSize} -{name}_mosaic_{date:yyyy-MM-dd_HH-mm-ss}"
```

`MosaicConfiguration.animationFilenameTemplateTokens` and `.animationDirectoryTemplateTokens` list the tokens. Players
read the loop count differently: a GIF's `N` is N plays in some and N repeats in others. A WebP encoder written before
2.4.0 refuses any count but `0` when it is asked to encode.

### Validation rules as data (2.4.0)

`MosaicConfiguration.constraints` and `PreviewConfiguration.constraints` list the rules `validate()` enforces as
`ConfigurationConstraint` values (`id`, `kind`, JSON `fields`, bounds, `message`), for a settings screen or a CLI.

## Advanced Usage

### Thumbnail Extraction

Extract individual frames without building a mosaic, in memory or as files:

```swift
let generator = try MetalMosaicGenerator()
let video = try await VideoInput(from: videoURL)
let options = ThumbnailExtractionOptions(count: 12, maximumSize: CGSize(width: 640, height: 640))

// In memory: [VideoThumbnail] (index, time in seconds, CGImage), or just [CGImage]
let thumbnails = try await generator.extractThumbnails(for: video, options: options)
let images = try await generator.extractThumbnailImages(for: video, options: options)

// On disk: one file per frame (clip_0001.jpg, …). With no directory, MosaicKit creates one under
// the temporary directory; the caller owns it and removes it when done.
let export = try await generator.exportThumbnails(for: video, options: options)
print(export.directory, export.files.map(\.url))
```

Frames are raw (no timestamp label), upright, and never scaled up. `sampling: .uniform` (default)
spaces them evenly over 5–95 % of the video; `.weighted` uses the mosaic's denser middle. Extraction
is strict (an undecodable frame throws), runs off the generator actor, and stops with
`CancellationError` on `cancel(for:)`, `cancelAll()` or task cancellation. A failed or cancelled
export removes only the files it wrote. `format: .webp` needs `MosaicKitWebP.register()`.

### Batch Processing

Process multiple videos with intelligent concurrency:

```swift
let generator = try MetalMosaicGenerator()
let coordinator = MosaicGeneratorCoordinator(
    mosaicGenerator: generator,
    concurrencyLimit: 4
)

let videos: [VideoInput] = [video1, video2, video3]

let results = try await coordinator.generateMosaicsforbatch(
    videos: videos,
    config: config
) { progress in
    print("Video: \(progress.video.title)")
    print("Progress: \(Int(progress.progress * 100))%")
    print("Status: \(progress.status)")
}

// Check results
for result in results {
    if result.isSuccess {
        print("✅ Success: \(result.outputURL?.path ?? "unknown")")
    } else {
        print("❌ Failed: \(result.error?.localizedDescription ?? "unknown")")
    }
}
```

### Progress Tracking

Monitor generation progress in real-time using `MosaicGeneratorCoordinator`:

```swift
let result = try await coordinator.generateMosaic(
    for: video,
    config: config
) { progress in
    // progress.progress is 0.0–1.0
    // progress.status indicates the current phase
    print("Progress: \(Int(progress.progress * 100))% - \(progress.status)")
}
```

### Custom Video Input

Give a video a custom display `title` and inspect it, so a bad file is reported instead of
producing an input without metadata:

```swift
let video = try await VideoSource(url: videoURL, title: "My Video").inspect()
```

`VideoInput(from:)` (used elsewhere in this guide) is the same call without a custom
title. Both are throwing and async: they acquire security-scoped access to the URL, load the
metadata once, and throw `MosaicError.invalidVideo` (or `VideoError` on iOS for undecodable
video) if the file can't be used.

The older `VideoInput(url:title:…) async` never throws. If inspection fails it quietly returns an
input with only the values you passed (no duration or dimensions), and values you pass are used
as given. Avoid it in new code.

### Performance Metrics

Track generator performance:

```swift
let metrics = await generator.getPerformanceMetrics()
print("Average generation time: \(metrics["averageGenerationTime"] ?? 0)")
print("Total generations: \(metrics["generationCount"] ?? 0)")
```

### Cancellation

Cancel ongoing operations:

```swift
// Cancel specific video
await generator.cancel(for: video)

// Cancel all operations
await generator.cancelAll()

// Or cancel batch operations
await coordinator.cancelAllGenerations()
```

Cancellation semantics (mosaic and preview coordinators alike):

- `cancelGeneration(for:)` cancels a single video. During a batch, that video
  completes as a `.failure` result (reported to progress handlers with the
  `.cancelled` status) and the rest of the batch continues.
- `cancelAllGenerations()` cancels every in-flight generation **and stops the
  batch**: videos still queued are never started, and the awaited batch call
  (`generateMosaicsforbatch` / `generateMosaicsForFiles` /
  `generatePreviewsForBatch` / `generatePreviewCompositionsForBatch`) throws
  `CancellationError`.
- Cancelling the Swift `Task` that awaits a generator or coordinator call also
  stops the underlying work — frame extraction, Metal composition, export
  sessions (native, SJS, and ffmpeg) and animated-image encoding all observe
  cancellation.

## Video Preview Generation

MosaicKit can generate short highlight-reel previews from any video. A preview stitches together evenly-distributed clips from across the video into a single condensed output.

Two delivery modes are available:

| Mode | API | Use case |
|------|-----|----------|
| **Export to file** | `PreviewVideoGenerator.generate(for:config:)` | Share, upload, or store the preview |
| **Composition** | `PreviewVideoGenerator.generateComposition(for:config:)` | Instant playback in `AVPlayer` — no file written |

### Basic Preview Export

```swift
import MosaicKit

let video = try await VideoInput(from: URL(fileURLWithPath: "/path/to/video.mp4"))

let config = PreviewConfiguration(
    targetDuration: 60,          // ~60-second preview
    density: .m,                 // 16 clips
    format: .mp4,
    includeAudio: true,
    outputDirectory: URL(fileURLWithPath: "/path/to/output"),
    compressionQuality: 0.8
)

let generator = PreviewVideoGenerator()
let previewURL = try await generator.generate(for: video, config: config)
print("Preview saved to: \(previewURL.path)")
```

### Instant Composition (No Export)

Generate a ready-to-play `AVPlayerItem` without writing any file — significantly faster than exporting:

```swift
let playerItem = try await generator.generateComposition(for: video, config: config)

let player = AVPlayer(playerItem: playerItem)
player.play()
```

Every preview extract also displays its source start timestamp as a bottom-left dark pill with white text for the first second of playback. The same overlay is rendered in both live `AVPlayerItem` compositions and exported preview files.

### Preview Configuration

```swift
public struct PreviewConfiguration {
    public var targetDuration: TimeInterval          // Target preview length in seconds
    public var minimumExtractDuration: TimeInterval? // Per-clip floor, nil disables
    public var maximumPlaybackSpeed: Double?         // Speed cap, nil disables
    public var density: DensityConfig                // Number of clips (same levels as mosaic)
    public var format: VideoFormat                   // .mp4, .mov, .hevc, etc.
    public var includeAudio: Bool                    // Include audio track in preview
    public var outputDirectory: URL?                 // Root output folder (nil = video's parent)
    public var fullPathInName: Bool                  // Embed full source path in filename
    public var compressionQuality: Double            // 0.0–1.0
    public var exportMode: PreviewExportMode         // .native | .sjs | .ffmpeg
    public var ffmpegBinaryPath: String?             // Required when exportMode == .ffmpeg
    public var ffmpegTempFolder: URL?                // Temp dir for passthrough file (auto if nil)
    public var ffmpegEncodingOptions: FFmpegEncodingOptions? // nil → derived from compressionQuality
    public var existingOutputPolicy: ExistingOutputPolicy // .skip (default) | .overwrite | .uniqueSuffix | .fail | .skipIfUnchanged
    public var overwrite: Bool                       // Derived: existingOutputPolicy == .overwrite (default: false)
    public var outputDirectoryTemplate: String?      // Token-based directory path (nil = default)
    public var filenameTemplate: String?             // Token-based filename (nil = default)
    public var outputFolderLayout: OutputFolderLayout // .automatic (default) | .baseFolder | .template
    public var sourceRoot: URL?                      // Folder the output tree is relative to (nil = the scan's folder)
    public var mirrorSourceTree: Bool                // Copy the source's folders below the output folder (default: false)
    public var nameSanitization: NameSanitization    // .strict (default for previews) | .standard | .minimal | .none
    public var writeManifest: Bool                   // Write <output>.mosaickit.json (default: false)
    public var staleStagingMaxAge: TimeInterval?     // Batches delete .mosaickit-* staging files older than this (default: 24 h, nil = off)
    public var minimumFreeSpace: Int64?              // Bytes free on the output volume (nil = 500 MiB, 0 = off)
    public var fileMetadata: OutputFileMetadata      // Source dates, source info, Finder tags (default: all off)
    public var outputLocation: OutputLocation?       // Output folder with a bookmark (default: nil)
    public var ffmpegTempLocation: OutputLocation?   // ffmpeg working folder with a bookmark (default: nil)
    public var enableAppLifecycleMonitor: Bool       // Wait for foreground before exporting (default: true)
    public var enableExportRetry: Bool               // Retry on export stall, up to 3 times (default: true)
    public var enableResumableExport: Bool           // Continue an interrupted .native export (OS 27, default: false)
    public var resumableExportDirectory: URL?        // Checkpoint folder (nil = Application Support)
}
```

Clip count scales automatically with video duration. Use `extractCount(forVideoDuration:)` to inspect the calculated value:

```swift
let count = config.extractCount(forVideoDuration: video.duration)
print("Clips to extract: \(count)")
```

### Resolution Cap (macOS 26+ / iOS 26+)

On macOS 26 and iOS 26, you can cap the output resolution to reduce file size:

```swift
if #available(macOS 26, iOS 26, *) {
    config.exportMaxResolution = ._1080p   // or ._720p, ._4K, etc.
}
```

On earlier OS versions the setting is silently ignored and the full source resolution is used.

### Preview with Progress Tracking

```swift
let coordinator = PreviewGeneratorCoordinator()

let playerItem = try await coordinator.generatePreviewComposition(
    for: video,
    config: config
) { progress in
    print("\(Int(progress.progress * 100))% — \(progress.status.displayLabel)")
}
```

### Batch Preview Generation

```swift
let coordinator = PreviewGeneratorCoordinator(concurrencyLimit: 2)

let results = try await coordinator.generatePreviewCompositionsForBatch(
    videos: [video1, video2, video3],
    config: config
) { progress in
    print("\(progress.video.title): \(progress.status.displayLabel)")
}

let succeeded = results.filter(\.isSuccess)
print("Generated \(succeeded.count)/\(results.count) previews")

if let first = succeeded.first, let playerItem = first.playerItem {
    AVPlayer(playerItem: playerItem).play()
}
```

To stop a running batch, call `cancelAllGenerations()` from another task:
in-flight exports are cancelled, queued videos never start, and the awaited
batch call throws `CancellationError`.

## Layout Algorithm Details

### Custom Layout (Recommended)

Three-zone layout with small thumbnails at top/bottom and large thumbnails in the center:

```swift
config.layout.layoutType = .custom
// Automatically calculates optimal grid based on:
// - Target aspect ratio
// - Video aspect ratio
// - Thumbnail count
// - Density settings
config.layout.spacing = LayoutConfiguration.automaticSpacing   // the default; or a gap in pixels
```

The finished image has the configured aspect ratio, header included.

### Classic Layout

Traditional grid layout with uniform thumbnail sizes:

```swift
config.layout.layoutType = .classic
// Simple rows × columns grid
```

### Auto Layout

Adapts to your display size for optimal viewing:

```swift
config.layout.layoutType = .auto
// Calculates based on:
// - Screen resolution
// - DPI/scaling factor
// - Minimum readable thumbnail size
```

### Fixed Grid Layout

Exactly `rows × columns` frames, sampled evenly over the video (density does not change the count):

```swift
config.layout = .fixedGrid(rows: 4, columns: 6)                      // .adaptCanvas
config.layout = .fixedGrid(rows: 4, columns: 6, fit: .letterbox, aspectRatio: .widescreen)
```

| `fit` | Canvas | Frames | Fails when |
|---|---|---|---|
| `.adaptCanvas` (default) | Width is a maximum, height follows the grid | Source aspect, never altered | Frames under 40 px, or the grid taller than 16,384 px |
| `.letterbox` | Exactly `width × width/aspect`, header and ColorDNA strip included | Bars around the picture | The picture fills less than `minimumFill` (50 %) of the cell |
| `.crop` | Same | Fill the cell, center kept | Less than `minimumFill` of the picture survives |
| `.stretch` | Same | Stretched | Cell aspect more than `aspectTolerance` (2 %) off the video |

A grid that cannot work throws `MosaicError.invalidConfiguration` before any frame is decoded (the fixed-aspect modes name up to three grids that would work); a video that cannot fill the grid (unknown dimensions, fewer distinct frames than cells) throws `MosaicError.invalidVideo`. For a live preview, `LayoutProcessor().planFixedGrid(…)` returns the same answer as data (`FixedGridPlan`) without touching the video: see [Examples/FixedGridPreviewExample.swift](Examples/FixedGridPreviewExample.swift).

### Uneven Tiles Layout

Frames at several sizes in one sheet: a bento grid of video-shaped unit tiles where the larger tiles are 2 × 2, 3 × 3 … blocks of them, so no frame is cropped or distorted:

```swift
config.layout.layoutType = .uneven
```

Density chooses the frame count (as for `.custom`) and the largest tile (`XXL`/`XL` 2 ×, `L`/`M` 3 ×, `S`/`XS` 4 ×, `XXS` 5 ×). The width is exact and the height follows whole tiles, usually within 1–2 % of `width / aspectRatio` from about 100 frames up. Below 12 frames, or for a source aspect outside 0.2…5, the classic layout is used. Unit tiles never get narrower than 120 px, and the canvas stays within the 16,384 px texture limit, header included; when either limit binds, the frame count drops.

### Dynamic Layout (deprecated)

`.dynamic` was removed in 2.0. Saved configurations that contain `"dynamic"` decode as `.custom`.

## Examples

### Example 1: High-Quality Mosaic

```swift
var config = MosaicConfiguration(
    width: 10000,
    density: .xs,
    format: .heif,
    layout: .default,
    includeMetadata: true,
    useAccurateTimestamps: true,
    compressionQuality: 0.6
)
config.outputdirectory = outputDir

let mosaicURL = try await generator.generate(for: video, config: config)
```

### Example 2: Fast Preview Mosaic

```swift
var config = MosaicConfiguration(
    width: 2000,
    density: .xl,
    format: .jpeg,
    layout: .default,
    includeMetadata: false,
    useAccurateTimestamps: false,
    compressionQuality: 0.4
)
config.outputdirectory = outputDir

let mosaicURL = try await generator.generate(for: video, config: config)
```

### Example 3: Square Social Media Mosaic

```swift
var config = MosaicConfiguration()
config.width = 3000
config.layout.aspectRatio = .square
config.density = .m
config.format = .jpeg
config.compressionQuality = 0.8
config.outputdirectory = outputDir

let mosaicURL = try await generator.generate(for: video, config: config)
```

### Example 4: Fully Annotated Mosaic

```swift
var config = MosaicConfiguration(
    width: 5120, density: .m, format: .heif, includeMetadata: true
)
config.outputdirectory = outputDir
config.overlay = OverlayConfiguration(
    frameLabel: FrameLabelConfig(format: .timestamp, position: .bottomRight, backgroundStyle: .pill),
    header:     HeaderConfig(
        fields: [.title, .duration, .resolution, .codec, .colorPalette(swatchCount: 8)],
        height: .fixed(80)
    ),
    watermark:  WatermarkConfig(content: .text("© My Studio"), position: .bottomRight, opacity: 0.35, scale: 0.10),
    colorDNA:   ColorDNAConfig(show: true, height: 24, position: .bottom, style: .gradient)
)

let mosaicURL = try await generator.generate(for: video, config: config)
```

## Performance Tips

1. **Use HEIF format** - Best compression with good quality
2. **Start with medium density** - Adjust based on video length
3. **Disable accurate timestamps** for faster processing when precision isn't critical
4. **Use batch processing** for multiple videos to leverage concurrency
5. **Consider screen size** - Match output width to your display for optimal viewing
6. **Monitor memory usage** - Very high densities or large widths can use significant memory

## Frame Extraction Strategy

MosaicKit uses an intelligent frame extraction strategy:

- **Skips** first 5% and last 5% of video (avoid fade in/out)
- **First third**: 20% of frames (opening scenes)
- **Middle third**: 60% of frames (main content)
- **Last third**: 20% of frames (ending)
- **Hardware accelerated** using VideoToolbox
- **Concurrent extraction** based on available CPU cores

## Error Handling

```swift
do {
    let generator = try MetalMosaicGenerator()  // throws MetalProcessorError.deviceNotAvailable
    let mosaicURL = try await generator.generate(for: video, config: config)
} catch MetalProcessorError.deviceNotAvailable {
    print("Metal is not available on this device")
} catch MosaicError.invalidVideo(let message) {
    print("Invalid video: \(message)")
} catch MosaicError.layoutCreationFailed(let error) {
    print("Layout creation failed: \(error)")
} catch MosaicError.saveFailed(let url, let error) {
    print("Failed to save mosaic to \(url): \(error)")
} catch {
    print("Unexpected error: \(error)")
}
```

## System Requirements for Best Performance

- **Apple Silicon (M1/M2/M3)** - Optimal performance with unified memory
- **16GB+ RAM** - For processing large videos or high densities
- **Intel Mac with dedicated GPU** - Good performance with AMD/NVIDIA GPUs
- **Fast SSD** - For quick frame extraction and mosaic saving

## Concurrency Management

When `concurrencyLimit` is `0` (the default), `MosaicGeneratorCoordinator` picks a limit per batch:

- **CPU-based limit**: `max(2, activeProcessorCount / 2)`
- **Memory-based limit**: `max(2, Int(physicalMemoryGB / (config.width * config.density.factor / 2000)))` — scales down for larger/denser mosaics
- **Effective limit**: the smaller of the two

```swift
// Configure custom concurrency limit
let generator = try MetalMosaicGenerator()
let coordinator = MosaicGeneratorCoordinator(
    mosaicGenerator: generator,
    concurrencyLimit: 8  // Max 8 videos processed simultaneously
)
```

## Troubleshooting

### `MetalProcessorError.deviceNotAvailable`
- Ensure you're running on a Metal-capable device
- Check minimum OS requirements (macOS 26+ / iOS 26+ / macCatalyst 26+)
- Metal is guaranteed on all iOS 26+ and macOS 26+ devices; this error should not occur in practice — there is no Core Graphics fallback to switch to if it does

### Out of memory errors
- Reduce mosaic width
- Lower density setting
- Process videos in smaller batches
- Close other applications

### Slow processing
- Check if accurate timestamps are needed (slower but more precise)
- Verify Metal is being used (check device capabilities)
- Consider reducing frame count for long videos
- Use batch processing for multiple videos

### Quality issues
- Increase compression quality (0.6-0.8 for HEIF/JPEG)
- Use higher density settings
- Increase output width
- Try PNG format for lossless output

## Contributing

Contributions are welcome! Please feel free to submit a Pull Request.

## License

This project is licensed under the MIT License - see the LICENSE file for details.

## Acknowledgments

- Built with Swift 6's modern concurrency features
- Uses Metal for GPU-accelerated processing
- VideoToolbox for hardware-accelerated frame extraction
- [swift-log](https://github.com/apple/swift-log) for structured logging

## Support

For issues, questions, or feature requests, please open an issue on GitHub.

## Remote read metering

When a source is remote (an `http(s)` URL, or a file on an SMB/NFS/AFP/WebDAV volume, detected with
`URLResourceValues.volumeIsLocal` and `statfs`), MosaicKit logs the bytes received while it was
processed, per file and per batch, in the `com.mosaicKit` / `remote-io` OSLog category (plus a
signpost event). `RemoteReadLedger.shared.records` and `.fileTotals` expose the same data. The figures
come from system counters, not from AVFoundation: network bytes are the 64-bit interface counters
(include protocol overhead and other apps' traffic, split equally between overlapping files; the
batch total is exact for the interface). Process disk reads do not include SMB/NFS reads. Set
`MOSAICKIT_REMOTE_IO=0` to disable.
