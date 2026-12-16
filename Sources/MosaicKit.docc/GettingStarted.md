# Getting Started with MosaicKit

Learn how to integrate MosaicKit into your project and generate your first video mosaic.

## Overview

MosaicKit makes it easy to create beautiful video mosaics with just a few lines of code. This guide will walk you through installation, basic usage, and your first mosaic generation.

## Installation

### Swift Package Manager

Add MosaicKit to your project using Swift Package Manager:

1. In Xcode, select **File → Add Package Dependencies**
2. Enter the repository URL: `https://github.com/fdenis75/MosaicKit`
3. Select the version you want to use
4. Click **Add Package**

Alternatively, add it to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/fdenis75/MosaicKit.git", from: "2.2.1")
]
```

Link the `MosaicKit` product for mosaic and preview generation. For still or animated WebP output, additionally link the separate `MosaicKitWebP` product and call
`MosaicKitWebP.register()` once at startup (before generating any WebP output) — it's kept
out of the main `MosaicKit` product so that only clients that write WebP compile
[libwebp](https://github.com/SDWebImage/libwebp-Xcode) (built from source):

```swift
dependencies: [
    .product(name: "MosaicKit", package: "MosaicKit"),
    .product(name: "MosaicKitWebP", package: "MosaicKit")  // only if you need .webp output
]
```

```swift
import MosaicKitWebP

MosaicKitWebP.register()
```

## Platform Requirements

- **macOS 26.0+**, **iOS 26.0+**, **macCatalyst 26.0+**
- **Swift 6.2+**
- A single Metal GPU engine (`MetalMosaicGenerator`) is used on every platform — there is no
  Core Graphics fallback or platform-selection wrapper.

## Basic Usage

### Single Video Mosaic

Generate a mosaic from a single video file:

```swift
import Foundation
import MosaicKit

// 1. Create a generator
let generator = try MetalMosaicGenerator()

// 2. Describe the source video
let videoURL = URL(fileURLWithPath: "/path/to/video.mp4")
let video = try await VideoInput(from: videoURL)

// 3. Configure and generate the mosaic
let config = MosaicConfiguration(outputdirectory: URL(fileURLWithPath: "/path/to/output"))
let mosaicURL = try await generator.generate(for: video, config: config)

print("Mosaic saved to: \(mosaicURL.path)")
```

### Custom Configuration

Customize the mosaic appearance and settings:

```swift
let config = MosaicConfiguration(
    width: 5120,                           // Output width in pixels
    density: .xl,                          // Frame extraction density
    format: .heif,                         // Output format (.heif, .jpeg, .png, .webp)
    layout: LayoutConfiguration(
        aspectRatio: .widescreen,          // 16:9 aspect ratio
        layoutType: .custom                // Use custom layout algorithm
    ),
    includeMetadata: true,                 // Include metadata header
    compressionQuality: 0.8,               // High quality output
    outputdirectory: outputDir
)

let mosaicURL = try await generator.generate(for: video, config: config)
```

### Batch Processing

Generate mosaics for multiple videos concurrently with `MosaicGeneratorCoordinator`:

```swift
var videos: [VideoInput] = []
for url in [url1, url2, url3, url4, url5] {
    videos.append(try await VideoInput(from: url))
}

let coordinator = try createDefaultMosaicCoordinator(concurrencyLimit: 4)

let results = try await coordinator.generateMosaicsforbatch(
    videos: videos,
    config: config
) { progress in
    print("Progress: \(progress)")
}

print("Generated \(results.count) mosaics")
```

`scanVideos(in:recursive:)` builds a `[VideoInput]` from every video file in a directory if you'd
rather not construct `VideoInput` values by hand:

```swift
let videos = await scanVideos(in: URL(fileURLWithPath: "/path/to/folder"), recursive: true)
```

`discoverVideos(in:recursive:)` inspects every file and throws on the first one it can't read. To keep going and get the failures as data, use `discoverVideosReportingFailures(in:recursive:)`:

```swift
let report = try await discoverVideosReportingFailures(in: folder, recursive: true)
// report.videos: [VideoInput]; report.failures: [(url, error)], both in filename order
for failure in report.failures { print("Skipped \(failure.url.lastPathComponent): \(failure.error)") }
```

For persisted queues, keep a lightweight ``VideoSource`` and inspect it when a worker starts:

```swift
let source = VideoSource(url: videoURL, title: "Camera roll")
let input = try await source.inspect()
```

The inspection step validates that duration and dimensions are finite and positive. It also checks
task cancellation before and after metadata extraction, so a cancelled queued job does not retain
AVFoundation work.

### Remote sources

A video can also be an `https` URL, including a download link with no file extension that the
server sends as `application/octet-stream` (for example `https://host/download/?fid=…`). Such a
link is read as MPEG-4. Set an output directory, because a remote URL has no folder to write
next to (generation throws ``MosaicError/invalidConfiguration(_:)`` otherwise), and pass a
`title`: it names the outputs (``VideoInput/outputBaseName``), so the name stays the same when
the signed link is refreshed. Without a title the name is the last path component plus 8 hex
digits of the URL's SHA-256.

```swift
let input = try await VideoSource(url: downloadLink, title: "Holiday").inspect()
var config = MosaicConfiguration()
config.outputdirectory = outputFolder
let mosaicURL = try await MetalMosaicGenerator().generate(for: input, config: config)
```

Frames are fetched over the network as the mosaic is built, so a local copy is faster for large
files or slow links.

To download less, turn on ``MosaicConfiguration/reduceSourceReads``. MosaicKit then reads the
source with small byte-range requests made only when a frame needs them, and takes every frame
from the nearest keyframe. A mosaic of a 10-minute 1080p source drops from about 35 MB to
17 MB. Neighboring tiles can show the same frame when keyframes are far apart, and the option
can't be combined with `useAccurateTimestamps`. The server must support byte-range requests.

```swift
config.reduceSourceReads = true
```

## Understanding Density Levels

Density controls how many frames are extracted from your video:

| Density | Description | Use Case |
|---------|-------------|----------|
| `.xxl` | Minimal frames | Quick previews, very long videos |
| `.xl` | Low density | Long videos, fast processing |
| `.l` | Medium density | Balanced quality and speed |
| `.m` | High density (default) | Best quality for most videos |
| `.s` | Very high density | Short videos, maximum detail |
| `.xs` | Super high density | Very short clips |
| `.xxs` | Maximal frames | Maximum possible detail |

```swift
// Quick preview with fewer frames
let quickConfig = MosaicConfiguration(density: .xxl)

// Maximum detail with many frames
let detailedConfig = MosaicConfiguration(density: .xxs)
```

## Layout Types

MosaicKit supports multiple layout algorithms:

```swift
// Custom layout - three-zone layout with centered large thumbnails
let customLayout = LayoutConfiguration(layoutType: .custom)

// Classic layout - traditional grid arrangement
let classicLayout = LayoutConfiguration(layoutType: .classic)

// Auto layout - adapts to screen size
let autoLayout = LayoutConfiguration(layoutType: .auto)

// iPhone layout - optimized for vertical scrolling
let iphoneLayout = LayoutConfiguration(layoutType: .iphone)
```

See <doc:LayoutAlgorithms> for detailed comparison of each layout type.

## Output Formats

Choose the best output format for your needs:

```swift
// HEIF - Best compression, smallest file size (recommended)
let heifConfig = MosaicConfiguration(format: .heif)

// JPEG - Universal compatibility
let jpegConfig = MosaicConfiguration(format: .jpeg)

// PNG - Lossless, larger file size
let pngConfig = MosaicConfiguration(format: .png)
```

## Overlay & Annotations

All visual decorations are configured through `MosaicConfiguration.overlay`, an ``OverlayConfiguration`` value that groups four subsystems. Every property defaults to the original hardcoded appearance so no migration is required.

### Per-Frame Labels

```swift
config.overlay.frameLabel = FrameLabelConfig(
    show:            true,
    format:          .timestamp,     // .timestamp | .frameIndex | .none
    position:        .bottomRight,   // five anchor positions
    textColor:       MosaicColor(red: 1, green: 1, blue: 1),
    backgroundStyle: .pill           // .pill | .none | .fullWidth
)
```

### Metadata Header Band

Shown only when `includeMetadata` is `true`. Choose which fields appear and in what order:

```swift
config.overlay.header = HeaderConfig(
    fields: [
        .title, .duration, .fileSize, .resolution, .codec, .bitrate,
        .frameRate, .filePath,
        .colorPalette(swatchCount: 8),                    // colour swatches row
        .custom(label: "Director", value: "Jane Doe")     // arbitrary key/value
    ],
    height:          .fixed(80),   // or .auto (fit rendered content)
    textColor:       nil,          // nil → platform default
    backgroundColor: nil           // nil → semi-transparent dark default
)
```

### Watermark

```swift
// Text watermark
config.overlay.watermark = WatermarkConfig(
    content:  .text("© Studio 2025"),
    position: .bottomRight,   // .topLeft | .topRight | .bottomLeft | .bottomRight | .center
    opacity:  0.35,           // 0.0–1.0 (clamped)
    scale:    0.12            // fraction of mosaic width (clamped to 0.01–1.0)
)

// Image watermark (loaded from a local file)
config.overlay.watermark = WatermarkConfig(
    content:  .image(URL(fileURLWithPath: "/path/to/logo.png")),
    position: .topLeft,
    opacity:  0.5,
    scale:    0.08
)
```

### Color DNA Strip

A thin band where each column shows the dominant colour of one frame — a MovieBarcode-style visualisation:

```swift
config.overlay.colorDNA = ColorDNAConfig(
    show:     true,
    height:   24,          // pixels (clamped to minimum 8)
    position: .bottom,     // .top | .bottom
    style:    .gradient    // .barcode (hard columns) | .gradient (smooth transition)
)
```

### Full Annotation Example

```swift
config.includeMetadata = true
config.overlay = OverlayConfiguration(
    frameLabel: FrameLabelConfig(
        format: .timestamp, position: .bottomRight, backgroundStyle: .pill
    ),
    header: HeaderConfig(
        fields: [.title, .duration, .resolution, .colorPalette(swatchCount: 8)],
        height: .fixed(80)
    ),
    watermark: WatermarkConfig(
        content: .text("© My Studio"), position: .bottomRight, opacity: 0.35, scale: 0.10
    ),
    colorDNA: ColorDNAConfig(show: true, height: 24, position: .bottom, style: .gradient)
)
```

## Output Path Control

### Existing files

Both `MosaicConfiguration` and `PreviewConfiguration` have an ``MosaicConfiguration/existingOutputPolicy`` (default ``ExistingOutputPolicy/skip``) that says what to do when the output file already exists. The generator decides before doing any work, so a finished video costs one file check — ideal for incremental batch runs.

```swift
var config = MosaicConfiguration()
config.existingOutputPolicy = .skip           // leave it, return its URL (default)
config.existingOutputPolicy = .overwrite      // replace the file at the exact name (same as config.overwrite = true)
config.existingOutputPolicy = .uniqueSuffix   // write a free name_N.heic beside it
config.existingOutputPolicy = .fail           // throw MosaicError.fileExists before decoding
```

The older `overwrite` flag still works: `true` selects `.overwrite`, `false` selects `.skip`.

With the default names, `.overwrite` and `.uniqueSuffix` act on the exact name only. It holds the run's timestamp, so they do not find an earlier run's file: `.overwrite` writes a new file beside it, and ``PlannedOutputState/willGenerate`` (not ``PlannedOutputState/willOverwrite``) is planned. Use a `filenameTemplate` without `{date}` or `{time}` to replace the same file on every run. A preview's `.fail` and collisions throw ``MosaicError`` cases (``MosaicError/fileExists(_:)``, ``MosaicError/outputCollision(_:firstSource:)``), not ``PreviewError`` ones.

The default file names hold the run's timestamp, so `.skip` and `.fail` look in the output folder for an earlier `<name>_mosaic_<timestamp>` (previews: `_preview_`) of the same video and use the newest one. A `filenameTemplate` is looked up by its exact name. A preview's name carries no setting, so any earlier preview of the same video in that folder counts as done. Mosaics of different settings that share a folder (`createOutputSubdirectory = false`) count too.

``MosaicGenerationOutcome``, ``MosaicGenerationResult`` and ``PreviewGenerationResult`` carry an ``OutputDisposition`` that says whether the file was generated, skipped, overwritten or renamed.

### Plan the outputs first

``MosaicConfiguration/planOutputs(for:runDate:)`` and ``PreviewConfiguration/planOutputs(for:runDate:)`` return an ``OutputPlan`` without decoding anything: the folder and files of each video, the ``PlannedOutputState`` of each file (`willGenerate`, `willSkip`, `willOverwrite`, `willRename`, `willFail`), the videos whose files collide, and ``OutputWarning`` values for paths that are probably not what was meant.

```swift
let plan = config.planOutputs(for: videos)
for entry in plan.entries {
    print(entry.primary.url, entry.primary.state)
}
if !plan.collisions.isEmpty { /* two videos would write one file */ }
```

Pass the same `runDate` to every call that belongs to one run. The batch coordinators fail the second and later videos of a collision with ``MosaicError/outputCollision(_:firstSource:)``. To keep MosaicKit's own outputs out of a library scan, filter with ``OutputNaming/isGeneratedOutput(_:)``.

### Disabling the output subdirectory

`MosaicConfiguration` creates a subdirectory inside the output directory before saving a mosaic
(the resolved `outputDirectoryTemplate`, or a `{configurationHash}` folder by default). Set
`createOutputSubdirectory = false` to save mosaics directly into the output directory instead:

```swift
config.createOutputSubdirectory = false   // no subdirectory; outputDirectoryTemplate is ignored (planOutputs warns)
```

### Custom directory and filename templates

Use token strings to fully control where output files are placed and how they are named:

```swift
// Group by density, then a date/time-stamped run folder
config.outputDirectoryTemplate = "{root}/{density}/{date}_{time}"

// Name each file with density and date
config.filenameTemplate = "{name}_{density}_{date}.{ext}"
```

Tokens shared by every mosaic and preview template (2.4.0): `{parent}`, `{relativeDir}`, `{sourceExt}`, `{sourceId}`, `{sourceResolution}`, `{index}` (batch rank, zero-padded), `{year}`, `{month}`, `{day}`, `{date:<pattern>}`, `{frames}`, `{quality}`, `{configId}`.

Tokens for `MosaicConfiguration`: `{root}`, `{hash}`, `{width}`, `{density}`, `{aspectRatio}`, `{layout}`, `{date}`, `{time}`, `{name}`, `{scenes}` (directory); `{name}`, `{ext}`, `{width}`, `{density}`, `{aspectRatio}`, `{layout}`, `{hash}`, `{scenes}`, `{date}`, `{time}` (filename).

Tokens for `PreviewConfiguration`: `{root}`, `{duration}`, `{density}`, `{format}`, `{exportMode}`, `{date}`, `{time}`, `{name}` (directory); `{name}`, `{ext}`, `{duration}`, `{density}`, `{format}`, `{exportMode}`, `{audio}`, `{scenes}`, `{date}`, `{time}` (filename).

Apps can read these lists at run time instead of hard-coding them: ``MosaicConfiguration/directoryTemplateTokens``, ``MosaicConfiguration/filenameTemplateTokens``, ``PreviewConfiguration/directoryTemplateTokens`` and ``PreviewConfiguration/filenameTemplateTokens`` each return ``NamingToken`` values with a name, a placeholder and a one-line summary.

`{date}` and `{time}` are the date and time the batch started, so the folder and the file name of one run agree.

A directory template that starts with `/` and has no `{root}` is absolute: it replaces the output folder instead of going under it. A file name template always ends in the format's extension: `{name}.2020` becomes `<name>.2020.heic` for a HEIC mosaic. A segment `..` or a name over 255 bytes is reported by ``OutputWarning``; a name over 255 bytes also fails validation before any decoding.

When either template is `nil` (the default), the default naming is used.

### Source tree, sanitization and animation names

```swift
config.sourceRoot = folder                // set by scanVideos; the folder `{relativeDir}` is relative to
config.mirrorSourceTree = true            // <output folder>/<source's folders below sourceRoot>
config.outputFolderLayout = .baseFolder   // .automatic (default), .baseFolder, .configurationSubfolder, .template
config.nameSanitization = .minimal        // .strict, .standard (mosaic default), .minimal, .none (preview default is .strict)
```

A mirror with no root reports ``OutputWarning/sourceRootUnavailable``; ``MosaicConfiguration/fullPathInName`` and `mirrorSourceTree` can't both be on.

The animation is named `<name>_<gifSize>_<fps>fps_<timestamp>.<ext>` by default (before 2.4.0: `<gifSize> -<mosaic file name>`). Set ``MosaicConfiguration/animationFilenameTemplate`` and ``MosaicConfiguration/animationOutputDirectoryTemplate`` (the mosaic tokens plus `{fps}`, `{gifSize}`, `{animatedFormat}`; `{ext}` is the animation's) to choose, and ``MosaicConfiguration/animationLoopCount`` (`0` = forever) to set the loop.

### Output manifest

`writeManifest = true` writes `<output>.mosaickit.json` next to each output: the source, ``MosaicConfiguration/configId``, the configuration and the output paths (`OutputManifest`, `formatVersion` 1). With ``ExistingOutputPolicy/skipIfUnchanged``, an earlier output is skipped only when its manifest has the same `configId` and source; otherwise it is regenerated in place. ``MosaicConfiguration/constraints`` and ``PreviewConfiguration/constraints`` list the rules `validate()` enforces as data.

### Where outputs are written (2.5.0)

Before any decoding, the generators check that the output folder is writable and that the volume has ``MosaicConfiguration/minimumFreeSpace`` bytes free (a preview defaults to 500 MiB; `0` turns it off). They throw ``MosaicError/outputNotWritable(_:)`` or ``MosaicError/insufficientDiskSpace(_:availableBytes:requiredBytes:)`` (``PreviewError`` has the same two), and `planOutputs` reports them as ``OutputWarning/folderNotWritable(_:)`` and ``OutputWarning/lowFreeSpace(folder:availableBytes:requiredBytes:)``.

Publication adapts to the folder: a local volume is written atomically; a network share is encoded in a local temporary folder, copied under a hidden name and renamed; an iCloud or File Provider folder is published as before (staged in the folder, then renamed) unless ``MosaicConfiguration/coordinatedPublication`` is on, which publishes it through `NSFileCoordinator` (not yet measured on a real iCloud volume). Thumbnail export always publishes locally. A batch removes the staging files that interrupted runs left behind (``MosaicConfiguration/staleStagingMaxAge``, default 24 hours); ``OutputMaintenance/removeStaleStaging(in:olderThan:recursive:)`` does the same on demand.

``OutputFileMetadata`` (``MosaicConfiguration/fileMetadata``, off by default) gives an output the source's dates, the source's name and `MosaicKit <version>` (XMP in a still image or GIF, movie metadata in a preview) and Finder tags. A sandboxed app stores ``OutputLocation`` (``MosaicConfiguration/outputLocation``), the output folder with a security-scoped bookmark, instead of a bare `URL`.

## Other formats through ffmpeg (macOS)

AVFoundation can't read some sources: AVI, WMV, FLV, MKV, WebM, or HEVC in a transport stream. On
macOS, with `ffmpeg` and `ffprobe` installed, turn on ``FFmpegFallback`` once at startup.
AVFoundation stays the default. Such a source is either copied into MP4 (no re-encode) when its
codec is decodable, or decoded by ffmpeg for the frames and extracts needed.

```swift
#if os(macOS)
try FFmpegFallback.enable(ffmpegBinaryPath: "/opt/homebrew/bin/ffmpeg")
#endif
let input = try await VideoInput(from: wmvURL)            // described by ffprobe
let route = try await FFmpegFallback.route(for: wmvURL)   // .ffmpeg
```

Copies are kept in a cache capped at 20 GB by default (``FFmpegFallback/clearCache()`` empties
it). On iOS and Mac Catalyst `enable` throws.

## Error Handling

MosaicKit provides comprehensive error types:

```swift
do {
    let generator = try MetalMosaicGenerator()
    let mosaicURL = try await generator.generate(for: video, config: config)
} catch MetalProcessorError.deviceNotAvailable {
    // No usable Metal device — there is no Core Graphics fallback to retry with.
    print("Metal is not supported on this device")
} catch MosaicError.invalidVideo(let message) {
    print("Invalid video: \(message)")
} catch {
    print("Generation failed: \(error.localizedDescription)")
}
```

## Next Steps

Now that you've created your first mosaic, explore these topics:

- <doc:Architecture> - Understanding the Metal-based architecture
- <doc:LayoutAlgorithms> - Deep dive into layout algorithms
- <doc:PerformanceGuide> - Optimization strategies for large batches
- <doc:PreviewExporting> - Generating condensed preview videos
- <doc:BackgroundProcessing> - Running generation from an iOS background task

## See Also

- ``MetalMosaicGenerator``
- ``MosaicGeneratorCoordinator``
- ``MosaicConfiguration``
- ``PreviewConfiguration``
- ``DensityConfig``
- ``LayoutConfiguration``
- ``OverlayConfiguration``
- ``FrameLabelConfig``
- ``HeaderConfig``
- ``WatermarkConfig``
- ``ColorDNAConfig``
