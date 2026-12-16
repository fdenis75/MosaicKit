# ``MosaicKit``

High-performance video mosaic generation with platform-optimized image processing for macOS and iOS.

@Metadata {
    @Available(macOS, introduced: "26.0")
    @Available(iOS, introduced: "26.0")
}

## Overview

MosaicKit is a powerful Swift package that generates beautiful video mosaics by extracting frames from videos and arranging them into configurable layouts. The library uses Metal GPU acceleration on all supported platforms (macOS, iOS, macCatalyst) for maximum performance.

### Key Features

- **Metal GPU Acceleration**: Single high-performance engine on every platform
- **Multiple Layout Algorithms**: Classic, custom, auto, uneven, fixed-grid and iPhone-optimized layouts
- **Flexible Configuration**: Control density, aspect ratio, output format, and visual styling
- **Batch Processing**: Generate mosaics for multiple videos with intelligent concurrency management
- **Hardware Acceleration**: VideoToolbox for frame extraction, Metal for image processing
- **Preview Generation**: Create condensed video previews from full-length videos

## Topics

### Getting Started

- <doc:GettingStarted>
- <doc:QuickStart>
- <doc:PreviewExporting>
- <doc:SceneAwareSampling>
- <doc:BackgroundProcessing>

### Architecture & Design

- <doc:PlatformStrategy>
- <doc:Architecture>
- <doc:LayoutAlgorithms>
- <doc:PerformanceGuide>
- <doc:RemoteReadMetering>

### Core Components

- ``MosaicGeneratorProtocol``
- ``MetalMosaicGenerator``
- ``MosaicGeneratorCoordinator``
- ``VideoInput``
- ``VideoSource``
- ``VideoDiscoveryReport``
- ``VideoDiscoveryFailure``

### Thumbnail Extraction

- ``ThumbnailExtractionOptions``
- ``ThumbnailSampling``
- ``VideoThumbnail``
- ``ThumbnailExport``

### Configuration

- ``MosaicConfiguration``
- ``DensityConfig``
- ``LayoutConfiguration``
- ``OutputFormat``
- ``AnimatedFormat``
- ``GifCreationMode``
- ``GifSize``

### Output Paths and Existing Files

- ``ExistingOutputPolicy``
- ``OutputDisposition``
- ``OutputPlan``
- ``OutputPlanEntry``
- ``PlannedOutput``
- ``PlannedOutputState``
- ``OutputCollision``
- ``OutputWarning``
- ``OutputNaming``
- ``OutputLocation``
- ``OutputFileMetadata``
- ``OutputMetadataKind``
- ``OutputMaintenance``
- ``StagingSweepResult``
- ``MosaicGenerationOutcome``

### Layout System

- ``LayoutProcessor``
- ``MosaicLayout``
- ``LayoutType``
- ``AspectRatio``

### Animated Export

- ``AnimatedGifGenerator``

WebP output (`OutputFormat.webp` / `AnimatedFormat.webp`) requires linking the separate
`MosaicKitWebP` product and calling `MosaicKitWebP.register()` at startup — see
<doc:GettingStarted>.

### Preview Generation

- ``PreviewGeneratorCoordinator``
- ``PreviewVideoGenerator``
- ``PreviewConfiguration``
- ``PreviewExportMode``
- ``FFmpegEncodingOptions``
- ``PreviewGenerationProgress``
- ``PreviewExportDescription``

### Performance & Optimization

- <doc:PerformanceGuide>

### Error Handling

- ``MosaicError``
- ``LibraryError``
- ``VideoError``
- ``PreviewError``
- ``MetalProcessorError``

### Deprecated

Removed in MosaicKit 2.0.

