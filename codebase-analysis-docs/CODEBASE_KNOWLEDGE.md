# MosaicKit — Codebase Knowledge Base

> **Purpose of this document.** A self-contained "brain dump" of the MosaicKit repository that
> another engineer or LLM can use to implement features, fix bugs, and refactor safely without
> first re-reading the whole codebase.
>
> **Status:** complete (all six analysis phases done), dated 2026-09-25.
>
> **Snapshot:** `main` @ `8f0c82f` ("Update swift.yml"). The README advertises release line
> **1.7.0**, and an unreleased revert of its frame source is noted. All 20 file anchors were
> re-verified against `main` in the final pass. Related open PRs:
> - **#33**: iOS CI scheme + 8-bit test fixture (CI green).
> - **#34**: ffmpeg cancellation watchdog (macOS CI green).
>
> **Conventions used here**
> - All paths are relative to the repository root.
> - File anchors use `[[F:path#line-range#hash8]]`, where `hash8` is the first 8 hex chars of the
>   file's SHA-256 at the snapshot above. If the hash no longer matches, re-verify the claim.
> - "**⚠ Finding**" marks something that disagrees with other docs or is likely to surprise you.

---

## Executive summary

**What it is.** MosaicKit is a Swift 6.2 package for macOS/iOS/macCatalyst 26+. It turns videos
into two kinds of visual summary:
- **mosaics / contact sheets**: one still image, optionally with an animated GIF/HEICS/WebP
  version;
- **previews / highlight reels**: a short video built from clips of the source, exported to a
  file or returned as an `AVPlayerItem`.

It runs entirely on-device: AVFoundation decoding, Metal compositing, and ImageIO,
AVAssetExportSession, SJS, or an external ffmpeg for encoding.

**How it is built.**
- Codable config structs (`MosaicConfiguration`, `PreviewConfiguration`) and inspected inputs
  (`VideoInput`) feed two actor engines, `MetalMosaicGenerator` and `PreviewVideoGenerator`.
- Coordinator actors on top add batching, concurrency limits, cancellation, and preview retry.
  `GenerationJobController` (job and attempt IDs) was removed in 2.0.
- Since 2.0, an opt-in macOS `FFmpegFallback` reads sources AVFoundation can't (§F2, I-38).
- Every output is published through `OutputTransaction` (staging file + rename), with a strategy chosen per
  destination since 2.5.0: local, network share, or (opt-in since 2.5.1, I-83) iCloud folder (I-4).
- There is no database. The only network access is reading a remote (`https`) source and,
  for its file size, one range request (I-30). The only persistent "schema" is the Codable
  model graph (§5.3).

**What matters most before changing code:**
1. The persisted identity of configs and outputs (Codable keys, enum raw values,
   `configurationHash`, filenames) must stay stable (§4.1 rules 2–4).
2. The heavy CPU steps of mosaic generation run on the generator actor. Preview export hops to
   the main actor. Throughput is a hard requirement: the bounded 1.7.0 frame source was reverted
   for being 30–45 % slower (§2.6).
3. Output publication is destination-aware since 2.5.0 (I-4, decision D6): `OutputTransaction` picks an
   `OutputStrategy` once per folder. On a local volume the staging file sits in the folder, `.overwrite` is
   `rename(2)` and the no-overwrite policies are atomic `renamex_np(RENAME_EXCL)`, falling back to `link(2)` and,
   where both fail (SMB), to the `fopen("wx")` claim of 2.3.0 (an empty claim counts as absent and is removed if the
   rename fails). A network share is encoded in a local temp folder and copied to a hidden name, then renamed. An
   iCloud or File Provider folder is published as in 2.4 (staged in the folder, then renamed) **unless
   `coordinatedPublication` is on** (2.5.1, I-83, default `false`): then it is published inside an `NSFileCoordinator`
   write. **The share and iCloud paths are not measured on real volumes (Q14, §F12 manual protocol); the iCloud one
   stays opt-in until it is.** Before any work a preflight checks that the folder is
   writable and, with `minimumFreeSpace`, that the volume has room (I-80); batches sweep stale `.mosaickit-*` staging
   files (I-79); opt-in `fileMetadata` and `OutputLocation` bookmarks arrive with 2.5.0 (I-81, I-82). Existing outputs are decided
   by `ExistingOutputPolicy` (default `.skip`, which resumes a batch by name pattern) and can be
   previewed with `planOutputs(for:)` (I-67, I-68). Since 2.4.0 ("Nommage") names can read the source's
   folders and run settings (I-73, I-74), an animation has its own name, templates and loop count
   (📁 I-76), and an opt-in `<output>.mosaickit.json` manifest lets `.skipIfUnchanged` skip only what
   was made from the same source with the same `configId` (I-77, I-78).

**Top issues** (register in §4.2):

| Priority | Issue |
|---|---|
| High | ~~**I-1** rotated/portrait sources are stretched~~ (fixed in F-1) |
| High | ~~**I-2** the ffmpeg scale filter distorts non-16:9 and portrait video~~ (fixed in F-2) |
| Medium | ~~**I-3** ffmpeg HEVC forced to 30 fps~~ (fixed in F-2) |
| Medium | ~~**I-4** no-overwrite placeholder race~~ (fixed in 2.5.0: destination-aware publication; the SMB path is not measured, and the iCloud path is opt-in since 2.5.1, I-83; Q14) |
| Medium | ~~**I-8** `.dynamic` layout overlaps and clips cells~~ (deprecated in F-7; removed in 2.0) |
| Medium | ~~**I-12** preview skip-if-exists never matches~~ (fixed in F-3) |
| Medium | **I-16** slow ffmpeg cancellation (fix in #34) |
| Medium | **I-20** `.nochange` animation holds all frames in memory |
| Medium | ~~**I-22** 10-bit H.264 is undecodable on iOS (fixture fixed in #33)~~ (fails fast since F-6) |
| Medium | ~~**I-24** strict `MosaicConfiguration` decoding breaks older saved configs~~ (fixed in S-5) |
| Medium | **I-26** native preview export stalls mid-encode under macOS background scheduling or a background QoS cap (reproduced), and on the CI virtual machine (known issue in the smoke test) |
| Medium | ~~**I-39** `.classic` ignores the mosaic aspect when `5 × (count − 1) > width`~~ (fixed in 2.0.1) |
| Medium | **I-43** the mosaic header labels a bits-per-second bitrate as MB/s or KB/s |
| Medium | ~~**I-50** `.auto` was not a screen-sized mosaic (the 2.0.1 behavior was approved by mistake)~~ (fixed, ships in 2.0.4) |
| Low-Medium | ~~**I-51** `.auto` cells mostly blank on portrait screens; frame count 2-5 on phones, ~289 on a 5K at XXS~~ (fixed, ships in 2.0.7) |
| Low-Medium | ~~**I-52** `.auto` gave the same thumbnail count whatever the duration, and identical grids for several densities on portrait screens~~ (fixed in 2.0.9) |
| Medium | ~~**I-53** `.classic` and `.custom` unbalanced or oddly counted~~ (fixed in 2.0.9) |
| Low-Medium | ~~**I-54** no automatic spacing; blank margins unused~~ (fixed in 2.0.9; `.fixedGrid`/`.uneven` open) |
| Low-Medium | ~~**I-55** still WebP swapped red and blue for BGRA input~~ (fixed in 2.0.10) |
| Medium | ~~**I-63** an absolute `outputDirectoryTemplate` was ignored~~ (fixed in 2.3.0, 📁) |
| Medium | ~~**I-64** a template file name could lack the format's extension~~ (fixed in 2.3.0, 📁) |
| Low-Medium | ~~**I-65** preview `{name}` ignored `fullPathInName`~~ (fixed in 2.3.0, 📁) |
| Low-Medium | ~~**I-66** `{date}`/`{time}` read the clock separately for the folder and the name~~ (fixed in 2.3.0) |
| Medium | ~~**I-67** no choice of what to do with an existing output; rerun skipping never matched a timestamped name~~ (fixed in 2.3.0: `ExistingOutputPolicy`) |
| Medium | ~~**I-68** no way to see where outputs go, or that two videos collide, before running~~ (fixed in 2.3.0: `planOutputs(for:)`) |
| Low | **I-72** a lost `.uniqueSuffix` race gave `name_2_2` instead of `name_3` (found in the 2.3.0 review, fixed in 2.3.0) |
| Low-Medium | ~~**I-73** naming templates lacked the source, run and setting tokens a library needs (`{parent}`, `{relativeDir}`, `{sourceId}`, `{index}`, `{frames}`, `{date:<pattern>}`, `{time}` in the mosaic file name, …)~~ (fixed in 2.4.0, unreleased) |
| Low-Medium | ~~**I-74** no source-tree reproduction; `createOutputSubdirectory = false` silently ignored a folder template~~ (fixed in 2.4.0, unreleased: `sourceRoot`, `mirrorSourceTree`, `OutputFolderLayout`, warnings) |
| Low | ~~**I-75** one fixed sanitization per configuration~~ (fixed in 2.4.0, unreleased: `NameSanitization`) |
| Medium | ~~**I-76** the animation was named `small -<mosaic name>`, had no templates and no loop-count control~~ (fixed in 2.4.0, unreleased, 📁) |
| Low | ~~**I-77** no settings fingerprint for names, no machine-readable validation rules, `outputDirectory` spelled differently on the two configurations~~ (fixed in 2.4.0, unreleased: `configId`, `constraints`, alias) |
| Medium | ~~**I-78** no output manifest; skipping only by name~~ (fixed in 2.4.0, unreleased: `writeManifest`, `.skipIfUnchanged`) |
| Low-Medium | ~~**I-79** stale `.mosaickit-*` staging files from crashed runs were never cleaned~~ (fixed in 2.5.0, unreleased: `OutputMaintenance`, batch sweep) |
| Medium | ~~**I-80** no up-front check that the output folder is writable or the disk has room~~ (fixed in 2.5.0, unreleased: preflight, `minimumFreeSpace`, typed errors) |
| Low-Medium | ~~**I-81** outputs carried no source dates, source name or Finder tags~~ (fixed in 2.5.0, unreleased: opt-in `OutputFileMetadata`) |
| Medium | ~~**I-82** an output folder saved as a plain `URL` loses its sandbox grant between launches~~ (fixed in 2.5.0, unreleased: `OutputLocation` bookmarks) |
| Medium | ~~**I-83** the unmeasured iCloud / File Provider publication (`.coordinated`) was active by default in 2.5.0~~ (fixed in 2.5.1, unreleased: opt-in `coordinatedPublication`, default `false`; such folders are published as in 2.4) |
| Medium | ~~**I-84** a client generating a batch video by video with `generateMosaic(for:config:)` could not pin the run date and the batch order: every file got `{index}` 001 and its own `{date}`/`{time}`~~ (fixed in 2.5.2, unreleased: public `pinnedForBatch`) |

**Most valuable platform addition:** iOS/macOS 27
`AVAssetExportSession.configureForResumableExport()`, which lets interrupted preview exports
resume instead of restarting (§4.9).

## How to read this document

| Level | Read | For |
|---|---|---|
| **High-level overview** | Executive summary, Part 1 | What the library does, features and their business purpose, how they fit together |
| **Mid-level technical notes** | Part 2 (architecture), Part 3 (per feature) | How data flows, where code runs, how each feature works, and edge cases |
| **Deep reference** | Part 4 (must-know, issue register, roadmap), Part 5 (API, schema, errors, cookbook), Part 6 (consolidated roadmap), appendices | Before changing code; lookups |

Each Part ends with a "wrap-up" subsection. These are the working log of the phase that
produced the Part: decisions, open questions, and next steps at that time. **§4.2 (issue
register) and Part 6 hold the current status.** Where a wrap-up item was later corrected, the
correction is marked inline.

## Table of contents

- [Executive summary](#executive-summary) · [How to read this document](#how-to-read-this-document)
1. [Part 1 — High-Level Overview](#part-1--high-level-overview)
   1. [What MosaicKit is](#11-what-mosaickit-is)
   2. [Who uses it](#12-who-uses-it)
   3. [Tech stack & dependencies](#13-tech-stack--dependencies)
   4. [Package products & targets](#14-package-products--targets)
   5. [Repository structure](#15-repository-structure)
   6. [Feature catalog & business purpose](#16-feature-catalog--business-purpose)
   7. [How the features interact](#17-how-the-features-interact)
   8. [Public entry points at a glance](#18-public-entry-points-at-a-glance)
   9. [Which existing docs to trust](#19-which-existing-docs-to-trust)
   10. [Early findings (status tracked in §4.2)](#110-early-findings-status-tracked-in-42)
   11. [Phase 1 wrap-up](#111-phase-1-wrap-up)
2. [Part 2 — System Architecture](#part-2--system-architecture)
   1. [Architectural style](#21-architectural-style-in-one-paragraph)
   2. [Component map](#22-component-map)
   3. [Mosaic data flow](#23-mosaic-data-flow-f3f7)
   4. [Preview data flow](#24-preview-data-flow-f8f9)
   5. [Orchestration layer](#25-orchestration-layer-f10f11)
   6. [Concurrency & isolation](#26-concurrency--isolation-model)
   7. [Cancellation model](#27-cancellation-model)
   8. [Error model](#28-error-model)
   9. [Cross-cutting concerns](#29-cross-cutting-concerns)
   10. [Third-party boundaries](#210-third-party-integration-boundaries)
   11. [Build, test & CI](#211-build-test--ci-architecture)
   12. [Phase 2 wrap-up](#212-phase-2-wrap-up)
3. [Part 3 — Feature-by-Feature Analysis](#part-3--feature-by-feature-analysis)
   - [F1 Discovery](#f1--video-discovery) · [F2 Input](#f2--video-input--inspection) · [F3 Mosaic](#f3--mosaic-generation) · [F4 Layout](#f4--layout-engine) · [F5 Overlays](#f5--overlays--annotations) · [F6 Animated](#f6--animated-export-gif--heics--animated-webp) · [F7 WebP](#f7--optional-webp-support)
   - [F8 Preview](#f8--preview-video-highlight-reel) · [F9 Export backends](#f9--preview-export-backends) · [F10 Batch](#f10--batch-coordination) · [F11 Jobs](#f11--explicit-job-lifecycle) · [F12 Output & publication](#f12--output-paths-idempotency--atomic-publication) · [F13 Validation](#f13--up-front-validation--typed-errors)
   - [3.14 Interaction matrix](#314-cross-feature-interaction-matrix) · [3.15 Capabilities](#315-how-the-features-combine-into-product-capabilities) · [3.16 Wrap-up](#316-phase-3-wrap-up)
4. [Part 4 — Things You Must Know Before Changing Code](#part-4--things-you-must-know-before-changing-code)
   - [4.1 Rules card](#41-the-rules-card-read-this-first) · [4.2 Issue register](#42-verified-issue-register) · [4.3 Performance](#43-performance-hotspots--budgets) · [4.4 Security](#44-security-implications) · [4.5 Business rules](#45-hard-coded-business-rules--constants)
   - [4.6 Design decisions](#46-non-obvious-design-decisions--likely-rationale) · [4.7 Tricky code](#47-tricky-code-explained) · [4.8 Checklists](#48-change-checklists) · [4.9 iOS/macOS 27 roadmap](#49-platform-roadmap-ios--macos-27-apis-relevant-to-mosaickit) · [4.10 Wrap-up](#410-phase-4-wrap-up)
5. [Part 5 — Technical Reference & Glossary](#part-5--technical-reference--glossary)
   - [5.1 Glossary](#51-glossary) · [5.2 Public API](#52-public-api-reference) · [5.3 Model schema](#53-model-relationship-diagram-the-persisted-schema) · [5.4 Status reference](#54-progress--status-reference) · [5.5 Error catalog](#55-error-catalog) · [5.6 Cookbook](#56-usage-cookbook) · [5.7 Output naming](#57-output-artifact-naming-reference) · [5.8 Docs map](#58-documentation-map) · [5.9 Wrap-up](#59-phase-5-wrap-up)
6. [Part 6 — Consolidated Findings, Roadmap & Maintenance](#part-6--consolidated-findings-roadmap--maintenance)
   - [6.1 Roadmap](#61-recommended-roadmap-prioritized) · [6.2 Open questions](#62-open-questions-still-unresolved) · [6.3 Maintenance](#63-keeping-this-document-current) · [6.4 Decisions](#64-maintainer-decisions-2026-09-26)
7. [Appendix A — File Index](#appendix-a--file-index)
8. [Appendix B — Assumptions](#appendix-b--assumptions)
9. [Appendix C — State Block](#appendix-c--state-block)

---

## Part 1 — High-Level Overview

### 1.1 What MosaicKit is

MosaicKit is a **Swift Package (library, not an app)** that turns video files into two kinds of
visual summaries:

1. **Video mosaics / contact sheets.** One large still image (HEIF, JPEG, PNG, or WebP)
   containing a grid of frames sampled across the whole video. You can add a metadata header,
   per-frame timestamps, a watermark, and a "Color DNA" strip. The package can also produce an
   **animated** version (GIF, HEICS, or animated WebP) made from the same frames.
2. **Preview videos / highlight reels.** A short video (default ~60 s) made from many short clips
   spread evenly across the source. It can be exported to a file (`.mp4`/`.mov`/`.m4v`) or
   returned as an in-memory `AVPlayerItem` for immediate playback.

Everything runs on-device with Apple frameworks: AVFoundation for decoding and export, Metal
compute shaders for compositing, and ImageIO for encoding. On macOS, previews can optionally be
transcoded by an external `ffmpeg` binary.

- **Platforms:** macOS 26+, iOS 26+, macCatalyst 26+ (`Package.swift` `platforms:`)
  [[F:Package.swift#8#140c7d11]].
- **Language/tooling:** Swift 6.2 (`swift-tools-version: 6.2`), strict concurrency (CI builds
  iOS with `SWIFT_STRICT_CONCURRENCY=complete`).
- **License:** Apache 2.0 (`LICENSE`).
- **Size:** about 13.4k lines of Swift in `Sources/` + `SourcesWebP/`, 160 lines of Metal, and about 5.6k lines
  of tests in `Tests/`.

### 1.2 Who uses it

The package is a library. Nothing in this repo is an end-user app. Its consumers are:

| Consumer type | What they need from MosaicKit | Evidence |
|---|---|---|
| **Media-library / video-manager apps (macOS & iOS)** | Thumbnail sheets for browsing large collections of videos, and previews that play without re-encoding | `generateComposition` returns an `AVPlayerItem`; batch coordinators; `scanVideos`/`discoverVideos` folder scanning; `overwrite == false` skip-if-exists for incremental runs |
| **Batch / archival pipelines (CLI tools, daemons, XPC services)** | Unattended, resumable bulk generation with predictable output paths | `enableAppLifecycleMonitor = false` and `enableExportRetry = false` exist specifically for daemons/CLI (`Sources/Models/PreviewConfiguration.swift`); `outputDirectoryTemplate`/`filenameTemplate`; `.ffmpeg` export mode |
| **Apps with persisted work queues** | Stable job IDs, pause, retry, and cancel | `VideoSource` (`GenerationJobController` was removed in 2.0) (Codable, no I/O on construction) |
| **Web/social publishing workflows** | Web-friendly formats and animated teasers | `.webp` still/animated output, `GifSize` presets, `AspectRatio.vertical` (9:16) |

The field `VideoMetadata.custom`, plus the removed `serviceName`/`creatorName`
(README "New in 1.3.0") and `postID` (removed in 2.0.3) fields, show that the library was first built for an app that organized
downloaded videos by **service/creator/post**. That coupling has mostly been removed, but a few
traces remained. For example, `{service}` and `{creator}` were still listed as filename tokens in
the `MosaicConfiguration.filenameTemplate` doc comment until 2.2.1 (corrected; the supported
tokens are now published as `NamingToken` lists, see §5.2).

### 1.3 Tech stack & dependencies

**Apple frameworks used (all first-party):**

| Framework | Used for | Main files |
|---|---|---|
| AVFoundation | Asset loading, metadata, frame extraction (`AVAssetImageGenerator`), composition (`AVMutableComposition`), export (`AVAssetExportSession`) | `ThumbnailProcessor.swift`, `VideoMetadataExtractor.swift`, `Preview/PreviewVideoGenerator.swift` |
| VideoToolbox | Hardware decode (implicitly through AVFoundation) | `MetalMosaicGenerator.swift` imports it |
| Metal | GPU compute kernels for scale, composite, fill, border, and shadow | `MetalImageProcessor.swift`, `Shaders/MetalShaders.metal` |
| CoreGraphics / CoreImage / ImageIO / UniformTypeIdentifiers | Text/overlay rasterization, `CGImageDestination` encoding (HEIF/JPEG/PNG/GIF/HEICS) | `ThumbnailProcessor.swift`, `OverlayProcessor.swift`, `AnimatedGifGenerator.swift` |
| QuartzCore (Core Animation) | Burned-in timestamp pills in preview video (`AVVideoCompositionCoreAnimationTool`) | `Preview/PreviewVideoGenerator.swift` |
| OSLog | Logging (`Logger(subsystem:category:)`) and `OSSignposter` performance intervals | nearly every processing file |
| Synchronization | `Mutex` for lock-protected state (`CancellationToken`, WebP registry) | `WebPSupport.swift`, `PreviewVideoGenerator.swift` |
| AppKit / UIKit | Lifecycle notifications and platform font/color/image types | `AppLifecycleMonitor.swift`, `PreviewVideoGenerator.swift`, `MosaicKitWebP.swift` |

**Third-party SPM dependencies** (`Package.swift`, pinned in `Package.resolved`):

| Package | Pinned | Linked into | Actual use |
|---|---|---|---|
| ~~`apple/swift-log`~~ | — | — | **Removed in S-1 (#38).** It was declared but never imported; all logging uses OSLog's `Logger(subsystem: "com.mosaicKit", …)`. |
| ~~`DenDmitriev/DominantColors`~~ | — | — | **Removed in 2.0.3.** The background colors come from `MosaicPalette`. |
| `samsonjs/SJSAssetExportSession` | 0.4.0 | `MosaicKit` | `.sjs` preview export mode; its `VideoOutputSettings.Codec` type also appears in the public models (`VideoFormat.swift`, `PreviewConfiguration.swift`, `PreviewExportDescription.swift`) |
| `SDWebImage/libwebp-Xcode` (libwebp, **built from source**) | 1.6.0 | **`MosaicKitWebP` only** | Still and animated WebP encoding |

**Runtime (non-SPM) dependencies:** external `ffmpeg` and `ffprobe` executables, macOS only.
`PreviewExportMode.ffmpeg` needs `ffmpeg` (`PreviewConfiguration.ffmpegBinaryPath`). The opt-in
`FFmpegFallback` (2.0) needs both (`FFmpegFallback.enable`). MosaicKit ships neither.

**Tooling:**
- SwiftPM is the real build system: `swift build` and `swift test`.
- `Makefile` + `scripts/*.sh` are an **agent/xcodebuild scaffold** (`xcbuild.sh`, `task.sh`,
  simulator runners). `scripts/xcbuild.sh` exists and the Makefile uses it as `XCBUILD`, but
  every target builds `MosaicKit.xcodeproj` / `-scheme MosaicKit`, and **no `.xcodeproj` exists**
  in the repo. Treat the Makefile as unusable as configured. (`CLAUDE.md` used to claim "There is no
  Makefile"; corrected on 2026-09-26.)
- `.spi.yml` requests DocC for both MosaicKit and MosaicKitWebP on the Swift Package Index (macOS + iOS, Swift 6.2).
- `MosaicKitTests.xctestplan` is an Xcode test plan.

### 1.4 Package products & targets

```mermaid
graph LR
  subgraph Products
    P1[library MosaicKit]
    P2[library MosaicKitWebP]
  end
  T1[target MosaicKit<br/>path: Sources/<br/>resources: Shaders]
  T2[target MosaicKitWebP<br/>path: SourcesWebP/]
  T3[testTarget MosaicKitTests<br/>resources: embeddedAsset]
  P1 --> T1
  P2 --> T2
  T2 --> T1
  T2 --> W[libwebp-Xcode: libwebp from source]
  T1 --> D3[SJSAssetExportSession]
  T3 --> T1
  T3 --> T2
```

**Why WebP is split out** (see `Sources/Processing/WebPSupport.swift` and the `Package.swift`
comments): only clients that write WebP should compile libwebp. (Until 2.0.10 it was a binary
xcframework that broke Xcode SwiftUI Preview JIT.) The core target therefore only declares the
`MosaicKitWebPEncoding` protocol and a `Mutex`-guarded registry
(`MosaicKitWebPSupport.encoder`). Clients that want WebP link `MosaicKitWebP` and call
`MosaicKitWebP.register()` once at startup. Without that call, any WebP request throws
`MosaicKitWebPError.encoderNotRegistered`. `MosaicConfiguration.validate()` checks this before
any work starts.

**⚠ Finding:** `Examples/README.md` says to run `swift run SimpleExample` and similar commands
(`CLAUDE.md` said so too until 2026-09-26). `Package.swift` declares **no executable targets**, so those commands cannot
work as the package stands. The files in `Examples/` are reference snippets only.

### 1.5 Repository structure

```
.
├── Package.swift / Package.resolved   SPM manifest (2 library products, 1 test target)
├── Sources/                           → target "MosaicKit"
│   ├── Models/                        Codable+Sendable value types (configs, inputs, progress)
│   │   ├── MosaicConfiguration.swift  Mosaic config, output-path/filename templating, OutputFormat,
│   │   │                              AnimatedFormat, GifCreationMode, GifSize, MosaicColor
│   │   ├── PreviewConfiguration.swift Preview config, PreviewExportMode, extract-count math, paths
│   │   ├── ConfigurationValidation.swift  validate() for DensityConfig / MosaicConfiguration / PreviewConfiguration
│   │   ├── DensityConfig.swift        7 density presets (XXL…XXS) + custom
│   │   ├── LayoutConfiguration.swift  LayoutType, AspectRatio, VisualSettings, BorderColor, ShadowSettings
│   │   ├── MosaicLayout.swift         Computed layout (positions, sizes) + ASCII debug art
│   │   ├── OverlayConfiguration.swift FrameLabel / Header / Watermark / ColorDNA configs
│   │   ├── VideoInput.swift           Inspected video (metadata) — the unit of work everywhere
│   │   ├── VideoSource.swift          Lightweight Codable source ref + inspect() + VideoInput.validate()
│   │   ├── VideoFormat.swift          Preview containers + native/SJS presets + ExportMaxResolution
│   │   ├── FFmpegEncodingOptions.swift  Codec/CRF/preset/resolution for ffmpeg export
│   │   ├── PreviewExportDescription.swift  "What will this export produce?" description for UI
│   │   ├── NameSanitization.swift     How source-derived name parts are made safe: strict / standard / minimal / none (2.4.0, I-75)
│   │   ├── OutputFolderLayout.swift   automatic / baseFolder / configurationSubfolder / template; internal `BatchRanks` for `{index}` (2.4.0, I-74)
│   │   ├── MosaicConfiguration+Naming.swift  Mosaic and animation folder/file names, token values (2.4.0; moved out of `MosaicConfiguration.swift`)
│   │   ├── ConfigurationIdentity.swift  `configId` of both configs (2.4.0, I-77)
│   │   ├── ConfigurationConstraint.swift  `constraints` of both configs, as data (2.4.0, I-77)
│   │   ├── OutputManifest.swift       `<output>.mosaickit.json`, `OutputManifestStore`, `MosaicKitInfo` (2.4.0, I-78)
│   │   ├── OutputFileMetadata.swift   `OutputFileMetadata`, `OutputMetadataKind`: source dates, source info, Finder tags (2.5.0, I-81)
│   │   ├── OutputLocation.swift       `OutputLocation` (folder + security-scoped bookmark), `OutputLocationAccess`, `OutputGrants` (2.5.0, I-82)
│   │   └── PreviewGenerationProgress.swift Preview status/progress/result types
│   ├── Processing/
│   │   ├── MetalMosaicGenerator.swift  ★ Main mosaic entry point (actor)
│   │   ├── MosaicGeneratorProtocol.swift  Actor-constrained generator protocol
│   │   ├── MosaicGeneratorCoordinator.swift  ★ Batch/concurrency manager (generic actor) + progress/result types
│   │   ├── FFmpeg/                    Opt-in macOS ffmpeg fallback for sources AVFoundation can't read (2.0, I-38)
│   │   ├── LayoutProcessor.swift      Thumbnail count + layout algorithms + cache
│   │   ├── ThumbnailProcessor.swift   Frame extraction/streaming, labels, metadata header rendering
│   │   ├── MetalImageProcessor.swift  Metal pipeline + mesh background
│   │   ├── MosaicPalette.swift        background colors and mesh math (pure)
│   │   ├── OverlayProcessor.swift     Color DNA strip, watermark, average color
│   │   ├── AnimatedGifGenerator.swift GIF/HEICS/WebP animation writer
│   │   ├── OutputTransaction.swift    Staging file + commit; strategy per destination (2.5.0); modes replace, exclusive, uniqueSuffix
│   │   ├── OutputStrategy.swift       `OutputStrategy` (localAtomic, remoteStaged, coordinated), `VolumeCapabilities`, `NoClobberMethod`, staging registry (2.5.0, I-4)
│   │   ├── OutputMaintenance.swift    Public `removeStaleStaging`, `StagingSweepResult`, the batch sweep (2.5.0, I-79)
│   │   ├── OutputPreflight.swift      Writable folder and free-space checks before any work (2.5.0, I-80)
│   │   ├── OutputFileMetadataApplier.swift  Source stamp (XMP, movie items, ffmpeg), dates and Finder tags after publish (2.5.0, I-81)
│   │   ├── OutputPathResolver.swift   One folder/file-name template resolver (2.3.0)
│   │   ├── ExistingOutputResolver.swift  Skip/overwrite/suffix/fail decision, resume by pattern (2.3.0)
│   │   ├── OutputNaming.swift         Default-name grammar, `isGeneratedOutput` (2.3.0; animation names and manifests 2.4.0)
│   │   ├── OutputNamingContext.swift  What a template reads about one video: source tokens, `{index}`, run date (2.4.0, I-73)
│   │   ├── OutputPlanning.swift       `planOutputs(for:runDate:)`, collisions (2.3.0)
│   │   ├── WebPSupport.swift          WebP encoder injection point
│   │   ├── VideoMetadataExtractor.swift  AVFoundation metadata (actor)
│   │   ├── ProcessingError.swift / VideoError.swift  MosaicError, LibraryError, VideoError
│   │   └── Preview/
│   │       ├── PreviewVideoGenerator.swift  ★ Preview entry point (actor) + PreviewGenerationLogic
│   │       ├── PreviewGeneratorCoordinator.swift  ★ Preview batch manager + background retry
│   │       ├── FFmpegEncoder.swift     Passthrough export + ffmpeg Process (macOS)
│   │       ├── AppLifecycleMonitor.swift  Foreground-wait gate (singleton actor)
│   │       └── PreviewError.swift
│   ├── Shaders/MetalShaders.metal     5 kernels: scaleTexture, compositeTextures, fillTexture, addBorder, addShadow
│   ├── VideoInputScanner.swift        scanVideos / discoverVideoSources / discoverVideos / discoverVideosReportingFailures
│   └── MosaicKit.docc/                DocC catalog (10 articles)
├── SourcesWebP/MosaicKitWebP.swift    → target "MosaicKitWebP" (DefaultMosaicKitWebPEncoder + register())
├── Tests/MosaicKitTests/              Swift Testing suites (32 files) + embeddedAsset/ (test_video.mp4, rotated_portrait.mp4, pinned config JSON)
├── Examples/                          6 illustrative .swift files (NOT wired as SPM targets; FixedGridPreviewExample is a SwiftUI view)
├── Media.xcassets/                    test_video dataset (same fixture, for Xcode)
├── .github/workflows/                 swift.yml (macOS + iOS Simulator CI), claude*.yml
├── scripts/, Makefile, tasks/         Agent/xcodebuild scaffolding (see §1.3)
└── README.md, DOCUMENTATION.md, CONTRIBUTING.md, CLAUDE.md, AGENTS.md,
    MosaicKit-DeepDive.md, spec.md    Human/agent docs (reliability varies — §1.9)
```

★ = primary public entry points.

### 1.6 Feature catalog & business purpose

Each feature has a stable ID (F1…F13) that later phases reuse.

| ID | Feature | Business purpose | Primary code |
|---|---|---|---|
| **F1** | **Video discovery** | Turn a folder of videos into a work list without the app writing its own file-walking code. | `scanVideos(in:recursive:)` (lenient, legacy), `discoverVideoSources` (no I/O), `discoverVideos(in:recursive:metadataConcurrency:)` (throwing, bounded concurrency, results in filename order). All in `Sources/VideoInputScanner.swift`. Recognizes 15 extensions (mp4, mov, mkv, webm, ts, mxf, …). |
| **F2** | **Video input & inspection** | Load the metadata that sizing and labels depend on (duration, dimensions, fps, codec, bitrate, size) once, validate it, and make it serializable for queues. | `VideoSource` (Codable; `inspect()` loads metadata), `VideoInput` (inspected; `init(from:)` throws, while the legacy `init(url:…) async` never throws and falls back to the values you passed in), `VideoInput.validate()`, `VideoMetadataExtractor` actor. |
| **F3** | **Mosaic generation** | Core product: a single image that summarizes a whole video, for browsing, cataloguing, and sharing. | `MetalMosaicGenerator.generate(for:config:forIphone:) → URL`, `generateMosaicImage(…) → CGImage` (in memory, nothing saved), `generateallcombinations` (3 widths × 7 densities, always HEIF). Rejects videos shorter than **5 s**. |
| **F4** | **Layout engine** | Choose how many frames and how to arrange them so the sheet is readable at the target size and aspect ratio. | `LayoutProcessor.calculateThumbnailCount` + `calculateLayout`. 6 `LayoutType`s (`dynamic` was removed in 2.0): `custom` (default, three-zone), `classic`, `auto` (the screen's pixel size, filled with readable letterboxed frames, I-50; not cached), `iphone` (deprecated), `fixedGrid` (caller-chosen rows × columns with four fit modes; `planFixedGrid` plans one without a video, for live previews), `uneven` (tiles in several sizes, U-2). 6 `AspectRatio`s. `DensityConfig` scales frame count from 0.25× to 4× (for `auto` it sets the minimum frame width instead). |
| **F5** | **Overlays & annotations** | Make the sheet informative and brandable: timestamps show *where* each frame comes from, the header shows *what* the file is, the watermark shows ownership, and Color DNA gives a visual fingerprint. | `OverlayConfiguration` (`FrameLabelConfig`, `HeaderConfig` with `MetadataField`s, `WatermarkConfig`, `ColorDNAConfig`). Rendering is split between `ThumbnailProcessor` (labels, header), `OverlayProcessor` (DNA, watermark), and `MetalImageProcessor` (borders/shadow, mesh background; the header's default text color follows it). |
| **F6** | **Animated export** | A lightweight animated teaser (GIF/HEICS/WebP) for places where a big still or a video is not suitable. | `MosaicConfiguration.gifMode` (`.disabled` / `.withMosaic` / `.gifOnly`), `gifSize`, `animatedFormat` (default `.webp`), `gifFps` (default 10). Written by `AnimatedGifGenerator.save`. |
| **F7** | **Optional WebP support** | Offer web-optimized output without making every client compile libwebp. | `MosaicKitWebP` product, `MosaicKitWebPEncoding` protocol, `MosaicKitWebPSupport.encoder` registry. |
| **F8** | **Preview video (highlight reel)** | A short watchable summary of a long video. It can play instantly (`AVPlayerItem`) or be saved to a file for sharing or storage. | `PreviewVideoGenerator.generate(for:config:progressHandler:) → URL` and `generateComposition(…) → AVPlayerItem`. Implemented by `PreviewGenerationLogic` (validate → timestamps → compose → export). Clip count comes from `PreviewConfiguration.extractCount(forVideoDuration:)`, which is a density base (4…48) plus a log-duration adjustment. |
| **F9** | **Preview export backends** | Trade speed, quality, and control: `.native` = simplest (Apple presets), `.sjs` = codec/bitrate/resolution control, `.ffmpeg` = best compression/codec choice on macOS. | `PreviewExportMode`; `exportWithNativeSession`, `exportWithSJSSession`, `exportWithFFmpeg` → `FFmpegEncoder` (passthrough `.mov` then `ffmpeg` transcode). Supporting types: `nativeExportPreset`, `SjSExportPreset`, `ExportMaxResolution`, `FFmpegEncodingOptions`, `PreviewExportDescription`. |
| **F10** | **Batch coordination** | Process many videos quickly without exhausting CPU, RAM, or hardware encoders, with per-video progress and correct cancellation. | `MosaicGeneratorCoordinator<Generator>`: dynamic limit = min(cores/2, RAM / (width·density/2000 GB)), minimum 2 (for `.auto`, `width` is the screen's pixel width). `PreviewGeneratorCoordinator`: dynamic limit capped at **2** because of VideoToolbox encoder channels, plus a foreground-wait/stall retry up to 3×. Both use a `batchEpoch` so a cancelled batch stops. |
| **F11** | ~~**Explicit job lifecycle**~~ | **Removed in 2.0** (deprecated in S-6; D1, I-14). | — |
| **F12** | **Output paths & atomic commit** | Predictable, idempotent output locations (skip work already done), and encoders never write directly to the final path. With a non-`overwrite` policy there is a brief zero-byte claim window; see §2.9. Since 2.3.0 `ExistingOutputPolicy` chooses skip, overwrite, `_2` suffix or fail, and `planOutputs(for:)` reports the result before anything runs. Since 2.4.0 templates read source and run tokens (`MosaicConfiguration+Naming.swift`, `OutputNamingContext`), `mirrorSourceTree` copies the source's folders, `writeManifest` + `.skipIfUnchanged` skip by source and `configId` (`OutputManifest.swift`), and the animation has its own name (📁), templates and loop count. | `MosaicConfiguration.generateOutputDirectory` / `generateFilename` / `animatedOutputURL` / `configurationHash`, `createOutputSubdirectory`, `outputDirectoryTemplate` and `filenameTemplate` tokens, `existingOutputPolicy` (+ derived `overwrite`), `planOutputs(for:runDate:)`. `OutputPathResolver` (internal: one folder/file-name resolver for both configs), `ExistingOutputResolver`, `OutputNaming`. `OutputTransaction` (hidden `.mosaickit-<UUID>.<ext>` staging file → `rename(2)`, or an exclusive `fopen("wx")` claim followed by rename, with `_2`, `_3` retries for `.uniqueSuffix`). The preview side has its own equivalents in `PreviewConfiguration`. |
| **F13** | **Up-front validation & typed errors** | Fail fast with actionable messages before spending GPU, decoder, or encoder time. | `DensityConfig.validate`, `MosaicConfiguration.validate`, `PreviewConfiguration.validate`, `VideoInput.validate`; error enums `MosaicError`, `LibraryError`, `VideoError`, `PreviewError`, `MetalProcessorError`, `MosaicKitWebPError`. |

**Cross-cutting capabilities** (these are not features themselves; Phase 2 covers them):
cancellation propagation (tracked tasks, `withTaskCancellationHandler`, `CancellationToken`),
progress reporting (`MosaicGenerationProgress`/`Status`, `PreviewGenerationProgress`/`Status`),
performance metrics (`getPerformanceMetrics()` dictionaries, `OSSignposter` intervals), and
background/lifecycle handling (`AppLifecycleMonitor`, `ProcessInfo.beginActivity` on macOS during
preview export).

### 1.7 How the features interact

```mermaid
graph LR
  F1[F1 Discovery] --> F2[F2 VideoInput]
  F2 --> F3[F3 Mosaic]
  F2 --> F8[F8 Preview]
  F13[F13 Validation] --> F3
  F13 --> F8
  F3 --> F4[F4 Layout]
  F3 --> F5[F5 Overlays]
  F3 --> F6[F6 Animated]
  F3 -.webp.-> F7[F7 WebP]
  F6 -.webp.-> F7
  F8 --> F9[F9 Export backends]
  F10[F10 Batch coordinators] --> F3
  F10 --> F8
  F3 --> F12[F12 Paths + atomic commit]
  F6 --> F12
  F9 --> F12
```

(Also stored as `codebase-analysis-docs/assets/feature-map.mmd`. The mosaic pipeline flowchart
is in `codebase-analysis-docs/assets/mosaic-pipeline.mmd`.)

**The two main flows:**

- **"Make a contact sheet":** F1/F2 produce a `VideoInput` → F13 validates `MosaicConfiguration`
  → F3 checks F12 paths (skip if the output exists) → F4 sizes the grid → frames stream through
  F5 labeling and color sampling into the Metal compositor → the F5 DNA strip and watermark are
  applied → F12 commits atomically → optionally F6 writes the animation next to the mosaic (via
  F7 if WebP).
- **"Make a highlight reel":** F2 `VideoInput` → F13 validates `PreviewConfiguration` → F8
  computes extract count/duration/speed → builds an `AVMutableComposition` (optionally with
  timestamp overlays) → returns an `AVPlayerItem` **or** hands off to F9 (native/SJS/ffmpeg) →
  F12-style staged commit.

**How they fit together:**

- The mosaic path and the preview path **share `VideoInput` and `DensityConfig`** (both use the
  same seven density names). They also share **`OutputTransaction`**: the mosaic save, the
  animated export, and all three preview exporters publish through it. A change to that type
  affects both product lines. Otherwise they are separate: configs, generators, coordinators,
  error enums, and path-templating code. A mosaic and a preview of the same video are
  independent jobs.
- **F6 depends on F3's layout.** The animation reuses `layout.thumbCount` and the mosaic's output
  directory and filename (`animatedOutputURL`: by default the mosaic's folder and
  `<name>_<gifSize>_<fps>fps_<timestamp>.<ext>`, 📁 2.4.0, I-76; before, `"<gifSize> -" + mosaic file name`;
  since 2.3.0 it follows the mosaic that was kept or published, which can be an earlier run's file or a
  `_2` name; `animationFilenameTemplate` and `animationOutputDirectoryTemplate` override it). `.gifOnly` still runs layout calculation but skips compositing. In the `.skip`
  early-exit path, F3 will **backfill a missing animation** next to an existing mosaic.
- **F10 wraps F3/F8.** F11 (`GenerationJobController`) was removed in 2.0. The larger
  service/plan/batch-handle API in `spec.md` is not implemented.
- **F12 drives incremental processing.** The `.skip` early return needs to find the earlier
  output. The default names hold the batch timestamp since 2.0.5/2.0.6, so since 2.3.0 `.skip` and
  `.fail` look for `<name>_mosaic_*` / `<name>_preview_*` of earlier runs in the resolved folder
  (I-67); a `filenameTemplate` without `{date}`/`{time}` keeps the exact-name check (see §1.10 item 3).

**Combined value:** an app can scan a library (F1) and batch-generate (F10) a browsable,
annotated contact sheet (F3–F5) for each video, plus a playable teaser (F8/F9) or an animated
thumbnail (F6). Idempotent paths (F12) allow re-running cheaply as new files arrive. Validation
(F13) keeps this manageable in long-running or user-facing apps.

### 1.8 Public entry points at a glance

| Task | Call | Returns |
|---|---|---|
| Inspect one file | `try await VideoInput(from: url)` or `try await VideoSource(url:).inspect()` | `VideoInput` |
| Scan a folder | `try await discoverVideos(in: folder, recursive: true)` | `[VideoInput]` (sorted by filename) |
| One mosaic → file | `try await MetalMosaicGenerator().generate(for: video, config: config)` | `URL` |
| One mosaic → file, with what was done | `try await MetalMosaicGenerator().generateReportingOutcome(for: video, config: config)` | `MosaicGenerationOutcome` (`url`, `disposition`) |
| Where outputs will go, before running | `config.planOutputs(for: videos)` (mosaic or preview config) | `OutputPlan` |
| One mosaic → memory | `try await generator.generateMosaicImage(for:config:)` | `CGImage` |
| Mosaic batch | `try createDefaultMosaicCoordinator().generateMosaicsforbatch(videos:config:progressHandler:)` or `generateMosaicsForFiles(_:config:…)` | `[MosaicGenerationResult]` |
| One preview → file | `try await PreviewVideoGenerator().generate(for:config:)` | `URL` |
| One preview → player | `try await PreviewVideoGenerator().generateComposition(for:config:)` | `AVPlayerItem` |
| Preview batch | `PreviewGeneratorCoordinator().generatePreviewsForBatch(…)` / `generatePreviewCompositionsForBatch(…)` | `[PreviewGenerationResult]` / `[PreviewCompositionResult]` |
| Read AVI, WMV, FLV, MKV, WebM… (macOS, opt-in) | `try FFmpegFallback.enable(ffmpegBinaryPath:)` once, then the calls above | — |
| Plan a fixed grid (live preview, no video I/O) | `LayoutProcessor().planFixedGrid(_:sourceAspectRatio:mosaicAspectRatio:mosaicWidth:…)` | `FixedGridPlan` (`.layout` or `.infeasible` with suggestions) |
| Enable WebP | `MosaicKitWebP.register()` (link `MosaicKitWebP`) | — |
| Cancel | `generator.cancel(for:)` / `cancelAll()`; `coordinator.cancelGeneration(for:)` / `cancelAllGenerations()`; or cancel the awaiting `Task` | — |

Default values worth knowing:

- **`MosaicConfiguration()`:** width 2000 (every initializer, 2.0.5), density `.m`, `.heif`, quality 0.4, `.custom` layout,
  metadata header on, movie-color background on, `animatedFormat` `.webp`.
- **`MosaicConfiguration.default`:** width 2000, density `.xl`. The density differs from the plain
  initializer's default.
- **`PreviewConfiguration()`:** 60 s, `.m`, `.mp4`, quality 0.8, `.native` export.

### 1.9 Which existing docs to trust

| Doc | Reliability | Notes |
|---|---|---|
| Source code | **Authoritative** | Always verify against it. |
| `README.md` | High, with exceptions | Current through 1.7.0, but the 1.7.0 "bounded pull-based stream" note describes a design that was later **reverted** for performance (§2.6). Other exception: "New in 1.6.2" says the default `ExportMaxResolution` is **4K**, but the code defaults to **"1080p"** (§1.10 item 4). The installation snippet still says `from: "1.2.0"`. |
| `MIGRATING-TO-1.8.md` | High | Upgrade guide from 1.7.x to 1.8.0 (breaking and behavior changes, deprecations). Verified against tags `1.7.4` and `1.8.0` (public API diff). |
| `MIGRATING-TO-1.9.md` | High | Upgrade guide from 1.8.x to 1.9.0 (source breaks, naming and layout behavior changes). Verified against tags `1.8.0` and `1.9.0` (public API diff). |
| `MIGRATING-TO-1.10.md` | High | Upgrade guide from 1.9.x to 1.10.0 (one new function, one header change). Verified against tags `1.9.1` and `1.10.0` (public API diff: additive only). |
| `MIGRATING-TO-1.11.md` | High | Upgrade guide from 1.10.x to 1.11.0 (fixed-grid layout; one source break: the new `LayoutType` case). Verified against tags `1.10.0` and `1.11.0` (public API diff: additive plus the new enum case). |
| `MIGRATING-TO-1.12.md` | High | Upgrade guide from 1.11.x to 1.12.0 (uneven-tiles layout; one source break: the new `LayoutType` case; the fixed-grid header reserve). Includes a Tessera checklist |
| `MIGRATING-TO-1.13.md` | High | Upgrade guide from 1.12.x to 1.13.0 (additive: `HeaderConfig.filePathShowsFileNameOnly`; `.creatingMosaic` progress now 0.02 → 0.9 and monotonic) |
| `MIGRATING-TO-1.14.md` | High | Upgrade guide from 1.13.x to 1.14.0 (additive: thumbnail extraction on `MetalMosaicGenerator`, `ThumbnailExtractionOptions`; no behavior change for mosaics) |
| `MIGRATING-TO-1.15.md` | High | Upgrade guide from 1.14.x to 1.15.0 (remote download links, I-30: MIME override, `VideoInput.outputBaseName`, `validateOutputLocation(for:)`; 📁 names change only for extensionless remote URLs) |
| `MIGRATING-TO-1.16.md` | High | Upgrade guide from 1.15.x to 1.16.0 (remote read metering: `RemoteReadLedger`, `RemoteSourceInfo`; additive) |
| `MIGRATING-TO-1.17.md` | High | Upgrade guide from 1.16.x to 1.17.0 (opt-in `reduceSourceReads`, I-33: range loader + keyframe snapping, invalid with `useAccurateTimestamps`; `minimal()`; no output name change) |
| `MIGRATING-TO-1.18.md` | High | Upgrade guide from 1.17.x to 1.18.0 (MPEG-TS container sniffing, I-38; `VideoError.unsupportedCodec` for HEVC/AV1 TS; no API or config change) |
| `MIGRATING-TO-1.19.md` | High | Upgrade guide from 1.18.x to 1.19.0 (opt-in `TransportStreamRemuxer` for HEVC/AV1 TS on macOS, I-38; additive; replaced in 2.0) |
| `MIGRATING-TO-2.0.md` | High | Upgrade guide from 1.19.x to 2.0.0 (`FFmpegFallback` replaces `TransportStreamRemuxer`; S-6 deprecated API and `LayoutType.dynamic` removed; 📁 output path changes once for configs that used `.dynamic`) |
| `MIGRATING-TO-2.0.1.md` | High | Upgrade guide from 2.0.0 to 2.0.1 (`.classic`, `.custom` and `.auto` rewritten, so counts and appearance change; `.iphone` deprecated; no API removed, output names and `configurationHash` unchanged). Includes a Tessera checklist. Its `.auto` description is superseded by `MIGRATING-TO-2.0.4.md` |
| `MIGRATING-TO-2.0.8.md` | High | Upgrade guide to 2.0.8 (new `AspectRatio.standardVertical`, 3:4). Includes Tessera notes |
| `MIGRATING-TO-2.0.9.md` | High | Upgrade guide to 2.0.9 (`.auto`, `.classic` and `.custom` mosaics change; automatic spacing by default). Includes Tessera notes |
| `MIGRATING-TO-2.0.7.md` | High | Upgrade guide to 2.0.7 (`.auto` rows from the real cell width, base width from the screen, I-51; no API change). Includes Tessera notes |
| `MIGRATING-TO-2.0.4.md` | High | Upgrade guide from 2.0.3 to 2.0.4 (`.auto` fills the screen, I-50; 📁 `.auto` output names change; no API removed or added). Includes Tessera notes |
| `CLAUDE.md` / `AGENTS.md` | High (rewritten 2026-09-26) | Both files are identical except for the title and first paragraph, and point agents to this document first. Earlier errors (swift-log, "no Makefile", `swift run` examples, nonexistent workflows, `Models/AspectRatio.swift`, Core Graphics/vImage, `VideoFormat` as the mosaic format) are corrected. Keep the two files in sync. |
| `MosaicKit-DeepDive.md` | **Stale — do not trust architecture sections** | Describes the removed dual engine (`CoreGraphicsMosaicGenerator`, `MosaicGeneratorFactory`, vImage buffer pool) and a `.gif` still format. The coordinator concurrency formula it gives is for previews only, and the cap of 8 it quotes is really 2. |
| `spec.md` | **Design intent, only partly implemented** | Describes a `GenerationRequest/Plan`, `JobHandle/BatchHandle`, checkpoint ledger, and a single processing-service actor. None of these exist. What does exist: `VideoSource`, `OutputTransaction`, validation, `GenerationJobController` (the spec's `MosaicFrameSource` shipped in 1.7.0, was reverted, and was removed in S-1, #38). |
| `Sources/MosaicKit.docc/*` | High, reviewed | `Architecture.md` is accurate and, since S-6, shows the streaming path (`generateMosaicStream`; the array-based `generateMosaic(from:)` was removed in 2.0). `PreviewExporting.md` matches the stall timeouts. `BackgroundProcessing.md` is current. `PerformanceGuide.md` benchmark numbers are unverified. `PlatformStrategy.md` is historical context. |

### 1.10 Early findings (status tracked in §4.2)

These were found during the initial scan. Their verified status now lives in the §4.2
register:

| Item | Now tracked as |
|---|---|
| 1 | I-23 |
| 2 | §4.5 constants |
| 3 | I-12 |
| 4 | I-13 |
| 5 | I-24 |
| 6 | I-25 |
| 7 | resolved (§2.6) |
| 8 | §5.2.3 |
| 9 | I-25 |

1. **swift-log is an unused dependency.** Code uses OSLog only. Subsystem strings are also
   inconsistent: `"com.mosaicKit"` in most files, but `"com.mosaickit"` (lowercase k) in
   `PreviewVideoGenerator.swift` and `PreviewConfiguration.swift`. This matters when filtering
   logs in Console. *(Fixed in S-1, #38: swift-log removed, one subsystem.)*
2. **Mosaic output-dimension limit.** `MetalMosaicGenerator` rejects `config.width > 16_384`
   inside generation (not in `validate()`) and videos shorter than 5 s, both as
   `MosaicError.invalidVideo`.
   [[F:Sources/Processing/MetalMosaicGenerator.swift#456-462#594f7cc0]]
3. **Preview skip-if-exists never matches in default naming mode.** With `fullPathInName ==
   false` and no `filenameTemplate`, `PreviewConfiguration.generateFilename` embeds a
   run-time timestamp (`yyyy-MM-dd_HH-mm-ss`). As a result, `overwrite == false` never finds an
   existing file, and each run writes a new preview. *(Fixed in F-3, I-12: the default name no
   longer has the timestamp; it is an opt-in `{time}` token. Reversed on purpose in 2.0.6: the default name is `<name>_preview_<timestamp>` like mosaics. Since 2.3.0, `.skip` finds an earlier `<name>_preview_*` by pattern again, I-67.)*
   [[F:Sources/Models/PreviewConfiguration.swift#740-774#e1cee1c6]]
4. **Preview max-resolution default mismatch.** `_exportMaxResolutionRaw` defaults to `"1080p"`
   (the declaration, the decoder fallback, and the `init(…maxResolution:)` fallback all agree).
   Comments in two initializers say "defaults to 4K", and the README says 4K. *(Fixed in S-5:
   one `defaultExportMaxResolutionRaw` constant, the comment and README corrected, I-13.)*
5. **`MosaicConfiguration` decoding is strict.** `gifMode`, `gifSize`, `animatedFormat`,
   `gifFps`, `overwrite`, and the other fields use `decode`, not `decodeIfPresent`. Only
   `createOutputSubdirectory` and the two templates are tolerant. Configs persisted before those
   fields existed will fail to decode. *(Fixed in S-5: every key added after 1.0 falls back to
   a default; pinned 1.0.0 and 1.3.2 payloads decode, I-24.)*
6. **`generateallcombinations` ignores most of the caller's config.** It builds fresh HEIF
   configs (quality 0.4, default layout, metadata on, accurate timestamps) and does not use
   the caller's `outputdirectory`, overlay, or templates. *(Deprecated in S-6; removed in 2.0.)*
7. *(Resolved in §2.6: guarded by `NSRecursiveLock`; OK.)* **`LayoutProcessor` is a non-`Sendable` `final class` with mutable state.**
   `mosaicAspectRatio` and a 64-entry cache (guarded by `stateLock`) are shared by the
   generator actor.
8. **Several `MosaicConfiguration` initializers have conflicting animation defaults.** The main
   initializer uses `gifSize .nochange` and `.webp`. The overlay initializer without `gifMode`
   uses `.small` and `.webp`. The deprecated `forIphone:` initializer uses `.nochange` and
   `.gif`. The "density-only" initializer sets width 2000, quality 0.3, and **turns off** the
   movie-color background.
9. **Dead code in `MetalMosaicGenerator`.** `extractFramesWithVideoToolbox`,
   `calculateExtractionTimes`, and `calculateAspectRatio` are private and never called.
   Extraction really goes through `ThumbnailProcessor.processedFramesStream`. *(Removed in S-1,
   #38.)*

### 1.11 Phase 1 wrap-up

**Decisions / findings**
- MosaicKit is a single-backend (Metal) Apple-platform library with two independent product
  lines, **Mosaic** (F3–F7) and **Preview** (F8–F9). They are joined by shared input (F1–F2),
  orchestration (F10–F11), and output/validation infrastructure (F12–F13).
- Source code is the only fully reliable reference. `MosaicKit-DeepDive.md` and parts of
  `CLAUDE.md`/`AGENTS.md` are stale.

**Open questions** (carried into the State Block)
- How exactly does `MetalImageProcessor.generateMosaicStream` bound GPU submissions, and how does
  it use `MosaicFrameSource` versus `ThumbnailProcessor.processedFramesStream`?
- Details of the `LayoutProcessor` formulas (thumbnail count vs. density vs. width) and the cache
  key contents.
- How the preview composition handles speed-up (`playbackSpeed`), audio, and orientation, and how
  the three export paths commit output (do they all use `OutputTransaction`?).
- `FFmpegEncoder` process lifecycle: termination, diagnostics, and temp cleanup.
- What the tests actually cover and which ones are skipped in CI (`MOSAICKIT_SUITE_MODE=none`).

**Next steps (Phase 2):** read `MetalImageProcessor.swift`, `ThumbnailProcessor.swift` (stream +
header), `LayoutProcessor.swift`, the rest of `PreviewVideoGenerator.swift` (compose/export),
`FFmpegEncoder.swift`, `PreviewGeneratorCoordinator.swift`, `VideoMetadataExtractor.swift`, the
error files, and the DocC `Architecture.md`/`PerformanceGuide.md`. Then produce component maps,
sequence diagrams, and the concurrency/cancellation model.

---

## Part 2 — System Architecture

> Phase 2 goal: map every major component, how data moves through it, where each piece of code
> runs (actor / main actor / global executor), how cancellation and errors propagate, and the
> cross-cutting concerns. Feature IDs (F1–F13) are defined in §1.6.

### 2.1 Architectural style in one paragraph

MosaicKit is a **layered, actor-based media-processing library**:

- **Configuration** lives in immutable-by-value `Codable`/`Sendable` structs (`MosaicConfiguration`,
  `PreviewConfiguration`, `VideoInput`, …).
- **Public engines are actors.** `MetalMosaicGenerator` and `PreviewVideoGenerator` own per-job
  bookkeeping (tracked tasks, progress handlers, cancellation tokens).
- **The heavy lifting is delegated to non-actor helpers.** These are either stateless static
  namespaces (`PreviewGenerationLogic`, `FFmpegEncoder`, `OverlayProcessor`,
  `AnimatedGifGenerator`) or `Sendable` classes (`ThumbnailProcessor`, `MetalImageProcessor`,
  `LayoutProcessor` with an internal lock).
- **Coordinator actors sit on top.** `MosaicGeneratorCoordinator`, `PreviewGeneratorCoordinator`,
  add batching, admission control, and lifecycle (`GenerationJobController` was removed in 2.0).

There is **no persistence layer, no network I/O, and no database**. The only external side
effects are:

- reading video files;
- writing output files (through staging and an atomic commit);
- spawning an `ffmpeg` process (macOS, opt-in);
- creating temp files (ffmpeg passthrough).

> **Note on the "database schema" requirement of the brief:** there is no database. The
> equivalent "schema" is the Codable model graph. It is diagrammed in Part 5 (Phase 5).

### 2.2 Component map

```mermaid
graph TB
  subgraph API["Public API"]
    SCAN["discoverVideos / scanVideos"]
    SRC["VideoSource → VideoInput"]
    CFG["MosaicConfiguration / PreviewConfiguration"]
  end
  subgraph ORCH["Orchestration (actors)"]
    MCO["MosaicGeneratorCoordinator&lt;G&gt;"]
    PCO["PreviewGeneratorCoordinator"]
  end
  subgraph ENG["Engines"]
    MMG["MetalMosaicGenerator (actor)"]
    PVG["PreviewVideoGenerator (actor)"]
    PGL["PreviewGenerationLogic (static)"]
  end
  subgraph PROC["Processing helpers"]
    LAY["LayoutProcessor"]
    THP["ThumbnailProcessor"]
    MIP["MetalImageProcessor"]
    OVP["OverlayProcessor"]
    AGG["AnimatedGifGenerator"]
    FFE["FFmpegEncoder (macOS)"]
    OTX["OutputTransaction"]
    ALM["AppLifecycleMonitor"]
  end
  SCAN --> SRC
  MCO --> MMG
  PCO --> PVG --> PGL
  PCO --> ALM
  MMG --> LAY & THP & MIP & OVP & AGG & OTX
  PGL --> FFE & OTX
  AGG --> OTX
  FFE --> OTX
```

Full version with more edges: `codebase-analysis-docs/assets/component-map.mmd`.

#### Component catalog

| Component | Kind / isolation | Owned mutable state | Talks to |
|---|---|---|---|
| `MetalMosaicGenerator` | `actor` | `generationTasks[videoID][attemptID]`, `imageGenerationTasks`, `progressHandlers[videoID]` + revision UUIDs, perf counters | `LayoutProcessor`, `ThumbnailProcessor(config: .default)`, `MetalImageProcessor`, `OverlayProcessor`, `AnimatedGifGenerator`, `OutputTransaction` |
| `MosaicGeneratorCoordinator<Generator>` | generic `actor` | `attemptTasks[attemptID]`, `attemptImageTasks[attemptID]`, `attemptSources[attemptID] = videoID`, `progressHandlers[attemptID]` (per attempt since S-3, I-15), `batchEpoch`, `concurrencyLimit` | one shared `Generator` instance |
| `PreviewVideoGenerator` | `actor` | `progressHandlers[videoID]`, `cancellationTokens[attemptID] = (sourceID, token)` | `PreviewGenerationLogic` |
| `PreviewGenerationLogic` | `struct` of static funcs; `generate` is nonisolated, `generateComposition` is **`@MainActor`** | none | AVFoundation, `SJSAssetExportSession`, `FFmpegEncoder`, `OutputTransaction` |
| `PreviewGeneratorCoordinator` | `actor` | `activeTasks[attemptID]`, `activeCompositionTasks[attemptID]`, `taskSources[attemptID] = videoID`, `batchEpoch`, `concurrencyLimit` | one `PreviewVideoGenerator`, `AppLifecycleMonitor.shared` |
| `SourceRouter` (2.0) | internal `enum` (static); verdicts in a `Mutex` | verdict per source and contents (≤ 1024) | `ContainerSniffer`, `ffprobe`/`ffmpeg` (`FFmpegRunner`), `FFmpegCache`, `RemuxJobs` (`actor`) |
| `LayoutProcessor` | `public final class` (not `Sendable`); `NSRecursiveLock` guards `calculateLayout` and the aspect-ratio property | `storedAspectRatio`, `layoutCache` (≤ 64 entries) | `NSScreen` / `UIScreen` through `AutoScreen` (for `.auto`, `AutoScreen.swift`) |
| `ThumbnailProcessor` | `final class: Sendable` (immutable) | none (config snapshot, `decodeQualityScale` clamped 1…4) | `AVAssetImageGenerator`, CoreText/CoreGraphics |
| `MetalImageProcessor` | `final class: @unchecked Sendable` | `MTLDevice`, one `MTLCommandQueue`, 4 pipelines, `CVMetalTextureCache`, `CIContext`, metrics `Mutex` | Metal, CoreImage |
| `OverlayProcessor` | `enum` (static) | none | CoreGraphics |
| `AnimatedGifGenerator` | `struct` (static `save`) | none | ImageIO, `MosaicKitWebPSupport` |
| `FFmpegEncoder` | `enum` (static); `encode`/`exportPassthrough` are **`@MainActor`**, `runFFmpeg` nonisolated | none | `Process`, `AVAssetExportSession` |
| `OutputTransaction` | internal `struct` | staging URL (and, for a share, a hidden URL in the destination) | Darwin `renamex_np` / `link` / `rename` / `fopen("wx")`, `NSFileCoordinator`, `FileHandle` copy; `OutputStrategy` picks per destination (2.5.0) |
| `OutputStrategy`, `VolumeCapabilities`, `NoClobberMethod`, `OutputStaging` | internal `enum`s / `struct` (2.5.0) | probe cache per folder (60 s) and the registry of live staging files, both in a `Mutex` | `URLResourceValues` (`volumeIsLocal`, `volumeSupportsExclusiveRenaming`, `volumeSupportsHardLinks`, `isUbiquitousItem`) |
| `OutputMaintenance`, `OutputPreflight`, `OutputFileMetadata` + applier, `OutputLocation` (2.5.0) | public `enum` / `struct`s and internal helpers | none (`OutputLocationAccess` holds a security-scoped grant for a run) | `proc_listpidspath` (macOS), `URLResourceValues` capacity keys, ImageIO XMP, `AVMetadataItem`, `URL` bookmarks |
| `OutputPathResolver`, `ExistingOutputResolver` | internal `enum`s (stateless, 2.3.0) | none | `OutputPathResolver`: token substitution, folder/file name rules. `ExistingOutputResolver`: `stat` and a directory listing for `ExistingOutputPolicy`; used by `plannedEntry` (both configs), the thumbnail export and `OutputPlan` |
| `OutputNaming` | public `enum` (2.3.0) | none | `isGeneratedOutput`; `DefaultName` (internal parser of `_mosaic_`/`_preview_` names, and since 2.4.0 the animation's `_<size>_<fps>fps_` form) |
| `OutputNamingContext` | internal `struct` (2.4.0) | the video, the run date, the source root, the batch rank | `CryptoKit` (SHA-256 for `{sourceId}`); one definition of the source tokens for mosaic, animation and preview |
| `OutputManifest`, `OutputManifestStore`, `MosaicKitInfo` | public `struct` / `enum`s (2.4.0) | none | `OutputManifestStore` reads and writes `<output>.mosaickit.json` (the write goes through `OutputTransaction`); `.skipIfUnchanged` asks it |
| `AppLifecycleMonitor` | `actor`, singleton `shared` | `isInBackground`, waiter continuations | `NotificationCenter` (UIKit/AppKit) |
| `VideoMetadataExtractor` | internal `actor` | none | `AVURLAsset`, `FileManager` |
| ~~`MosaicFrameSource` / `MosaicImageDecoder`~~ | removed | — | **Removed in S-1 (#38).** The reverted 1.7.0 pull-based source (§2.6); it had no callers. |

### 2.3 Mosaic data flow (F3–F7)

```mermaid
sequenceDiagram
  participant App
  participant Gen as MetalMosaicGenerator
  participant Thumb as ThumbnailProcessor
  participant GPU as MetalImageProcessor
  participant FS as OutputTransaction
  App->>Gen: generate(for:config:)
  Gen->>Gen: validate · skip-if-exists · layout
  Gen->>Thumb: processedFramesStream(layout)
  Thumb-->>GPU: (index, labeled CGImage) stream
  GPU->>GPU: 20-frame cmd buffers · barrier · mesh under tiles · readback
  GPU-->>Gen: CGImage
  Gen->>Gen: Color DNA · watermark
  Gen->>FS: encode → staging → commit
  Gen-->>App: URL
```

Full sequence including the coordinator: `codebase-analysis-docs/assets/mosaic-sequence.mmd`.

#### Stage-by-stage table

The stage body is `MetalMosaicGenerator.generate`
[[F:Sources/Processing/MetalMosaicGenerator.swift#150-338#594f7cc0]]. Since S-2, stages 2–5 run in
`planMosaic`, stages 6–12 in `composeMosaic` and stage 14 in `exportAnimation`
[[F:Sources/Processing/MetalMosaicGenerator.swift#420-1030#594f7cc0]]. `generateMosaicImage` calls
the same `planMosaic` + `composeMosaic`, so both entry points compose the same image.

| # | Stage | Code | Runs on | Key facts |
|---|---|---|---|---|
| 0 | Validate | `MosaicConfiguration.validate()` [[F:Sources/Models/ConfigurationValidation.swift#17-101#ca1fb793]] | caller → actor | Checks geometry, quality, fps, colors, `reduceSourceReads` vs `useAccurateTimestamps` (I-33), the fixedGrid rules (G-1), whether WebP is registered, and the scene options (`minimumShotDuration` 0.1…10 s; scenes with an animated export are rejected). 2.4.0 adds the naming rules (I-74, I-76, I-78): `fullPathInName` with `mirrorSourceTree`, `animationLoopCount` outside 0…65535, `outputFolderLayout == .template` without a template, and `.skipIfUnchanged` without `writeManifest` are all `invalidConfiguration`. 2.5.0 adds `minimumFreeSpace` and `staleStagingMaxAge` (negative or non-finite are `invalidConfiguration`). The rules that depend on the configuration alone are also published as `MosaicConfiguration.constraints` (I-77). Since 2.5.0 `generate` resolves `outputLocation` first (`resolvingOutputLocation()`, I-82) and calls the name-only `validateOutputPaths(for:)`; the public `validateOutputLocation(for:)` also runs the writable/space preflight. |
| 1 | Existing output (`ExistingOutputPolicy`) | inside `generate`: `config.plannedEntry(for:date:removeStale:)` | off the generator actor (`@concurrent`) | The same code `planOutputs(for:)` runs, with one `referenceDate` for the check and the save. `.skip` returns the existing (or an earlier run's) file with `disposition == .skipped`; `.fail` throws `fileExists` before decoding; `.overwrite` and `.uniqueSuffix` go on. With `.withMosaic`, a missing animation is backfilled. `.skipIfUnchanged` (2.4.0, I-78) skips only when the manifest beside the file names the same source and `configId`; otherwise it replaces the file where it is. **Preflight (2.5.0, I-80):** right after this decision, for the outputs that will be written (not a `.willSkip` one), `preflightOffActor` checks that the folder is writable and has `minimumFreeSpace` (`@concurrent`, off the generator actor); it throws `outputNotWritable` / `insufficientDiskSpace` before any decoding. |
| 2 | Duration / AR | inside `generate` | generator actor | Uses `video.duration` if known, else loads it. Rejects `< 5 s`, `width > 16 384`, and non-finite dimensions. Aspect ratio = `video.width / video.height`, which are display dimensions since F-1 (`preferredTransform` is applied in the extractor). |
| 3 | Thumbnail count | `LayoutProcessor.calculateThumbnailCount` [[F:Sources/Processing/LayoutProcessor.swift#237-281#a3735427]] | generator actor | `count = clamp((width/200 + 10·ln(duration)) × density.factor, 4, 800)`. For `.auto` it returns `autoTargetCount` (I-52); the generator does not call it, but calls that function and `planAutoGrid` in `makeLayout`. `.fixedGrid` returns exactly `rows × columns`, before the short-video rule (G-2). |
| 4 | Layout | `LayoutProcessor.calculateLayout` [[F:Sources/Processing/LayoutProcessor.swift#57-210#a3735427]] | generator actor (under `NSRecursiveLock`) | Cache key: `aspectRatio-originalAR-count-width-density-layoutType`. `.auto` is never cached; the generator does not call `calculateLayout` for it, but `planAutoGrid` with the pinned screen, the exact header and strip height and the frame budget (`autoCellBudget`) (I-50, I-52). For `.classic` and `.custom` it also holds the spacing (and `.custom` the overlay height). For `.fixedGrid` the key gains `-grid=<R>x<C>-<fit>-<tol>-<fill>-sp=<spacing>-rh=<reservedHeight>`; for `.uneven`, `-rh=<reservedHeight>`. Invalid input returns an **empty** layout, which later throws "Empty mosaic layout" (a grid is planned first by `makeLayout`, so it throws its own typed error instead). The deprecated `.iphone` (the switch's `default`) forces width 1200, 1 column, max height 8000. |
| 5 | Aspect normalization | `planMosaic`: `adjustedConfig.updateAspectRatio(AspectRatio.findNearest(to: layout.mosaicSize))` | generator actor | The config passed down may carry a **different** `layout.aspectRatio` than the caller set. Path/filename generation still uses the caller's original `config`. |
| 6 | Header | `prepareMetadataHeader` → `createMetadataHeader` | generator actor, drawn in stage 9 or 10 | Only when `includeMetadata`. Height (`metadataHeaderHeight`) is added on top of the layout height (`.auto` and the fixed-aspect grids subtract it from the canvas beforehand and size the header from `W/20`); the drawing is deferred so its text color can follow the background. |
| 7 | Frame extraction | `ThumbnailProcessor.processedFramesStream` [[F:Sources/Processing/ThumbnailProcessor.swift#282-374#24c8c815]] | producer `Task` on the global executor | Native and remuxed sources (`.ffmpeg`-route sources are decoded by `FFmpegFrames`, one pass per tile size, always at exact times; §F2). One `AVAssetImageGenerator` with the batched `images(for:)` API. `maximumSize` = largest cell × `decodeQualityScale` (1). Exception (U-3): when the largest cell is more than 2.05× the smallest (`.uneven`), `extractionGroups` splits the indices by tile size and each group gets its own generator sized to its tile; groups decode in parallel (one feeder each, 8-frame labeling window each), each in time order. Labels are `HH:MM:SS`; `.auto` with `useAccurateTimestamps` adds tenths (`subsecondLabels`, I-52). Tolerance ±1 s, 0 when `useAccurateTimestamps`, unbounded (nearest keyframe) when `reduceSourceReads` (I-33). Sampling (`.fixedGrid`, and `.auto` unless `forIphone` replaces it: uniform over 5–95 %; every other layout): first 20 % of frames in the first 33 % of the 5–95 % window, 60 % in the middle, 20 % in the last third [[F:Sources/Processing/ThumbnailProcessor.swift#574-619#24c8c815]]. With scenes on, `FrameSamplingPolicy.explicit([Double])` carries the `ShotPlanner` times instead (used only when the count equals the cell count). Any `.failure` throws: mosaics are strict (**no placeholder frames**). |
| 8 | Labeling + color sampling | same | child tasks, **≤ 8 in flight** | Each frame is labeled (`addTimestampToImage`). If Color DNA is on, `OverlayProcessor.averageColor` goes into `FrameColorCollector`. Results are yielded **out of order**; the index travels with each frame. |
| 9 | Background | `paintBackground`, `MosaicPalette` | `renderMosaic`, after the last tile | `composeMosaic` samples (24 × 14 pixels) the unlabeled tiles taken at 25–75 % of the duration, or all tiles if none is there. The pixels are clustered in CIELAB (k-means, deterministic); groups with L* < 15 or > 90 are dropped unless the dark (or light) ones together cover more than half, or the mid tones cover under 10 %; the 5 largest colors are used as found. A 3 × 3 mesh is computed at 256 × 256, upscaled by `scaleTexture`, the header composited on it, then the tile canvas. No colors gives gray 0.1. With `useMovieColorsForBg == false` the canvas is filled with `backgroundColor` first and nothing is sampled. |
| 10 | Compositing | `renderMosaic` (behind `generateMosaicStream`), `processBatch`, `renderFrame` | nonisolated async | One setup command buffer (canvas fill: transparent with movie colors; otherwise `backgroundColor` + header), awaited. Frames are then rendered in **20-frame command buffers**, committed without waiting. Each frame: `createTexture(from: CGImage)`, `scaleTexture` if the size differs, `compositeTexture`, optional `addBorder`. The shadow path draws a CPU `CGContext` shadow and composites that. Duplicate or out-of-range indices throw. **All** positions must be filled, or it throws "Missing mosaic frames". |
| 11 | GPU sync + readback | `synchronizeGPU` @L930, `createCGImage(from:)` | nonisolated | An empty barrier command buffer is committed last and awaited. GPU errors from completion handlers are collected in `CommandBufferErrorState` and rethrown as `MetalProcessorError.commandBufferExecutionFailed`. |
| 12 | Have the macOS stall retry wait until the app is active again, as iOS waits for foreground, and document background exporting for apps. Done: mechanism reproduced (background scheduling, background QoS cap; #46), CI attributed to the runner VM (known issue there, #47) | I-26 | A stalled export fails after 120 s and retries while still throttled | S |
| 13 | Encode + commit | `saveMosaic` [[F:Sources/Processing/MetalMosaicGenerator.swift#1139-1168#594f7cc0]] | generator actor (synchronous CPU) | Output path = the one the output plan resolved before decoding (`plannedEntry`, which calls `OutputPathResolver`; 2.3.0), published through `OutputTransaction` under the config's `ExistingOutputPolicy`. Encodes through `ImageFileWriter.write` (shared with thumbnail export): `CGImageDestination` (HEIF embeds a thumbnail, `HasAlpha = false`), or the injected WebP encoder, into the staging file (with `fileMetadata.embedSourceInfo`, plus the XMP and TIFF stamp, 2.5.0, I-81). Then `OutputTransaction.commitAsync()` (2.5.0: a network share or an opted-in iCloud publication runs off the actor), then the scene sidecar (`SceneSidecarStore.record`, `@concurrent`) and `finishOutput` (`@concurrent`: source dates and Finder tags on the published file). The manifest (`writeManifest`, 2.4.0, I-78) is written by `generate` after the mosaic and the animation are published, not inside `saveMosaic` (`recordManifest`; a failure is logged and swallowed). |
| 14 | Animation | `exportAnimation` (`extractFramesForGif` + `AnimatedGifGenerator.save`), shared by the `.gifOnly`, `.withMosaic` and skip-if-exists backfill sites | generator actor → global | This is a **second, full decode pass** with a separate generator (`ThumbnailProcessor.forEachFrame`, shared with the public thumbnail extraction): `.large` caps at 1280×720, `.small` at 960×540. Any failed frame throws. `frameDelay = 1 / gifFps`. 2.4.0: passes `loopCount: config.animationLoopCount` to the writer (I-76); the file name comes from `resolvedAnimation` (default `<name>_<gifSize>_<fps>fps_<timestamp>.<ext>`). |

**Progress reported to handlers** (`MosaicGenerationProgress.progress`):

| Status | Progress value |
|---|---|
| `.countingThumbnails` | 0 |
| `.computingLayout` | 0 |
| `.creatingMosaic` | `0.02 + 0.88 × s`, where `s = (p − 0.15) / 0.85` clamped to 0…1 and p comes from the GPU: 0.15, 0.25, 0.25–0.95 per batch, 0.95, 1.0. So 0.02 → 0.9, monotonic (I-28) |
| `.savingMosaic` | 0.9, then 0.999 |

- The coordinator adds `.queued`/`.inProgress` at 0 and `.completed` at 1.0.
- `.extractingThumbnails` is declared but **never emitted**. There is no progress signal during
  decoding; the first frames arrive before `.creatingMosaic` leaves 0.02.

### 2.4 Preview data flow (F8–F9)

```mermaid
sequenceDiagram
  participant App
  participant PVG as PreviewVideoGenerator
  participant PGL as PreviewGenerationLogic
  participant EXP as Exporter
  participant FS as OutputTransaction
  App->>PVG: generate(for:config:)
  PVG->>PVG: validate · skip-if-exists · token
  PVG->>PGL: generate(cancellationCheck)
  PGL->>PGL: validateVideo · params · timestamps
  PGL->>PGL: compose segments (+audio, speed) · videoComposition
  PGL->>EXP: export to staging (+watchdog)
  EXP-->>FS: commit
  PGL-->>App: URL
```

Full sequence including the coordinator retry: `codebase-analysis-docs/assets/preview-sequence.mmd`.

#### Stage-by-stage table

The body is `PreviewGenerationLogic.generate`
[[F:Sources/Processing/Preview/PreviewVideoGenerator.swift#330-494#ec30c787]].

| # | Stage | Code | Key facts |
|---|---|---|---|
| 0 | Validate + existing output | `PreviewVideoGenerator.generate` | `PreviewConfiguration.validate()`, then `plannedEntry` decides skip, fail, overwrite or suffix like the mosaic generator (2.3.0, I-67). With the default (timestamped) name, `.skip` finds an earlier `<name>_preview_*` of the same video by pattern, whatever its duration or format (the name carries no settings); a `filenameTemplate` with `{duration}` etc. tells previews apart (see §1.10 item 3). 2.4.0: `.skipIfUnchanged` compares the manifest (I-78); after a successful export `generate` writes the manifest when `writeManifest` is on. 2.5.0: `generate` first resolves `outputLocation` / `ffmpegTempLocation` (I-82) and, once the skip decision says the preview is written, runs `preflightOffActor` (writable folder, `minimumFreeSpace` or the 500 MiB floor, I-80); after the export `finishOutput` sets dates and Finder tags unless the file was skipped. |
| 1 | Keep-alive | `ProcessInfo.beginActivity([.userInitiated, .idleSystemSleepDisabled, .automaticTerminationDisabled])` | **macOS only**. Held for the whole generation. |
| 2 | Asset + validation | `validateVideo` | `SourceRouter.prepare` first: an `.ffmpeg`-route source has its extracts encoded and joined before composing (§F8). `AVURLAsset` with precise timing. Requires ≥ 1 video track and `duration ≥ extractDuration × extractCount`, otherwise throws `PreviewError.insufficientVideoDuration`. |
| 3 | Parameters | `PreviewConfiguration.extractCount(forVideoDuration:)` / `calculateExtractParameters` | `count = base(density) + k·ln(duration)`, with k = 8 if duration > 30 min, else 4. Base counts: XXL 4, XL 8, L 12, **M 16**, S 24, XS 32, XXS 48; custom = 16 × factor. `extractDuration = targetDuration / count`. If `minimumExtractDuration` is set and not met, playback speeds up (capped by `maximumPlaybackSpeed`). |
| 4 | Timestamps | `calculateExtractTimestamps` | Same 20/60/20 weighting over 5–95 % as mosaics. Starts are clamped so each extract fits. Near-duplicates (< 10 ms apart) are removed, so the actual count can be **lower** than planned. |
| 5 | ffmpeg preflight | `FFmpegEncoder.validate(binaryPath:)` | Resolves symlinks, then checks the file exists and is executable. Runs **before** composition. |
| 6 | Compose | `composeVideoSegments` [[F:Sources/Processing/Preview/PreviewVideoGenerator.swift#901-1084#ec30c787]] | One composition video track (source `preferredTransform` copied) plus an optional audio track. For each segment: insert video, then audio, then `composition.scaleTimeRange` if speed ≠ 1. Segments are validated. Audio mix uses `.timeDomain` pitch correction only when speed ≠ 1. Overlay cues (first ≤ 1 s of each extract) are collected. |
| 7 | Video composition | `buildVideoComposition` [[F:Sources/Processing/Preview/PreviewVideoGenerator.swift#1109-1201#ec30c787]] | Target size = the preset's forced size (native) or the ffmpeg `maxResolution`; otherwise the `exportMaxResolution` cap, swapped for portrait. Only downscales. Returns **`nil`** when no scaling and no overlays are needed, so no render pass happens. Always uses the legacy `AVMutableVideoComposition` path on purpose (the code comment explains that the new Configuration API drops the scale transform). |
| 8a | Export `.native` | `exportWithNativeSession` [[F:Sources/Processing/Preview/PreviewVideoGenerator.swift#1713-1931#ec30c787]] — **`@MainActor`** | `AVAssetExportSession(preset: effectiveExportPreset)`, `allowsParallelizedExport` (macOS), `shouldOptimizeForNetworkUse`. Progress comes from `states(updateInterval: 5)`. The export itself runs in `Task.detached(priority: .userInitiated)`. |
| 8b | Export `.sjs` | `exportWithSJSSession` [[F:Sources/Processing/Preview/PreviewVideoGenerator.swift#1474-1664#ec30c787]] | `SJSAssetExportSession.ExportSession`. The codec comes from the `SjSExportPreset` or, when it is `nil`, from `PreviewQualityTier(quality:)` (`videoSettings(for:presetname:renderSize:)`); the audio bitrate is a fixed 128 kbps. The render size is capped by `exportMaxResolution`. Runs as a **stored** detached task so it can be cancelled (SJS has no `cancelExport`). |
| 8c | Export `.ffmpeg` | `FFmpegEncoder.encode` (`@MainActor`) → `exportPassthrough` → `runFFmpeg` | Temp dir: `ffmpegTempFolder`, or `$TMPDIR/MosaicKitFFmpeg/<UUID>/` (auto-deleted). Needs `minimumFreeSpace` (default **500 MiB**, `0` = off) free on the temp volume; since 2.5.0 a shortfall is `PreviewError.insufficientDiskSpace`, not `invalidConfiguration`. Stage 1 exports a `.mov` (Passthrough preset, or **HighestQuality when an audio mix exists**; the `videoComposition` is intentionally not applied). Stage 2 runs `Process` with the arguments from `FFmpegEncodingOptions.buildArguments` (no shell). Progress is parsed from `time=` in stderr; the last 8 KB of stderr is kept for errors. |
| 9 | Commit | `OutputTransaction.commitAsync(isCancelled:)` (all three exporters) | 2.5.0: the strategy decides. `.localAtomic`: staging file next to the final file (same volume, so the rename is atomic). `.remoteStaged` / `.coordinated` (the latter only with `coordinatedPublication`, 2.5.1, I-83; `OutputTransaction` gets `allowCoordinated: config.coordinatedPublication`): the export writes into `MosaicKitStaging`, and the copy or the file-coordinated publication runs off the main actor; the token's `cancellationCheck` stops a copy between 4 MiB chunks. |

**Stall/cancel watchdogs** (these are the cause of `PreviewError.exportStalled`). Since S-4 the
native, SJS and passthrough exports share `ExportWatchdog`: a `DispatchSourceTimer` on its own
serial queue (not a `Task`, so a saturated cooperative pool cannot delay it, I-16), plus one
outcome mapper, `failure(error:outputURL:…)`, checked in the order stall → cancellation (the
caller's check or a `CancellationError`) → export error → missing output file.

| Exporter | Poll interval | Stall timeout | Action taken |
|---|---|---|---|
| native / SJS | 0.5 s (`ExportWatchdog`) | 120 s (macOS) / 60 s (iOS) without progress change | `cancelExport()` / `exportTask.cancel()` |
| ffmpeg passthrough | 0.5 s (`ExportWatchdog`) | 120 s (macOS only) | `cancelExport()` |
| ffmpeg process | 0.5 s (own `DispatchSourceTimer`, #34) | 120 s without progress, or **3600 s** total | `SIGTERM`, then `SIGKILL` after 2 s if still running |

Progress is still recorded from `Task`s (`exportSession.states`, SJS `progressStream`). A false
stall would need the cooperative pool starved for the whole stall budget, not seconds.

**Progress mapping:**

| Status | Range |
|---|---|
| `.analyzing` | 0–0.05 |
| `.composing` | 0.05–0.10 |
| `.encoding` | 0.10–1.0 (ffmpeg: passthrough 0.10–0.30, transcode 0.30–1.0) |

- Native maps `.pending`/`.waiting` to `.queued` at 0.
- `PreviewProgressDelivery` serializes callbacks and drops anything that arrives after a
  terminal status.

**Composition-only path** (`generateComposition`, `@MainActor`) differs from file export in
three ways:

- stages 5 and 8 are skipped;
- overlay cues are **never** included (Core Animation tools don't work with live
  `AVPlayerItem`);
- `customTargetSize` is `nil`, so only the `exportMaxResolution` cap (default "1080p") applies.

It returns an `AVPlayerItem` with `videoComposition` and `audioMix` attached.

### 2.5 Orchestration layer (F10–F11)

| Aspect | `MosaicGeneratorCoordinator` | `PreviewGeneratorCoordinator` |
|---|---|---|
| Admission | Sliding window over `withThrowingTaskGroup` in one private `runBatch`, shared by both batch entry points (S-3): add until `active ≥ limit`, then `group.next()` | Same pattern, in its own `runBatch` (S-3) |
| Auto limit (`concurrencyLimit == 0`) | `min(max(2, activeCores/2), max(2, RAM_GB / (width·density.factor/2000)))`, computed **once per batch** (for `.auto`, `width` is `autoScreen.pixelWidth`, I-50) | `min(max(2, cores−1), max(2, RAM_GB/0.5), 2)`, so **≤ 2**, re-read on every loop iteration |
| Mid-batch limit change | Applied only if a non-zero explicit limit was set | Always re-read |
| Task priority | single: `.userInitiated`; batch child: `.medium` | batch file: `.medium`; batch composition: `.utility`; single: inherits |
| Tracking key | **attempt UUID** plus `attemptSources` (since S-3, I-15). The public `activeTasks` is a read-only view keyed by video ID | **attempt UUID** plus `taskSources` (safe) |
| Batch cancel | `batchEpoch += 1`. The loop checks it before each dequeue and after each result; children re-check before starting. | Same |
| Retry | none | `executeWithBackgroundRetry`: up to **3 attempts**, 1 s sleep, only for `exportStalled` or `AVFoundationErrorDomain −11847` (operation interrupted) [[F:Sources/Processing/Preview/PreviewGeneratorCoordinator.swift#474-534#d7fc050d]] |
| Foreground gate | none | `AppLifecycleMonitor.waitUntilForeground()` before each attempt. It is **compiled only for non-macOS** (`#if !os(macOS)`) and only when `enableAppLifecycleMonitor`. |
| File-URL batch | `generateMosaicsForFiles` builds `VideoInput(url:)` lazily inside each child (a non-throwing init; metadata may be missing) | — |

- Batches run in input order (`prioritizedVideos = videos`). The unused `prioritizeVideos`
  helper was removed in S-1 (#38).
- Batch results come back in **completion order**, not input order.

### 2.6 Concurrency & isolation model

**Rule of thumb:** actors hold bookkeeping, helpers do the work. Three facts matter most when you
change code:

1. **Mosaic generation body runs on the `MetalMosaicGenerator` actor.**
   - The tracked `Task<URL, Error> { … }` is created inside an actor method, so it inherits
     actor isolation. You can see this in the code: it calls actor methods such as
     `trackPerformance` without `await`.
   - Therefore these synchronous CPU steps run *on the actor* and serialize across all
     concurrent generations that share one generator (the coordinator shares one):
     - layout;
     - metadata header rendering;
     - Color DNA and watermark;
     - **`saveMosaic` encoding**, which includes a full-size HEIF/JPEG `CGImageDestinationFinalize`.
   - Frame decoding and GPU compositing run off-actor (the `ThumbnailProcessor` producer task;
     `MetalImageProcessor` is nonisolated async), so different jobs overlap only in those phases.
   - *Impact:* raising the coordinator's `concurrencyLimit` gives less than linear speedup.
     To be measured in Phase 4.
2. **All generations that share a `MetalMosaicGenerator` share one `MTLCommandQueue`.**
   - `synchronizeGPU` commits a barrier and waits for **every** earlier command buffer on that
     queue, including buffers from other concurrent videos. Jobs are coupled at the GPU level.
3. **Parts of the preview pipeline hop to the main actor.**
   - `generateComposition`, `exportWithNativeSession`, `FFmpegEncoder.encode`, and
     `exportPassthrough` are `@MainActor`. The actual export runs in detached tasks and the main
     actor mostly just awaits.
   - **A host that blocks the main thread**, for example a CLI tool waiting on a semaphore
     instead of using `async main`, **will deadlock `.native`/`.ffmpeg` exports and
     compositions**.

**Isolation summary:**

| Code | Executes on |
|---|---|
| `MetalMosaicGenerator.generate` body, `saveMosaic`, header/DNA/watermark | `MetalMosaicGenerator` actor |
| `ThumbnailProcessor.processedFramesStream` producer + labeling children | global concurrent executor |
| ffmpeg fallback runs (`FFmpegRunner`, remux jobs) | no thread blocked: continuations resumed by `Process.terminationHandler` |
| `MetalImageProcessor.generateMosaicStream` | global (nonisolated async); GPU completion handlers on Metal threads |
| `PreviewGenerationLogic.generate`, compose, SJS export | global (nonisolated static async) |
| native export, ffmpeg orchestration, `generateComposition` | **main actor** (the heavy parts are detached `.userInitiated`) |
| `runFFmpeg` wait | no thread: a continuation resumed by `Process.terminationHandler` (installed before `run()`; `waitUntilExit` could hang, I-27) |
| ffmpeg stderr parsing | Foundation's `readabilityHandler` queue; state behind a `Mutex`; the handler detaches itself at EOF |
| `AppLifecycleMonitor` notifications | `NotificationCenter` → `Task` → actor |

**Thread-safety of non-actor shared objects:**

| Object | Mechanism | Assessment |
|---|---|---|
| `LayoutProcessor` | `NSRecursiveLock` around `calculateLayout` and the aspect-ratio property | OK. `calculateThumbnailCount` is not locked and is pure. `.auto` reads `NSScreen`/`UIScreen` through `AutoScreen.largest()`, reached from `calculateLayout` and `MosaicConfiguration.autoScreen` (the generator's screen pinning, `layoutToken`, the coordinator limit). Doing that off the main thread is a UIKit/AppKit API-contract concern. |
| `MetalImageProcessor` | Metal objects are thread-safe; metrics use a `Mutex` | `nonisolated(unsafe) static let bitrateFormatter` is shared mutable state (ByteCountFormatter is thread-safe in practice). |
| Stream producer | `nonisolated(unsafe)` wrappers for `AVAsset`/`AVAssetImageGenerator` | Relies on single-producer use. |
| SJS/native export | `nonisolated(unsafe)` for the session, composition, and audio mix | Documented as safe because they are configured before transfer. |

**Backpressure:**

- Mosaic frames go through `AsyncThrowingStream.makeStream()` with the **default unbounded
  buffer**. Only labeling concurrency is bounded (8).
- If decoding outpaces GPU submission, decoded frames can queue up in memory. In practice the
  GPU side commits without waiting, so it is rarely the bottleneck.
- **History (maintainer input, 2026-09-25):**
  - 1.7.0 shipped a pull-based, bounded frame source (`MosaicFrameSource`).
  - It was **reverted** because mosaic generation became **30–45 % slower** than with the
    batched implementation, which was not acceptable.
  - The revert is PR #29, "Restore batched AVAssetImageGenerator extraction", together with
    PR #28, "Restore pipelined Metal mosaic batches".
- `MosaicFrameSource` had no callers after the revert and was removed in S-1 (#38).
- The README's "New in 1.7.0" note ("frame extraction uses a pull-based bounded stream")
  describes the 1.7.0 release, not the current code. There is no changelog entry for the
  revert yet.
- **Constraint for future work:** memory bounding must not cost throughput. Before
  reintroducing backpressure, benchmark against the batched path. Cheaper options:
  - bound the `AsyncThrowingStream` buffer with `.bufferingOldest(n)`. **This is not
    acceptable as-is, because it drops frames**, and strict mode would then fail.
  - Better: throttle the producer. The producer could await a semaphore-like credit that the
    GPU side releases per batch, so decoding stays batched and never runs more than
    N frames ahead.

### 2.7 Cancellation model

```mermaid
graph LR
  A[Caller Task cancelled] -->|withTaskCancellationHandler| B[Tracked Task]
  C[cancel for: / cancelAll] --> B
  C2[cancelAllGenerations] -->|batchEpoch++| D[batch loop throws CancellationError]
  B -->|mosaic| E[checkCancellation: stream · GPU loop · commit]
  B -->|preview| F[CancellationToken.cancel]
  F --> G[watchdog: cancelExport / task.cancel / SIGTERM→SIGKILL]
  E --> H[OutputTransaction.discard]
  G --> H
```

(`codebase-analysis-docs/assets/cancellation-model.mmd`)

- **Mosaic:**
  - Checkpoints: `Task.checkCancellation()` at task start, per streamed frame, per GPU batch loop
    iteration, before readback, and in `OutputTransaction.commit()`.
  - Stream termination cancels both the producer task and the AVFoundation generator
    (`ImageGeneratorCancellation`).
  - Cancellation surfaces as `CancellationError`. The coordinator also treats
    `MetalProcessorError.cancelled` and `VideoError.cancelled` as cancellation.
- **Preview:**
  - Uses a token plus a poll. `cancellationCheck` closures are checked between phases, per
    composed segment, and by the watchdogs.
  - Cancellation surfaces as `PreviewError.cancelled`.
  - `PreviewVideoGenerator.cancel(for:)` cancels **every attempt** for that source ID.
- **Partial output:** every exporter writes only to a staging file, and `defer
  transaction.discard()` removes it on any exit. A cancelled or failed job therefore never leaves
  partially *encoded* data at the final path, and never deletes a pre-existing valid output. The
  exception is the zero-byte claim of the non-`overwrite` policies described in §2.9 (a race
  window; since 2.3.0 it is removed if `rename` fails, and an empty file counts as absent).

### 2.8 Error model

| Layer | Error type | Notes |
|---|---|---|
| Input/config | `MosaicError.invalidVideo`, `.invalidConfiguration`; `PreviewError.invalidConfiguration`; `MosaicKitWebPError.encoderNotRegistered`; `DecodingError` (density) | Thrown before any heavy work |
| Mosaic processing | `MosaicError.processingFailed(String)` (missing or duplicate frames, empty layout, empty encoder output, publish errno), `.saveFailed(URL, NSError)`, `.fileExists(URL)` (exclusive create lost a race, or `ExistingOutputPolicy.fail` found the file before decoding), `.outputCollision(URL, firstSource:)` (two videos of one coordinator batch claim one file, 2.3.0) | Many messages are free-form strings |
| GPU | `MetalProcessorError.*`, including `commandBufferExecutionFailed(context:underlying:)` | **Does not conform to `LocalizedError`**, so the user-visible text is generic |
| Preview | `PreviewError` (see §5.5; `outputNotWritable` and `insufficientDiskSpace` added in 2.5.0), wrapping AVFoundation `NSError`s in `encodingFailed` / `compositionFailed` | `exportStalled` drives the retry logic |
| Unused | `LibraryError` (and most `VideoError` cases) | Declared and tested for descriptions, but **never thrown** anywhere in `Sources/`; `VideoError.unsupportedCodec` is thrown by inspection since F-6 |

### 2.9 Cross-cutting concerns

**Logging & observability**

- OSLog `Logger(subsystem:category:)` everywhere.
  - Subsystem `com.mosaicKit` everywhere (unified in S-1, #38; the preview files used
    `com.mosaickit` before).
  - Categories: `metal-mosaic-generator`, `metal-processor`, `thumbnail-processor`,
    `layout-processing`, `mosaic-coordinator`, `gif-generator`, `FFmpegEncoder`,
    `PreviewVideoGenerator`, `PreviewGenerationLogic`, `PreviewGeneratorCoordinator`,
    `PreviewConfiguration`.
- `OSSignposter` intervals wrap almost **every** method on the mosaic side (even trivial ones
  like `borderColor` and `renderRect`). This is useful in Instruments but adds overhead per frame.
- `getPerformanceMetrics()` returns `[String: Any]`: generator timings plus `metal_*` keys from
  the processor. The preview coordinator returns counts and hardware info. The value is not
  `Sendable`, so it cannot cross actors as a value.

**File system, sandboxing, security**

- *Security-scoped URLs:* input sites (discovery, inspection, thumbnails) bracket
  `startAccessingSecurityScopedResource()` directly with `defer`. Output sites go through
  `SecurityScopedAccess.begin(for:)` (`Sources/Processing/SecurityScopedAccess.swift`), which walks up to the
  nearest existing ancestor, because the call returns `false` for a directory or file that doesn't exist yet
  (I-31). `OutputTransaction` holds the grant from `init` until `discard()`, so directory creation, encoder
  writes and publication run inside it.
- *Output folders as bookmarks (2.5.0, I-82):* a plain `URL` in a saved configuration loses its sandbox grant when the
  app quits. `OutputLocation { url, bookmarkData }` (`MosaicConfiguration.outputLocation`,
  `PreviewConfiguration.outputLocation` and `.ffmpegTempLocation`) keeps it. `effectiveOutputDirectory` and
  `effectiveFFmpegTempFolder` are the one place that picks the location over the plain property. Every entry point
  (`generate`, the coordinator batch methods, `planOutputs`, `validateOutputLocation`) calls
  `resolvingOutputLocation()` / `resolvingOutputLocations()`, which follows the bookmark (a renamed or moved folder,
  stale data renewed), starts access through `OutputLocationAccess` and returns `OutputGrants` that the caller
  stops in a `defer`. `.withSecurityScope` is used on macOS only. The manifest strips the bookmark data
  (`strippingBookmarks()`). The grant itself is not covered by tests (they are not sandboxed).
- *Space and writability (2.5.0, I-80):* `OutputPreflight` runs after a generator knows it will write (so `.skip`
  over a read-only folder of finished outputs still works), in `validateOutputLocation(for:)` and in `planOutputs`.
- *Output publication (2.5.0 rewrite; the manifest and the scene sidecar are written the same way):* `OutputTransaction` [[F:Sources/Processing/OutputTransaction.swift#1-374#843838a2]].
  - **A strategy per destination** (`OutputStrategy`, I-4, decision D6): chosen once, in `OutputTransaction.init`,
    after the folder exists, from `URLResourceValues` (`volumeIsLocal`, `isUbiquitousItem`) and the path
    (`Library/Mobile Documents`, `Library/CloudStorage`): a non-local volume gives `.remoteStaged`, anything else
    `.localAtomic`. **An iCloud or File Provider folder gives `.coordinated` only when the caller asks**
    (`coordinatedPublication`, default `false`, 2.5.1, I-83): `OutputStrategy.choose(_:allowCoordinated:)` returns
    `.localAtomic` for it otherwise (even when `volumeIsLocal` is `false`), and with the option iCloud wins over
    "remote". Every config-driven producer passes `config.coordinatedPublication` to the `OutputTransaction` init
    (mosaic, animation through `AnimatedGifGenerator.save`/`saveAsync`, the three preview exporters, and the manifest
    and scene sidecar writers). **Thumbnail export has no configuration, so it always publishes locally.** The probe is
    cached per folder for 60 s.
  - Staging name: `.mosaickit-<UUID>.<ext>`. In the destination folder for `.localAtomic`; in
    `<temporary directory>/MosaicKitStaging` for the other two, so encoders never seek and rewrite over the network or
    inside a synced folder. `stagingURL` is where every producer writes.
  - Commit rejects empty files and returns the URL it published. `commit()` is synchronous (the right call for one
    `rename`); `commitAsync()` runs the share and (opted-in) iCloud work off the caller's actor (`@concurrent`) and is what the
    mosaic, animation (`AnimatedGifGenerator.saveAsync`), the three preview exporters and thumbnail export use.
    `commitAsync(isCancelled:)` also polls a caller's cancellation closure between the copy chunks (the preview
    generator passes its `CancellationToken` check, because `cancel(for:)` does not cancel the task); a stop throws
    `CancellationError` and removes the partial copy. The manifest (`OutputManifestStore.record`) and the scene
    sidecar (`SceneSidecarStore.record`) are written through the transaction with the synchronous `commit()`, but
    both functions are `@concurrent async`, so a slow share never blocks the generator actor. The same holds for
    the preflight (`preflightOffActor`) and for `finishOutput` (dates and Finder tags).
  - `Publication` has three modes, chosen from `ExistingOutputPolicy`: `.replace` (`.overwrite`, and since 2.4.0
    `.skipIfUnchanged`): `rename(2)`, which atomically replaces. `.exclusive` (`.skip`, `.fail`) and `.uniqueSuffix`:
    **`.localAtomic` and the rename of `.remoteStaged` claim the name with `NoClobberMethod`**: `renamex_np(RENAME_EXCL)`
    (atomic, no empty file) when the volume supports exclusive renaming, else `link(2)` then unlink of the staging
    name, else the `fopen("wx")` claim of 2.3.0 (create the final name empty, rename over it, unlink the claim if the
    rename fails). A runtime `ENOTSUP`/`EINVAL` (and `EPERM`/`EXDEV` for `link`) moves down the list whatever the
    volume reported, because `link(2)` returns `ENOTSUP` on SMB. A taken name is `MosaicError.fileExists` (a lost race:
    the early check already looked); `.uniqueSuffix` retries with a `_N` suffix (at most 10 000 attempts, `splitSuffix`
    continues a plan's `name_2` at `name_3`, I-72).
  - `.remoteStaged`: the finished file is copied in 4 MiB chunks (`FileHandle`, a cancellation check per chunk, a
    final `synchronize()`) to a hidden `.mosaickit-` name in the destination folder, then renamed by the same
    methods. The partial copy is removed when the copy or the rename fails.
  - `.coordinated` (opt-in, I-83): published inside `NSFileCoordinator(.forReplacing)`: `.replace` uses `replaceItemAt` (or
    `moveItem` when nothing is there); the other modes check and `moveItem` inside the coordination, so **no-overwrite
    is check-then-move there, not an atomic no-clobber**.
  - **Remaining non-atomic spot:** with the claim fallback an empty file is visible at the final path until the
    rename. Since 2.3.0 `ExistingOutputResolver.fileState` counts a zero-byte file as absent (the generators remove it
    before publishing when it is at least 5 s old, so a concurrent run's claim survives).
  - Hidden staging files left by a crash are swept by `OutputMaintenance` (I-79): the three coordinator batch
    methods do it before they start; see F12.
  - Tests force a strategy or a volume report with the `@TaskLocal`s `OutputStrategy.forced` and
    `forcedCapabilities`; no test touches a real share or iCloud folder (Q14). The opt-in is tested with
    `OutputTransaction(finalURL:allowCoordinated:)` under a forced iCloud report (`coordinatedIsOptIn`).
- *Process execution:* `.ffmpeg` runs whatever binary `ffmpegBinaryPath` points to. **Treat that
  path as trusted configuration.** Arguments are passed as an array (no shell), so there is no
  argument injection through filenames.
- *No network access; no credentials; no user data leaves the device.*
- *Temp data:* `.remoteStaged` and (opted-in) `.coordinated` outputs are encoded in `MosaicKitStaging` under the temporary
  directory before they are copied (the preflight checks that volume too). The ffmpeg passthrough `.mov` can be as large as the preview at source bitrate.
  It is removed in `defer`; the auto-created UUID dir is removed too, but a user-supplied
  `ffmpegTempFolder` is kept.

**Caching & resource reuse**

- Layout cache: 64 entries, cleared **wholesale** when full, skipped for `.auto`.
- Per-`MetalMosaicGenerator`: one Metal device, queue, pipelines (built at `init`; loaded from
  `default.metallib`, else `makeDefaultLibrary`, else compiled from `MetalShaders.metal`
  source), `CVMetalTextureCache`, `CIContext`.
  → **Create generators once and reuse them.** Each `init` recompiles pipelines.
- No frame, thumbnail, or metadata caching across calls. `VideoInput` is the only metadata
  carrier, so pass inspected inputs around rather than URLs.

**Lifecycle / background execution**

- *macOS:* the preview uses a `ProcessInfo` activity, and watchdog stall timeouts are doubled to
  120 s. The foreground gate is never used.
- *iOS:* the coordinator (not the generator) waits for foreground before each attempt and
  retries stalled exports. Direct `PreviewVideoGenerator` users get neither.
- The DocC `BackgroundProcessing.md` article documents wrapping calls in
  `BGContinuedProcessingTask` and disabling the monitor there.
- Mosaic generation has no lifecycle handling at all.

**Platform abstraction**

- `#if canImport(AppKit)` / `UIKit` for fonts, colors, screens, and `NSImage`/`UIImage` (WebP).
- `#if os(macOS)` for ffmpeg, `allowsParallelizedExport`, the activity token, and stall timeouts.
- Linux and other platforms are not supported (Metal, AVFoundation).

**Configuration validation** (one place per model, called at the top of each engine entry point).
`validate()` is **not** called by the coordinators themselves; it relies on the engine doing it.

### 2.10 Third-party integration boundaries

| Dependency | Boundary / adapter | What would break if replaced |
|---|---|---|
| SJSAssetExportSession | `exportWithSJSSession`, **plus public model types**: `SjSExportPreset.SJSCodec → VideoOutputSettings.Codec`, and `import SJSAssetExportSession` in `VideoFormat.swift`, `PreviewConfiguration.swift`, `PreviewExportDescription.swift` | Public API surface. Replacing it is a breaking change. |
| libwebp | isolated behind the `MosaicKitWebPEncoding` protocol in a separate product | Nothing in core |
| swift-log | none | Removed from `Package.swift` in S-1 (#38) |
| ffmpeg / ffprobe binaries | `FFmpegEncoder` + `FFmpegEncodingOptions.buildArguments`; `Processing/FFmpeg/` (fallback, 2.0) | The argument set assumes ffmpeg supports `libx264`/`libx265`/VideoToolbox encoders and `-tag:v hvc1`. To verify in Phase 3. |

### 2.11 Build, test & CI architecture

- **Build:**
  - SwiftPM, Swift 6 language mode (tools 6.2). Metal shaders are processed as a resource
    (`.process("Shaders")`), and `Bundle.module` locates `default.metallib`.
  - The test target embeds `embeddedAsset/test_video.mp4` (87 s, 8-bit H.264 High, 720p, video-only).
- **Tests:**
  - Swift Testing, 32 files. `CombinationTests` and `PreviewCombinationTests` are `.serialized`.
  - Suites that need a media folder read `MOSAICKIT_SUITE_MODE` (`single` | `folder` | `none`;
    unrecognized values → `single`, missing → `none`) and skip in `none`.
  - Every external input (video files, media folder, playlist, output folder, ffmpeg binary) is
    read through `Tests/MosaicKitTests/TestEnvironment.swift`: `MOSAICKIT_LOCALVIDEO1…4`,
    `MOSAICKIT_LOCALFOLDER`, `MOSAICKIT_LOCALPLAYLIST`, `MOSAICKIT_OUTPUTFOLDER`,
    `MOSAICKIT_FFMPEG_PATH`. Tests hard-code no path and an unset input skips the test; a new
    input goes into that helper and its table (also in `CLAUDE.md`), not into a literal path.
  - `BenchmarkTests` (plan P-1, #39) is an opt-in throughput benchmark, enabled only by
    `MOSAICKIT_BENCHMARK=1` plus `MOSAICKIT_LOCALFOLDER=/path/to/videos`. It is the before/after gate for pipeline changes
    (§4.3).
- **CI (`.github/workflows/swift.yml`):**
  - Triggers: push to `main`/`claude/**`, and PRs to `main`. Docs-only changes skip the
    workflow (`paths-ignore`: `**/*.md`, `codebase-analysis-docs/**`, `tasks/**`, `LICENSE`, #52);
    a docs-only PR therefore shows no macOS or iOS check.
  - *macOS job:* `swift build --build-tests` + `swift test --skip-build`, currently green.
  - *iOS Simulator job:* `xcodebuild build-for-testing` / `test-without-building` on the
    `MosaicKit-Package` scheme, with `TEST_RUNNER_MOSAICKIT_SUITE_MODE=none` (**PR #33,
    merged**). It had been red because `-scheme MosaicKit` has no test action; #33 also fixed an
    iOS-unavailable API in `CombinationTests` and re-encoded the 10-bit fixture to 8-bit (I-22).
    The job is **green**.
  - *Runtime (PR #36, merged):* the 108-run "create all versions" animated matrix is skipped when
    `MOSAICKIT_SUITE_MODE=none` and replaced by a millisecond format × fps frame-delay test.
    Test runs dropped from 156 s to 41 s (macOS) and from 961 s to 253 s (iOS Simulator).
  - *Nightly animated tests:* the six end-to-end tests in `AnimatedGifGeneratorTests` took 273 s of
    the 343 s iOS test run (one software HEIC encode alone took 172 s). They are gated by
    `MOSAICKIT_SKIP_ANIMATED`: the iOS job sets it to `1` on push and pull_request, and the
    `schedule` (03:17 UTC) and `workflow_dispatch` triggers of the same workflow leave it empty, so
    they run every night on `main` and on demand (`gh workflow run Swift --ref <branch>`). The
    macOS job still runs them (seconds). The HEIC integration test now uses density `.xxl`.
    The two diagnostic steps (simulator list, `xcodebuild -list`) were removed. The nightly and manual runs use their own concurrency group (`swift-<ref>-extended`), so a push to `main` can't cancel them.
  - Plus `claude-code-review.yml` (PR review bot; since PR #35 it runs only when code paths
    change) and `claude.yml` (@claude mentions).

### 2.12 Phase 2 wrap-up

**Decisions / findings (new in Phase 2)**

1. The mosaic engine's synchronous CPU phases (header, overlays, **encoding**) are serialized on
   the generator actor. Concurrency helps decoding and the GPU only.
2. Several `@MainActor` hops in the preview export path mean hosts must keep the main actor
   serviced.
3. The live frame path uses an unbounded `AsyncThrowingStream`. This is **deliberate**: the
   bounded `MosaicFrameSource` from 1.7.0 was reverted because it cost 30–45 % throughput
   (maintainer). It is now dead code. The README's 1.7.0 note describes the reverted design.
4. Mosaic frame extraction is strict (any failed frame fails the job). There is no best-effort
   mode, despite `spec.md` asking for an explicit policy.
5. `VideoFormat.exportPreset(quality:)` [[F:Sources/Models/VideoFormat.swift#422-433#acaec0af]]
   uses **exact floating-point equality**:
   - quality values other than {1.0, 0.9, 0.8, 0.7, 0.5, 0.4} fall through to
     **Passthrough**, so 0.6 or 0.75 silently produce a passthrough export;
   - the `0.7` branch is duplicated, so `AVAssetExportPresetMediumQuality` is unreachable.
   *(Fixed in F-8b, I-5: the mapping uses ranges and MediumQuality is the 0.55 step.)*

   Combined with overlays or speed-changes, Passthrough may ignore the video composition or
   audio mix. `validate()` rejects overlays only when Passthrough is chosen *explicitly*.
   *(Scope, verified in Phase 5: this mapping runs only when `exportPresetName == nil`. The
   `init` default is `AVAssetExportPresetHEVC1920x1080`, so it affects decoded configs that lack
   the key, or an explicit `nil`.)*
6. `MosaicGeneratorCoordinator` tracks tasks and handlers by `video.id`, so concurrent jobs for
   the same input can clobber each other's cancellation and progress. The preview coordinator
   was fixed to use attempt IDs; the mosaic one was not. *(Fixed in S-3: per-attempt keys,
   I-15.)*
7. `LibraryError` and most `VideoError` cases are dead (`VideoError.unsupportedCodec` is live since F-6). `MetalProcessorError` lacks `LocalizedError`.
8. `prioritizeVideos` is dead. `GenerationJobState.pausing` and `.retryScheduled` are never
   entered. *(The job types were removed in 2.0.)*
9. iOS CI is red on `main` because of the scheme name (not code).
10. **Suspected: rotated sources get the wrong aspect ratio.**
    - `VideoMetadataExtractor` records `naturalSize` without applying `preferredTransform`, so a
      portrait phone video (stored 1920×1080 with a 90° transform) gets `width 1920 / height 1080`.
    - `AVAssetImageGenerator` *does* apply the transform (`appliesPreferredTrackTransform = true`),
      so the frames arrive portrait while the layout cells are landscape. `scaleTexture` then
      stretches them to fit.
    - *Confirmed in Phase 4 from API semantics → I-1 (High).*
11. **`OutputTransaction` with `overwrite == false` is not fully atomic.**
    - There is a zero-byte placeholder window during which other generations' skip-if-exists
      checks treat the output as done.
    - The placeholder is leaked if the final `rename` fails (§2.9).
    - *(Corrected in 2.3.0, I-4: a zero-byte file counts as absent, and the placeholder is removed
      if the `rename` fails. The window itself remains.)*

**Answered open questions:** Q1 (GPU batching/errors), Q2 (live path = `processedFramesStream`,
strict), Q4 (compose; all exporters use `OutputTransaction`), Q5 (ffmpeg lifecycle), Q6 (retry =
stall or −11847; foreground gate iOS-only), Q8 (DocC `Architecture.md` is accurate apart from
showing the array-based `generateMosaic(from:)` instead of the streaming path;
`PreviewExporting.md` matches the stall timeouts). *(Corrected in S-6: `Architecture.md` now
shows the streaming path.)*

**Open questions carried forward**

- Q3′: per-layout algorithm details (custom/dynamic/classic/auto internals), for Phase 3 (F4).
- Q7: test coverage map by feature, for Phase 3.
- Q9: `FFmpegEncodingOptions.buildArguments` and `from(quality:format:)` mapping, for Phase 3 (F9).
- Q10: header rendering (`createMetadataHeader`) sizing rules and `MetadataField` rendering, for
  Phase 3 (F5).
- Q11: measure actor serialization impact (item 1), for Phase 4.

**Next steps (Phase 3):** feature-by-feature deep dives F1–F13 using the stage tables above as the
backbone. Read `LayoutProcessor` algorithms, `ThumbnailProcessor` header/label rendering,
`OverlayProcessor`, `FFmpegEncodingOptions`, `PreviewExportDescription`, `VideoFormat` presets,
`MosaicConfiguration`/`PreviewConfiguration` templating, and the test suites per feature.


## Part 3 — Feature-by-Feature Analysis

> Every feature below follows the same template: **Purpose** (the business need) → **Entry
> points** → **How it works** → **Interactions** → **Edge cases & hidden dependencies** →
> **Tests**. Stage numbers such as "M7" refer to the mosaic stage table in §2.3; "P6" refers to
> the preview stage table in §2.4.

### F1 — Video discovery

- **Purpose:** turn a folder into a work list (e.g. "generate sheets for my whole library")
  without the host app writing its own file-walking code.
- **Entry points** (`Sources/VideoInputScanner.swift`):

  | API | Throws? | Loads metadata? | Notes |
  |---|---|---|---|
  | `scanVideos(in:recursive:)` | no | yes, via the non-throwing `VideoInput(url:)` | Legacy. Swallows enumeration errors (returns `[]`). Stops early on cancellation and returns a partial list. |
  | `discoverVideoSources(in:recursive:)` | yes | no | Returns `[VideoSource]`. Cheap, and suitable for persisted queues. |
  | `discoverVideos(in:recursive:metadataConcurrency:)` | yes | yes, via `VideoSource.inspect()` | At most `metadataConcurrency` inspections run at once (1…64, default 2). **The first failing file fails the whole call.** |
  | `discoverVideosReportingFailures(in:recursive:metadataConcurrency:)` (F-8c, I-17) | yes (folder, concurrency, cancellation) | yes, same engine | Returns a `VideoDiscoveryReport`: `videos` plus `failures` (`VideoDiscoveryFailure(url, error)`), both in filename order. A file that can't be inspected no longer aborts the scan. |

- **2.4.0 (I-74):** `scanVideos`, `discoverVideos` and `discoverVideosReportingFailures` record the scanned folder as each `VideoInput.sourceRoot`, which `{relativeDir}` and `mirrorSourceTree` read. `discoverVideoSources` returns `VideoSource` values, which have none.
- **How it works:** `collectVideoURLs` does the following.
  1. Requires the URL to be a directory.
  2. Recursive mode uses an enumerator with `.skipsHiddenFiles` and
     `.skipsPackageDescendants`, and captures the first enumeration error.
  3. Keeps regular files with one of 15 extensions: mp4 mov m4v avi mkv wmv flv webm 3gp ts
     m2ts mts mxf f4v asf. While `FFmpegFallback` is enabled (2.0), also mpg mpeg vob ogv divx rm
     rmvb dv.
  4. Sorts with Finder-like `localizedStandardCompare` on the filename, using the full path as
     a tie-break.
  5. Wraps the root in security-scoped access. `discoverVideos` and
     `discoverVideosReportingFailures` hold it for the enumeration *and* the inspections (one
     private `discoverAndInspect`, then `inspect` with a sliding window of tasks).
- **Edge cases:**
  - The extension list includes containers AVFoundation often **cannot** decode (mkv, webm,
    avi, wmv, flv, asf). They are discovered but then fail at inspection. With
    `discoverVideos`, a single unreadable `.mkv` aborts the whole scan (use
    `discoverVideosReportingFailures` to collect those files as failures instead, F-8c).
    `scanVideos` keeps them as metadata-less `VideoInput`s, which later fail in generation.
    With the opt-in `FFmpegFallback` (macOS, §F2) these containers can be read.
  - Symlinks are neither followed nor rejected explicitly.
- **Tests:** `InputValidationRegressionTests` → "Discovery is throwing, filters files and
  observes cancellation"; `VideoDiscoveryReportTests` (failures listed in filename order, strict
  discovery still throws, empty and clean folders, concurrency and cancellation still throw).

### F2 — Video input & inspection

- **Purpose:** load the facts that drive sizing, labels, and headers (duration, dimensions, fps,
  codec, bitrate, file size) **once**, validate them, and keep them serializable so apps can
  queue work.
- **Entry points:**
  - `VideoSource(url:title:)` performs no I/O. `.inspect(id:)` / `.inspect(preserving:)`
    load metadata.
  - `VideoInput(from:) async throws` is the recommended way to inspect a URL.
  - `VideoInput(url:…) async` (legacy) **never throws**. On failure it silently returns the
    supplied values, possibly with `duration == nil`.
  - `VideoInput(canonicalID:…)` performs no I/O. `withID(_:)` clones an input with a new ID.
  - `VideoInput.validate()` checks the loaded values.
- **How it works:** `VideoMetadataExtractor.extractMetadataValues(from:)`:
  - loads `.tracks` and `.duration`, requires a video track and a finite positive duration;
  - reads the first video track's `naturalSize`, `nominalFrameRate`, and format description
    (FourCC → "H.264", "HEVC (H.265)", "ProRes 422", …);
  - computes bitrate as `fileSize × 8 / duration`;
  - reads file size from `FileManager`, or for an `http(s)` source from a one-byte range
    request (`Content-Range` total; best effort, `nil` on failure; I-30).
  Values the caller already supplied win over loaded ones (`inspect(preserving:)`).
- **Remote sources (I-30):** every source `AVURLAsset` is built by `RemoteVideoSupport.nativeAsset`,
  reached through `SourceRouter.prepare` (2.0; `makeAsset` is its wrapper for AVFoundation-only
  readers). A
  non-file URL whose path has no known video extension (`mp4 m4v mov qt 3gp 3g2 mts m2ts ts
  m3u8`), such as a download link served as `application/octet-stream`, gets
  `AVURLAssetOverrideMIMETypeKey: "video/mp4"`; without it AVFoundation fails with "Cannot
  Open". Output names use `VideoInput.outputBaseName` (F12), and generation requires a local
  output directory (`validateOutputLocation(for:)`, F13). Tests: `RemoteVideoSourceTests` (no
  network).
- **Container sniffing (I-38):** a source (remote *or local*) without a known extension is
  identified from its first 1 KB by `ContainerSniffer` (one `bytes=0-1023` request, or a file
  read; successful reads cached per URL, at most 1024 entries): `0x47` at every 188-byte (TS) or 192-byte
  offset-4 (M2TS) packet start → `video/mp2t`; an ISO box type at offset 4 (`ftyp`, `moov`,
  `mdat`, …) → `video/mp4`; otherwise remote → `video/mp4` (I-30 default), local → no override.
  `sourceContainer(for:)` is `async` for this; a source with a known extension is never
  read. The override is also set on range-loader assets (`reduceSourceReads`): AVFoundation picks
  an extensionless URL's parser before it asks the loader's content type. On macOS AVFoundation's
  TS demuxer reads H.264 (8- and 10-bit) and MPEG-2 video; HEVC and AV1 in TS give no tracks and
  "Cannot Open", MPEG-4 Part 2 gives no video track (measured 2026-11-25, macOS 27.2). On iOS
  (Simulator, CI) no standalone TS opens, even H.264 with a `.ts` extension ("Cannot Open"
  -11828); the decode tests are macOS-only. For a TS
  source (sniffed or `.ts`/`.m2ts`/`.mts`) those failures become
  `VideoError.unsupportedCodec(url, RemoteVideoSupport.unreadableTransportStreamDescription)` (text per platform),
  thrown by `VideoMetadataExtractor` and, for a caller-supplied `VideoInput`, by
  `MetalMosaicGenerator.planMosaic` (which loads the video tracks of TS sources only); only
  AVFoundation media errors (`isUnreadableMediaError`) are mapped, cancellation and network
  errors keep their own. Reading
  such codecs takes the opt-in ffmpeg fallback below. Tests:
  `TransportStreamSourceTests`, `ReduceSourceReadsTests.loaderReadsTransportStream`; fixtures
  `test_stream.ts` (H.264) and `hevc_stream.ts` (HEVC), 6 s 320×180.
- **FFmpeg fallback (2.0, I-38, macOS, opt-in `FFmpegFallback`, `Processing/FFmpeg/`):** replaces
  1.19's `TransportStreamRemuxer`. Process-wide, because `VideoInput(from:)` has no configuration:
  `enable(ffmpegBinaryPath:ffprobeBinaryPath:cacheDirectory:maximumCacheBytes:)` (`ffprobe`
  defaults to the one next to `ffmpeg`; throws on iOS/Catalyst), `disable()`, `clearCache()`,
  `isEnabled`, `route(for:)`. Off, nothing changes
  [[F:Sources/Processing/FFmpeg/FFmpegFallback.swift#8-125#1a9521b0]].
  - **Routing** (`SourceRouter`, every source, not only TS; `.m3u8` is never probed): if
    AVFoundation decodes it → `.native` (MP4/MOV family: `isDecodable`; anything else: one frame
    is decoded). Otherwise `ffprobe`: codec in h264, hevc, mpeg4, mpeg2video, prores, av1 →
    `.remuxed`, else `.ffmpeg`. If neither can read it → `.native`, so AVFoundation's error
    surfaces (not cached; neither is a remote source whose probe failed for a network reason).
    Verdicts are cached per URL + size + mtime
    [[F:Sources/Processing/FFmpeg/SourceRouter.swift#28-196#83759d32]]. `route(for:)` writes nothing,
    so its `.remuxed` answer is a prediction. The routing probe
    always uses AVFoundation's own loader (`reduceReads: false`), so with the fallback on, a
    remote non-MP4/MOV source is probed that way even under `reduceSourceReads`.
  - **`.remuxed`:** `ffmpeg -c copy` into a cached MP4: `hvc1` tag first (AVFoundation decodes
    HEVC in MP4 only with it; `hev1` gives "Cannot Open", measured 2026-11-25), then without, then
    video only. Only an ffmpeg error exit is retried; a stall or time-out fails at once. Free space
    is checked against the source size + 500 MB; failures are `VideoError.processingFailed(url, …)`. AAC, AC-3, E-AC-3 and ALAC audio is copied, other audio re-encoded to AAC. If ffmpeg refuses every
    attempt or no copy decodes, the source falls back to `.ffmpeg`
    [[F:Sources/Processing/FFmpeg/SourceRouter.swift#198-383#83759d32]]. A remote source is downloaded
    in full, once.
  - **`.ffmpeg`:** `RemoteVideoSupport.makeAsset` throws `VideoError.unsupportedCodec`; callers
    that handle the route use `SourceRouter.prepare`. Frames come from `FFmpegFrames` (one `-ss`
    input per time, 10 per process, 4 processes; strict, deinterlaced, square pixels). Preview
    extracts are encoded by `FFmpegExtracts` (§F8). An avi/divx/flv/mpg/mpeg/vob file whose seek
    near the end takes > 1 s longer than at the start is first copied to Matroska.
    Thumbnail extraction (`allowCopies: false`) never copies a source on either
    route: it uses an existing cached copy or seeks in the source. `reduceSourceReads` and `useAccurateTimestamps` don't apply: frames are at exact times. HDR is
    not tone-mapped.
  - **Inspection** never remuxes: for non-native routes `VideoMetadataExtractor` returns
    `ffprobe`'s values for the original file.
  - **Cache** (`FFmpegCache`, default `<temp>/MosaicKitFFmpegCache`, 20 GiB): names are 16 hex
    digits of SHA-256(URL [+ size + mtime] + variant); only files with such names (and their
    `.part` files) are ever deleted. Eviction is least recently used first and counts finished
    files, reservations for files being written and stray `.part` files. Files and `.part` files
    unused for 48 hours expire, on `enable` (which only expires) and on every reservation and
    trim; trims follow a publish and the release of a file's last lease. Files being read
    (`FFmpegCache.Lease`, taken before the file is looked up or made) or written are skipped, in
    this process only. A player item and its composition keep the source asset, and so its leases,
    alive
    [[F:Sources/Processing/FFmpeg/FFmpegCache.swift#11-253#1b2e4ea9]].
    Concurrent readers share one run (`RemuxJobs`):
    cancelling one reader doesn't stop the others.
  - **Processes** (`FFmpegRunner`): stdin closed (I-32), time-limited, `SIGKILL` on cancel,
    `-protocol_whitelist` limited to what the source needs.
  - `FFmpegEncoder.runFFmpeg` (used for the copies) counts any `time=` advance as progress when
    the duration is unknown, so the 120 s stall watchdog doesn't kill a long download.
  - Output names, headers and metadata always describe the original file. Tests:
    `FFmpegFallbackTests`, `TransportStreamSourceTests`.
- **Low-data reads (I-33, opt-in `MosaicConfiguration.reduceSourceReads`):** AVFoundation's own
  HTTP loader answers every seek with an open-ended `Range: bytes=N-` request and cancels it after
  ~0.5 MB, about 3× a 1080p keyframe. With the flag on, `RemoteVideoSupport.nativeAsset(url:options:reduceReads:container:)`
  gives an `http(s)` source (not an `.m3u8`/`.m3u` playlist) a `RangeRequestLoader`
  (`AVAssetResourceLoaderDelegate` on a private `mosaickit-http(s)` scheme): 192 KB first, then
  64 KB range fetches made only while AVFoundation still waits, server size and type cached.
  - **Every loading request is capped at 1 MB**, bounded ones too: AVFoundation asks for large
    ranges and doesn't cancel all of them (a released palette asset kept one streaming toward the
    end of the file; capping only open-ended requests let it come back). A capped request is
    reopened when more is needed; frame extraction handles that (tested up to 2.9 MB 4K
    keyframes), a preview export does not.
  - **Range support is required.** The first fetch streams the response and refuses anything but
    206 before reading the body, so a server that ignores `Range` never sends the whole file;
    later fetches are buffered and still refused unless 206 (`MosaicError.processingFailed`).
  - The fetch task holds the loader weakly; the asset retains the loader (associated object).
  - The flag also snaps every frame (mosaic, animation, palette swatches) to the nearest keyframe
    (`ThumbnailProcessor.applyTimeTolerance`, `.positiveInfinity`): tiles can repeat when keyframes
    are sparser than the samples, labels show the keyframe time, and a fixed grid loses its equal
    time steps. Not in `configurationHash`; rejected with `useAccurateTimestamps`. Local files keep
    AVFoundation's loader (only snapping applies). Previews don't use it (§4.2 I-36).
  - **Measured** with a local Range-capable HTTP server that counts the body bytes it sends,
    throttled to 25 Mbit/s, optionally with 40 ms added per request (60-frame default mosaic):

    | Source | Off | On | On, +40 ms/request |
    |---|---|---|---|
    | 10 min 1080p 6 Mbit/s, 2 s GOP | 35.2 MB, 63 req, 14.5 s | 16.7 MB, ~170 req, 8.9 s | 15.4 MB, 12.7 s (off: 17.3 s) |
    | 90 s 4K 40 Mbit/s, 4 s GOP | 215 MB | 20.4 MB | — |
    | `test_video.mp4`, 8.3 s GOP | 10.3 MB | 2.0 MB | — |

    The exact keyframe bytes the 1080p mosaic needs are 10.4 MB (+0.5 MB moov), the floor an
    `AVSampleCursor`-based fetch could reach. Tests: `ReduceSourceReadsTests` (`URLProtocol`
    stub, no network).
- **Interactions:** `VideoInput` is the unit of work for F3, F8, and F10.
  - Its `id` is the key for progress handlers and cancellation in the generators and in the
    mosaic coordinator.
  - `title` feeds the header.
  - `metadata.custom` is carried through, but no built-in feature renders it. Only
    `.custom(label:value:)` header fields render custom text, and those take literal values.
- **Edge cases & hidden dependencies:**
  - Since F-1 (I-1), `width`/`height` are **display dimensions**: `naturalSize` with
    `preferredTransform` applied (absolute values), so a portrait phone video reports portrait
    width and height. Before F-1 it reported the stored, landscape size (§2.12 item 10).
  - `frameRate` is `nil` when nominal fps is 0 (VFR or odd streams).
  - `resolution`, `audioCodec`, `hasAudio`, and `fileCreationDate` are computed but **dropped**:
    `VideoInput` has no fields for them.
  - `VideoInput` equality and hashing include `id`, so two inspections of the same file are
    **not equal**.
  - Since F-6 (I-22), inspection on iOS (not Mac Catalyst) throws `VideoError.unsupportedCodec`
    for H.264 profiles the decoder rejects: High 10 (`profile_idc` 110), High 4:2:2 (122) and
    High 4:4:4 (244, 44). The profile comes from the `avcC` atom of every format
    description of the track (`VideoCodecSupport`), since a track can switch descriptions. macOS decodes these profiles, so nothing is thrown there.
    HEVC (including Main 10) is not checked. Inputs created with `VideoInput(url:…)` and
    supplied metadata skip inspection, so they are not checked either.
- **Tests:** `InputValidationRegressionTests` (cloning without I/O, inspection keeps custom
  metadata, invalid sources, cancellation).

### F3 — Mosaic generation

- **Purpose:** the core product: a single high-resolution image summarizing a whole video, used
  for browsing, cataloguing, and sharing.
- **Entry points:**
  - `MetalMosaicGenerator.generate(for:config:forIphone:) → URL`, and since 2.3.0
    `generateReportingOutcome(for:config:forIphone:) → MosaicGenerationOutcome` (`url` plus
    `disposition`: `.generated`, `.skipped`, `.overwritten`, `.renamed`); `generate` is its `.url`.
    `generateReportingOutcome` is also a `MosaicGeneratorProtocol` requirement with a default
    implementation (calls `generate`, reports `.generated`).
  - `generateMosaicImage(…) → CGImage` (in memory; no skip-if-exists, no file, no animation).
    It shares `planMosaic` + `composeMosaic` with `generate` (S-2); `MosaicCompositionPathTests`
    checks that both give a mosaic of the same size.
  - ~~`generateallcombinations(for:config:)`~~: removed in 2.0 (deprecated in S-6).
  - `cancel(for:)`, `cancelAll()`, `setProgressHandler(for:handler:)`,
    `getPerformanceMetrics()`.
  - **Thumbnail extraction (1.14):** `extractThumbnails(for:options:) → [VideoThumbnail]`,
    `extractThumbnailImages(for:options:) → [CGImage]`, `exportThumbnails(for:options:to:) →
    ThumbnailExport` (`MetalMosaicGenerator+Thumbnails.swift`). Raw, upright frames, no mosaic,
    no progress handler, no 5 s minimum. They run in `@concurrent` static helpers (off the actor,
    rules card #6) inside a task tracked in `thumbnailTaskCancellers`, so `cancel(for:)` and
    `cancelAll()` reach them. Decoding is `ThumbnailProcessor.forEachFrame` (strict, the same
    decoder as F6 animation frames); `.uniform` sampling maps to `FrameSamplingPolicy.uniform`.
    Export encodes each frame as it arrives through `ImageFileWriter` + `OutputTransaction`
    (overwrite). On failure it removes its private `temporaryDirectory/MosaicKitThumbnails/<UUID>/`
    whole, but in a caller directory (possibly shared by concurrent exports) only its own files,
    and the directory only if then empty. The decode holds security-scoped access on `video.url`
    (`VideoInput(from:)` releases its own grant). They are not
    `MosaicGeneratorProtocol` requirements, so external conformers are unaffected. Tests:
    `ThumbnailExtractionTests`. The old `ThumbnailProcessor` helpers (they needed a `MosaicLayout`
    and burned in labels) were removed in 2.0. `.ffmpeg`-route sources (§F2) are decoded by
    `FFmpegFrames`.
- **Scenes (2.1, opt-in):** `MosaicConfiguration.scenes` (`SceneOptions`, default `.off`) chooses
  *where* the cells come from; the cell count stays `layout.positions.count`. `planMosaic`
  reports `.detectingScenes`, resolves `SceneAnalysis` through a `SceneAnalysisProviding`
  (`SceneAnalyzer` on the default disk cache, or an injected provider in tests), runs the pure
  `ShotPlanner`, and hands the times to the `.explicit` sampling policy (`MosaicScenePlan`). One
  shot, no cut, or a video under 5 s gives the legacy plan (`SceneReport.outcome == .noCuts`).
  `SceneMarkOverlay` draws a divider where the shot changes between cells, a shot-number badge
  and the header line `N shots (M shown)`; `.uneven` drops the divider (`effectiveSceneMarking`).
  The detector runs on `asset.url`; a non-file or ffmpeg-converted source throws
  `sceneDetectionFailed(.unsupportedSource)`. A missing detector, a failing one, or cancellation is
  never turned into legacy sampling (cancel is `.cancelled`). Skip-if-exists runs before detection.
  Scenes with animated export are rejected by `validate()`. Names: layout token `+sc` or
  `+sc-<4hex>`; `configurationHash` includes the options only when on; `{scenes}` template token.
  With `writeSidecar` (default true) a scenes-on run writes `<output name>.scenes.json`
  (`SceneSidecar`: report, markers or per-cell shot indexes, detector identity, fingerprint) after
  the output is saved; a write failure is logged only. `SceneSidecarStore.read(forOutput:)` reads it;
  planning never does. `SceneAnalyzer.cachedAnalysis(for:)` is a cache-only lookup.
  Tests: `ShotPlannerTests`, `SceneConfigurationTests`, `MosaicSceneTests`, `SceneStatusTests`, `SceneSidecarTests`.
- **How it works:** see the stage table in §2.3 (M0–M14). Also, `forIphone: true` forces
  the deprecated `.iphone` layout (except for `.fixedGrid`, which wins: `effectiveLayoutType`, G-2; it does replace `.auto`) and smaller header fonts. `planMosaic` and the animation backfill compute the layout through one `makeLayout` helper (P2). It no longer affects background color; that is now
  controlled by `useMovieColorsForBg`, which also lets the background pick the header text color
  when `overlay.header.textColor` is `nil`.
- **Interactions:**
  - Uses F4 (layout), F5 (labels, header, overlays), F6 (animation), F7 (WebP), and F12 (paths
    + commit).
  - Is wrapped by F10 (coordinator).
  - Reads its source through `SourceRouter.prepare` (§F2): layout duration, mosaic frames,
    animation frames and palette swatches follow the source's route.
- **Edge cases & hidden dependencies:**
  - Videos shorter than **5 s** are rejected (`MosaicError.invalidVideo("video too short")`).
  - Maximum width is 16,384 px, checked inside generation. The texture size is validated
    again in `validateTextureSize`, which covers header height plus layout height.
  - `layout.mosaicSize` rarely equals `width × width/aspectRatio`. For example, custom-layout
    height is whatever fits. The generator rewrites the config's `aspectRatio` to the nearest
    preset **after** layout. That rewritten value is **not** used for paths; paths use the
    caller's config.
  - A progress handler registered with `setProgressHandler` is **released after the next
    generation for that video finishes** (revision-guarded). Handlers are one-shot per
    generation, not persistent.
  - `.gifOnly` never checks or creates the mosaic: the animation is the primary output the
    policy looks at.
  - `.withMosaic` + existing mosaic + missing animation leads to **backfill**. This path
    re-derives layout without the aspect-ratio normalization, so the frame count still matches.
- **Tests:**
  - `MosaicGeneratorCoordinatorTests`: embedded video → HEIF, WebP, header + labels.
  - `MosaicPipelineReliabilityTests`: a missing frame fails the job; animation no-overwrite.
  - `CombinationTests`: 200 combinations, serialized. **Skipped in CI** (needs local media).
  - `MosaicCancellationTests` (skipped in CI).

### F4 — Layout engine

- **Purpose:** choose *how many* frames to show and *where*, so the sheet is readable at the
  target size and matches the requested shape.
- **Entry points:** `LayoutProcessor.calculateThumbnailCount(duration:width:density:layoutType:videoAR:)`
  and `calculateLayout(originalAspectRatio:mosaicAspectRatio:thumbnailCount:mosaicWidth:density:layoutType:)`.
  Both are public, so apps can preview a layout without generating it.
- **Frame count:**
  - `.classic`: `max(4, gridTargetCount(…))`, the `.auto` formula on a `width × width/aspect` canvas (I-53), capped by the generator at `autoCellBudget`.
  - `.custom`, `.uneven` (and `.iphone`): `clamp((width/200 + 10·ln(duration)) × density.factor, 4, 800)`. So 4 is the
    floor, 800 the ceiling, and durations under 5 s return 4.
  - Example: 5120 px, 1 h video, M → (25.6 + 81.9) × 1 ≈ **107** frames. XXL gives ≈ 26; XXS
    gives ≈ 430.
- **Algorithms** (the count requested is a *target*; each algorithm returns its own actual count):

  | Type | Shape | Actual count vs. requested | Size / spacing | Notable behavior |
  |---|---|---|---|---|
  | `.custom` (default) | 3 zones of about a third each: small rows, a centered band of large rows, the same small rows (the MosaicKit 1.19 algorithm, I-53) | Of the grids holding 0.5×–2.5× the request, the closest; otherwise the request × 0.8, down to a 4-frame `.classic` grid | Large/small ratio by target AR (≥2.0 → 2.0, ≥1.6 → 1.6, ≥1.33 → 1.33, else 1.25). Chosen with 4 px padding (or the set spacing), then `fitted` scales it into `width × (width/A − header − strip)` and places the gaps | Not monotonic; no 50 px floor; canvas is exactly the mosaic aspect |
  | `.classic` | Uniform grid of source-aspect cells, full rows only | The columns and rows scoring best on `2 × aspect error + count error`; never above the frame budget | Gaps per spacing (below); width is exact; height follows the rows | `fittedClassicLayout`; 50 px cell floor (I-53) |
  | `.auto` (I-50, I-52) | A canvas **exactly the pixel size of the screen** with the most pixels (`AutoScreen.largest()`: full `NSScreen.frame`, menu bar and Dock included; `UIScreen.main.bounds` on UIKit), header and ColorDNA strip included | Target count from `autoTargetCount`: Medium thumbnail width `clamp(300 × √(width / 2500), 100, 400)` ÷ `√(factor × time)`, `time = clamp(∛(duration / 1800), 0.4, 1.6)`; past 30 min the factors move one step down (0.125…3), fully from 50 min; phones (short side < 500 pt) in points; at most 1000. `planAutoGrid` picks the grid: frames within ±10 % of the ideal width first, then at most ~35 % blank, then nearest the target, then least blank. `width` is ignored | Source-shaped frames, grid centered; `spacing` as for fixed grids | Never cached. `width` and `layout.aspectRatio` only matter without a screen (canvas = that width in that ratio, scale 1) |
  | `.iphone` (deprecated in 2.0.1; or `forIphone: true`) | 1 column, fixed width **1200 px**, max height 8000 px | `min(n, rows that fit in 8000)` | 4 px spacing | Ignores `config.width`. Still decodes and is laid out as before; not in `LayoutType.allCases`; `forIphone:` still selects it through the internal `LayoutType.phone` (I-42, D8). |
  | `.fixedGrid` (plan G-1, G-2, G-4, G-5) | Caller-chosen `rows × columns` (`LayoutConfiguration.grid`). `LayoutProcessor.planFixedGrid` (pure, never throws) returns a `FixedGridPlan`. **`.adaptCanvas` (default)**: whole-pixel slots `cw = ⌊(W − (C−1)·4)/C⌋`, frame `cw − e` wide and `round((cw − e)/s)` tall (`s` = source aspect, `e` = extra spacing inset), slot height `fh + e`; the canvas follows the grid and is `C·cw + (C−1)·4` wide (width is a maximum: trimmed to whole cells and shrunk by a binary search to fit `16384 − reservedHeight`). **`.letterbox` and `.stretch` (G-4)** keep the configured aspect: the canvas is `W × round(W/A)` including the header and the ColorDNA strip, so the cells get `round(W/A) − overlayHeight` (the exact header height from `ThumbnailProcessor.metadataHeaderHeight`, sized from `W/20`, plus the strip), narrowed first if that is over 16384. Slots are `⌊(W − (C−1)·4)/C⌋ × ⌊(H − (R−1)·4)/R⌋`, centered in the canvas. A slot within `aspectTolerance` of the source is stretched (`.stretched` note); otherwise `.stretch` fails with `aspectMismatch` and up to three suggested grids, `.letterbox` pillar/letterboxes (`.letterboxed(fill:)`) unless the fill is under `minimumFill` (`fillTooLow` + suggestions). **`.crop` (G-5)** uses the same slots with no bars: `ThumbnailProcessor.processedFramesStream(crop:)` decodes into a box that covers the frame (`AVAssetImageGenerator.maximumSize` fits *inside* its box, so the box is `fw·max(1, s/σ') × fh·max(1, σ'/s)`) and cuts each frame to the cell aspect with a centered `CGImage.cropping(to:)` (zero-copy) before the label; a cell within `aspectTolerance` is stretched instead (`MetalMosaicGenerator.frameCrop` returns `nil`). `.cropped(retained:)` note; `fillTooLow` + suggestions when too little survives. Animation frames are not cropped (they keep the source aspect) | Exactly `rows × columns` (density is ignored for the count) | 4 px gutter, plus a compensated inset for `spacing` above 4 | Row-major order. Not cached when infeasible; the cache key gains `-grid=…-sp=…-rh=…-oh=…` for grids only. `calculateLayout` with an infeasible grid returns the empty layout; the generator plans first and throws `invalidConfiguration(issue.explanation)` before any decode. Unknown source dimensions are rejected for grids. Design: [specs/SPEC_FIXED_GRID_LAYOUT.md](specs/SPEC_FIXED_GRID_LAYOUT.md). Adding the case is a source break for exhaustive `switch`es over `LayoutType`. |

- **`.uneven` (plan U-1, U-2):** `calculateUnevenLayout` (`LayoutProcessor+Uneven.swift`) calls
  `UnevenTilePacker` (internal, pure, deterministic): a bento lattice of source-aspect unit
  cells with `k × k` tiles, so every tile keeps the source aspect and coverage is exact (spec
  `specs/SPEC_UNEVEN_TILES_LAYOUT.md` §4). Count from density as for `.custom`; largest span
  from the density factor (`unevenMaxSpan`: XXL/XL 2, L/M 3, S/XS 4, XXS 5). Frames are decoded
  per tile size (U-3): `ThumbnailProcessor.extractionGroups` splits the indices by span when the
  largest cell is more than 2.05× the smallest, one `AVAssetImageGenerator` per group with
  `maximumSize` = that tile, decoding in parallel; every other layout keeps one generator. Fewer than 12 frames or a source aspect outside 0.2…5 use
  `.classic`. Unit tiles ≥ 120 px; height ≤ 16384 − `reservedHeight` (the generator passes
  `fixedGridReservedHeight`, which also covers a fixed header taller than the estimate). The
  cache key gets `-rh=` for `.uneven` only. `thumbnailSize` is the unit tile. `forIphone` still
  forces `.iphone`. The `calculateLayout` switch names every case except the deprecated `.iphone`,
  which is its `default` (to keep the file warning-free).
- **`.auto` (I-50, 2.0.4; counts I-52)** (`LayoutProcessor+Auto.swift` [[F:Sources/Processing/LayoutProcessor+Auto.swift#5-176#6cf25241]], `AutoScreen.swift`
  [[F:Sources/Processing/AutoScreen.swift#1-57#dfee0fa4]]). The generator resolves the screen once per generation
  (`pinningScreen` sets the unpersisted `MosaicConfiguration.pinnedScreen`), so the layout, the existence check and the
  file name agree. `makeLayout` plans with the header and strip height for the screen width, subtracted from the screen
  height. Frames are sampled uniformly, also for animations. `forIphone: true` replaces the layout with `.iphone` (weighted
  sampling), but the file name still carries `auto-<W>x<H>[@<scale>x]`. Public `calculateLayout` takes `thumbnailCount` as the target for
  `.auto`, reads the live screen, needs `overlayHeight` and applies no frame
  budget. The generator's budget (`autoCellBudget`) is the distinct frames, and in fast mode at most one per second. A
  header leaving less than the smallest frame makes the image taller than the screen. `calculateThumbnailCount` returns the target without a header, so it can differ slightly from the generator. On UIKit the size follows `UIScreen.main.bounds`, so it can
  depend on orientation (static reading, not measured). Spec:
  `docs/superpowers/specs/2026-12-01-auto-screen-grid-design.md`; upgrade notes: `MIGRATING-TO-2.0.4.md`.
- **`.dynamic` was removed in 2.0** (deprecated in F-7, I-8). A saved `"dynamic"` still decodes,
  as `.custom` [[F:Sources/Models/LayoutConfiguration.swift#97-107#d1294d7f]]; its `configurationHash`
  and `{layout}` token now say `custom`, so its output path changes once (📁).
- **`.classic` and `.custom` (I-53)** are in `LayoutProcessor+Grids.swift`. The 2.0.1 column-based
  grids (I-39, I-40) are gone: neither count is guaranteed monotonic. `.classic` keeps the 50 px floor.
  `.custom` draws its header from `width/20`, like fixed-aspect grids, so the reserved and drawn
  heights agree. When the grid plus header cannot fit, `fitted` scales it down.
- **Spacing (I-54):** `LayoutConfiguration.spacing` defaults to `automaticSpacing` (−1). `.auto`,
  `.classic` and `.custom` put the gaps in the layout positions: a set value is the gap; automatic is
  2 % of the frame width (columns) or height (rows), widened up to 5 % by `.auto` and `.custom`.
  `.fixedGrid`, `.uneven` and `.iphone` keep their 4 px gutters, and the renderer insets each cell by
  `(spacing − 4)/2` when above 4 (§2.3 stage M10), so −1 acts as 4 there.
- **Cache:** keyed by AR, video AR, count, width, density name, and type. 64 entries. `.auto`
  is excluded.
- **Edge cases:**
  - Invalid input (AR outside 0.01…100, count ≤ 0 or > 100k, width outside 1…16384) returns
    an **empty layout**, which throws later.
- **Tests:** `LayoutProcessorTests` (23 tests): count bounds, positive sizes, classic count ≥
  requested, custom three size groups, a stored `dynamic` decodes as `.custom`, the `.iphone` rules. `LayoutCoherenceTests`: `.classic` width, cell floor,
  bounds and mosaic aspect; counts never drop with density by much. `ClassicCustomTests` (I-53, I-54): counts, frame budget,
  fitted aspect, automatic and set gaps. `AutoLayoutTests` (I-50, I-52): target formula, long-video step down,
  phone points, density order, centering, minimum side, frame budget, timestamp labels, no-screen canvas, screen-sized output, file name and
  skip-if-exists, `forIphone`, uniform sampling. `AutoScreenSimulationTests` (I-51): simulated screens (phones, iPad, Mac, 5K) at every density; writes the mosaics for a visual check and only asserts that no generation fails; fill, counts and cell sizes are checked by `AutoLayoutTests`. It needs `MOSAICKIT_LOCALVIDEO1` (no new environment variable).
  `MosaicPipelineReliabilityTests`: non-finite inputs, cache includes target AR.

### F5 — Overlays & annotations

- **Purpose:**
  - *Frame labels* show **where** in the video each frame comes from.
  - The *header* shows **what** the file is (catalogue use).
  - The *watermark* shows **ownership** (sharing).
  - *Color DNA* is a visual **fingerprint** ("movie barcode").
- **Configuration:** `MosaicConfiguration.overlay: OverlayConfiguration`, plus `includeMetadata`
  (header on/off) and `layout.visual` (border and shadow).

  | Sub-feature | Default | Rendered by | Where it goes |
  |---|---|---|---|
  | Frame "visual treatment" (rounded corners 8 %, vignette 0.65→1.0 radius, 35 % black) | **always on, even with `show: false`** | `ThumbnailProcessor.addTimestampToImage` (CPU, per frame, ≤ 8 in parallel) | Baked into each frame before the GPU |
  | Frame label (`FrameLabelConfig`: `.timestamp` "HH:MM:SS" of the *actual* decoded time / `.frameIndex` "Frame N" / `.none`; 5 positions; `.pill` gradient, `.fullWidth` band, or `.none` background) | show, timestamp, bottomRight, white, pill | same | Per frame. Font = `clamp(0.08 × max(cellW, cellH), 10, 24) × 1.5`, semibold system font. |
  | Header (`HeaderConfig`) | fields: title, duration, fileSize, codec, resolution, bitrate, filePath; height `.auto`; `filePathShowsFileNameOnly` `false`; background white 0.1 α 0.25; text black on macOS | `ThumbnailProcessor.createMetadataHeader` (CPU) | Separate image composited at the top by the GPU; the mosaic grows by its height (not for `.auto` or the fixed-aspect grids, which subtract it first) |
  | Border (`VisualSettings.addBorder`) | **off**, white, 1 px | Metal `addBorder` kernel | Per cell |
  | Shadow (`VisualSettings.addShadow`) | **on**, opacity 0.5, radius 4, offset (0, −2) | **CPU** `CGContext` shadow per frame in `createShadowedImage`, then composited | Per cell. This replaces the GPU scale path for that frame. |
  | Watermark (`WatermarkConfig`: `.text` or `.image(URL)`) | none | `OverlayProcessor.applyWatermark` (CPU, full-mosaic redraw) | After compositing |
  | Color DNA (`ColorDNAConfig`) | **off**, 24 px, bottom, barcode | `OverlayProcessor.applyColorDNA` (CPU, full-mosaic redraw) | Adds a strip, so the mosaic grows by its height (not for `.auto` or the fixed-aspect grids, which subtract it first) |

- **Header layout rules:**
  - Text fields are joined with " | ", 3 per row. `filePath` always goes on its own
    shrink-to-fit row (scale 0.78, minimum 0.45). It reads `Path: <full path>`, or
    `Path: <file name with extension>` when `HeaderConfig.filePathShowsFileNameOnly` is `true`
    (a batch shares one config, so a per-video `.custom` field cannot do this; I-29).
  - Base font = `max(8 (6 on iPhone), 1 % of width × verticality)`, where verticality is
    √(videoVerticality × outputVerticality), each clamped to 0.6…2.
  - `.auto` height = `lineHeight × Σ rowScales + 16`.
  - Minimum height = `thumbnailHeight × (0.3 → 1.0 as density goes M → XXS)`, doubled for
    portrait output. When the minimum raises the height, the font grows to fill it.
  - Missing values: `duration` and `fps` rows disappear when unknown; `codec` shows "Unknown";
    `resolution` shows "0×0".
- **Edge cases & hidden dependencies:**
  - `.colorPalette(swatchCount:)` renders since F-8d (I-10). `MetalMosaicGenerator.makeMetadataHeader`
    asks `ThumbnailProcessor.paletteSwatchColors(url:duration:count:)` for the colors before it
    draws the header: the average color of `swatchCount` frames (capped at 32) spread evenly over
    the middle 90 % of the video, read at 64×64 with a loose time tolerance (an input without a
    `duration` gets it from the file, as the layout planning does). The step runs only
    when the header has the field, so the default pipeline pays nothing (a failed sampling logs
    a warning and leaves the swatch row out). Before F-8d the field was accepted, round-tripped
    and silently ignored.
  - ⚠ The **default shadow is CPU-bound per frame**, a hidden performance cost. Disabling
    `addShadow` lets frames take the GPU scale path.
  - Watermark image: loaded with `CGImageSource` *without* security-scoped access. If loading
    fails, it is logged and the mosaic is returned **without** a watermark (no error).
  - Text watermarks are always white bold.
  - DNA: one column per frame in index order. Colors come from a 1×1 downsample of each
    *un-labeled* frame. `ColorDNAConfig.init` clamps height to ≥ 8, and since F-8a (I-18)
    Codable decoding and `OverlayProcessor.applyColorDNA` clamp it too (a non-finite height
    becomes 8), so a saved `"height": 0` still draws a strip. Before, decoding bypassed the
    clamp and the strip was silently skipped.
  - Any `nil` return from `OverlayProcessor` (context failure, empty frame colors) keeps the
    un-annotated mosaic. Since F-8a (I-18) `MetalMosaicGenerator` logs a warning for the DNA
    strip and the watermark instead of dropping them silently.
- **Tests:** `ThumbnailProcessorTests` (labels: all positions, styles, formats; header width
  and sizing), `OverlayProcessorTests` (average color, DNA shapes, strip-height clamping),
  `OverlayConfigurationTests` (Codable), `ColorPaletteSwatchTests` (sampling, the header gets swatches from the generator).

### F6 — Animated export (GIF / HEICS / animated WebP)

- **Purpose:** a lightweight animated teaser for places where a still image or a video is not
  suitable (chat, web cards, hover previews).
- **Entry points:**
  - `MosaicConfiguration.gifMode` (`.disabled` default / `.withMosaic` / `.gifOnly`).
  - `gifSize` (`.nochange` = source size; `.large` ≤ 1280×720; `.small` ≤ 960×540).
  - `animatedFormat` (**`.webp` default**, which **requires F7 registration**, otherwise
    validation throws).
  - `gifFps` (default 10, validated 0 < fps ≤ 240).
  - 2.4.0 (I-76): `animationFilenameTemplate` and `animationOutputDirectoryTemplate` (both `nil` by default)
    and `animationLoopCount` (default `0` = forever, validated 0…65 535).
  - `AnimatedGifGenerator.save(frames:to:format:frameDelay:overwrite:loopCount:)` is also public and
    usable on its own (an internal overload takes an `ExistingOutputPolicy` and returns the URL it
    published).
- **How it works:**
  1. `ThumbnailProcessor.extractFramesForGif` runs a **second, independent decode pass** with
     `layout.thumbCount` frames at the same center-weighted times (evenly spaced for a fixed
     or `.auto` grid), with **no labels and no rounded corners**.
  2. Failed frames are skipped, then a count check fails the job if any are missing.
  3. `AnimatedGifGenerator.save` writes GIF/HEICS through `CGImageDestination`
     (`kCGImagePropertyGIFDelayTime`, and the loop count `animationLoopCount` in the GIF, HEICS or
     WebP container properties), or WebP through the injected encoder (`encodeAnimatedWebP(frames:frameDelay:loopCount:)`,
     F7). It writes into an `OutputTransaction`.
  4. Output path (`MosaicConfiguration.resolvedAnimation`, `MosaicConfiguration+Naming.swift`):
     - **📁 2.4.0 default (I-76):** the mosaic's folder and
       `<name>_<gifSize>_<fps>fps_<timestamp>[_N].<ext>` (`gifSize` is `nochange`, `large` or `small`; `fps` is `10`,
       or `7.5`). `<name>`, the timestamp and `_N` are the mosaic's. When the mosaic's name came from
       a `filenameTemplate` (no `_mosaic_` marker) the name is `<mosaic name>_<gifSize>_<fps>fps.<ext>`, with no
       timestamp. The extension is the real one (`gif`, `heics`, `webp`).
     - **Before 2.4.0** it was `"<gifSize> -<mosaic base name>.<gif|heics|webp>"` (a space before `-`). A template
       reproduces it: `animationFilenameTemplate = "{gifSize} -{name}_mosaic_{date:yyyy-MM-dd_HH-mm-ss}"`.
     - `animationFilenameTemplate` / `animationOutputDirectoryTemplate` read every token of the mosaic's own
       templates plus `{fps}` `{gifSize}` `{animatedFormat}`; `{ext}` is the animation's
       (published as `MosaicConfiguration.animationFilenameTemplateTokens` and `.animationDirectoryTemplateTokens`).
       A template sets the folder, the name or both and then no longer follows the mosaic's name.
       `mirrorSourceTree` is applied to the animation's folder only when `animationOutputDirectoryTemplate` is set
       (otherwise the animation shares the mosaic's, already mirrored, folder).
     - With `.skipIfUnchanged` the animation is left when its mosaic is skipped and made again when the mosaic is.
       With `animationFilenameTemplate` set the resume-by-pattern search is off for the animation: only the exact
       name is checked.
- **Edge cases:**
  - HEICS support depends on the platform. `AnimatedFormat.isWritable` checks
    `CGImageDestinationCopyTypeIdentifiers`.
  - The WebP animated encoder uses a fixed quality of 80. `compressionQuality` is ignored.
  - **Loop count semantics differ between players (2.4.0).** `animationLoopCount` is written to the file as is
    (`0` is forever). Whether `1` means one play or one repeat after the first depends on the player and the
    container (a GIF "N" may mean N plays or N repeats). MosaicKit does not translate.
  - With `.withMosaic` and `.skip`, an existing animation is kept, and a missing one is created
    even when the mosaic is skipped. The animation's name follows the mosaic that was kept or
    published (an earlier run's file, or a `_2` suffix), so the pair stays together; with
    `.uniqueSuffix` it is suffixed by its own check.
  - `.nochange` on a 4K source means hundreds of full 4K frames are held **in memory** before
    encoding.
- **Tests:** `AnimatedGifGeneratorTests` (17 tests: formats, signatures, delays, Codable, modes
  end-to-end on the embedded video). 2.4.0: `NamingPhase2AnimationTests` (default and template names,
  the old name by template, loop count in the GIF file, range check), `WebPEncoderTests` (loop count).

### F7 — Optional WebP support

- **Purpose:** web-optimized output without making every client compile libwebp.
- **How it works:**
  - The `MosaicKitWebPEncoding` protocol (still + animated) lives in core, behind the
    `MosaicKitWebPSupport.encoder` registry (a `Mutex`).
  - `MosaicKitWebP.register()` installs `DefaultMosaicKitWebPEncoder`:
    - still: `WEBP_PRESET_PICTURE`, quality 0…100 = `compressionQuality × 100`;
    - animated: `WebPAnimEncoder`, quality 80, loop count `animationLoopCount` (2.4.0; `0` = forever, 0…65 535, written to `anim_params.loop_count`), whole-millisecond delays ≥ 1 ms,
      all frames must have the same size;
    - both redraw each image as sRGB RGBA with straight alpha first (I-55); sides are limited to
      16383 px; libwebp is unoptimized, so much slower, in Debug builds.
  - Apps can inject their own encoder by assigning `MosaicKitWebPSupport.encoder`.
  - **2.4.0 protocol requirement with a default:** `encodeAnimatedWebP(frames:frameDelay:loopCount:)`. The default
    implementation (`extension MosaicKitWebPEncoding`) calls the old two-argument method when `loopCount == 0` and
    throws `MosaicError.invalidConfiguration` for any other count, so an encoder written for an earlier release
    never silently writes an animation that loops forever. That throw happens **at encode time, after the
    animation's frames are decoded**; `validate()` does not catch it.
- **Edge cases:**
  - `validate()` checks registration for `format == .webp` (unless `.gifOnly`) and for
    `animatedFormat == .webp` when an animation is requested.
  - Because **`animatedFormat` defaults to `.webp`**, enabling `gifMode` without registering
    WebP fails validation. Switch to `.gif`/`.heic` or register the encoder.
- **Tests:** WebP mosaic end-to-end (`MosaicGeneratorCoordinatorTests`), WebP animation
  (`AnimatedGifGeneratorTests`), invalid timing (`InputValidationRegressionTests`), pixel layouts
  and alpha (`WebPEncoderTests`).

### F8 — Preview video (highlight reel)

- **Purpose:** a short, watchable summary of a long video. Played instantly in-app
  (`AVPlayerItem`) or saved to a file for sharing or storage.
- **Entry points:**
  - `PreviewVideoGenerator.generate(for:config:progressHandler:) → URL`.
  - `generateComposition(for:config:progressHandler:) → AVPlayerItem`.
  - `setProgressHandler`, `cancel(for:)`, `cancelAll()`.
  - Planning helpers on `PreviewConfiguration`:
    - `extractCount(forVideoDuration:)` and `calculateExtractParameters(forVideoDuration:)`;
    - statics `extractCountExt`, `exterEtractCount` (sic), `standardDurations`,
      `durationLabel(for:)`;
    - `exportDescription`.
- **Clip math** (`Sources/Models/PreviewConfiguration.swift` @L415–500):
  - `count = base + (8 if duration > 1800 s else 4) × ln(duration)`.
  - Base counts: XXL 4, XL 8, L 12, M 16, S 24, XS 32, XXS 48; custom density = 16 × factor.
  - `extractDuration = targetDuration / count`.
  - If `minimumExtractDuration` is set and not met, clips run at the minimum length and
    playback speeds up by `min × count / target`, capped by `maximumPlaybackSpeed` (≥ 1).
  - Example: a 1 h video, M, 60 s target → 16 + 8·ln(3600) ≈ 16 + 65.5 = **82 clips of ≈ 0.73 s**.
    Short clips like this are why `minimumExtractDuration` exists.
- **Scenes (2.1, opt-in):** `PreviewConfiguration.scenes` keeps the legacy `extractCount`, slot
  length and speed, and moves the extracts onto shots (`PreviewScenePlan.extracts`: one contiguous
  extract of up to 5 s per shot slot when it fits, else separate ones). Shots under 0.75 s get no
  extract; speed-up is never added, so `ResumablePreviewExports.isEligible` is unchanged. Scenes on
  adds a `shot i/N` pill beside the timestamp pill and 30 ms audio ramps at joins; the default file
  name is unchanged. `generateReportingScenes(for:config:progressHandler:) → PreviewOutcome { url,
  scenes: SceneReport?, markers: [PreviewSceneMarker] }` is the new entry; `generate` calls it and
  returns the URL (2.0 callers compile). Progress during detection is the analyzer's real fraction.
  `PreviewVideoGenerator(sceneCache:)` chooses where analyses live (mosaics: `MetalMosaicGenerator(sceneCache:)` or `(sceneCacheRoot:)`). Tests: `PreviewSceneTests`.
- **How it works:** stages P0–P9 in §2.4.
- **Edge cases:**
  - The video must be at least `extractDuration × count` long (`insufficientVideoDuration`).
  - **`.ffmpeg`-route sources (2.0, §F2):** `previewSource` picks the timestamps from
    `ffprobe`'s duration, `FFmpegExtracts` encodes only those extracts (VideoToolbox H.264, or
    HEVC above 4096 × 2304; AAC audio; 3 at a time) and joins them into a composition that the
    usual pipeline reads. Timestamp overlays keep source times. File export removes the extracts;
    `generateComposition` leaves them in the fallback cache folder.
  - Timestamps closer than 10 ms are deduplicated, so the actual clip count and output
    duration can be **shorter** than planned.
  - Audio is included only if the source has an audio track. A missing track is logged, not an
    error.
  - Timestamp overlays show the source time `"HH:MM:SS"` for the first ≤ 1 s of each clip.
    They are **file export only**: they are not applied in compositions, and `.ffmpeg` rejects
    them at validation. (The deprecated wording "burned in via Core Animation" applies to
    native/SJS.)
  - **Superseded in 2.0.6:** the default name is `<name>_preview_<yyyy-MM-dd_HH-mm-ss>.<ext>`, the same pattern as mosaics (batch timestamp from the internal `PreviewConfiguration.runDate`); skip-if-exists then needed a `filenameTemplate`, until 2.3.0 (I-67) made `.skip` find an earlier `<name>_preview_*` by pattern. **Caveat:** that name carries no setting, so any earlier preview of the same video in the same folder counts as done, whatever its duration, density or format; put those in the folder or a `filenameTemplate` to tell them apart. Before 2.0.6, since F-3 (I-12) the default filename was deterministic: it has no run timestamp, so
    skip-if-exists matches a previous run. A timestamp is available only through the opt-in
    `{time}` token (`HH-mm-ss`) of `filenameTemplate`; `generateFilename(for:referenceDate:)`
    takes the date used by `{date}`/`{time}`. A template with `{time}` never matches an
    earlier run, so don't combine it with `.skip` if you want skipping (a template with a time
    token is looked up by exact name, not by pattern).
- **Tests:**
  - `PreviewConfigurationTests`: clip math, Codable, filenames, export description.
  - `PreviewReliabilityRegressionTests`: late progress delivery, frame duration, ffmpeg
    diagnostics and kill.
  - `PreviewVideoGeneratorTests`: timestamp format.
  - `PreviewExportSmokeTests` (plan P-2b): **the only end-to-end preview export in CI**: a native
    export (`AVAssetExportPresetMediumQuality`) of a 10 s preview from the embedded video, on
    macOS and the iOS Simulator. `PreviewCombinationTests` and `PreviewCoordinatorTests` use
    hard-coded `/Volumes/Ext-Photos5/...` media. Cancellation suites skip in
    `MOSAICKIT_SUITE_MODE=none`. SJS and ffmpeg exports still have no end-to-end test.
    It stalls intermittently on the CI virtual machine (I-26): there, and only there, an
    `exportStalled` is a known intermittent issue. It leaves darwin background scheduling first
    and logs the scheduling state (main-thread QoS, VM, thermal). On failure it reports
    the export's timestamped progress trail.

### F9 — Preview export backends

- **Purpose:** trade simplicity, control, and compression.
  - `.native`: Apple presets, zero setup.
  - `.sjs`: explicit codec and bitrate.
  - `.ffmpeg`: the best compression and codec choice (libx265/x264 CRF), macOS only.
- **Preset / codec selection:**

  | Mode | How settings are chosen | Resolution control |
  |---|---|---|
  | `.native` | `exportPresetName`, which **defaults to `AVAssetExportPresetHEVC1920x1080`** in `init`. When it is `nil` (a decoded config without the key, or set to `nil` explicitly), `VideoFormat.exportPreset(quality:)` is used with **ranges** (F-8b, I-5): ≥ 0.95 → HEVCHighest, ≥ 0.85 → HEVC1920x1080, ≥ 0.75 → HighestQuality (H.264), ≥ 0.65 → `AVAssetExportPreset1920x1080` (H.264), ≥ 0.55 → MediumQuality, ≥ 0.45 → LowQuality, ≥ 0.35 → 960x540, below that → Passthrough. Before F-8b the mapping matched exact floats and anything unmatched (0.85, 0.6, …) went to Passthrough. | Preset-forced size (`nativeExportPreset.profile.maxResolution` or a size in the preset name) takes priority; otherwise the `exportMaxResolution` cap via the video composition. |
  | `.sjs` | `sJSExportPresetName`, which is **never `nil` from `init` or decoding** (both fall back to `.hevc`, so the default is HEVC at `renderSize`): `.hevc` → HEVC; `.h264_HighAutoLevel` (**raw value "HEVC High"**) → H.264 High; `.h264_lowAutoLevel` → H.264 Baseline. Uses `renderSize`. Only if the property is later set to `nil` explicitly: the quality tier from `PreviewQualityTier` (F-8b, I-6): ≥ 0.875 → HEVC; ≥ 0.625 → H.264 High; ≥ 0.375 → H.264 Main; below → H.264 Baseline. Dimensions are the video composition's render size, as for the presets (I-7). | `exportMaxResolution` via `renderSize` and the video composition |
  | `.ffmpeg` | `ffmpegEncodingOptions` if set, else `FFmpegEncodingOptions.from(quality:format:)` with **range** matching: ≥ 1.0 → libx265 CRF 18 slow, 4K; ≥ 0.75 → libx264 CRF 20 medium, 4K (**default 0.8 lands here**); ≥ 0.5 → libx264 CRF 23 fast, 1080p; else libx264 CRF 28 fast, 720p. (`forPreview(quality:)` was removed in 2.0.) | `options.maxResolution` → `-vf scale=…` in ffmpeg (the composition is not applied in passthrough) |

- **ffmpeg argument template** (`FFmpegEncodingOptions.buildArguments`):

  ```
  -i <tmp>.mov -y -c:v <codec>
    [VideoToolbox: -b:v <br> | -q:v <40…90 from preset>]
    [software:    -crf N | -b:v <br>] -preset <preset>
    -movflags +faststart
    [hevc:    -pix_fmt yuv420p10le -tag:v hvc1]
    [hevc_vt: -pix_fmt p010le -tag:v hvc1]
    [-vf "scale=w='if(gt(ih,iw),min(H,iw),min(W,iw))':h='if(gt(ih,iw),min(W,ih),min(H,ih))'
          :force_original_aspect_ratio=decrease:force_divisible_by=2"]
    [-c:a <codec> -b:a <br> | -an] <extraArgs…> <staging output>
  ```

- **Edge cases / likely bugs:**
  - ~~⚠ **The ffmpeg scale filter does not preserve aspect ratio.**~~ *Fixed in F-2 (I-2); the
    template above shows the current filter. Original finding:*
    `scale='min(1920,iw)':'min(ih,1080)'` clamps width and height independently:
    - a 3840×1600 source becomes 1920×1080 (**stretched**);
    - a portrait 1080×1920 source becomes 1080×1080 (**squashed**).
    A correct form is
    `scale='min(W,iw)':'min(H,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2`
    (with portrait-aware W/H).
  - ~~⚠~~ *Fixed in F-2 (I-3): no `-r`, and libx265 gets `yuv420p10le`. Q13 answered: ffmpeg 9
    warns "Incompatible pixel format 'p010le' for codec 'libx265'" and auto-selects
    `yuv420p10le`, so the old `pix_fmt` was cosmetic. Original finding:* The HEVC paths force **`-r 30`**, discarding the source frame rate (24/25/50/60 fps).
    This contradicts the "fractional frame rates preserved" note, which only covers the
    composition's `frameDuration`. They also force `-pix_fmt p010le` (10-bit), a VideoToolbox
    pixel format. libx265 normally expects `yuv420p10le`, so ffmpeg will auto-convert or warn.
    To verify.
  - The SJS default is HEVC at `renderSize`, as `PreviewExportDescription` reports. Only when
    `sJSExportPresetName` is **explicitly set to `nil`** does the exporter pick the codec from
    the quality tier (`PreviewQualityTier`, ranges: 0.8 → H.264 High). Since F-8b the writer
    dimensions are `renderSize` in that case too (before, `scaleDimensions(naturalSize)`), and
    `PreviewExportDescription.sjs` asks the same tier resolver, so the description matches
    ("Automatic (from compression quality)"). This is an edge case, not the default.
  - Native Passthrough (explicit or via an unmatched quality) cannot apply a video composition
    or audio mix. Overlays are rejected only when Passthrough is *explicitly* selected.
    Speed-ups with audio (time-pitch mix) and resolution caps are silently ignored.
  - `SjSExportPreset` raw values (`"HEVC High"` for an H.264 preset) are persisted by Codable.
    **Renaming them breaks saved configs.**
- **Tests:** `PreviewConfigurationTests` ("exportDescription is mode-agnostic"),
  `InputValidationRegressionTests` ("HEVC 1080p reports its actual preset cap"),
  `PreviewReliabilityRegressionTests` (ffmpeg process handling with a fake binary). No test
  checks the output dimensions of an ffmpeg export.

### F10 — Batch coordination

- **Purpose:** process many videos as fast as the machine allows, without exhausting RAM or
  hardware encoders, while giving per-video progress and correct cancellation.
- **Entry points:**
  - Mosaic: `createDefaultMosaicCoordinator(concurrencyLimit:)` /
    `createMosaicCoordinatorWithMetal` → `MosaicGeneratorCoordinator<MetalMosaicGenerator>`,
    with `generateMosaic`, `generateMosaicImage`, `generateMosaicsforbatch(videos:…)`,
    `generateMosaicsForFiles(_:…)`, `cancelGeneration(for:)`, `cancelAllGenerations()`,
    `setConcurrencyLimit(_:)`.
  - Preview: `PreviewGeneratorCoordinator(concurrencyLimit:)` with `generatePreview`,
    `generatePreviewComposition`, `generatePreviewsForBatch`,
    `generatePreviewCompositionsForBatch`, `cancelGeneration`, `cancelAllGenerations`,
    `setConcurrencyLimit`, `getPerformanceMetrics`. (The unused `getConcurrencyLimit` and
    `getActiveGenerationCount` were removed in 2.0.)
- **How it works:** §2.5. Results are returned in **completion order**. Each result carries its
  `VideoInput` to correlate.
- **"Pause" semantics used by the app and tests:** setting the concurrency limit to 0 mid-batch.
  - Mosaic: 0 means *auto* at batch start, but a mid-batch change to 0 with an explicit limit
    is ignored, because the loop only applies non-zero explicit limits.
  - Preview: re-reads `effectiveConcurrencyLimit`, where 0 means *auto* (≤ 2), so it does
    **not** pause.
  - The cancellation test names ("pause (concurrency=0) and resume") describe app-level intent.
    Verify their expectations before relying on this.
- **Output collisions (2.3.0, I-68):** before it starts, each batch method builds a name-only
  plan (`planOutputs(for:runDate:inspectDisk: false)`, internal) and fails the second and later
  videos that would claim a file an earlier video of the batch claims, with
  `MosaicError.outputCollision(url, firstSource:)`, instead of letting them overwrite the first
  or be handed it as their own. Mosaic: `generateMosaicsforbatch` and `generateMosaicsForFiles`;
  preview: `generatePreviewsForBatch`. `.uniqueSuffix` resolves collisions by renaming, so none
  are reported then. Results carry `disposition`.
- **Edge cases:**
  - `generateMosaicsForFiles` inspects each file with the non-throwing `VideoInput(url:)`
    inside the task. Unreadable files become failed results with metadata-less inputs.
  - Two concurrent jobs on the same video are tracked separately (per-attempt keys since S-3,
    I-15), so `cancelGeneration(for:)` cancels both and each handler gets `.cancelled`.
  - A mosaic result for a video cancelled individually is a `.failure` with a
    `CancellationError`, and handlers get `.cancelled`.
- **Tests:** `MosaicCancellationTests` and `PreviewCancellationTests` (4 scenarios each; skipped
  in CI). `MosaicGeneratorCoordinatorTests` (single video on the embedded asset).
  `BatchRunnerTests` (S-3, runs in CI): a fake mosaic generator checks the concurrency limit,
  `.queued` events, one result per input, `cancelAllGenerations()` and I-15; a composition-only
  preview batch checks the preview runner.

### F11 — Explicit job lifecycle

**Removed in 2.0** (deprecated in S-6, decision D1): `GenerationJobController`, `GenerationJobID`,
`GenerationAttemptID`, `GenerationJobState`, `GenerationJobSnapshot` and `GenerationJobs.swift`.
I-14 closed with them. Use the F10 coordinators, or cancel your own `Task`. The feature number is
kept so references stay valid.

### F12 — Output paths, idempotency & atomic publication

- **Purpose:**
  - *Predictable locations*, so apps can find outputs and re-runs can **skip finished work**
    (incremental library processing).
  - *Publication safety*: no half-encoded file at the final path, and no destroying a good
    previous output.
- **One resolver (2.3.0).** `OutputPathResolver` (`Sources/Processing/OutputPathResolver.swift`,
  internal) turns folder and file name templates into paths for mosaic, animation, preview and
  thumbnails: token substitution, the `{root}` base, absolute templates, the format's extension,
  the 255-byte limit. Token *values* stay with each config (`NamingToken` lists differ).
  `MosaicConfiguration.plannedEntry(for:date:…)` and `PreviewConfiguration.plannedEntry(for:date:…)`
  (internal, in `OutputPlanning.swift`) are what both the generators and the public
  `planOutputs(for:runDate:)` call, so a plan names the file a generation writes (unless a file
  appears or goes away in between). The public `generateOutputDirectory` / `generateFilename`
  methods remain and read the same code.
- **Mosaic path resolution** (`MosaicConfiguration` + `OutputPathResolver`):
  - Root = `outputdirectory` ?? the video's folder. A remote source (I-30) has no folder:
    `generate` throws `MosaicError.invalidConfiguration` unless the resolved directory is a
    file URL (`validateOutputLocation(for:)`; the preview generator does the same).
  - Directory:
    - Since 2.4.0 (I-74) the rule is `outputFolderLayout`: `.automatic` (default, the historical rule below),
      `.baseFolder`, `.configurationSubfolder` or `.template` (the template, whatever `createOutputSubdirectory`
      says; `validate()` needs a template). A template that the rule leaves unused is reported by `planOutputs` as
      `OutputWarning.directoryTemplateIgnored(reason:)`; before 2.4.0 that was silent. The folder is unchanged.
    - `.automatic`: if `createOutputSubdirectory == false` → the root itself;
    - else if `outputDirectoryTemplate` → resolved template;
    - else → `root/<configurationHash>`, where the hash is `"<width>_<density>_<W-H>_<layout>"`
      (`<layout>` is `layoutToken`: the raw value, except for `.auto`, where it is
      `auto-<pixelWidth>x<pixelHeight>` of the canvas, plus `@<scale>x` when the scale isn't 1 (📁 2.0.4, I-50; since 2.0.5 the whole `.auto` hash is
      `<density>_<layout token>`, and an unpinned config reads the live screen), and `.fixedGrid`, where it is
      `fixedGrid-<R>x<C>-sp<S>` for `.adaptCanvas` and `fixedGrid-<R>x<C>-<fit>-tol<T>-sp<S>` (`S` the exact effective spacing, `T` the tolerance as given, e.g. `sp7.4`, `tol0.02`)
      otherwise, so spacing, tolerance and fit never return a stale file; G-1),
      e.g. `5120_M_16-9_custom`; for `.auto` `M_auto-5120x2880@2x` (width and aspect left out, 2.0.5).
  - Directory template tokens: `{root}` `{hash}` `{width}` `{density}` `{aspectRatio}`
    (e.g. `16-9`; the colon is a dash) `{layout}` `{date}` (yyyy-MM-dd) `{time}` (HH-mm-ss), and
    since 2.4.0 `{name}` `{scenes}` plus the shared tokens of "Naming, phase 2" below.
    - Components that resolve to empty are dropped.
    - **📁 2.3.0 (I-63): a template that starts with `/` and has no `{root}` is absolute and
      replaces the root** (`/Volumes/Exports/{date}`). Before, the empty first component was
      skipped before the absolute test, so it landed *under* the root. `{root}` anywhere still
      wins and keeps the root as the base. `planOutputs` reports `.absoluteDirectoryTemplate`.
    - Unknown tokens are left verbatim.
  - Filename:
    - template: `{name}` `{ext}` `{width}` `{density}` `{aspectRatio}` `{layout}` `{hash}`
      `{scenes}` `{date}` `{time}` (published as `MosaicConfiguration.filenameTemplateTokens`, 2.2.1; `{time}` since 2.4.0, I-73, plus the shared tokens below), **📁 2.3.0 (I-64): the format's extension is appended unless the resolved name already ends in it** (`jpg`/`jpeg` and `heic`/`heif` count as the same), so `clip` → `clip.heic`, `clip.2020` → `clip.2020.heic`, `x.jpg` for a HEIC mosaic → `x.jpg.heic` (warning `.extensionCorrected`); with `fullPathInName`, `{name}` includes the path, trimmed from the front to 200 bytes. `{date}` is the batch run date (I-66), not `Date()`;
    - `<name>` is `VideoInput.outputBaseName`: the file name without extension, except for a
      remote URL with no video extension, which uses a supplied `title`, else
      `<last path component>-<8 hex of SHA-256(url)>` (I-30);
    - otherwise the default is `<sanitized name>_mosaic_<yyyy-MM-dd_HH-mm-ss>.<ext>` (2.0.5; the
      timestamp is `runDate`, set once per batch, else the generation's start), or with
      `fullPathInName`, `_<sanitized path parts>_<name>_mosaic_<timestamp>.<ext>`. The base is truncated
      to 200 characters.
  - Sanitizing is `nameSanitization` (2.4.0, I-75), default `.standard` for a mosaic: it replaces `/:@#$%^&*(){}[]|\<>?"'+,=!`~;` and spaces with `_`, the historical rule.
- **Preview path resolution** (`PreviewConfiguration` + `OutputPathResolver`):
  - Directory = `outputDirectory` ?? the video's folder (optionally templated with `{root}`
    `{duration}` `{density}` `{format}` `{exportMode}` `{date}` `{time}`, and since 2.4.0 `{name}` and the shared tokens; published as
    `PreviewConfiguration.directoryTemplateTokens` and `.filenameTemplateTokens`, 2.2.1). `{time}`
    in the folder template is new in 2.3.0 (I-66); `{date}` and `{time}` both read the batch run
    date, the same as the file name. An absolute template replaces `outputDirectory` (I-63).
  - Filename templates: the extension rule of mosaics applies (I-64). **📁 2.3.0 (I-65):** `{name}`
    honors `fullPathInName` (`<sanitized path>_<name>`, trimmed from the front to 200 bytes);
    before it ignored it.
  - Default filename (2.0.6: `<name>_preview_<yyyy-MM-dd_HH-mm-ss>.<ext>`; the rest of this bullet describes the earlier name): `_preview_<name>_<dur>_<density>_<fmt>_<audio|noaudio>_<exportLabel>_<res>[_<timing>]_<yyyy-MM-dd_HH-mm-ss>_.<ext>`.
    With `fullPathInName` there is no run timestamp. Since F-3 (I-11) the `{aspectRatio}` token
    renders with a dash (`16-9`), like `configurationHash`.
  - Sanitizing is `nameSanitization` (2.4.0), default `.strict` for a preview: it replaces *every* non-alphanumeric character with `_`, the historical rule.
- **Naming, phase 2 (2.4.0, "Nommage", I-73 … I-78).** Everything below is additive and opt-in except the
  📁 animation name (I-76). The default mosaic and preview names are unchanged. The code is
  `OutputNamingContext.swift`, `MosaicConfiguration+Naming.swift`, `NameSanitization.swift`,
  `OutputFolderLayout.swift`, `ConfigurationIdentity.swift`, `ConfigurationConstraint.swift` and
  `OutputManifest.swift`; tests are `NamingPhase2Tests.swift`.
  - **Shared tokens (I-73).** `OutputNamingContext.sharedValues` gives mosaic folder and file name
    templates, animation templates and preview templates the same values; the list is `NamingToken.sourceAndRun`
    (published in every `*TemplateTokens`): `{parent}` (the video's own folder, sanitized; empty for a remote
    source), `{relativeDir}` (folders below the source root, joined by `/` in a folder template and by `_` in a
    file name; empty without a root or outside it), `{sourceExt}` (lowercase extension), `{sourceId}` (the first 8
    hex digits of the SHA-256 of the source's address, standardized for a file URL: stable while the source stays
    where it is), `{sourceResolution}` (`1920x1080`, empty when unknown), `{index}` (rank in the batch, at least
    3 digits, growing with the batch size), `{year}` `{month}` `{day}`, `{frames}`, `{quality}` (percent) and
    `{configId}`. Besides: `{time}` in the mosaic file name, `{name}` and `{scenes}` in the mosaic folder template,
    `{name}` in the preview folder template, and `{date:<pattern>}` (a `DateFormatter` pattern in the POSIX locale:
    `{date:yyyyMMdd}`; a `/` in the result is a folder separator in a folder template and `-` in a file name; `:` is
    always `-`; an unfinished token is kept as typed).
    **Caveats:** `{frames}` is the frame count the density rule *asks for* (a preview's extract count), not
    necessarily the number of cells the finished layout holds (`.custom` and `.auto` can place a few more or
    fewer), and it is empty when the duration is unknown (a mosaic's also when the source's size is unknown). `{quality}` truncates
    (`0.29` gives `28`). `{index}` is set by the coordinator batch methods and
    by `planOutputs(for:)` of a list, or by `pinnedForBatch` (2.5.2, I-84: it also pins the run date, for a client that generates video by video); a direct `generate` call on an unpinned configuration sees `001`. An empty token value drops its
    folder component.
  - **Source tree (I-74).** `sourceRoot` (configuration) else `VideoInput.sourceRoot` (set by `scanVideos`,
    `discoverVideos` and `discoverVideosReportingFailures`, which record the scanned folder) gives
    `{relativeDir}` its value. `mirrorSourceTree` appends that tree below the output folder, unless the folder
    template already has `{relativeDir}`. With no root, a remote source or a source outside the root nothing is
    appended and `planOutputs` warns `OutputWarning.sourceRootUnavailable`. `fullPathInName` and
    `mirrorSourceTree` are mutually exclusive (`validate()`).
  - **Sanitization (I-75).** `NameSanitization` (`strict`, `standard`, `minimal`, `none`; raw values persisted) is applied to
    `{name}`, `{parent}`, `{relativeDir}`, the default names and the folder path of `fullPathInName`; never to a
    template's literal text. Defaults keep the old behavior: mosaic `.standard`, preview `.strict`. Every level
    replaces `/` and NUL; the 255-byte limit still applies (`.nameTooLong`).
  - **Animation (I-76, 📁).** See F6. The default name changed; two templates and a loop count are new.
  - **`configId` (I-77).** An 8-hex fingerprint (first 4 bytes of a SHA-256 over canonical JSON,
    `ConfigurationIdentity.swift`) of every setting that changes the pixels: size, density, layout, format and
    quality, overlays, background, timestamp precision, scene sampling and, when animating, the animation settings
    (preview: duration, density, format, quality, export engine, presets, timestamp overlay, scenes). Folders,
    templates, policies and sanitization are out. It is not part of `configurationHash` or of any default name.
    **It can change when a release adds a pixel-affecting option or a field to a nested type, so after a
    MosaicKit upgrade `.skipIfUnchanged` can regenerate everything once.**
  - **Constraints (I-77).** `MosaicConfiguration.constraints` and `PreviewConfiguration.constraints` list the
    rules of `validate()` that depend on the configuration alone, as `ConfigurationConstraint` values
    (`id`, `kind`: range, maximum, exclusive, requires, unsupportedValue; `fields` are JSON keys; bounds; message).
    A test runs every listed rule against a configuration that breaks it, so a listed rule is enforced. What
    depends on the source or the machine is not listed. `outputDirectory` is a Swift alias of the mosaic's
    `outputdirectory` (the saved key is unchanged).
  - **Manifest (I-78).** With `writeManifest` (default `false`, both configs) a successful run writes
    `<output file name>.mosaickit.json` beside the primary output (the mosaic, or the animation with `.gifOnly`;
    the preview): `formatVersion` 1, `kind`, `configId`, `kitVersion` (`MosaicKitInfo.version`), `runDate`,
    the source (name, path, bytes, seconds, pixels, codec, bits/s: raw units), the outputs and the full
    configuration. Only `formatVersion`, `kind` and `configId` are required on decode; a higher `formatVersion` is
    refused with `OutputManifestError.unsupportedFormatVersion`. It is a separate file from the scene sidecar.
    The plan lists it as `PlannedOutput.Role.manifest`; `OutputNaming.isGeneratedOutput` recognizes it.
    A failed manifest write is logged and swallowed, so the next run finds none and makes the output again.
  - **`ExistingOutputPolicy.skipIfUnchanged` (I-78).** Needs `writeManifest` (`validate()`). The file is found like
    `.skip` finds it (the exact name, or with a default name an earlier run's). It is left only when its manifest
    has the same `kind`, the same `configId` and the same source (the same path, and the same size and duration
    wherever both sides know them); otherwise it is made again **in place** (the earlier file is replaced under
    its own name, so a default name's earlier timestamp does not leave a stale file beside the new one). No
    readable manifest counts as changed. A plan reports `.willSkip` or `.willOverwrite`. A payload with this
    value cannot be read by MosaicKit before 2.4.0.
- **Existing outputs: `ExistingOutputPolicy`** (2.3.0, I-67; `existingOutputPolicy` on both
  configs, default `.skip`):
  - `.skip` leaves an existing file and returns it (`disposition == .skipped`); `.overwrite`
    replaces it atomically; `.uniqueSuffix` writes a free `name_N` beside it; `.fail`
    throws `MosaicError.fileExists` before any decoding. `overwrite: Bool` stays as a derived
    property (`existingOutputPolicy == .overwrite`) and as a persisted key written next to
    `existingOutputPolicy`; on decode `existingOutputPolicy` wins when present, else `overwrite`
    maps to `.overwrite` / `.skip`. The decision is made by `ExistingOutputResolver` before
    decoding, in the generator and in `planOutputs`, so they agree.
  - **`.overwrite` and `.uniqueSuffix` act on the exact name only.** With the default (timestamped)
    name a rerun does not find the earlier run's file: `.overwrite` writes a new file beside it, a
    `_N` suffix appears only for an exact clash (a template name, same-named videos), and
    `planOutputs` shows `.willGenerate`, not `.willOverwrite`. Only `.skip`, `.fail` and (2.4.0) `.skipIfUnchanged` match by
    pattern. A stable `filenameTemplate` name (no `{date}`/`{time}`) is what `.overwrite` replaces.
  - "Exists" means a regular file of at least one byte. A zero-byte file at the final path (an
    interrupted claim, I-4) counts as absent and is removed before publishing once it is 5 s old (a younger one may be a concurrent run's claim); `.mosaickit-*`
    staging files are never outputs. Skip and fail look at the resolved folder only.
  - **Resume by pattern.** With the default (timestamped) name, a later run never writes the same
    name, so `.skip`, `.fail` and `.skipIfUnchanged` look for `<stem>_mosaic_<timestamp>[_N].<ext>` (previews:
    `_preview_`) of earlier runs in the resolved folder, and use the newest. The match is the
    stem before the marker plus the extension (case-insensitively); the timestamp and the `_N`
    counter are ignored. A `filenameTemplate` keeps the exact-name check, so a template without
    `{date}`/`{time}` resumes and one with them does not. **Caveats:** a preview's folder and
    name carry no setting, so any earlier preview of the same video in the folder counts as done;
    mosaics of different settings that share a folder (`createOutputSubdirectory == false`, or a
    template without `{hash}`) count as done too if the stem and extension match; and a folder
    that changes (a `{date}` folder) never finds an earlier day's file.
  - `.uniqueSuffix` reserves the `_N` name exclusively in `OutputTransaction` (`Publication
    .uniqueSuffix`), so concurrent runs get different names; a lost race under the other policies
    stays `.fileExists`.
  - Mosaic uses a single `referenceDate` (the batch `runDate`) for the folder, the name and the
    `{date}`/`{time}` tokens, so they agree within a run (I-66).
- **Planning** (`OutputPlanning.swift`, `Models/OutputPlan.swift`): `planOutputs(for:runDate:)` on
  both configs returns an `OutputPlan`: per video an `OutputPlanEntry` (folder, `outputs`
  of `PlannedOutput` with `role` mosaic/animation/preview/sceneSidecar, `url`, `requestedURL`,
  `existingURL`, `state` willGenerate/willSkip/willOverwrite/willRename/willFail, and
  `warnings`), plus `collisions` (videos that claim one file; empty with `.uniqueSuffix`) and
  `warnings`. `OutputWarning`: `.absoluteDirectoryTemplate`, `.extensionCorrected`,
  `.parentDirectorySegment` (a `..` segment), `.nameTooLong` (over 255 UTF-8 bytes; I-71),
  `.directoryTemplateIgnored(reason:)` and `.sourceRootUnavailable` (2.4.0, I-74); 2.5.0 adds `.folderNotWritable(URL)`
  and `.lowFreeSpace(folder:availableBytes:requiredBytes:)` (I-80, only for outputs that will be written, so a
  `.willSkip` output never warns), `.sourceDatesUnavailable`, `.sourceInfoNotEmbedded(format:)` and
  `.finderTagsUnavailable` (I-81). `PlannedOutput.Role` also has `.manifest` (2.4.0), and `PlannedOutput.metadata`
  (2.5.0) lists the `OutputMetadataKind`s that will be applied (empty for a skipped file, a manifest and a sidecar).
  `validateOutputLocation(for:)` throws `invalidConfiguration` for `.nameTooLong` before decoding, and since 2.5.0
  `outputNotWritable` / `insufficientDiskSpace` (I-80).
  A scene sidecar follows its output's state, and so does a manifest (`.willSkip` with a skipped output, else generated or overwritten).
- **Recognizing outputs:** `OutputNaming.isGeneratedOutput(_:)` / `isGeneratedOutput(named:)`
  (public, I-70) says whether a file name is a default mosaic, preview or animation name, so a
  library scan can skip them. It is the parser `ExistingOutputResolver` resumes with
  (`OutputNaming.DefaultName`: `_mosaic_`/`_preview_`, `yyyy-MM-dd_HH-mm-ss`, optional `_N`,
  a written extension; since 2.4.0 also the animation's `_<size>_<fps>fps_` marker, and any `*.mosaickit.json` manifest). The
  earlier animation name `<size> -<mosaic name>` is still recognized. Names from a `filenameTemplate` can't be recognized.
- **Publication** (`OutputTransaction`, §2.9; a strategy per destination since 2.5.0, I-4): the staging file
  `.mosaickit-<UUID>.<ext>` is in the destination folder (`.localAtomic`) or in the local `MosaicKitStaging` folder
  (`.remoteStaged`, and `.coordinated` when `coordinatedPublication` is on), then, by policy:
  - `.overwrite` and `.skipIfUnchanged`: `rename(2)`, which atomically replaces (`replaceItemAt` inside a file
    coordination for an opted-in iCloud folder);
  - `.skip`/`.fail`: claim the name without clobbering (`renamex_np(RENAME_EXCL)` → `link(2)` → `fopen("wx")` claim
    + rename, falling down the list at runtime on `ENOTSUP`/`EINVAL`); a taken name is `fileExists`;
  - `.uniqueSuffix`: the same claim, retried with the next `_N` suffix (I-72); the publish call returns the
    published URL.
  Strategy table (implemented in 2.5.0, iCloud opt-in since 2.5.1; the design note below is the earlier proposal):

  | Destination | Detected by | Staging | Publish |
  |---|---|---|---|
  | `.localAtomic` (APFS, HFS+, any local volume; **also an iCloud or File Provider folder unless `coordinatedPublication`**, as in 2.4) | `volumeIsLocal != false` and not iCloud, or iCloud without the option | destination folder | rename; no-overwrite by `renamex_np(RENAME_EXCL)`, else `link(2)`, else the placeholder claim |
  | `.remoteStaged` (SMB, AFP, NFS) | `volumeIsLocal == false` | local `MosaicKitStaging` | 4 MiB sequential copy + fsync to a hidden name in the folder, then rename as above (on SMB usually the claim); the claim is removed if the rename fails, the partial copy if the copy fails |
  | `.coordinated` (iCloud Drive, File Provider; **opt-in: `coordinatedPublication = true`**, I-83) | `isUbiquitousItem`, or a path under `Library/Mobile Documents` or `Library/CloudStorage`, and the option on (it then wins over "remote") | local `MosaicKitStaging` | `NSFileCoordinator(.forReplacing)`: `replaceItemAt`/`moveItem`; no-overwrite is check-then-move |

  **Not atomic no-clobber:** only the claim fallback has a zero-byte window (I-4, 2.3.0 mitigation stays), and the
  coordinated no-overwrite path. **Not measured:** the `.coordinated` path and the SMB path have never run on a real
  iCloud Drive or share (Q14); see "Manual test protocol" below. That is why `.coordinated` is opt-in
  (`coordinatedPublication`, default `false` on `MosaicConfiguration` and `PreviewConfiguration`, 2.5.1, I-83; Codable
  with `decodeIfPresent`, always encoded; not in `configId` or `configurationHash`): the maintainer decided on
  2026-12-16 that it stays off until the protocol has been run. Without it an iCloud folder behaves as in 2.4 (hidden
  staging file in the folder, then rename). The SMB `.remoteStaged` path is unchanged and still automatic.
- **Housekeeping and preflight (2.5.0, I-79, I-80).** `OutputMaintenance.removeStaleStaging(in:olderThan:recursive:)`
  (public) deletes `.mosaickit-*` regular files at least `age` old (`age` is raised to the 5-minute floor
  `minimumStagingAge`; default `defaultStagingAge`, 24 h) and returns a `StagingSweepResult` (`removed`,
  `removedBytes`, `skippedRecent`, `skippedInUse`, `removedCount`). It never touches a file in this process's live
  registry (`OutputStaging`), a file another process of the user holds open (`proc_listpidspath`, macOS only; the
  age is the only guard on iOS), or a younger one. The scene sidecar and manifest are not staging names.
  `MosaicConfiguration.staleStagingMaxAge` and `PreviewConfiguration.staleStagingMaxAge` (default 24 h, `nil` turns it
  off) drive the automatic sweep, which runs **only in the three coordinator batch methods**
  (`generateMosaicsforbatch`, `generateMosaicsForFiles`, `generatePreviewsForBatch`), once, off the actor, over
  `plan.entries.map(\.directory)` plus the local staging folder, not recursively. A single `generate` call and an
  animation sent to its own folder by `animationOutputDirectoryTemplate` are not swept: call `removeStaleStaging`
  yourself. `OutputPreflight` checks, after the skip decision, that the nearest existing ancestor of the folder is a
  writable directory (`MosaicError`/`PreviewError.outputNotWritable(URL)`) and that the volume has
  `minimumFreeSpace` bytes (`insufficientDiskSpace(URL, availableBytes:, requiredBytes:)`; the "important usage"
  capacity, else the plain one; a volume that says nothing passes). Mosaic: `minimumFreeSpace == nil` checks only
  writability. **Preview: `nil` means 500 MiB for every export mode (not only ffmpeg), `0` turns the check off.** A
  strategy that stages locally is checked on the temporary volume as well. The same checks run in
  `validateOutputLocation(for:)` and as `planOutputs` warnings. In the ffmpeg exporter the temp-folder check uses the
  same code and the same figure: `checkFreeSpace(at:minimumBytes:)` now throws `PreviewError.insufficientDiskSpace`
  (it was `invalidConfiguration`) and honors `minimumFreeSpace` (a custom figure, or `0` for off) instead of a fixed
  500 MB.
- **File metadata (2.5.0, I-81).** `fileMetadata: OutputFileMetadata` on both configs, all off by default; it does not
  change `configId` or `configurationHash`. `copySourceDates` gives the output the source's creation and
  modification dates; `embedSourceInfo` writes `MosaicKit <version>` and the source's file name; `includeSourcePath`
  writes the full path or URL instead (off by default; no effect alone); `finderTags` sets Finder tags (macOS only,
  decodable everywhere). **Two moments:** the stamp is written by the encoder into the *staging* file (XMP
  `xmp:CreatorTool` and `dc:source` plus the TIFF `Software` tag through `ImageFileWriter` for HEIC, JPEG and PNG
  stills and for a GIF's first frame; for preview movies `exportSession.metadata` / SJS `metadata:` get a software
  item and a `Source: <name>` description item, and `.ffmpeg` gets `-metadata comment=<source> · <tool>`), so it is
  in the file from the first byte. **Dates and Finder tags are set on the published file** by
  `OutputFileMetadata.finish`, after `commit`, never on the staging file. MP4 drops the common `source` metadata
  item, hence the description item. Cannot carry it: a WebP still, a HEICS animation and an animated WebP (the WebP
  encoder is injected and writes pixels only) give `OutputWarning.sourceInfoNotEmbedded(format:)`; a remote source
  gives `.sourceDatesUnavailable`; iOS gives `.finderTagsUnavailable`. A skipped output is left untouched (a preview
  that was already there gets neither dates nor tags); a failure is logged (`file-metadata`) and never fails the run.
  The plan lists the kinds per output (`PlannedOutput.metadata`) and the manifest records what was applied
  (`OutputManifest.Output.metadata`, `[String]`, `decodeIfPresent`, `formatVersion` stays 1).
- **Bookmarked output folders (2.5.0, I-82; finding O-16).** See §2.9. `OutputLocation.bookmarking(_:)` creates the
  bookmark (the app must hold the grant now, usually from an open panel), `refreshed()` follows it. The plain
  `outputdirectory` / `outputDirectory` / `ffmpegTempFolder` keep working; the location wins when both are set. A
  bookmark that no longer resolves falls back to `url`.

#### Design history & future requirement (maintainer input, 2026-09-25)

> The previous version published no-overwrite outputs **atomically**. That approach used
> `link(2)` to claim the final name, which is the only POSIX way to get atomic no-clobber
> without a placeholder. It **failed on mounted SMB shares**, where `link` returns `ENOTSUP`.
> PR #30 (`f466dc8`, "Fix non-overwrite output publish failing on SMB shares") therefore
> replaced it with the current `fopen("wx")` + `rename` sequence.
>
> **Status (2.5.0): implemented** as `OutputStrategy` (I-4, plan F-4); the table below is the earlier analysis and
> the section "Publication" above is what the code does. Decision D6 deferred iCloud until Q14 is measured; the
> `.coordinated` strategy was built anyway and is **not measured on a real iCloud volume**, nor is the SMB path
> (**Q14 stays open**). *Correction (2.5.1, I-83):* `.coordinated` is opt-in (`coordinatedPublication`, default
> `false`) until Q14 is measured, which is closer to what D6 decided.
>
> **Future feature (planned; now done in code, unmeasured):**
> - publication should be **truly atomic when writing to local volumes**;
> - a **separate strategy must be chosen for remote mounted volumes**:
>   - non-atomic may be acceptable;
>   - or stage in a *local* temp folder and then copy.
> - **iCloud-replicated folders may raise similar issues** (unconfirmed; to investigate).

Analysis that supported that feature (written before 2.5.0; the code now follows it, but nothing was validated on a real share or iCloud folder):

| Destination | How to detect | Suggested publish strategy | Notes |
|---|---|---|---|
| **Local APFS/HFS+** | `URLResourceValues.volumeIsLocal == true` | *overwrite:* same-directory staging + `rename(2)` (as today), or `FileManager.replaceItemAt`. *no-overwrite:* same-directory staging + **`renamex_np(src, dst, RENAME_EXCL)`**, which is atomic no-clobber with **no placeholder**. Gate on `URLResourceValues.volumeSupportsExclusiveRenaming`. | Removes today's placeholder race locally. Falls back to `link(2)` where exclusive rename is unsupported but hard links are. |
| **SMB / AFP / NFS mounts** | `volumeIsLocal == false`, `volumeSupportsExclusiveRenaming` probably false, `link` → `ENOTSUP` | 1) **Encode into a local temp dir**. Encoders like `CGImageDestination`, `AVAssetExportSession`, and ffmpeg do random-access writes (e.g. the MP4 `moov` atom with `+faststart`), which are slow and fragile over the network. 2) Copy the finished file sequentially to a hidden staging name *in the destination directory*. 3) Publish: *overwrite* → `rename` (atomic on the server for SMB2 same-share renames); *no-overwrite* → either accept a check-then-rename TOCTOU window (documented, non-atomic), or keep the `fopen("wx")` claim but **delete the placeholder if the rename fails**, and make skip-if-exists treat **zero-byte files as not done**. | Also removes the partial-file risk if the connection drops mid-encode. Costs local temp space (the ffmpeg path already needs ≥ 500 MB). |
| **iCloud Drive / FileProvider folders** (implemented as **opt-in**, `coordinatedPublication`, since 2.5.1) | `URLResourceValues.isUbiquitousItem == true` (or the path is inside a ubiquity container / `~/Library/Mobile Documents`) | Stage **outside** the synced folder (local temp), then publish inside an **`NSFileCoordinator`** write (`.forReplacing`) using `FileManager.replaceItemAt` / `moveItem`. | Risks with today's approach (plausible, unverified): (a) the sync daemon may pick up the hidden `.mosaickit-*` staging file or the zero-byte placeholder and upload them; (b) uncoordinated writes can race the daemon and produce conflict copies ("name 2.heic"), especially when several devices write the same path; (c) evicted (dataless) outputs still pass `fileExists`, which is correct for skip-if-exists. Needs testing on a real iCloud Drive folder. |

Implementation notes for that work (all implemented in 2.5.0 unless marked):

- `OutputTransaction` is the single choke point: mosaic, animation, the three preview
  exporters, thumbnails, the manifest and the scene sidecar use it. The strategy enum (`.localAtomic`, `.remoteStaged`,
  `.coordinated`, the last one only when `coordinatedPublication` is on), chosen once per destination from `URLResourceValues`,
  covers every producer except thumbnail export, which has no configuration and always publishes locally.
- It decides where the **staging file** lives *before* encoding starts (`OutputTransaction.init`); `stagingURL`
  is in the destination directory only for `.localAtomic`.
- Keep `MosaicError.fileExists` semantics for lost no-overwrite races (kept).
- Make the skip-if-exists checks in `MetalMosaicGenerator.generate` and
  `PreviewVideoGenerator.generate` ignore zero-byte files (or files older than a staging
  marker). This closes the placeholder race regardless of strategy. *(Done in 2.3.0: the checks
  go through `ExistingOutputResolver.fileState`, and a failed rename unlinks the claim.)*

- **Tests:** `OutputTransactionTests` (no-overwrite publishes when free; throws `fileExists`
  when taken). `MosaicConfigurationTests` (path and filename determinism, templates,
  `createOutputSubdirectory`). `MosaicPipelineReliabilityTests` (no-overwrite preserves the
  previous artifact). 2.3.0: `OutputPathCharacterizationTests` (pins the 2.2 names and folders
  before the refactor), `OutputPathCorrectionTests` (I-63…I-66, I-71), `ExistingOutputPolicyTests`
  (policies, resume by pattern, empty files, suffix races, thumbnails, `isGeneratedOutput`),
  `OutputPlanTests` (states, collisions, warnings, sidecars, coordinators, validation). 2.4.0:
  `NamingPhase2Tests` (six suites: tokens, mirror and layouts, sanitization, animation, `configId` and constraints,
  manifest and `skipIfUnchanged`). 2.5.0: `OutputStrategyTests` (decision table, no-clobber fallbacks, remote staging,
  cancelled copy, coordinated publication, `coordinatedIsOptIn` (2.5.1, I-83), an animation through every strategy; all with forced strategies or
  capabilities), `OutputMaintenanceTests` (sweep rules, live registry, config default, batch sweep),
  `OutputPreflightTests` (read-only folder, `minimumFreeSpace`, the 500 MiB preview floor, ffmpeg check, plan
  warnings), `OutputFileMetadataTests` (defaults, plan, XMP in HEIC/JPEG/PNG and GIF, dates, skipped output, preview
  movie items), `OutputLocationTests` (Codable, including `coordinatedPublication`, bookmark following a renamed folder, fallback, no bookmark in the
  manifest). **No test covers a real SMB share, a real iCloud folder, a sandboxed grant or an interrupted copy
  to a share; those are the manual protocol below.**

#### Manual test protocol: SMB and iCloud (Q14)

**None of these steps has been run.** (The iCloud part needs `coordinatedPublication = true` on the configuration since 2.5.1;
without it an iCloud folder is published as in 2.4 and the steps below do not apply to it.) The `.remoteStaged` and `.coordinated` strategies, and the claim fallback on
SMB, are covered only by tests that force a strategy on a local folder. Run this before trusting them, and record
the results in §6.2 (Q14) and in the plan's §8 (O-5).

The kit has no log or API that names the chosen strategy. Read it from where `.mosaickit-*` files appear while a
run is in progress (`ls -la` in the destination and in `$TMPDIR/MosaicKitStaging`): in the destination folder only is
`.localAtomic`; in `$TMPDIR/MosaicKitStaging` is `.remoteStaged` or `.coordinated`; a hidden copy in the destination
*as well*, during the commit, is `.remoteStaged`. The copy happens at commit, so a long preview (several hundred
megabytes) is the easiest way to see it.

*Setup (both):* a build with the five 2.5.0 commits; five or more source videos, one of them long enough for a large
preview (a 4K clip of 10 minutes or more); `OSLog` open on subsystem `com.mosaicKit` (categories `output-maintenance`,
`file-metadata`); a `MosaicConfiguration` with `format = .heif` and a `PreviewConfiguration` with `.native` export.

1. **SMB share (and NFS or AFP if available)**
   1. Mount the share in Finder (`smb://host/share`); check `mount | grep smbfs`. Make a destination folder on it.
   2. Run a batch of five videos with `outputdirectory` on the share and `existingOutputPolicy = .skip`, then again,
      then with `.overwrite` and with `.uniqueSuffix` (`name_2`, `name_3`, …). Expected: a first run writes five
      files; the second run skips all five; `.overwrite` replaces the five; `.uniqueSuffix` writes five `_N` files.
      After each run: `ls -la` the folder, expect no `.mosaickit-*` and no zero-byte file.
   3. Watch the strategy during a run: `.mosaickit-*` appears in `$TMPDIR/MosaicKitStaging`, then a hidden copy in the
      share's folder, then the final name. Note which no-clobber method the share used (`volumeSupportsExclusiveRenaming`
      and `volumeSupportsHardLinks` from `URL.resourceValues`; on SMB expect the claim).
   4. Preview batch, same policies. Record the timing of encode versus copy for the large preview.
   5. **Kill the app mid-copy** (`kill -9`, or pull the network) during the commit of the large preview. Expected:
      the final name is absent (or the previous output is intact with `.overwrite`), and a `.mosaickit-*` file stays in
      the share's folder and/or `$TMPDIR/MosaicKitStaging`.
   6. Wait or backdate: `touch -t <yesterday> <file>` (or set `staleStagingMaxAge = 300` for the test; the floor is 5
      minutes). Start a batch. Expected: the leftovers are deleted before the batch writes, a file written by another
      live process is not, and `StagingSweepResult` / the `output-maintenance` log says how many.
   7. Compare timings with the same batch on a local folder, and with `OutputStrategy` forced local if you can
      (a test hook only): the cost of the staged copy is the number to record.
2. **iCloud Drive** (`~/Library/Mobile Documents/com~apple~CloudDocs/<folder>`; also one `~/Library/CloudStorage/...`
   File Provider folder such as Dropbox)
   1. Set `coordinatedPublication = true` (it is off by default), then run the same batch with `.skip`. Expected: staging in
      `$TMPDIR/MosaicKitStaging`, never a hidden `.mosaickit-*` in the iCloud folder. Optionally run it once with the default
      (`false`) to see the 2.4 behavior for comparison: the hidden file is in the folder.
   2. `brctl log -w` (or Console, process `bird`) during the run: check that no `.mosaickit-*` name and no zero-byte
      file is uploaded, and that no conflict copy (`name 2.heic`) appears. List the folder afterwards.
   3. Run again: everything is skipped. Run with `.overwrite` twice in a row and check for conflict copies.
   4. Eviction: right-click a finished output, "Remove Download", rerun with `.skip`. Expected: skipped (an evicted
      file still exists), nothing re-downloaded or regenerated. Rerun with `.skipIfUnchanged` and `writeManifest` and
      check the manifest next to it.
   5. Two Macs signed in to the same iCloud account: start the same batch on both at the same time, with `.skip` and
      with `.uniqueSuffix`. Record conflict copies, `fileExists` errors, duplicate work.
   6. Kill the app mid-run; check for leftovers in the iCloud folder and in the staging folder, then the sweep.
3. **What to record:** macOS version, file system and `mount` line, the strategy seen, the no-clobber method that
   worked, timings (encode, copy, total) against a local run, any leftover or conflict file, the `brctl` lines for
   anything unexpected, and whether the sweep removed exactly the dead files. Update Q14 with the answer; if a path
   misbehaves, open a register row and keep the strategy off that destination type until it is fixed (for iCloud it is off
   already; once it passes, the maintainer decides whether to make it the default).

### F13 — Up-front validation & typed errors

- **Purpose:** fail in milliseconds with an actionable message, instead of after minutes of
  decoding or encoding.
- **Rules:**
  - `DensityConfig.validate`: factors finite, > 0, and small enough to convert.
  - `MosaicConfiguration.validate`:
    - density;
    - `width > 0` and `width × height × 4` addressable;
    - quality 0…1;
    - fps in (0, 240];
    - spacing ≥ 0 or −1 (automatic), border ≥ 0;
    - shadow values finite, opacity 0…1;
    - fixed header height > 0;
    - DNA height ≥ 0;
    - watermark opacity 0…1 and scale > 0;
    - all colors in 0…1;
    - WebP registered when needed;
    - **`.fixedGrid` (G-1)**: `layout.grid` present; 1…50 rows and columns; at most 1000 cells; tolerance finite in 0…0.25; minimum fill finite in 0.1…1; at least 4 cells when animating; frame width `(width − (columns−1)·4)/columns − inset ≥ 40` (inset = `max(0, round(spacing) − 4)`) with the largest usable column count in the message; in the fixed-aspect modes the frame height in a `width/aspect` canvas `≥ 40` too; every fit mode validates (the `fitModeUnavailable` issue is no longer produced). The checks that need the video run in `planMosaic` (G-2): unknown dimensions, and `planFixedGrid`'s infeasible issues, as `invalidConfiguration`/`invalidVideo`.
  - `PreviewConfiguration.validate`:
    - density;
    - target duration finite, > 0, and representable;
    - minimum extract duration > 0;
    - max speed ≥ 1;
    - quality 0…1;
    - `.ffmpeg`: macOS only, no timestamp overlay, CRF 0…51;
    - `.native` + explicit Passthrough + overlay → error.
  - `VideoInput.validate`: finite positive duration and dimensions; fps > 0 if present; size
    ≥ 0.
  - Naming rules (2.4.0, I-74, I-76, I-78; listed in `constraints`): mosaic and preview reject `fullPathInName`
    with `mirrorSourceTree`, `outputFolderLayout == .template` without an `outputDirectoryTemplate`, and
    `.skipIfUnchanged` without `writeManifest`; a preview also rejects `.configurationSubfolder`; a mosaic
    rejects `animationLoopCount` outside 0…65 535.
  - `validateOutputLocation(for:)` (mosaic and preview, I-30): the resolved output directory
    must be a file URL, so a remote source needs `outputdirectory` / `outputDirectory`. Called by
    `MetalMosaicGenerator.generate` and `PreviewVideoGenerator.generate`. Since 2.3.0 (I-71) it
    also plans the names without touching the disk and throws `invalidConfiguration` when a
    folder or file name is over 255 UTF-8 bytes (which the volume would refuse after minutes of
    work). `..` segments are only a warning in `planOutputs`.
  - `DensityConfig` decoding validates too, and **decodes factor-only legacy payloads** by
    matching the known presets.
- **Gaps:** width ≤ 16,384 and duration ≥ 5 s are enforced only during generation.
  `validate()` does not cover unmatched native quality (Passthrough), SJS or ffmpeg
  aspect-ratio issues.
- **Error types:** §2.8.
- **Tests:** `InputValidationRegressionTests`, `ErrorTypesTests` (descriptions for every case,
  including the unused `VideoError` and `LibraryError`), `MosaicConfigurationTests`,
  `PreviewConfigurationTests`.

### 3.14 Cross-feature interaction matrix

Rows depend on columns. "●" = hard runtime dependency, "○" = optional or config-driven, blank =
none. F11 was removed in 2.0.

| ↓ uses → | F1 | F2 | F3 | F4 | F5 | F6 | F7 | F8 | F9 | F10 | F12 | F13 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| **F1 Discovery** |  | ● |  |  |  |  |  |  |  |  |  |  |
| **F3 Mosaic** |  | ● |  | ● | ● | ○ | ○ |  |  |  | ● | ● |
| **F5 Overlays** |  | ● (header fields) |  | ● (cell sizes) |  |  |  |  |  |  |  |  |
| **F6 Animated** |  | ● |  | ● (thumbCount) |  |  | ○ |  |  |  | ● (mosaic name) | ● |
| **F8 Preview** |  | ● |  |  |  |  |  |  | ● |  | ● | ● |
| **F9 Export** |  |  |  |  |  |  |  |  |  |  | ● |  |
| **F10 Batch** | ○ (`ForFiles`) | ● | ● |  |  |  |  | ● |  |  |  |  |

**Shared-code hotspots.** A change to any of these affects several features at once:

| Hotspot | Features affected |
|---|---|
| `OutputTransaction` + `OutputStrategy` | F3, F6, F8, F9, F12 (and thumbnail export, the manifest and the scene sidecar; modes `.replace`, `.exclusive`, `.uniqueSuffix`, 2.3.0; a strategy per destination since 2.5.0, so `stagingURL` may be outside the folder) |
| `OutputMaintenance`, `OutputPreflight` (2.5.0) | F10 (the batch sweep runs in both coordinators), F3, F8, F13 (`validateOutputLocation`), F12 (`planOutputs` warnings); the preflight runs in `generate` after the skip decision |
| `OutputFileMetadata` + `OutputFileMetadataApplier` (2.5.0) | F3 (`ImageFileWriter` stamp), F6 (GIF first frame), F8/F9 (movie items, ffmpeg `-metadata`), F12 (plan, manifest) |
| `OutputLocation`, `OutputGrants` (2.5.0) | every entry point of F3, F8, F10, F12, F13 resolves it first; `effectiveOutputDirectory` is the one place the folder is read |
| `OutputPathResolver`, `ExistingOutputResolver`, `OutputNaming.DefaultName` (2.3.0) | F3, F6, F8, F10 (collision plan), F12, F13 (name length); the thumbnail export. One change to the name grammar moves every default name |
| `DensityConfig` | F4 frame count, F8 clip count, and the folder/filename hash |
| `VideoInput.id` | progress and cancellation keys in F3, F8, F10 |
| `ThumbnailProcessor.calculateExtractionTimes` | F3 and F6 frame times, and which tiles color the F3 background |
| Mesh background (`MosaicPalette`) | F3 image, and F5 header text color when `textColor` is `nil` |
| `PreviewGenerationLogic.calculateExtractTimestamps` | F8 clip times (same 20/60/20 policy, separate implementation) |
| `ShotPlanner` + `SceneAnalyzer` (`Sources/Scenes/`, 2.1) | F3 cell times and F8 extracts when `scenes` is on (hard dependency on F2 for the source URL); also F12 names (`+sc`, `{scenes}`) and F13 (`minimumShotDuration`, animated-export rejection). Off: no call is made |

### 3.15 How the features combine into product capabilities

| Capability (what an app offers) | Features chained | Typical call sequence |
|---|---|---|
| "Index my video library with contact sheets" | F1 → F2 → F10 → F3/F4/F5 → F12 (skip-if-exists) | `discoverVideos` → `createDefaultMosaicCoordinator()` → `generateMosaicsforbatch` → re-run later; finished files are skipped |
| "Hover/scrub teaser in a grid UI" | F2 → F3 (`.gifOnly`) → F6 (+F7) | `MetalMosaicGenerator().generate(…gifMode: .gifOnly, animatedFormat: .webp)` after `MosaicKitWebP.register()` |
| "Quick look at a long video" | F2 → F8 composition | `PreviewVideoGenerator().generateComposition` → `AVPlayer(playerItem:)` |
| "Share a highlight reel" | F2 → F8 → F9 → F12 | `PreviewGeneratorCoordinator().generatePreview` (with retry and foreground gate on iOS) |
| "Background/unattended processing" | F10 + lifecycle flags | `enableAppLifecycleMonitor = false`, `enableExportRetry = false` (daemon), or `BGContinuedProcessingTask` on iOS (DocC `BackgroundProcessing`) |
| "Archive to a NAS" | F12 on SMB | Works since PR #30, with the non-atomic no-overwrite caveat. See the F12 design note for the planned strategy. |

### 3.16 Phase 3 wrap-up

**New findings in Phase 3.** Each needs verification in Phase 4 before being called a bug.

1. **The ffmpeg scale filter distorts non-16:9 and portrait video.** It clamps width and height
   independently (F9).
2. **The ffmpeg HEVC path forces 30 fps** and a p010le pixel format (F9).
3. **SJS with `sJSExportPresetName` explicitly set to `nil`** falls back to exact quality
   matching, so 0.8 gives H.264 Baseline, while `PreviewExportDescription.sjs` still reports
   HEVC. *(Corrected in Phase 5: the default config is HEVC and is described accurately.)*
   *(Fixed in F-8b, I-6/I-7: one `PreviewQualityTier` resolver feeds the exporter and the description, and the writer uses the composition's render size.)* (F9)
4. **Native `exportPreset(quality:)`**, used only when `exportPresetName == nil`, which is not
   the `init` default (HEVC 1920×1080): 0.7 → 1080p **H.264** (the comment says HEVC). The
   MediumQuality branch can never be reached. Unmatched values fall back to Passthrough (F9).
   *(Fixed in F-8b, I-5: ranges; 0.7 stays H.264 1080p, and the comment is corrected.)*
5. **`MetadataField.colorPalette` never renders** (no swatch colors are passed) (F5). *(Fixed in F-8d, I-10.)*
6. **The default `VisualSettings.addShadow = true`** routes every frame through a CPU shadow
   render (F5 performance).
7. **The rounded-corner and vignette treatment is always applied**, even with labels off (F5).
8. **`.dynamic` layout** could overlap rows, produce negative scale for large counts, and clip
   wide rows (F4). *(Fixed in F-7, I-8: deprecated and laid out as `.custom`. Removed in 2.0.)*
9. **`.auto` layout** mixed points and pixels, and yielded an empty layout (error) on iPhone
   (F4). *(Fixed in F-7, I-9: pixels throughout, count floored at 4.)*
10. **`LayoutConfiguration.spacing` is a layout input for `.auto`, `.classic` and `.custom` (I-54)**, and a render inset for `.fixedGrid` and `.uneven` (F4).
11. **`discoverVideos` fails the whole scan on one undecodable file**, and the extension list
    includes formats AVFoundation usually can't read (F1). *(Addressed in F-8c, I-17: `discoverVideosReportingFailures` reports per-file failures; `discoverVideos` is unchanged.)*
12. **Fixed in F-3 (I-11): the `{aspectRatio}` template token inserted a colon** (e.g. `16:9`) into directory and
    file names. On macOS, a colon is shown as `/` in Finder and is invalid on SMB and exFAT
    (F12).
13. **`GenerationJobController`:** untested, never frees records, and a job cancelled before it
    runs is stuck in `.cancelling` and can't be retried (F11). *(Removed in 2.0.)*
14. **No end-to-end preview export test runs in CI** (F8).
15. **Output publication strategy:** the maintainer confirmed the history and the future
    requirement (local atomic; remote strategy; iCloud to investigate). See the F12 design note.

**Open questions (carried to the state block):**
- Q11 actor-serialization impact.
- Q12 rotated sources.
- Q13 verify items 1–3 with real exports.
- Q14 iCloud Drive behavior with hidden staging files.
- Q15 what "pause (concurrency=0)" does in the cancellation tests versus the coordinator code.

**Next steps (Phase 4):** consolidate "Things you must know before changing code":
- verify the suspected bugs where possible (static reasoning, unit-level checks);
- rank risks by impact;
- write the performance notes (shadow CPU path, actor serialization, second decode pass for
  animations, unbounded stream);
- write the security notes (ffmpeg path, watermark URL, security scopes);
- list the hard-coded business rules (5 s minimum, 20/60/20 sampling, 800-frame cap, 500 MB
  temp, timeouts).


## Part 4 — Things You Must Know Before Changing Code

> This part consolidates the findings from §1.10, §2.12, and §3.16 into verified, prioritized,
> actionable guidance. Each item is checked against the code.
>
> **Verification status legend**
> - **Confirmed (static):** the code path makes the behavior certain.
> - **Confirmed (simulated):** the Swift arithmetic was re-run in Python on real inputs
>   (scripts reproduced below).
> - **Confirmed (API):** follows from documented Apple API semantics.
> - **Suspected:** needs a runtime check on Apple hardware.

### 4.1 The rules card (read this first)

1. **`OutputTransaction` is shared by eight producers** (mosaic, animation, thumbnail export, the
   three preview exporters, the manifest and the scene sidecar). Any change affects all of them. Since 2.5.0 it
   chooses an `OutputStrategy` per destination (§F12). The exclusive paths (`.skip`, `.fail`, `.uniqueSuffix`)
   claim the name with `renamex_np(RENAME_EXCL)`, then `link(2)`, then the `fopen("wx")` placeholder, chosen per
   volume with a runtime fallback on `ENOTSUP`/`EINVAL`, because `link(2)` fails on SMB: never reduce them to
   one call. Producers write to `stagingURL` (it is not always in the destination folder) and publish with
   `commitAsync()`; don't call the synchronous `commit()` from an actor for a producer that can reach a share.
   Keep `MosaicError.fileExists` semantics: it is what a lost race, and `ExistingOutputPolicy.fail`, throw.
2. **Add new `Codable` fields with `decodeIfPresent` plus a default.**
   `MosaicConfiguration.init(from:)` uses `decode` for most keys, so configs persisted by older
   versions stop decoding when a required key is added. Follow the `createOutputSubdirectory`
   precedent.
3. **Never rename enum raw values that are persisted.** This includes `SjSExportPreset`
   ("HEVC High" is an H.264 preset), `nativeExportPreset`, `AspectRatio` ("16:9"),
   `LayoutType`, `DensityConfig.name`, and `OutputFormat`. They appear in saved configs **and in
   output folder and file names** (`configurationHash`). Renaming them orphans existing outputs
   from skip-if-exists.
4. **Changing `configurationHash`, `generateFilename`, or the templates changes where outputs
   land.** Every existing library then looks "not generated" and is regenerated. The default
   names are also a **grammar** (`<name>_mosaic_<yyyy-MM-dd_HH-mm-ss>[_N].<ext>`, `_preview_`):
   `OutputNaming.DefaultName` parses it for resume-by-pattern (`.skip`, `.fail`) and for the
   public `OutputNaming.isGeneratedOutput(_:)`. Changing the markers, the timestamp format or the
   `_N` counter breaks both for existing libraries (2.3.0). The animation's name is a grammar too since 2.4.0
   (`<name>_<nochange|large|small>_<fps>fps_<timestamp>[_N]`); the parser keeps reading the earlier
   `<size> -<mosaic name>` form, so libraries written before 2.4.0 are still recognized.
5. **Every `try await task.value` on a tracked task needs `withTaskCancellationHandler`.** Long
   loops need `try Task.checkCancellation()`. Cancelled work must be reported as `.cancelled`,
   never `.failed` (CLAUDE.md contract, §2.7).
6. **Don't add synchronous heavy work to `MetalMosaicGenerator`'s actor.** Its tracked task
   inherits actor isolation (§2.6). Also avoid blocking calls (`waitUntilCompleted`, semaphores)
   in async code; they starve the cooperative pool, and this is already the cause of a flaky
   test (§4.3).
7. **Main-actor hops in preview export** (`@MainActor` on native/ffmpeg/composition) mean hosts
   must not block the main thread.
8. **Validation lives in `ConfigurationValidation.swift`, not in coordinators.** A new option
   with numeric or combination constraints must be validated there, and ideally rejected before
   any decode.
9. **Frame sampling policy is duplicated.** The 20/60/20 split over 5–95 % exists in
   `ThumbnailProcessor.calculateExtractionTimes` and
   `PreviewGenerationLogic.calculateExtractTimestamps` (the dead `MetalMosaicGenerator` copy was
   removed in S-1). Change them together, or unify them (plan S-7). A **fixed grid** (G-3) is the
   exception: it samples with `FrameSamplingPolicy.uniform` (cell-centered, equal time steps over
   5–95 %, so a 1-cell grid shows the middle of the video), also for its animation frames. So does
   **`.auto`** (I-50), unless `forIphone: true` replaces it (`MetalMosaicGenerator.samplingPolicy`
   goes through `effectiveLayoutType`). With scenes on, both are replaced by `ShotPlanner` times
   (rule 15), so a change to the legacy policy does not touch them.
10. **Mosaics are strict:** any undecodable frame fails the whole job. If you add a best-effort
    mode, make it explicit in config (spec.md requirement).
11. **`VideoInput.id` is identity for progress and cancellation.** The mosaic coordinator keys
    state by it, so don't run two concurrent jobs on the same `VideoInput` through one
    coordinator. Use `withID(_:)` to fork identity.
12. **WebP is injected.** Core must never import `webp`. `animatedFormat` defaults to `.webp`,
    so animation requires `MosaicKitWebP.register()` or another format.
13. **Preview quality → preset mapping uses exact floats** (native and SJS). *(Fixed in F-8b, I-5/I-6/I-7: ranges.)* It is only reached
    when the preset properties are `nil`: native after decoding an old config or explicit
    `nil`; SJS only after explicit `nil`. The `init` defaults are HEVC 1920×1080 (native) and
    `.hevc` (SJS) (§4.2 I-5, I-6).
14. **CI:**
    - macOS runs `swift test` in parallel with `MOSAICKIT_SUITE_MODE=none`; media-dependent
      suites self-skip.
    - iOS runs `xcodebuild` on the `MosaicKit-Package` scheme with an 8-bit fixture (PR #33).
      Keep test fixtures **8-bit 4:2:0**, because iOS can't decode 10-bit H.264 (I-22).
    - Test code must compile on iOS (no macOS-only Foundation APIs outside `#if os(macOS)`).
    - Only one preview export runs end-to-end in CI (`PreviewExportSmokeTests`, native).
15. **Scenes are opt-in and never change what they are off.** `SceneOptions.mode == .off` must
    give the 2.0.11 plan, names and `configurationHash` byte for byte (golden tests in
    `SceneConfigurationTests`). With scenes on, the count of cells or extracts never changes, a
    missing or failing detector is a typed error (never a silent legacy fallback), and the sidecar
    `.scenes.json` is never an input to planning, only the cache is. The detector id or version
    must not appear in names. Core imports no ML framework; detectors are registered.
16. **Docs drift:** `MosaicKit-DeepDive.md` is stale, and parts of the README are wrong (§1.9).
    `CLAUDE.md` and `AGENTS.md` were rewritten on 2026-09-26 and must stay mirrored. Update docs
    when you touch the corresponding area.
17. **Output names have one resolver and one existence decision.** Resolve folder and file names
    through `OutputPathResolver`, and decide what to do with an existing file only through
    `ExistingOutputResolver` (via `plannedEntry`), so `planOutputs(for:)` and the generators can
    never disagree. Don't add a second `fileExists` check to a generator.

### 4.2 Verified issue register

Severity reflects user-visible impact: **High** = wrong output or data loss for common inputs;
**Medium** = wrong output for specific inputs, or a broken advertised option; **Low** =
robustness, performance, or cosmetic.

| ID | Area | Issue | Status | Severity | Evidence | Fix sketch |
|---|---|---|---|---|---|---|
| I-1 | F2/F3 | **Rotated (portrait phone) videos get landscape layout cells.** Frames arrive rotated and are then **stretched**. | **Fixed (F-1)**: `VideoMetadataExtractor` loads `preferredTransform` with `naturalSize` and stores the absolute transformed size, so `VideoInput.width/height` and the header "Resolution" are display dimensions. **Test:** `RotatedSourceTests` (the `withKnownIssue` wrapper is removed). | **High** | `AVAssetTrack.naturalSize` is untransformed; `VideoMetadataExtractor` stores it as width/height; `AVAssetImageGenerator.appliesPreferredTrackTransform = true` rotates frames; `renderFrame` scales each frame to the exact cell size (`scaleTexture` ignores aspect). The decoder's `maximumSize` also fits the rotated frame inside the landscape box, so it is downscaled **and** blurred. | Applied `preferredTransform` to `naturalSize` in the extractor (abs of the transformed size), as `buildVideoComposition` does. |
| I-2 | F9 | **ffmpeg scale filter distorts** non-16:9 and portrait sources. | **Fixed (F-2)**: `scaleFilter` now bounds the box with `min()` per axis (W/H swapped when `ih > iw`), then `force_original_aspect_ratio=decrease:force_divisible_by=2`. Checked with ffmpeg 9: 3840×1600 → 1920×800, 2160×3840 → 1080×1920, 1280×720 unchanged. **Test:** `FFmpegArgumentsTests` (argument arrays; real encodes of 16:9, 21:9 and the rotated fixture when ffmpeg is installed) | **High** (ffmpeg users) | `ExportMaxResolution.scaleFilter` = `scale='min(W,iw)':'min(ih,H)'` clamps each axis independently. 3840×1600 → 1920×1080; 1080×1920 → 1080×1080. | `scale=w='min(W,iw)':h='min(H,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2`, with W/H swapped for portrait (as `buildVideoComposition` does). |
| I-3 | F9 | **ffmpeg HEVC forces `-r 30`** (and `-pix_fmt p010le`). | **Fixed (F-2)**: no `-r` (source rate kept); `-pix_fmt yuv420p10le` for libx265, `p010le` only for VideoToolbox. Q13: ffmpeg 9 warned and auto-converted `p010le` for libx265, so only `-r 30` changed the output. **Test:** `FFmpegArgumentsTests` | Medium | `buildArguments` adds `-r 30` for `.hevc` / `.hevcVideoToolbox`. | Drop `-r` (keep the source rate), or derive it from the composition's frame duration. Use `yuv420p10le` for libx265 and keep `p010le` only for VideoToolbox. |
| I-4 | F12 | **No-overwrite publication is not atomic, and nothing knew the destination.** Zero-byte placeholder race; placeholder leaked if `rename` fails; one publication path for local disks, SMB shares and iCloud folders. | **Fixed (2.5.0, unreleased; D6, plan F-4):** `OutputStrategy` is chosen once per destination in `OutputTransaction.init` from `URLResourceValues` (`volumeIsLocal`, `isUbiquitousItem`, a path under `Library/Mobile Documents` or `Library/CloudStorage`): `.localAtomic` (staging in the folder; no-overwrite by `renamex_np(RENAME_EXCL)`, falling back to `link(2)`, then to the `fopen("wx")` claim at runtime on `ENOTSUP`/`EINVAL`; overwrite by `rename(2)`), `.remoteStaged` (encode in `MosaicKitStaging`, 4 MiB chunked copy with a cancellation check per chunk and `synchronize()` to a hidden `.mosaickit-` name, then rename; the claim is removed if the rename fails), `.coordinated` (iCloud: temp file outside the synced folder, published inside `NSFileCoordinator(.forReplacing)` with `replaceItemAt`/`moveItem`; **opt-in since 2.5.1, I-83**: 2.5.0 chose it automatically for every iCloud or File Provider folder). `commit()` stays synchronous; `commitAsync(isCancelled:)` offloads the other strategies off the actor (`@concurrent`) and every producer uses it (mosaic, animation through `AnimatedGifGenerator.saveAsync`, native/sjs/ffmpeg previews, thumbnails); the manifest and the scene sidecar go through the transaction too, from `@concurrent` functions. `MosaicError.fileExists` still means a lost race; `.uniqueSuffix` semantics unchanged. **Tests:** `OutputStrategyTests` (forced strategies and capabilities through `@TaskLocal` `OutputStrategy.forced` / `forcedCapabilities`), `ExistingOutputPolicyTests`. | Medium | `OutputStrategy.swift`, `OutputTransaction.swift`, §F12 | **Caveats: the `.coordinated` path and the SMB path are NOT measured on real volumes (Q14; manual protocol in §F12); since 2.5.1 only the SMB one is automatic.** The coordinated no-overwrite path is check-then-move, not atomic; the claim fallback still has its zero-byte window (an empty file counts as absent, 2.3.0). Decision D6 deferred iCloud; it was built anyway, stays unverified and is opt-in (I-83). The probe is cached per folder for 60 s. |
| I-5 | F9 | **Native `exportPreset(quality:)` matches exact floats.** Unmatched values → **Passthrough**; 0.7 → H.264 1080p (the comment says HEVC); the MediumQuality branch is unreachable (duplicate `0.7`). Reached only when `exportPresetName == nil`: **configs decoded without that key** (the decoder uses `decodeIfPresent` with no default) or explicit `nil`. The `init` default is HEVC 1920×1080. | **Fixed (F-8b)**: `exportPreset(quality:)` uses ranges (table in its doc comment); 0.7 keeps the H.264 1080p preset and the wrong "HEVC" comment is gone; the duplicate branch is now the 0.55 MediumQuality step. Only qualities below 0.35 still map to Passthrough. **Tests:** `PreviewConfigurationTests` "Native preset follows ranges". Open: rejecting Passthrough when a composition or audio mix is required (needs a decision). | Low–Medium | `VideoFormat.swift` @L397–416 | Use ranges (`>= 0.95`, …). Decide what the 0.7 mapping should be. Reject Passthrough when a composition or audio mix is required (overlays, resize, speed ≠ 1). |
| I-6 | F9 | **SJS with `sJSExportPresetName` explicitly `nil`** produces H.264 Baseline at 0.8 (exact matching), while `PreviewExportDescription.sjs` reports **HEVC**. *(Corrected: `init` and decoding both default to `.hevc`, so the default config is fine.)* | **Fixed (F-8b)**: `PreviewQualityTier` (ranges) is the single resolver for the SJS exporter's codec and for `PreviewExportDescription.sjs`, which reports "Automatic (from compression quality)" with the tier's codec when no preset is set. **Tests:** `PreviewConfigurationTests` (tiers, description). | Low | `videoSettings(for:…)` matches only 1.0/0.75/0.5/0.25; `PreviewExportDescription.sjs` defaults to `.hevc` when no preset is set | Use range mapping and make the description call the same resolver as the exporter (one source of truth). |
| I-7 | F9 | In the same explicit-`nil` SJS branch, writer dimensions come from `scaleDimensions(naturalSize)`, but the composition renders at the capped `renderSize`. | **Fixed (F-8b)**: the SJS writer always gets the size the video composition renders (`videoComposition.renderSize`, falling back to the estimated `renderSize` without a composition); `scaleDimensions` and the unused width/height/format parameters are removed from `videoSettings`. Review finding: the estimated `renderSize` uses landscape bounds, so for a portrait source under the default cap it was about 607×1080 against a 1080×1920 composition, for explicit presets as well; using the composition's size fixes both paths. No automated test covers it (the portrait fixture is smaller than any cap). | Low | `exportWithSJSSession` | Always pass `renderSize` to `VideoOutputSettings` (as the preset branch already does). |
| I-8 | F4 | **`.dynamic` layout is geometrically broken.** Rows overlap, wide rows are clipped, and the width ignores `config.width`. | **Closed.** Deprecated in F-7 (laid out as `.custom`, broken algorithm deleted); **the case was removed in 2.0**. A stored `"dynamic"` decodes as `.custom`. **Test:** `LayoutProcessorTests`, `MosaicConfigurationTests`. | Medium | Simulation (5120 px, 16:9, pre-F-7): n=107 → canvas width 4737 but widest row 6257 (**clipped**); 40/107 cells taller than their row (**overlap**). | Done. **Decision D4.** |
| I-9 | F4 | **`.auto` fails on iPhone.** It mixes points and pixels; the count is 0, the layout is empty, and it throws "Empty mosaic layout". | **Fixed (F-7)**: `calculateAutoLayout(…screenSize:scale:)` and `calculateMaxThumbnails` work in pixels, each axis has at least one cell, and the automatic count is at least 4. **Tests:** `LayoutProcessorTests` (iPhone-sized, tiny and desktop screens). *Superseded in 2.0.1 (I-41): `calculateMaxThumbnails` is gone and only the screen's shape is used; since 2.0.4 `.auto` works in screen pixels again (I-50)* | Low–Medium | `calculateMaxThumbnails`: 390 pt / (160·3) → 0 columns | Use pixels consistently (points × scale), or points consistently. Floor the count at 4. |
| I-10 | F5 | **`MetadataField.colorPalette` never renders.** | **Fixed (F-8d)**: `makeMetadataHeader` samples `swatchCount` evenly spaced frames when the header has a `.colorPalette` field and passes their average colors to `createMetadataHeader`. The swatches are frame averages, not clustered dominant colors: reusing the background's dominant colors would have meant building the header after the frames stream. **Tests:** `ColorPaletteSwatchTests` (the generator's header differs from a palette-less one; sabotage-checked). ⚡ A/B/A benchmark: no regression (plan §8.1). | Low | The generator never passes `swatchColors` to `createMetadataHeader` | Compute swatches from the dominant colors (already computed for the background) and pass them in. This requires generating the header **after** the first frames. |
| I-11 | F12 | **The `{aspectRatio}` template token inserts `:`** into paths. | **Fixed (F-3)**: both token maps (`generateOutputDirectory`/`animatedOutputURL` and the filename template) render `16-9`. **Test:** `MosaicConfigurationTests` "{aspectRatio} renders with a dash…", and the pinned `3840_S_9-16_classic` path | Low–Medium | `layout.aspectRatio.rawValue` ("16:9") was used verbatim; `configurationHash` already replaced `:` with `-` | Used the hash-style `16-9` in templates (D5). This moves outputs for users of the token and the animation names derived from the mosaic name. |
| I-12 | F8 | **Preview skip-if-exists never matches** with default naming (run timestamp in the filename). | **Fixed (F-3), reversed by choice in 2.0.6** (default previews are named `<name>_preview_<timestamp>` like mosaics; use a `filenameTemplate` to skip existing files): the default name no longer had the run timestamp; `{time}` is an opt-in `filenameTemplate` token. **Tests:** `PreviewConfigurationTests` (deterministic name, `{time}` token) and `PreviewSkipExistingTests` (existing file returned, nothing exported) | Medium | `PreviewConfiguration.generateFilename` | Dropped the run timestamp from the default name (D2). This is a naming change (rule 4): existing default-named previews are regenerated once. **2.3.0:** default names skip again, by pattern (`<name>_preview_*`, I-67). |
| I-13 | F8 | Default `exportMaxResolution` is **1080p**; the README (1.6.2) and code comments say 4K. | **Fixed (S-5)**: one `defaultExportMaxResolutionRaw` constant (property default, macOS 26 init, decoder); the stale "4K" comment is gone and the README 1.6.2 note carries a correction | Low | `PreviewConfiguration.defaultExportMaxResolutionRaw` | Decision D3 (keep 1080p). **Test:** `ConfigurationInitializerTests` checks the 1080p default. |
| I-14 | F11 | **A `GenerationJobController` job cancelled before it runs is stuck in `.cancelling`** and cannot be retried. Records never freed; no tests. | **Closed: removed in 2.0** with the job types (won't fix; deprecated in S-6). | Low–Medium | `GenerationJobs.swift` (deleted) | Decision D1. |
| I-15 | F10 | **Mosaic coordinator keys state by `video.id`.** Concurrent jobs on the same input clobber each other's cancellation and progress. | **Fixed (S-3)**: tasks, handlers and sources keyed per attempt; `activeTasks` is a read-only view by video ID. **Test:** `BatchRunnerTests` "Cancelling a video cancels every concurrent attempt on it" | Low | `attemptTasks[attemptID]`, `attemptSources`, `progressHandlers[attemptID]` | The generator's own `setProgressHandler(for:)` is still keyed by video; two concurrent attempts on one video can swap per-stage progress handlers there (cancellation is unaffected). |
| I-16 | F3/F9 | **Slow ffmpeg cancellation under load** (16–20 s instead of ~4 s). This makes `ffmpegCancellationKillsUncooperativeProcess` fail intermittently in CI. | **Fixed (PR #34, merged)** | Medium | CI logs on PR #32/#33; the watchdog is a `Task` that polls every 2 s and escalates with `Task.sleep` | **Fixed in PR #34**: `DispatchSourceTimer` watchdog on a dedicated queue plus termination from `onCancel`. macOS CI is green, including this test. The native/SJS/passthrough watchdogs moved to the same `DispatchSourceTimer` approach in S-4 (`ExportWatchdog`). |
| I-17 | F1 | `discoverVideos` fails the whole scan on one undecodable file. The extension list includes formats AVFoundation rarely decodes (mkv, webm, avi, wmv, flv, asf). | **Fixed (F-8c)**: new `discoverVideosReportingFailures(in:recursive:metadataConcurrency:)` returns a `VideoDiscoveryReport` (`videos`, `failures`); `discoverVideos` keeps its throwing contract so existing callers are unchanged. **Tests:** `VideoDiscoveryReportTests`. | Low–Medium | `discoverVideos` rethrows the first inspection error | Collect per-file failures (a result type), or skip them with a report. |
| I-18 | F5 | ColorDNA height decoded as 0 (bypassing the init clamp) → strip **silently skipped**. Watermark image load failure → **silently omitted**. | **Fixed (F-8a)**: `ColorDNAConfig` decoding and `applyColorDNA` clamp the height (≥ 8, non-finite → 8); `MetalMosaicGenerator` logs a warning when the strip or watermark is requested but not drawn. **Tests:** `OverlayProcessorTests` (clamping, decoding). Throwing in a strict mode was not added. | Low | `OverlayProcessor` returns `nil`; the generator keeps the un-annotated image | Validate DNA height ≥ 8. Surface overlay failures (log at least, or throw in strict mode). |
| I-19 | F2 | `VideoInput(url:)` (legacy) swallows inspection errors and returns metadata-less inputs. `generateMosaicsForFiles` uses it. | **Fixed (F-8a, docs)**: the `VideoInput(url:…)` doc comment says it never throws and keeps only the supplied values; README "Custom Video Input" shows `VideoSource(url:title:).inspect()`. The legacy initializer is unchanged (`generateMosaicsForFiles` still uses it). | Low | `VideoInput.init(url:…) async` | Prefer `VideoInput(from:)` or `VideoSource.inspect()` in new code. |
| I-20 | F6 | Animated export with `.nochange` holds all full-resolution frames in memory (e.g. 4K × up to 800 frames). | Confirmed (static) | Medium (memory) | `extractFramesForGif` returns `[CGImage]` | Stream frames into `CGImageDestination` / the WebP encoder incrementally, or cap `.nochange` by frame count. |
| I-21 | CI | iOS job used a scheme with no test action; the tests never compiled for iOS. | **Fixed (PR #33, merged)**; #31 closed as duplicate | — | CI logs | Scheme `MosaicKit-Package` + `URL.homeDirectory` in `CombinationTests` + `TEST_RUNNER_` suite-mode forwarding |
| I-22 | F2/F3/F6/F8 + CI | **10-bit H.264 ("High 10") sources cannot be decoded on iOS.** Mosaic and animation jobs fail entirely because extraction is strict. The embedded test fixture is itself High 10, so the 10 embedded-media tests fail on the iOS Simulator (178 run, 10 fail). | Confirmed (fixture `avcC`: `profile_idc 110`, 10-bit luma/chroma; CI: VideoToolbox `err=-8969` on every frame) | Medium (iOS) | CI run on PR #33 @ 85c6d5e; local `avcC` parse | CI: **fixture re-encoded to 8-bit H.264 High in PR #33 (merged)**. **Product: fixed in F-6** — inspection reads the `avcC` profile from the format description and, on iOS, throws `VideoError.unsupportedCodec(url, "H.264 High 10")` (also High 4:2:2 and 4:4:4) before any extraction; the message suggests re-encoding. **Tests:** `VideoCodecSupportTests` (synthetic `avcC` records and format descriptions). No software fallback was added. |
| I-23 | Deps / logging | `swift-log` is declared in `Package.swift` but never imported. The OSLog subsystem is `com.mosaicKit` in most files but `com.mosaickit` in the preview files, which splits Console filtering. | **Fixed (S-1, #38)**: dependency removed; subsystem unified on `com.mosaicKit`. The stale `swift-log` pin left in `Package.resolved` was dropped in #44 | Low | `grep` finds no `import Logging`; `Logger(subsystem:)` strings | Remove the dependency (or adopt it). Unify the subsystem string. Fix the CLAUDE.md logging guidance. |
| I-24 | Codable | `MosaicConfiguration.init(from:)` required most keys (`decode`), so configs persisted by older versions failed to decode when a field was added. | **Fixed (S-5)**: every key added after 1.0 (`overlay`, `gifMode`, `gifSize`, `animatedFormat`, `overwrite`, `gifFps`, `createOutputSubdirectory`) uses `decodeIfPresent ?? MissingKeyDefault`, matching the designated init's defaults | Medium (upgrade risk) | `MosaicConfiguration.swift` decoder | Add new keys to `MissingKeyDefault`, never as a required `decode`. **Test:** `LegacyConfigurationDecodingTests` decodes pinned 1.0.0, 1.3.2 and 1.7.0 payloads plus the minimal one; never edit those fixtures to make it pass. |
| I-25 | Hygiene | Dead or misleading code: `generateallcombinations` ignores the caller's config; unused private helpers in `MetalMosaicGenerator` (`extractFramesWithVideoToolbox`, `calculateExtractionTimes`, `calculateAspectRatio`); unused `MosaicFrameSource`/`makeFrameSource`, `prioritizeVideos`, `VideoError`, `LibraryError`; never-emitted statuses. | **Mostly fixed.** S-1 (#38) removed the unused private helpers and `MosaicFrameSource`. S-6 deprecated the unused public API (`generateallcombinations`, the array-based `ThumbnailProcessor`/`MetalImageProcessor` paths, the job controller, `drawMosaicASCIIArt`, `FFmpegEncodingOptions.forPreview`, two preview-coordinator getters) for removal in 2.0. **2.0 removed them.** The quality cleanup also removed the private image stream, unused preview filename helpers and unused Metal shadow kernel. Still open: `LibraryError` and the never-emitted statuses; `VideoError` stays because F-6 will throw it. | Low | §2.12, §5.4 | Remove, or document as intentionally unused (`MosaicFrameSource` has history, §2.6). |
| I-26 | F8/F9 | **Native preview export stalls mid-encode.** `AVAssetExportSession` stops progressing while state updates keep arriving at a frozen percentage. Reproduced under macOS background scheduling (`PRIO_DARWIN_BG`, `taskpolicy -b`) and under a background QoS clamp (`taskpolicy -c background`). Also seen intermittently in `PreviewExportSmokeTests` on CI (runs 36323934052 on #40; 36732100248 on #45 and 36742667122 on #46, both frozen at exactly 60 % encoding for 120 s) and once locally. | **Mechanism reproduced; CI attributed to the virtual machine (known issue there)**. `ExportStressTests` on the maintainer's M-series Mac: normal priority 0 stalls in 640 exports (fixture and 4K/1080p drone footage, 10 at once plus HEIC/mosaic load); `taskpolicy -b` 6 of 60 (7 of 60 with `allowsParallelizedExport` off, so that flag is not a factor), 0 of 60 after `leaveBackground()`; `taskpolicy -c background` 7 of 60 even after `leaveBackground()` (a process cannot lift a QoS clamp). In one throttled round all 6 exports froze together for 194 s. The `.userInitiated` activity does not prevent it; the maintainer saw the same with backgrounded apps. **CI:** the GitHub macOS runner is a virtual machine and starts tests at utility QoS (logged: `mainThreadQoS=0x11 virtualMachine=true darwinBackground=false`). A utility QoS cap alone does not reproduce the stall on real hardware (0 of 60), and CI stalls always freeze at exactly 60 %, unlike the scattered local positions, so the VM (no real media hardware) is the remaining cause. It cannot be reproduced without a VM. Since #47 the smoke test records `exportStalled` as a known intermittent issue **only when `kern.hv_vmm_present` reports a VM**; on real Macs, and for any other error, it fails | Medium (apps exporting in the background; CI reliability) | `ExportStressTests`, CI logs above | Product (roadmap #12): the library never changes its host's scheduling; apps should export while active, and the macOS stall retry in `PreviewGeneratorCoordinator` could wait until the app is active again, as iOS waits for foreground. |
| I-27 | F9 | **`runFFmpeg` can hang forever after ffmpeg exits.** Found by F-2's real-encode test: a 0.07 s ffmpeg run left `waitUntilExit()` blocked on a dispatch thread with no ffmpeg process left, while the stderr `readabilityHandler` spun on empty EOF reads (~75 % CPU). | **Fixed (F-2)**: the exit status comes from `terminationHandler`, installed before `run()`, through a `Mutex`-guarded continuation (no blocked thread); the stderr handler detaches at EOF. A standalone repro hung within 300 fast runs with `waitUntilExit` (with or without the EOF fix) and completed 300/300 with `terminationHandler`. **Test:** `FFmpegArgumentsTests` real-encode test (15 consecutive passes); `PreviewReliabilityRegressionTests` ffmpeg cancellation still passes | Medium (ffmpeg users; short clips) | `FFmpegEncoder.runFFmpeg` waited with `DispatchQueue.global().async { waitUntilExit() }`. | Done. |
| I-28 | F2/F5 | **Per-item progress jumps and runs backwards.** `.creatingMosaic` was mapped as `0.7 + 0.299 × p` with p starting at 0.15, so the bar went 0 → ~0.745, climbed to ~0.999, then fell to 0.9 when `.savingMosaic` reported. | **Fixed.** `composeMosaic` maps the stream onto 0.02 → 0.9 (`0.02 + 0.88 × s`), so `.savingMosaic` (0.9, 0.999) continues it. Tessera also keeps a per-item high-water mark in `ProgressUpdatePump`. | Low | `MetalMosaicGenerator.composeMosaic`, §2.3 | Done. |
| I-29 | F5 | **Header `.filePath` always prints the full path.** A batch shares one `MosaicConfiguration`, so a caller could not show only the file name (a per-video `.custom` field is impossible). | **Fixed.** New `HeaderConfig.filePathShowsFileNameOnly` (default `false`, `decodeIfPresent`); `ThumbnailProcessor.formatHeaderField` prints `lastPathComponent` when set. | Low | `OverlayConfigurationTests`, §3 F5 | Done. |
| I-30 | F2/F12 | **Remote download links fail.** An `https` URL with no file extension served as `application/octet-stream` (e.g. `https://host/download/?fid=…`) could not be opened ("Cannot Open"), its outputs went next to the URL (not a folder), every such link was named `download`, so skip-if-exists returned another video's mosaic, and file size and bitrate were empty. | **Fixed.** `RemoteVideoSupport.makeAsset` adds `AVURLAssetOverrideMIMETypeKey: "video/mp4"` for remote URLs without a known video extension (every asset site); `VideoInput.outputBaseName` names those outputs from the supplied `title` (reduced to one path component: separators → `_`, leading dots dropped, so a title can't escape the output directory) or `<stem>-<sha8>`; `validateOutputLocation(for:)` (mosaic and preview) throws before any I/O when the output folder would be remote; the size comes from a one-byte range request. Local files and extension-bearing remote URLs keep their names. **Tests:** `RemoteVideoSourceTests`. | Medium | Server response `Content-Type: application/octet-stream`, no `Content-Disposition`; file starts with `ftyp mp42` | Done. A non-MP4/QuickTime container behind an extensionless link still failed (the override said MP4): fixed for MPEG-TS by container sniffing (I-38). |
| I-31 | F2/F12 | **Sandboxed output fails when the output directory doesn't exist yet.** `startAccessingSecurityScopedResource()` returns `false` for a path that doesn't exist, so `prepareOutputURL` (preview), `saveMosaic`, the thumbnail writer and the staging-file brackets got no grant, and `prepareOutputURL` released its grant before the encoder wrote. | **Fixed** | High (sandboxed apps) | Sandbox on macOS, user-picked root, `{root}/{service}/{hash}/` not yet created | `SecurityScopedAccess.begin(for:)` on the nearest existing ancestor; `OutputTransaction` owns the grant until `discard()` |
| I-32 | F8 | **`.ffmpeg` preview export hangs at ~30 % when the host runs in an interactive terminal** (CLI / TTY contexts). `runFFmpeg` left `standardInput` unset, so ffmpeg inherited the terminal; `Process` starts it in its own process group, making it a background job there, and ffmpeg's startup check of stdin for keyboard commands got it stopped by job control (SIGTTIN/SIGTTOU, state `T`). Progress froze and the 120 s stall watchdog failed every video. Running with `< /dev/null` avoided it. | **Fixed**: `process.standardInput = FileHandle.nullDevice` and `-nostdin` first in `FFmpegEncodingOptions.buildArguments` | Medium (CLI) | Reported from the Tessera CLI (MPGen2); a 20 s preview finished in ~5 s with stdin redirected | **Test:** `FFmpegArgumentsTests.noStdinFirst`. |
| I-33 | F2/F3 | **Remote mosaics download ~3× the frame data they decode.** AVFoundation's HTTP loader reads ~0.5 MB ahead per seek (open-ended `Range` request cancelled late), for ~0.17 MB keyframes; on long-GOP sources the ±1 s tolerance also decodes deep into GOPs (4K, 4 s GOP: 215 MB of a 451 MB file for one mosaic). | **Fixed, opt-in**: `MosaicConfiguration.reduceSourceReads` (`RangeRequestLoader` + keyframe snapping; §F2 "Low-data reads") | Medium | Server-side byte counts, 25 Mbit/s throttle (see §F2) | Default stays AVFoundation's loader. Exact-range fetching (`AVSampleCursor` storage range → VideoToolbox) would reach ~11 MB vs ~17 MB; not done. |
| I-34 | F3 | **Palette swatches open a second asset**: `paletteSwatchColors` makes its own `AVURLAsset`, so a `.colorPalette` header re-reads the moov and its frames (+4 MB, +10 requests on a 10-min 1080p remote source). | Open | Low | `ThumbnailProcessor.paletteSwatchColors` | Pass the plan's asset (needs a `Sendable` hand-off) or sample swatches from the decoded mosaic frames. |
| I-35 | F10 | **A failed batch item is inspected twice**: `MosaicGeneratorCoordinator.generateMosaicsForFiles` builds the error result with `await VideoInput(url:)`, which inspects the (possibly remote, unreachable) source again. URL batches also can't take already-inspected inputs. | Open | Low | `MosaicGeneratorCoordinator.swift` (`runBatch` job closure) | Build the failure result with the no-I/O `VideoInput(canonicalID:url:)`; offer a batch entry that takes `[VideoInput]`. |
| I-36 | F8 | **Remote previews make ~550 range requests** for a 60 s preview of a 10-min source (94 MB); `AVURLAssetPreferPreciseDurationAndTimingKey` and the composition re-load the duration and tracks even when `VideoInput` has them. The I-33 loader saves only 14 % here, doubles the requests, and its 1 MB per-request cap makes the export fail (-12705). | Open | Low | Step-0 measurements (§F2) | Trust supplied metadata; investigate request coalescing for composition reads. |
| I-37 | F3 | **A short high-resolution clip fails at XS density**: `382582_medium.mp4` (12.2 s, 2560×1440 H.264, ~30 fps, ~366 frames) fails `mosaic-10000-XS` with "Frame extraction failed" on `main@3b44ad5` and on `feat/low-data-reads`, in every benchmark run. | Open | Low | `BenchmarkTests` A/B/A of 2026-11-21 (plan §8.1, R-1) | Not investigated. Likely cause: the frame count requested at XS × 10000 px exceeds or crowds the distinct frames of a short clip, so one `images(for:)` request fails. Check `distinctFrameBudget` for non-grid layouts, or skip a failed time. |
| I-38 | F2/F12 | **MPEG-TS sources fail without a `.ts` extension, and unreadable TS codecs give "Cannot Open".** The I-30 override forced `video/mp4` on every extensionless remote URL, so a transport stream behind a download link (first byte `0x47`) failed; an extensionless local TS failed too (AVFoundation doesn't sniff it). HEVC/AV1/MPEG-4 Part 2 in TS can't be read by AVFoundation at all, and failed with "Cannot Open" or "no video track". | **Fixed** (container sniffing, 1.18.0; ffmpeg remux 1.19.0; **extended in 2.0** to the opt-in macOS `FFmpegFallback`). `ContainerSniffer` reads the first 1 KB of a source without a known extension (cached per URL) and picks `video/mp2t` or `video/mp4`; a TS source AVFoundation can't read throws `VideoError.unsupportedCodec` while the fallback is off. 2.0 replaces `TransportStreamRemuxer` with `FFmpegFallback`, which routes any source (TS, MKV, AVI, WMV, FLV, WebM…) as `native`, `remuxed` (cached MP4, video not re-encoded) or `ffmpeg` (ffmpeg supplies frames and preview extracts), §F2. **Tests:** `FFmpegFallbackTests`, `TransportStreamSourceTests`, `ReduceSourceReadsTests`. | Medium | Tessera CLI on 1.17.0: 211 MB HEVC Main 1080p + AAC + private-data TS behind `https://host/download/?fid=…`, `binary/octet-stream` | Done on macOS (opt-in). iOS/Catalyst: no ffmpeg, so such sources stay unsupported. |
| I-39 | F4 | **`.classic` ignores the mosaic aspect ratio for large counts**, and its count is not monotonic in width. The row search `break`s on the first `nil` layout; at `rows = 1` that happens when `5 × (count − 1) > width`, so no candidate is scored and the `rows = √count` start layout is returned. | **Fixed** (2.0.1, L-1) | Medium | `calculateClassicLayout` [[F:Sources/Processing/LayoutProcessor.swift#212-223#a3735427]] → `fittedClassicLayout` (since I-53) [[F:Sources/Processing/LayoutProcessor+Grids.swift#29-83#8103d263]]. Before the fix (Python port, 1 h 16:9 source, density factor 4): 529 cells at a narrower width, 506 at 10 000 px | The row search is replaced by a column choice that never depends on pixels; full rows only, 50 px floor. **Tests:** `LayoutCoherenceTests` (`monotonic`, `aspect`, `classicNarrow`) |
| I-40 | F4 | **`.custom` (default) count plateaus and is not monotonic in width.** Wider mosaics often give the same count, sometimes fewer cells. | **Reopened by choice**: `.custom` returned to the 1.19 algorithm (I-53) | Low | `calculateCustomLayout` [[F:Sources/Processing/LayoutProcessor+Grids.swift#88-221#8103d263]]. Before the fix, 16:9: a 10 min source stayed at 110 cells from 4500 to 10 000 px (density M); at factor 4, 1 h: 459 → 444 as width grew | Fewest columns whose three zones hold the request; the 0.5×–2.5× range and the 0.8× retry are gone. Counts change (median 1.15× over 525 combinations of a 16:9 source, `MIGRATING-TO-2.0.1.md`). A narrow mosaic at the 50 px floor can still give equal counts for neighboring requests. **Tests:** `LayoutCoherenceTests` (`monotonic`, `honorsSettings`) |
| I-41 | F4 | **`.auto` ignores the requested width and density.** Count and canvas come from the largest screen only. | **Fixed** (2.0.1, L-1); the `.auto` behavior it gave is **superseded by I-50** (2.0.4) | Low | `calculateAutoLayout` and its call in `calculateLayout` (both removed in 2.0.4) | Count uses the density formula and the canvas the configured width; only the shape comes from the screen. Its `.auto` tests were removed with I-50; `LayoutCoherenceTests` covers `.classic` and `.custom` |
| I-42 | F4 | **`.iphone` layout was to be deprecated** (one column, fixed 1200 px, ignores `config.width`). | **Done** (deprecated in 2.0.1, L-1; maintainer decision D8) | Low | `LayoutType` [[F:Sources/Models/LayoutConfiguration.swift#83-119#d1294d7f]]; `calculateiPhoneLayout` [[F:Sources/Processing/LayoutProcessor.swift#283-347#a3735427]] | `@available(*, deprecated)`, removed from `allCases`, raw value still decodes (rules card #3); `forIphone:` still selects it. **Tests:** `LayoutProcessorTests` (`allCasesList`, iPhone layout tests) |
| I-43 | F5 | **The header bitrate is labelled MB/s or KB/s but the value is bits per second** (about 8× overstated as read). | Confirmed (static); open, planned after 2.0 | Medium | `VideoMetadataExtractor.calculateBitrate` returns `fileSize × 8 / duration` [[F:Sources/Processing/VideoMetadataExtractor.swift#183-196#1d377045]]; `formatBitrate` formats it with a byte formatter (binary) and appends `/s` [[F:Sources/Processing/ThumbnailProcessor.swift#1019-1039#24c8c815]] | Format as kbit/s or Mbit/s (changes header text only). |
| I-44 | F2/F8 | **Player-composition extracts can take the ffmpeg cache past its size limit.** `generateComposition` writes `.ffmpeg`-route extracts into the cache, but eviction runs only before a stream copy. | **Done** (2.0.3): extracts reserve and trim | Low | Found by the 2.0 review | — |
| I-45 | F2 | **`RemuxJobs.cancelledBeforeJoining` can keep entries.** A cancel arriving after the job completed adds an ID nothing removes. | Confirmed (static); open | Low | Found by the 2.0 review | Track waiters that already finished. |
| I-46 | F2/F8 | **Little cancellation coverage for the ffmpeg fallback.** No test cancels a running ffmpeg, hits its time limit, or runs two player compositions of one source. | Open (tests) | Low | Found by the 2.0 review | Add those tests. |
| I-47 | F3/F12 | **`MosaicConfiguration()` and `init(density:)` turned movie colors off**, while `init(width:)`, `.default` and the property documentation had them on. | **Fixed** (2.0.3): every initializer defaults `useMovieColorsForBg` to `true`; the deprecated `forIphone: true` still gives a solid background. Stored configs keep their saved value. | Medium | Maintainer report, 2026-11-30 | `MosaicBackgroundTests.movieColorsDefaultOn` |
| I-48 | F3 | **Movie-color background faded to transparent at its edges**, and a single-color video got a fully transparent one. | **Fixed** (2.0.3): the blurred gradient was replaced by the opaque mesh background (2.0.3). | Medium | Found while documenting the background, 2026-11-30 | `MosaicBackgroundTests.singleColorMovieGivesOpaqueMatchingBackground` |
| I-49 | F2/F8 | **The ffmpeg cache could grow far past its limit and never emptied.** Parallel copies did not see each other, `.part` files left by a killed run were never counted or deleted, and nothing expired (42 GiB seen against a 20 GiB limit; the cause of that case was not reproduced). | **Done** (2.0.3): reservations, leases taken before a file is made, 48 h expiry | Medium | Found in a disk audit | — |
| I-50 | F4 | **`.auto` was not a screen-sized mosaic.** The 2.0.1 behavior (screen shape only; width and count from the settings, I-41) was approved by mistake: `.auto` is meant to fill the screen with readable frames, with no setting to choose. | **Fixed**, ships in 2.0.4 (📁 `.auto` names change) | Medium | Maintainer report; `docs/superpowers/specs/2026-12-01-auto-screen-grid-design.md` | Screen-sized letterboxed grid, `planAutoGrid` [[F:Sources/Processing/LayoutProcessor+Auto.swift#5-176#6cf25241]]; layout token `auto-<W>x<H>`; uniform sampling. **Tests:** `AutoLayoutTests` |
| I-51 | F4 | **`.auto` planned rows from the minimum frame height, not the real cell width**, so portrait phones got mostly blank cells; and the fixed 200 pt base width gave 2-5 frames on phones and about 289 on a 5K at XXS. | **Fixed**, ships in 2.0.7 (no output-name change, but `.auto` frame counts and sizes change) | Low-Medium | Maintainer report | Rows from the real cell width; base width `clamp(shorter screen side in points / 5, 100, 300)`; minimum frame width `base / √(density.factor / 2) × scale` (density factor halved: maintainer tweak); new internal `autoBaseFrameWidth(shortSidePoints:)`. **Tests:** `AutoLayoutTests`, `AutoScreenSimulationTests` (simulated screens: phones, iPad, Mac, 5K) |
| I-52 | F4 | **`.auto` ignored the duration** (a 60 s and a 60 min video got the same grid) and gave identical grids for several densities on portrait screens. The duration-based count of the pre-2.0.4 `.auto` was lost in I-50. | **Fixed** (2.0.9) (no output-name change, but `.auto` mosaics change) | Low-Medium | Maintainer report | `autoTargetCount` + centered grid in `planAutoGrid`; one frame per second in fast mode; tenths in accurate `.auto` labels. **Tests:** `AutoLayoutTests` |
| I-53 | F4 | **`.classic` and `.custom` gave unbalanced or oddly counted mosaics** after the 2.0.1 rewrite. | **Fixed** (2.0.9): `.classic` counts like `.auto`; `.custom` is the 1.19 algorithm fitted to the mosaic aspect | Medium | Maintainer visual comparison | `LayoutProcessor+Grids.swift`. Accepted cost: `.custom` counts are not monotonic and short videos can repeat frames. **Tests:** `ClassicCustomTests` |
| I-54 | F4 | **Spacing could not be left to the layout**, blank margins were not used, and values under 4 had no effect. | **Fixed** (2.0.9): `-1` automatic by default; set values enforced in `.auto`/`.classic`/`.custom` | Low-Medium | Maintainer report | Open: `.fixedGrid` and `.uneven` still treat −1 as 4. **Tests:** `ClassicCustomTests` |
| I-55 | F7 | **Still WebP swapped red and blue for BGRA input**: the encoder passed the image's raw bytes to an RGBA import. | **Fixed** (2.0.10): every input is redrawn as sRGB RGBA; `WebPEncoderTests` | Low-Medium | Dependency replacement | MosaicKit's own RGBA mosaics were not affected |
| I-56 | F8 | **AVFoundation: a resumable export of a hand-built video composition never progresses** (memory grows to GBs) unless `sourceTrackIDForFrameTiming` is set. | **Worked around** (2.0.11): set for resumable exports; a stall at 0 % retries without resumption. | High | `Sources/Processing/Preview/ResumableExport.swift`; macOS and iOS Simulator experiments, 2026-12-05 | Report to Apple. |
| I-57 | F8 | **AVFoundation: a resumable export with speed-up reports success with its video cut short.** | **Worked around** (2.0.11): speed-up is not eligible; output duration is checked before publishing. | High | `Sources/Processing/Preview/ResumableExport.swift`; macOS and iOS Simulator experiments, 2026-12-05 | Report to Apple. |
| I-58 | F3, F8 | **Scenes cannot combine with animated export in 2.1.** | Open limitation, by design: `validate()` throws `invalidConfiguration` for scenes plus an animated format | Low | `ConfigurationValidation.swift`; `SceneConfigurationTests` | The animation reuses the mosaic's frame times; a scene-aware animation needs its own plan (P6). |
| I-59 | F3, F8 | **Scenes need a plain file source.** An ffmpeg-converted or non-file source throws `sceneDetectionFailed(.unsupportedSource)` instead of falling back. | Open limitation, by design | Low | `MetalMosaicGenerator.resolveScenes`; `MosaicSceneTests` | Detectors open the file themselves. A silent fallback would hide that scenes are off. |
| I-60 | F3 | **The mosaic generator's scene cache root was not public** (previews had `init(sceneCache:)`). | **Fixed** (2.1.0): `MetalMosaicGenerator.init(layoutProcessor:sceneCache:)` and `init(layoutProcessor:sceneCacheRoot:)`; default `SceneAnalyzer.defaultCacheRoot` unchanged | Low-Medium | `MosaicSceneCacheFolderTests` | A whole provider is still injected only through the internal `init(layoutProcessor:sceneProvider:)` (tests). |
| I-61 | F8 | **A preview skipped because its output exists reports no scene report or markers** (`PreviewOutcome.scenes == nil`). | Open limitation, by design: skip-if-exists runs before detection | Low | `PreviewVideoGenerator.generateReportingScenes` | Read the sidecar of the existing output. |
| I-62 | F3 | **`PreviewGeneratorCoordinator` could not choose the scene cache folder** (it built its own `PreviewVideoGenerator()`); the mosaic coordinator factories could not either. | **Fixed** (2.1.1): `PreviewGeneratorCoordinator.init(concurrencyLimit:sceneCache:)` / `init(concurrencyLimit:sceneCacheRoot:)`; `createMosaicCoordinatorWithMetal(concurrencyLimit:sceneCache:)` / `(…sceneCacheRoot:)`; defaults unchanged. `MosaicGeneratorCoordinator(mosaicGenerator:)` already took any generator | Low | `PreviewCoordinatorSceneCacheTests` | None. |
| I-63 | F12 | **An absolute `outputDirectoryTemplate` was ignored** (`/Volumes/Exports/{date}` landed under the output folder): the empty first component of the split was skipped before the absolute test, in both configs. | **Fixed** (2.3.0, unreleased) 📁: a template that starts with `/` and has no `{root}` replaces the root; `{root}` anywhere still wins; `planOutputs` warns `.absoluteDirectoryTemplate`. **Tests:** `OutputPathCorrectionTests` | Medium | `OutputPathResolver.directory`; `OutputPathCharacterizationTests` pinned the 2.2 behavior first | Moves outputs for apps that set such a template (README "Behavior change", `MIGRATING-TO-2.3.0.md`). |
| I-64 | F12 | **A template file name could lack the format's extension**: `.ext` was appended only when `pathExtension` was empty, so `clip.2020` and a wrong literal (`x.jpg` for a HEIC mosaic) kept a name that did not match the content. | **Fixed** (2.3.0, unreleased) 📁: the extension is appended unless the name ends in the format's (`jpg`/`jpeg` and `heic`/`heif` are the same); `.extensionCorrected` warning. **Tests:** `OutputPathCorrectionTests` | Low-Medium | `OutputPathResolver.filename` | Names of such templates change (`clip.2020` → `clip.2020.heic`). |
| I-65 | F8 | **Preview `{name}` ignored `fullPathInName`** (mosaics honored it). | **Fixed** (2.3.0, unreleased) 📁: `{name}` is `<sanitized path>_<name>`, trimmed from the front to 200 bytes. **Tests:** `OutputPathCorrectionTests` | Low-Medium | `PreviewConfiguration.resolvedFilename` | Names of previews with a template and `fullPathInName` change. |
| I-66 | F12 | **`{date}` and `{time}` read the clock separately** for the folder and the file name (`Date()` in the mosaic filename template and the preview folder: a midnight race), and the preview folder had no `{time}`. | **Fixed** (2.3.0, unreleased): every token and the default timestamp read the batch `runDate`; `{time}` added to `PreviewConfiguration.directoryTemplateTokens`. The mosaic file name template still had no `{time}` in 2.3.0 (added in 2.4.0, I-73). **Tests:** `OutputPathCorrectionTests` | Low | `OutputPathResolver.dateString` / `timeString` | A mosaic `{time}` file token is possible later (extend `filenameTemplateTokens`). |
| I-67 | F12 | **No choice of what to do with an existing output**, and rerun skipping never matched the timestamped default names (I-12 reversed in 2.0.6; mosaics since 2.0.5). | **Fixed** (2.3.0, unreleased): `ExistingOutputPolicy` (`.skip` default, `.overwrite`, `.uniqueSuffix`, `.fail`) on both configs; `overwrite` stays as a derived property and persisted key, `existingOutputPolicy` is always encoded and wins on decode. With a timestamped default name `.skip` and `.fail` look for an earlier run's `<name>_mosaic_*` / `_preview_*` (newest wins), ignoring zero-byte files and `.mosaickit-*`. `.uniqueSuffix` writes a free `_N` with an exclusive claim in `OutputTransaction` (a lost race stays `.fileExists`). `.overwrite` and `.uniqueSuffix` act on the exact name only: with the default names they do not touch an earlier run's file. **Tests:** `ExistingOutputPolicyTests` | Medium | `ExistingOutputResolver`, `OutputTransaction.Publication` | Caveats (documented in §F12): a preview name carries no setting, so any earlier preview of the video counts as done; mosaics of different settings in one folder (`createOutputSubdirectory == false`, a template without `{hash}`) do too; a `{date}` folder never finds an earlier day. |
| I-68 | F10/F12 | **No way to see where outputs go, or that two videos collide, before running**; a shared output folder over a recursive scan let the second same-named video overwrite or be handed the first's file. | **Fixed** (2.3.0, unreleased): `planOutputs(for:runDate:)` on both configs returns an `OutputPlan` (planned state, collisions, warnings, scene sidecars) built by the code the generators run; `disposition` on `MosaicGenerationResult`, `PreviewOutcome`, `PreviewGenerationResult`, `MosaicGenerationOutcome`; both coordinators fail the later video with `MosaicError.outputCollision(_:firstSource:)`. **Tests:** `OutputPlanTests` | Medium | `OutputPlanning.swift`, `Models/OutputPlan.swift` | `.uniqueSuffix` resolves collisions by renaming, so none are listed then. |
| I-69 | F3 | **Thumbnail export always overwrote** its files. | **Fixed** (2.3.0, unreleased): `ThumbnailExtractionOptions.existingOutputPolicy` (default `.overwrite`, so behavior is unchanged). `.skip` keeps and lists the existing file, `.uniqueSuffix` writes `<name>_0001_2.jpg`, `.fail` throws before decoding; a failed run removes only the files it wrote. **Tests:** `ExistingOutputPolicyTests` | Low | `MetalMosaicGenerator+Thumbnails.swift` | Two videos with one name in one folder still overwrite each other under the default. |
| I-70 | F1/F12 | **A library scan fed MosaicKit's own mosaics, previews and animations back in as sources.** | **Fixed** (2.3.0, unreleased): public `OutputNaming.isGeneratedOutput(_:)` / `isGeneratedOutput(named:)` recognize default names (marker, timestamp, optional `_N`, written extension). Template names can't be recognized. `scanVideos` is unchanged. **Tests:** `ExistingOutputPolicyTests` | Low | `OutputNaming.swift` | An app filters its scan results with it. |
| I-71 | F12/F13 | **`..` segments and names over 255 bytes in templates** surfaced late, as a rename or write error after the work was done. | **Fixed** (2.3.0, unreleased): both are `OutputWarning`s in `planOutputs`; a name over 255 UTF-8 bytes also fails early in `validateOutputLocation(for:)` with `invalidConfiguration`, before decoding. **Tests:** `OutputPathCorrectionTests`, `OutputPlanTests` | Low | `OutputPathResolver.segmentWarnings`, `ConfigurationValidation.swift` | `..` is allowed (a warning only). |
| I-72 | F12 | **A lost `.uniqueSuffix` race gives `name_2_2`, not `name_3`.** The mosaic, animation and thumbnail paths hand `OutputTransaction(.uniqueSuffix)` the URL the plan already suffixed (`name_2`); its retry then suffixes that URL (`ExistingOutputResolver.suffixed(finalURL, attempt)`). Previews start from the bare name and get `_3`. | Fixed in 2.3.0 (`ExistingOutputResolver.splitSuffix`; test `lostRaceOnSuffixedName`) | Low | `OutputTransaction.commit()`, `MetalMosaicGenerator.saveMosaic`, `MetalMosaicGenerator+Thumbnails.swift` | Fix: `commit()` strips a trailing `_N` (N ≥ 2) from the URL it was given and continues from `N + 1`. |
| I-73 | F12/F6/F8 | **Naming templates lacked the tokens a library needs.** No `{parent}`, `{relativeDir}`, `{sourceExt}`, `{sourceId}`, `{sourceResolution}`, `{index}`, `{year}` `{month}` `{day}`, `{date:<pattern>}`, `{frames}`, `{quality}`; no `{time}` in the mosaic file name; no `{name}` or `{scenes}` in the mosaic folder template. | **Fixed** (2.4.0, unreleased): one `OutputNamingContext` holds the source, rank and run-date values for mosaic, animation and preview; `NamingToken.sourceAndRun` publishes them in every `*TemplateTokens` list (a test keeps lists and resolvers equal). **Tests:** `NamingPhase2TokenTests` | Low-Medium | `OutputNamingContext.swift`, `MosaicConfiguration+Naming.swift`, `NamingToken.swift` | Caveats: `{frames}` is the count the density rule asks for (a preview's extract count), not necessarily the final cell count, and is empty when the duration (a mosaic: or the size) is unknown; `{index}` is set only by the coordinator batch methods and by `planOutputs` of a list (a direct `generate` sees `001`). |
| I-74 | F12 | **No way to reproduce the source's folder tree, and `createOutputSubdirectory = false` silently ignored `outputDirectoryTemplate`.** | **Fixed** (2.4.0, unreleased): `sourceRoot` (also recorded on each scanned `VideoInput`), `mirrorSourceTree`, `OutputFolderLayout` (`automatic` keeps the old rule), and `OutputWarning.directoryTemplateIgnored(reason:)` / `.sourceRootUnavailable` in `planOutputs`; `fullPathInName` and `mirrorSourceTree` are mutually exclusive in `validate()`. The folder of an existing configuration does not change. **Tests:** `NamingPhase2MirrorTests` | Low-Medium | `MosaicConfiguration+Naming.swift` (`folderRule`, `mirroredFolder`), `OutputFolderLayout.swift`, `PreviewConfiguration.swift`, `VideoInputScanner.swift` | `VideoInput` gained a stored `sourceRoot` (synthesized `Codable` and `Hashable`): a `withSourceRoot(_:)` copy no longer equals the original, and saved payloads gain a `sourceRoot` key that older payloads simply lack. |
| I-75 | F12 | **One fixed sanitization per configuration** (mosaic: a symbol list; preview: every non-alphanumeric). | **Fixed** (2.4.0, unreleased): `NameSanitization` (`strict`, `standard`, `minimal`, `none`) on both configs, applied to `{name}`, `{parent}`, `{relativeDir}`, the default names and the `fullPathInName` path. Defaults are the old behavior (mosaic `.standard`, preview `.strict`). **Tests:** `NamingPhase2SanitizationTests` | Low | `NameSanitization.swift` | A template's literal text is never sanitized; a name over 255 bytes is still `.nameTooLong` at every level. |
| I-76 | F6 | **📁 The animation was named `<gifSize> -<mosaic name>` (a leading `small -`), had no template and no loop-count control.** | **Fixed** (2.4.0, unreleased) 📁: default `<name>_<gifSize>_<fps>fps_<timestamp>[_N].<ext>` in the mosaic's folder; `animationFilenameTemplate`, `animationOutputDirectoryTemplate` and `animationLoopCount` (0 = forever, written to GIF, HEICS and WebP; `MosaicKitWebPEncoding` gained `encodeAnimatedWebP(frames:frameDelay:loopCount:)` with a default). The old name is reproduced by `{gifSize} -{name}_mosaic_{date:yyyy-MM-dd_HH-mm-ss}`; `isGeneratedOutput` and resume-by-pattern read both forms. **Tests:** `NamingPhase2AnimationTests`, `WebPEncoderTests` | Medium | `MosaicConfiguration+Naming.swift` (`resolvedAnimation`), `AnimatedGifGenerator.swift`, `OutputNaming.swift`, `WebPSupport.swift`, `SourcesWebP/MosaicKitWebP.swift` | Caveats: players differ on what a loop count of 1 means; an encoder written before 2.4.0 throws `invalidConfiguration` for a non-zero count at encode time; animations written under the old name are not renamed. |
| I-77 | F12/F13 | **No fingerprint of the pixel settings for names, no machine-readable validation rules, and `outputDirectory` was spelled `outputdirectory` on the mosaic.** | **Fixed** (2.4.0, unreleased): `configId` on both configs (and the `{configId}` token); `MosaicConfiguration.constraints` / `PreviewConfiguration.constraints` as `ConfigurationConstraint` values, each enforced by a test; `MosaicConfiguration.outputDirectory` as an alias (the saved key is still `outputdirectory`). **Tests:** `NamingPhase2IdentityTests` | Low | `ConfigurationIdentity.swift`, `ConfigurationConstraint.swift`, `MosaicConfiguration.swift` | `configId` can change between releases (a new pixel-affecting option, or a field added to a nested type): it compares configurations of one release and is not a permanent key. |
| I-78 | F12/F10 | **No output manifest, and skipping only by name**: a rerun with other settings, or a source that changed, was skipped (or not) by the file name alone. | **Fixed** (2.4.0, unreleased): `writeManifest` writes `<output>.mosaickit.json` (source, `configId`, configuration, kit version, run date, outputs) through `OutputTransaction`; `ExistingOutputPolicy.skipIfUnchanged` leaves a file only when its manifest has the same kind, `configId` and source, else replaces it in place. `OutputManifestStore`, `OutputManifestError`, `MosaicKitInfo` are public. **Tests:** `NamingPhase2ManifestTests` | Medium | `OutputManifest.swift`, `ExistingOutputResolver.swift`, `OutputPlanning.swift` | Caveats: it needs `writeManifest` (`validate()`); a failed manifest write is only logged, so the next run regenerates; `configId` changes between releases can regenerate everything once. |
| I-79 | F12 | **Stale `.mosaickit-*` staging files left by crashed or killed runs were never cleaned** (sometimes gigabytes of preview, in the output folder or, since 2.5.0, in the local staging folder). | **Fixed (2.5.0, unreleased):** public `OutputMaintenance.removeStaleStaging(in:olderThan:recursive:) -> StagingSweepResult`; the three coordinator batch methods sweep before they start (`staleStagingMaxAge` on both configs, default 24 h, `nil` = off, never below the 5-minute `minimumStagingAge`). Never touches a file in this process's live registry (`OutputStaging`), a file another process holds open (`proc_listpidspath`, macOS) or a recent mtime. **Tests:** `OutputMaintenanceTests` | Low-Medium | `OutputMaintenance.swift`, `OutputStrategy.swift` (`OutputStaging`), both coordinators | Caveats: only the coordinator batch methods sweep, over `plan.entries.map(\.directory)` plus `MosaicKitStaging`, not recursively (an animation in its own `animationOutputDirectoryTemplate` folder is not swept; single `generate` calls do not sweep); on iOS the age is the only guard against another process's live file, so keep it above the longest export; the batch epoch is captured before the sweep so a cancel during it still stops the batch. |
| I-80 | F12/F13 | **No up-front check that the output folder is writable or the volume has room**: a read-only folder or a full disk failed after minutes of decoding and encoding. | **Fixed (2.5.0, unreleased):** `OutputPreflight` runs in the generators after the skip decision (so `.skip` over a read-only folder of finished outputs still works; `preflightOffActor` is `@concurrent`), in `validateOutputLocation(for:)` and as `planOutputs` warnings (`OutputWarning.folderNotWritable`, `.lowFreeSpace`). Typed errors `MosaicError` / `PreviewError` `.outputNotWritable(URL)` and `.insufficientDiskSpace(URL, availableBytes:, requiredBytes:)`. Config `minimumFreeSpace: Int64?` (mosaic: no space check when `nil`; preview: `nil` = 500 MiB, `0` = off). The ffmpeg temp-folder check shares the code: it throws `PreviewError.insufficientDiskSpace` instead of `invalidConfiguration` and honors `minimumFreeSpace`. A staging temp volume is checked too for non-local strategies. **Tests:** `OutputPreflightTests` | Medium | `OutputPreflight.swift`, `ConfigurationValidation.swift`, `OutputPlanning.swift`, `FFmpegEncoder.swift` | **Behavior changes:** every preview export mode (not only ffmpeg) now fails fast under 500 MiB free, which matters on a nearly full iPhone; the error type of the ffmpeg shortage changed. Capacity is the "important usage" figure (purgeable space counts), else the plain one; a volume that reports nothing passes. |
| I-81 | F12 | **Outputs carried no source dates, source name or Finder tags**, so a library could not sort mosaics by shooting date or trace a file to its video. | **Fixed (2.5.0, unreleased):** `fileMetadata: OutputFileMetadata` on both configs, opt-in, all off: `copySourceDates`; `embedSourceInfo` (XMP `xmp:CreatorTool` = `MosaicKit <version>` and `dc:source` = the file name, TIFF `Software`, for HEIC, JPEG, PNG and a GIF's first frame; preview movies get a software item and a `Source: <name>` description item through native, sjs and ffmpeg (`-metadata comment`)); `includeSourcePath` (full path, off by default); `finderTags` (macOS only, decodable everywhere). Not possible: a WebP still, HEICS and animated WebP (`OutputWarning.sourceInfoNotEmbedded(format:)`), a remote source (`.sourceDatesUnavailable`), iOS Finder tags (`.finderTagsUnavailable`). The stamp is written into the staging file; dates and tags are applied after publish, on the final file only; skipped outputs are untouched; a failure is logged and never fails the run. `PlannedOutput.metadata: [OutputMetadataKind]`; `OutputManifest.Output.metadata: [String]` (`decodeIfPresent`, `formatVersion` stays 1). Does not change `configId` or `configurationHash`. **Tests:** `OutputFileMetadataTests` | Low-Medium | `OutputFileMetadata.swift`, `OutputFileMetadataApplier.swift`, `ImageFileWriter.swift`, `AnimatedGifGenerator.swift`, `PreviewVideoGenerator.swift`, `FFmpegEncoder.swift` | Gotcha: MP4 drops the common `source` metadata item, hence the description item. Dates are copied from the source at publish time; a manifest-only or sidecar file gets nothing. |
| I-82 | F12/F2 | **Output folders were plain `URL`s, which lose the sandbox grant between launches** (finding O-16, confirmed). | **Fixed (2.5.0, unreleased):** public `OutputLocation { url, bookmarkData }` with `bookmarking(_:)` and `refreshed()`; additive properties `MosaicConfiguration.outputLocation`, `PreviewConfiguration.outputLocation` and `.ffmpegTempLocation` (the plain URL properties are unchanged; the location wins when set, through `effectiveOutputDirectory` / `effectiveFFmpegTempFolder`). Every entry point (generators, coordinator batches, `planOutputs`, `validateOutputLocation`) resolves the bookmark first (follows a renamed or moved folder, refreshes stale data), holds the grant (`OutputLocationAccess`, `OutputGrants`) for the run and releases it; the manifest strips `bookmarkData`. `.withSecurityScope` on macOS only. **Tests:** `OutputLocationTests` | Medium | `OutputLocation.swift`, `MosaicConfiguration.swift`, `PreviewConfiguration.swift`, both coordinators | **Caveat: the tests are not sandboxed, so the grant itself is covered only by a manual protocol** (a sandboxed app: pick a folder in an open panel, save the configuration, relaunch, run). A bookmark that does not resolve falls back to `url`. |
| I-83 | F12 | **The iCloud / File Provider publication path (`.coordinated`, `NSFileCoordinator`) was active by default in 2.5.0, although it had never run on a real iCloud volume** (open question Q14). A folder under `Library/Mobile Documents` or `Library/CloudStorage` was staged in `MosaicKitStaging` and published through a file coordination for every caller, with no way back to the 2.4 behavior. | **Fixed (2.5.1, unreleased; maintainer decision 2026-12-16):** new `coordinatedPublication: Bool = false` on `MosaicConfiguration` and `PreviewConfiguration` (`Codable`: `decodeIfPresent` with default `false`, always encoded; not in `configId` or `configurationHash`). `OutputStrategy.choose(_:allowCoordinated:)`: without the option an iCloud or CloudStorage folder (even when `volumeIsLocal` is `false`) gets `.localAtomic`, as in 2.4 (staging file in the folder, then rename); with it, `.coordinated`, which then wins over "remote". `OutputTransaction.init` (both overloads), `AnimatedGifGenerator.save`/`saveAsync`, `SceneSidecarStore.write`/`record` and `OutputManifestStore.record` take `allowCoordinated` (default `false`); every config-driven producer (mosaic, animation, scene sidecar, manifest, native/sjs/ffmpeg previews) passes `config.coordinatedPublication`. **Thumbnail export has no configuration, so it always publishes locally.** The `.remoteStaged` (SMB) path is unchanged and still automatic. **Tests:** `OutputStrategyTests` (`decisionTable` with and without the option, `coordinatedIsOptIn`: a forced iCloud report gives `.localAtomic` by default and `.coordinated` with `allowCoordinated`; both defaults are `false`), `OutputLocationTests` (Codable round trip keeps the flag). | Medium | `OutputStrategy.swift`, `OutputTransaction.swift`, `MosaicConfiguration.swift`, `PreviewConfiguration.swift`, `OutputManifest.swift`, `SceneSidecar.swift`, §F12 | **Behavior change from 2.5.0** (MIGRATING-TO-2.5.1.md): an app that relied on the coordinated iCloud publication of 2.5.0 must set `coordinatedPublication = true`. The option is ignored for every other volume. The iCloud path stays unmeasured and opt-in until the manual protocol (Q14) is run; making it the default again is a maintainer decision. No benchmark: nothing in the frame, composition or encode pipeline changed. |
| I-84 | F12/F2 | **A client-driven batch could not pin `{index}` and the run date.** `runDate` and `batchRanks` were internal and only `generateMosaicsforbatch` / `generateMosaicsForFiles` (and the preview batch) set them, so a caller that generates video by video (per-file cancel, live concurrency control) got `{index}` = 001 and a different `{date}`, `{time}`, `{year}`/`{month}`/`{day}` and default-name timestamp per file, in folder, file and animation templates. | **Fixed (2.5.2, unreleased):** public `MosaicConfiguration.pinnedForBatch(_:runDate:)` / `pinnedForBatch(sources:runDate:)` and the same on `PreviewConfiguration`: they set `runDate` and `batchRanks`. `withRunDate()` already kept a set date; `withBatch` now keeps a pinned order (before it overwrote), so the batch entry points and `planOutputs(for:)` do not replace what the caller pinned. The single path reads `config.runDate` / `batchRanks` everywhere (existence check, `MetalMosaicGenerator` `referenceDate`, animation name, manifest, `PreviewVideoGenerator`) and resets nothing. Not persisted, not in `configId`. Additive, no break (`MIGRATING-TO-2.5.2.md`). Test: `BatchPinningTests`. |

### 4.3 Performance: hotspots & budgets

**Measuring:** use `BenchmarkTests` (plan P-1). It is opt-in via `MOSAICKIT_BENCHMARK` and runs
fixed mosaic and animated-export scenarios at concurrency 1 and auto, with one warm-up run and
the median of N. Compare `main` and the branch on the same machine; there are no absolute
budgets, because throughput depends on the hardware.

**Per-job memory**, estimated for a 5120-px-wide, 16:9 mosaic (canvas ≈ 5120×2880 RGBA ≈ **59 MB**):

| Allocation | Size | Where |
|---|---|---|
| Tile canvas `MTLTexture` (+ header rows) | ~59 MB | `renderMosaic` |
| Background `MTLTexture` (movie colors only), alive with the canvas until composited | ~59 MB | `paintBackground` |
| Readback: `[UInt8]` buffer **and** `Data` copy **and** `CGImage` | ~2 × 59 MB | `createCGImage(from:)` copies twice |
| Color DNA / watermark: each redraws the full mosaic into a new context | +59 MB each | `OverlayProcessor` |
| HEIF/JPEG encoder working set | tens of MB | `CGImageDestinationFinalize` |
| Frames in flight | up to 8 labeling tasks + an **unbounded** stream buffer (a deliberate throughput trade-off: the bounded 1.7.0 design was reverted, see §2.6) + 20 per GPU batch | §2.6 |

- Peak ≈ **250–350 MB per job at 5120 px**, and roughly **4×** that at 10,000 px.
- The coordinator's auto-limit budget assumes `width × densityFactor / 2000` GB per task
  (5120 × 1.0 → 2.56 GB), which is conservative for the default layouts. For `.auto`, `width` is the
  screen's pixel width (I-50).

**CPU hotspots (ranked):**

1. **Per-frame CPU work before the GPU:**
   - `addTimestampToImage` redraws every frame into a new CGContext (rounded clip, vignette,
     label), even when labels are off;
   - `createTexture(from: CGImage)` redraws again into another CGContext and uploads with
     `replace(region:)`;
   - the default **shadow** path adds a third CPU render per frame.

   The zero-copy `createTexture(from: CVPixelBuffer)` path exists but is unused. Biggest win:
   decode to `CVPixelBuffer` (e.g. `AVAssetReader` / `AVAssetImageGenerator` with pixel-buffer
   output) → Metal texture via the texture cache → draw the rounded mask, vignette, and label on
   the GPU.
2. **Synchronous encode and overlays on the generator actor** serialize concurrent jobs (§2.6).
3. **The animated export decodes the video a second time** (`extractFramesForGif`). It could
   reuse the mosaic's decoded frames, downscaled, when the sizes are compatible.
4. **`OSSignposter` intervals on almost every method** (including per-frame helpers such as
   `renderRect` and `borderColor`) add overhead in hot loops.
5. **Blocking GPU waits.** `waitUntilCompleted()` in the non-batched `scaleTexture`,
   `compositeTexture`, `createFilledTexture`, and `addBorder` (when called without a command
   buffer) blocks cooperative threads. The streaming path passes a command buffer, so this only
   bites in ad-hoc calls (the array-based `generateMosaic(from:)` was removed in 2.0).

**Preview hotspots:**

- Export is dominated by the encoder.
- The ffmpeg path adds a full intermediate `.mov`. It is a passthrough, except that a **full
  re-encode at HighestQuality** happens when a speed-change audio mix exists.
- The native default preset (`AVAssetExportPresetHEVC1920x1080`) re-encodes HEVC with a
  preset-forced 1080p bound, and the composition applies that size.

### 4.4 Security implications

| Concern | Detail | Guidance |
|---|---|---|
| Arbitrary executable | `.ffmpeg` runs whatever `ffmpegBinaryPath` points to (only existence and executability are checked). | Treat it as trusted configuration. Never populate it from untrusted input (e.g. a shared config file). Arguments are an array, so there is no shell injection, but `extraArgs` is passed verbatim to ffmpeg (it could write files elsewhere via ffmpeg options). |
| Path construction | Templates can make the output directory absolute (a leading `/...`), and `{root}` can appear anywhere. `NameSanitization` (2.4.0; before, `sanitizeForFilePath`) only applies to name tokens, **not** to literal template text. | Don't accept templates from untrusted sources, or validate that the resolved path stays under an allowed root. |
| Sandbox / security scope | Access is balanced for input folders, output directories, and staging files. **Not** for watermark image URLs or a plain `ffmpegTempFolder`. Since 2.5.0 an `OutputLocation` (`outputLocation`, `ffmpegTempLocation`) keeps a security-scoped bookmark and the generators hold its grant for the run (I-82; not covered by tests, which are not sandboxed). | Callers must hold access to watermark URLs and plain temp folders themselves; a sandboxed app should save an `OutputLocation`, not a `URL`. |
| Temp data | ffmpeg intermediates in `$TMPDIR/MosaicKitFFmpeg/<UUID>` (removed with `defer`). Hidden `.mosaickit-*` staging files are removed with `defer`, but survive a crash; since 2.5.0 the coordinator batch methods sweep them (24 h, I-79) and `OutputMaintenance.removeStaleStaging` does the same on demand. Network destinations (and iCloud ones with `coordinatedPublication`, 2.5.1) stage in `$TMPDIR/MosaicKitStaging`. | Consider a startup sweep of stale `.mosaickit-*` files older than N hours. |
| Resource exhaustion | Unbounded frame stream; `.nochange` animation frames in memory; 16,384² textures allowed (~1 GB RGBA). | Lower limits for iOS hosts, or check `os_proc_available_memory()` before large jobs. |
| Privacy | Headers can embed **full file paths** (`.filePath` is on by default in `HeaderConfig.default`; set `filePathShowsFileNameOnly` to keep only the file name), and `fullPathInName` embeds paths in filenames. | Beware when sharing outputs. Consider defaulting `.filePath` off, or `filePathShowsFileNameOnly` on, for share-oriented presets. The manifest (`writeManifest`, 2.4.0) records the source's absolute path and the full configuration (output and source-root folders included). |

### 4.5 Hard-coded business rules & constants

| Rule / constant | Value | Location |
|---|---|---|
| Minimum video duration for a mosaic | 5 s | `MetalMosaicGenerator.planMosaic` (shared by `generate` and `generateMosaicImage`) |
| Maximum mosaic width / texture side | 16,384 px | generator guard; `validateTextureSize`; `LayoutProcessor` guards |
| Mosaic frame count | `.custom`/`.uneven`: `clamp((w/200 + 10·ln d) × factor, 4, 800)`, 4 if d < 5 s; `.classic`: `gridTargetCount` (I-53); `.fixedGrid` is rows × columns; `.auto`: `autoTargetCount` (I-52) | `LayoutProcessor.calculateThumbnailCount` |
| Frame sampling window & weights | 5 %–95 % of duration; 20 % / 60 % / 20 % over thirds; uniform for `.fixedGrid`, and `.auto` without `forIphone` | `ThumbnailProcessor.calculateExtractionTimes` (+ preview copy) |
| Decode tolerance | ±1 s (0 with `useAccurateTimestamps`, nearest keyframe with `reduceSourceReads`) | `ThumbnailProcessor.applyTimeTolerance` (generators, animation, palette swatches) |
| Frame labeling parallelism / GPU batch | 8 / 20 frames per command buffer | `processedFramesStream` / `generateMosaicStream` |
| Background sampling | tiles at 25–75 % of the duration, 24 × 14 px each, ≤ 20 000 pixels clustered (12 clusters, 10 iterations, merge ΔE 8), 5 colors, mesh 256 × 256 | `MosaicPalette` |
| Label font | text spans ¼ of the decoded frame's width (so ¼ of the cell once composited); at least 8 px, at most 25 % of the frame height; sized from a fixed template (`00:00:00`, or `Frame 000`, which is the one that spans ¼) | `overlayFontSize` |
| Frame corner radius / vignette | 8 % of min side; 35 % black from 65 % radius | `addTimestampToImage` |
| Header minimum height | thumbHeight × (0.3…1.0 from density M…XXS), ×2 for portrait | `minimumHeaderHeightFraction` |
| iPhone layout (deprecated in 2.0.1) | 1200 px wide, 1 column, ≤ 8000 px tall | `calculateiPhoneLayout` |
| Grid layouts and spacing | `.classic` cells ≥ 50 px; `.custom` size ratio 2.0/1.6/1.33/1.25 by AR; automatic gaps 2 %, at most 5 % (I-53, I-54) | `LayoutProcessor+Grids.swift` |
| Layout cache | 64 entries, cleared wholesale; `.auto` uncached | `LayoutProcessor` |
| `.auto` thumbnail count | Medium width `clamp(300 × √(w / 2500), 100, 400)`; factor × `clamp(∛(d / 1800), 0.4, 1.6)`; one step down past 30–50 min; ≤ 1000, ≤ 50 per axis; frames ≥ 40 px; fast mode ≤ 1 per second (I-52) | `LayoutProcessor+Auto.swift`, `autoCellBudget` |
| Animation sizes | `.large` ≤ 1280×720, `.small` ≤ 960×540; fps (0, 240]; WebP animated quality 80 | `extractFramesForGif`, validation, `MosaicKitWebP` |
| Color DNA minimum height | 8 px (init only) | `ColorDNAConfig.init` |
| Preview clip count | `base(density) + (8 if d > 1800 s else 4)·ln d`; base 4/8/12/16/24/32/48 | `PreviewConfiguration` |
| Preview timestamp dedupe | 10 ms | `calculateExtractTimestamps` |
| Preview overlay cue | first ≤ 1 s of each clip, "HH:MM:SS" | `composeVideoSegments` |
| Export stall timeout | 120 s macOS / 60 s iOS; ffmpeg 120 s stall, 3600 s total; SIGKILL 2 s after SIGTERM | exporters, `runFFmpeg` |
| Export retry | ≤ 3 attempts, 1 s apart, only on stall or AVError −11847 | `PreviewGeneratorCoordinator.executeWithBackgroundRetry` |
| Preview concurrency (auto) | `min(cores−1, RAM/0.5 GB, 2)` | `calculateOptimalConcurrency` |
| Mosaic concurrency (auto) | `min(max(2, cores/2), max(2, RAM_GB / (w·factor/2000)))` | `generateMosaicsForVideos` / `ForFiles` (`w` = screen pixel width for `.auto`) |
| Free space before a run (2.5.0) | `minimumFreeSpace`: mosaic `nil` = no check; preview `nil` = 500 MiB for every export mode, `0` = off; the ffmpeg temp folder uses the same figure | `OutputPreflight`, `FFmpegEncoder.checkFreeSpace` |
| Staging sweep (2.5.0) | `staleStagingMaxAge` default 24 h (`OutputMaintenance.defaultStagingAge`), floor 5 min (`minimumStagingAge`), `nil` = off | `OutputMaintenance.swift` |
| iCloud coordinated publication (2.5.1) | `coordinatedPublication` default `false` (opt-in; I-83) | `MosaicConfiguration`, `PreviewConfiguration`, `OutputStrategy.choose(_:allowCoordinated:)` |
| Share copy chunk, probe cache (2.5.0) | 4 MiB per chunk with a cancellation check; destination capabilities cached 60 s per folder | `OutputTransaction.copyChunkSize`, `OutputStrategy.cacheLifetime` |
| ffmpeg diagnostics | last 8 KB of stderr | `runFFmpeg` |
| Filename length | base truncated at 200 chars (mosaic default naming) | `MosaicConfiguration.generateFilename` |
| Discovery | 15 extensions; metadata concurrency 1…64 (default 2) | `VideoInputScanner.swift` |

### 4.6 Non-obvious design decisions & likely rationale

| Decision | Likely rationale | Consequence to respect |
|---|---|---|
| WebP split into its own product with an injected encoder | Only WebP clients compile libwebp (documented in `Package.swift`) | Never import `libwebp` in core. Keep the protocol small. |
| No-clobber by `renamex_np` → `link(2)` → `fopen("wx")` + `rename`, per volume with a runtime fallback (2.5.0) | `link` returns `ENOTSUP` on SMB (PR #30, confirmed by the maintainer); local volumes can do better, so the placeholder claim is the last resort, not the only path | Don't collapse it to one call; the `fopen("wx")` path is what a share without exclusive rename or hard links still uses (§F12) |
| A publication strategy per destination, chosen in `OutputTransaction.init` (2.5.0, D6) | A share needs a local encode and a sequential copy; iCloud needs the file coordinator and no hidden files in the synced folder | `stagingURL` is not always in the destination folder. SMB and iCloud paths are unmeasured (Q14); the iCloud one is opt-in (`coordinatedPublication`, I-83), so do not make it automatic again before Q14 is measured |
| Metadata stamp in the staging file, dates and tags after publish (2.5.0) | XMP and movie items are written by the encoder; `setAttributes` and Finder tags need the final path | Never apply dates or tags to a staging file; a skipped output is left alone |
| Legacy `AVMutableVideoComposition` instead of `AVVideoComposition.Configuration` | The new API drops the layer-instruction scale transform (the code comment explains this) | Don't "modernize" `buildLegacyVideoComposition` without re-testing downscaling |
| `.timeDomain` pitch algorithm for speed-ups | `.spectral` stalls the offline mixer in the background; `.varispeed` conflicts during export | Keep it unless background export is re-validated |
| Detached `.userInitiated` export tasks + `ProcessInfo` activity (macOS) | Prevent App Nap / background throttling from stalling VideoToolbox | Needed for long exports; see the DocC `PreviewExporting` article |
| Stored detached task for SJS | SJS has no cancel API; only Task cancellation stops its writer | Keep a handle to the task |
| Pull-based `MosaicFrameSource` was reverted, then removed (S-1, #38) | **Confirmed by the maintainer:** it shipped in 1.7.0 as a reliability-spec deliverable (bounded memory), then was reverted (PR #29, with PR #28 restoring pipelined GPU batches) because generation was **30–45 % slower** than the batched `images(for:)` path | Throughput is a hard requirement. The dead type was removed in S-1 (#38); the design stays in git history. Any backpressure must be benchmarked against the batched path; prefer producer credits over per-frame pulls (§2.6). |
| 20-frame command buffers | PR #28 "Restore pipelined Metal mosaic batches": 8-frame batches increased submissions ~2.5× | Don't shrink batches without measuring |
| Background painted after the tiles | Its colors come from the middle of the movie, known only then; tiles go on a transparent canvas | Costs a second mosaic-sized texture for the composite |
| `PreviewConfiguration` stores the max resolution as a raw `String` | Keeps the struct Codable without availability gating on `ExportMaxResolution` | Both are now OS 26+, so this could be simplified |

### 4.7 Tricky code explained

- **Progress handler revisions** (`MetalMosaicGenerator.setProgressHandler` / `releaseProgressHandler`):
  1. Each `setProgressHandler` stamps a new revision UUID.
  2. A generation captures the handler and the revision **at start**.
  3. When a generation ends, it removes the handler only if no other generation for that video
     is running **and** the revision is unchanged.

  Result: a handler set for the next run is not deleted by the previous run's cleanup, and a
  handler is effectively one-shot per generation.
- **`batchEpoch` race closure:** `generateMosaicForBatch` / `runTrackedGeneration(…batchEpoch:)`
  check the epoch and register the task in the same actor turn, with no `await` in between. A
  concurrent `cancelAllGenerations()` therefore either happens first (the guard throws) or finds
  the task registered (and cancels it).
- **`PreviewProgressDelivery`:** a `Mutex<Bool>`-guarded "terminal" latch. After a
  non-active status (completed, failed, cancelled), all later events (including late exporter
  progress) are dropped. `defer { delivery.finish() }` closes it even on throw.
- **`synchronizeGPU`:** command buffers on one queue execute in commit order, so awaiting an
  empty barrier buffer proves all earlier work (from *this and every other job* on the queue)
  completed before readback.
- **`OutputTransaction` and `defer discard()`:** `discard()` runs *after* a successful
  `commit()` too. It is harmless because the staging file was already renamed away.
- **Existing-output decision + `{time}`:** the batch `runDate` (or one `referenceDate`) is captured
  once so the existence check, `planOutputs` and the save resolve the same folder and name. Keep
  passing it when adding new path calls, and go through `plannedEntry` (rules card #17).

### 4.8 Change checklists

**Adding a configuration option (mosaic or preview):**
1. Add a stored property with a default. Add it to `CodingKeys`, `encode`, and
   `init(from:)` **with `decodeIfPresent ?? default`**.
2. Add it to the relevant initializers without breaking the existing signatures (there are
   several overlapping inits; add a trailing defaulted parameter).
3. Add validation in `ConfigurationValidation.swift`.
4. Decide whether it affects output identity. If so, include it in `configurationHash` (mosaic)
   or the filename config hash (preview). Otherwise, skip-if-exists will return stale outputs
   generated with the old value. (A preview's default name carries no setting: its `.skip`
   matches by name pattern, I-67.)
5. For preview options, update `PreviewConfiguration.hash(into:)` if needed, and
   `exportDescription` if it changes the encoding.
6. Add tests: Codable round-trip, decoding **without** the key, validation, and the
   path/filename effect. Update the README configuration reference and DocC.
7. If the option changes the pixels or the encoded file, add it to the config's `PixelIdentity` in
   `ConfigurationIdentity.swift` (`configId`; 2.4.0). Otherwise `.skipIfUnchanged` keeps a stale file.
8. If `validate()` gains a rule that depends on the configuration alone, list it in `constraints`
   (`ConfigurationConstraint.swift`); a test runs every listed rule against a breaking configuration.
   Add a persisted enum's raw values to the §5.2.3 enum table.

**Adding an output format:**
1. `OutputFormat` (still) and/or `AnimatedFormat`, with `fileExtension` and `uti`.
2. Encoding in `MetalMosaicGenerator.saveMosaic` and/or `AnimatedGifGenerator.save`. Always go
   through `OutputTransaction`.
3. Gate availability at runtime (`CGImageDestinationCopyTypeIdentifiers`, as
   `AnimatedFormat.isWritable` does), plus validation.
4. Say whether the format can carry the source stamp: `OutputFileMetadata.canEmbed(in:)` and `ImageFileWriter` / `AnimatedGifGenerator` (2.5.0, I-81); a format that can't gets `OutputWarning.sourceInfoNotEmbedded`.
5. README format table, tests.

**Adding a name input that a batch shares (2.5.2, I-84):** a value the batch entry points set once (run date, ranks) must be settable by `pinnedForBatch` too, and the single-video path must read it from the configuration and never reset it. Add it to the pin, to `BatchPinningTests`, and keep `withX()` helpers "keep what is set".

**Adding a naming token (2.4.0):**
1. A token both configs share (about the source, the batch or the run) goes in
   `OutputNamingContext.sharedValues` and in `NamingToken.sourceAndRun` (`NamingToken.swift`). Mind the joiner:
   `/` for a folder template, `_` for a file name.
2. A token specific to one output goes in that config's `directoryTemplateValues` / `filenameTemplateValues`
   (`MosaicConfiguration+Naming.swift`, `PreviewConfiguration.swift`) and in its published list; an animation
   token goes in `animationValues`.
3. `NamingTokenTests` and `NamingPhase2TokenTests` keep each list equal to what the resolver dictionaries hold:
   add a test for the value, and for the empty case (an empty value drops a folder component).
4. A token that reads something new about the source needs it on `VideoInput` (as `sourceRoot` was added).
5. Update the README token tables, DocC, §F12 and §5.7. Never rename a shipped token.

**Touching preview export:**
1. Keep `withTaskCancellationHandler` → token bridging and the watchdogs.
2. Keep staging via `OutputTransaction`.
3. Re-check `validate()` for combinations that the exporter silently ignores (Passthrough,
   overlays, ffmpeg).
4. Update `PreviewExportDescription` so the UI description stays truthful.

**Touching layout:**
1. The cache key must include every input that affects the result.
2. Check `thumbCount == positions.count == thumbnailSizes.count`, and that sizes and positions
   stay inside `mosaicSize`.
3. Run `LayoutProcessorTests` and `LayoutCoherenceTests`.

### 4.9 Platform roadmap: iOS / macOS 27 APIs relevant to MosaicKit

The package's minimum deployment target is **26**, so everything below must be gated with
`if #available(iOS 27, macOS 27, macCatalyst 27, *)`. Sources are Apple's documentation JSON
(developer.apple.com) as of 2026-09-25, plus one third-party observation, marked.

| API (27.0) | What it does | Relevance to MosaicKit | Recommendation |
|---|---|---|---|
| **`AVAssetExportSession.configureForResumableExport() async -> ResumptionState`** | Call it after configuring preset, file type, and output, and before exporting. It validates that the configuration supports resumption and looks in **`directoryForTemporaryFiles`** for partial results from previous attempts. Returns `.resumable(isResumingFromPreviousState:)` or `.notResumable(failureReason:)`. Failure reasons: `incompatibleSessionSettings`, `incompatibleTemporaryDirectoryContents`, `temporaryDirectoryDoesNotExist`, `unsupportedForPresetOnPlatform`. A non-resumable export still works normally. | **High.** The preview pipeline already *retries* stalled or interrupted exports (≤ 3×, AVError −11847) but restarts from zero, which is costly for long previews on iOS when the app is backgrounded. Applies to the **`.native`** exporter and the **ffmpeg passthrough stage** (both `AVAssetExportSession`). **Not** to `.sjs` (AVAssetWriter-based) or the ffmpeg transcode. | **Implemented** (opt-in, `.native` only, `ResumableExport.swift`). Corrections to this row: the ffmpeg passthrough stage is not supported; audio mix and the animation tool are accepted. A hand-built video composition hangs without `sourceTrackIDForFrameTiming`, speed-up can produce truncated video (excluded), and `allowsParallelizedExport` is rejected. The checkpoint holds the output too, so the final name and folder may change between attempts. |
| `kVTCompressionPreset_ConsistentQuality`, `kVTCompressionPropertyKey_ConstantQualityFactor` (0.0–1.0) | Hardware encoding tuned for **consistent visual quality**, with or without bitrate constraints (CRF-like). | **Medium.** Could give `.sjs` (AVAssetWriter / VideoToolbox) a real quality knob mapped from `compressionQuality`, closing much of the quality gap that motivates the external ffmpeg path, and without an external binary. | Prototype: pass it through `AVVideoCompressionPropertiesKey` in SJS's video output settings (verify SJS / AVAssetWriter forward unknown VT keys). Compare file size and quality with libx265 CRF. |
| `AVAssetWriter.isProVideoStorageSupported` / `usesProVideoStorage` | ProRes / pro-video storage optimization | Low (previews aren't ProRes) | None |
| `kCGImageSourcePrioritizeQuality`, `kCGImageSourceAllowableTypes` | Decode-side: best RAW decode; restrict decodable formats | Low. `kCGImageSourceAllowableTypes` could harden **watermark image** loading (restrict to PNG/JPEG/HEIC). | Optional hardening of `applyImageWatermark` |
| **WebP encoding in ImageIO** | **Still not available.** ImageIO decodes WebP (since iOS 14 / macOS 11) but ships no encoder; `org.webmproject.webp` is not among the writable types on macOS 27.2 (third-party observation: `xocialize/webp-swift` README). No 27.0 ImageIO symbol adds WebP writing (checked against the ImageIO symbol list). | **Keep `MosaicKitWebP`** (libwebp) for `.webp` | No change. Re-check `CGImageDestinationCopyTypeIdentifiers()` each OS release. |
| **AVIF encoding in ImageIO** | Reported **writable** via `CGImageDestination` on macOS 27.2 (same third-party source lists AVIF among 22 writable types). Decoding has been supported since iOS 16 / macOS 13. | **Medium–High.** A native, dependency-free, web-friendly format with better compression than WebP could become `OutputFormat.avif` (and possibly an animated AVIF sequence). | Add `.avif` gated at runtime by `CGImageDestinationCopyTypeIdentifiers().contains("public.avif")` (same pattern as `AnimatedFormat.isWritable`). Validate quality mapping and encode time on 5120-px mosaics. **Unverified on iOS 27:** test before promising. |
| HEIC / HEICS export | No new HEIC-writing API in 27.0. HEIC gain-map / HDR encode keys arrived in **26.0** (`kCGImageDestinationEncodeGenerateGainMapWithBaseImage`, …); irrelevant for SDR mosaics. | None for now | Keep the current HEIF path |
| `BGContinuedProcessingTask` | No 27.0 additions found | The DocC `BackgroundProcessing` article remains current | Pair it with resumable export: a backgrounded export that expires could *resume* on the next continued-processing task instead of restarting |

### 4.10 Phase 4 wrap-up

**Decisions / findings**
- 22 issues registered at the end of Phase 4 (I-23 … I-25 were added in the final pass). **Confirmed High:**
  - I-1 rotated sources are stretched;
  - I-2 the ffmpeg scale filter distorts non-16:9 and portrait video.
- **Confirmed Medium:** I-3, I-4, I-8, I-12, I-16, I-20, I-22. (I-5, I-6, and I-7 were downgraded in Phase 5 after re-checking the preset defaults.)
- **Q15 answered.** `MosaicCancellationTests` documents that `setConcurrencyLimit(0)` mid-batch is
  a no-op for the mosaic coordinator (not a pause). For the preview coordinator, 0 means *auto*
  (≤ 2), so there is no pause there either. **There is no pause primitive in either
  coordinator.**
- The `.custom` (default) layout is sound on typical inputs. Simulation: 107 requested → 110
  placed, AR ≈ 1.9 for a 16:9 target. A 9:16 source → 83 placed.
- iOS 27: **resumable export** is the most valuable addition, then the VideoToolbox
  constant-quality factor, then native **AVIF** (to verify). WebP still requires libwebp.

**Open questions**
- Q11 measure actor serialization.
- Q13 runtime checks for I-3 pix_fmt and I-7.
- Q14 iCloud staging behavior.
- Q16 which export settings `configureForResumableExport` accepts (composition, audio mix,
  presets).
- Q17 AVIF writability on iOS 27, and animated AVIF support.

**Next steps (Phase 5):** glossary, API reference tables for every public type, a Codable model
diagram (the "schema"), error catalog with messages, and usage examples.

<details><summary>Simulation scripts used for I-8 and the custom-layout check (Python ports of the Swift arithmetic)</summary>

```python
# .dynamic (LayoutProcessor.calculateDynamicLayout + calculateOptimalGridSize; removed in 2.0)
import math
def grid(n):
    base=int(math.sqrt(n)); rows=base; cols=math.ceil(n/rows); ar=cols/rows
    return (rows+1,cols-1) if ar>2 else (rows-1,cols+1) if ar<0.5 else (rows,cols)
def dynamic(n,W,ar):
    rows,cols=grid(n); cr,cc=rows//2,cols//2
    maxw=W/cols*1.5; minw=W/cols*0.8; maxh=maxw/ar; minh=minw/ar
    y=0; placed=0; overlap=0; widest=0
    for r in range(rows):
        x=0; rh=minh+(maxh-minh)*(1-abs(r-cr)*0.15)
        for c in range(cols):
            if placed<n:
                tw=minw+(maxw-minw)*(1-abs(c-cc)*0.15)
                if tw/ar>rh+4: overlap+=1
                x+=tw+4; placed+=1
        widest=max(widest,x); last=x; y+=rh+4
    return dict(canvasW=int(last), widestRow=int(widest), H=int(y), overlapping=overlap)
# dynamic(107,5120,16/9) -> {'canvasW': 4737, 'widestRow': 6257, 'H': 3280, 'overlapping': 40}
```
</details>


## Part 5 — Technical Reference & Glossary

> Quick-lookup reference: terms, every public type, the model "schema" (there is no database;
> the persisted schema is the `Codable` model graph), status and error catalogs, and
> copy-pasteable usage. Defaults are the values produced by the primary initializers unless
> noted otherwise.

### 5.1 Glossary

| Term | Meaning in MosaicKit | Where |
|---|---|---|
| **Mosaic / contact sheet** | One still image containing a grid of frames sampled across a video | F3 |
| **Preview / highlight reel** | A short video stitched from evenly distributed clips ("extracts") of the source | F8 |
| **Extract / clip** | One source time range inserted into a preview composition | `PreviewGenerationLogic` |
| **Density** | Named multiplier (`XXL` 0.25 … `M` 1.0 … `XXS` 4.0) that scales frame count (mosaic) and clip count (preview) | `DensityConfig` |
| **Layout type** | Frame-arrangement algorithm: `custom` (three-zone), `classic`, `auto`, `iphone` (deprecated), `fixedGrid`, `uneven` | `LayoutType`, `LayoutProcessor` |
| **Three-zone layout** | The `custom` algorithm: rows of small cells on top and bottom, larger centered cells in the middle | `calculateCustomLayout` |
| **Aspect ratio (target)** | Requested mosaic shape (`16:9`, `4:3`, `1:1`, `21:9`, `9:16`, `3:4`). The generator re-normalizes it to the nearest preset after layout | `AspectRatio` |
| **Cell / thumbnail** | One frame's slot in the layout (`positions[i]`, `thumbnailSizes[i]`) | `MosaicLayout` |
| **Visual treatment** | Rounded corners (8 %) + vignette applied to every frame before compositing | `addTimestampToImage` |
| **Frame label** | Timestamp or "Frame N" drawn on a frame | `FrameLabelConfig` |
| **Metadata header** | Band above the grid with title, duration, size, codec, … | `HeaderConfig`, `createMetadataHeader` |
| **Color DNA** | Strip where each column is the average color of one frame ("movie barcode") | `ColorDNAConfig`, `OverlayProcessor` |
| **Smart background** | Mesh gradient of the dominant colors from the middle of the movie | `MosaicPalette`, `paintBackground` |
| **Animated export** | GIF / HEICS / animated WebP made from the mosaic's frame times | `GifCreationMode`, `AnimatedGifGenerator` |
| **Configuration hash** | `"<width>_<density>_<W-H>_<layoutToken>"`, the default mosaic sub-folder and filename suffix | `MosaicConfiguration.configurationHash` |
| **Skip-if-exists** | With `ExistingOutputPolicy.skip` (the default; `overwrite == false`), return the existing output URL without generating. With a timestamped default name it matches an earlier run's `<name>_mosaic_*` / `_preview_*` by pattern | generators, `ExistingOutputResolver` |
| **ExistingOutputPolicy** | `.skip` / `.overwrite` / `.uniqueSuffix` / `.fail` (2.3.0) and `.skipIfUnchanged` (2.4.0, needs `writeManifest`): what to do with an output that exists | `Models/ExistingOutputPolicy.swift` |
| **OutputDisposition** | What a generation did with the file: `.generated`, `.skipped`, `.overwritten`, `.renamed` | results, `MosaicGenerationOutcome`, `PreviewOutcome` |
| **Output plan** | Dry-run list of the files a batch writes or leaves, with states, collisions and warnings | `OutputPlan`, `planOutputs(for:runDate:)` |
| **configId** | 8 hex digits that follow every setting that changes the pixels (2.4.0); the `{configId}` token and the manifest's identity. Not in `configurationHash` or any default name; can change between releases | `ConfigurationIdentity.swift` |
| **Manifest** | `<output file name>.mosaickit.json` beside an output (`writeManifest`, 2.4.0): source, `configId`, configuration, run. Not the scene sidecar | `OutputManifest.swift` |
| **Source root** | The folder a scan started from, on `VideoInput.sourceRoot` or `sourceRoot` of a configuration (2.4.0); `{relativeDir}` and `mirrorSourceTree` are relative to it | `OutputNamingContext.swift` |
| **NameSanitization** | How `{name}`, `{parent}`, `{relativeDir}` and default names are made safe (2.4.0): `strict`, `standard`, `minimal`, `none` | `NameSanitization.swift` |
| **OutputFolderLayout** | Where an output folder comes from (2.4.0): `automatic` (the historical rule), `baseFolder`, `configurationSubfolder`, `template` | `OutputFolderLayout.swift` |
| **Staging file / publication** | Hidden `.mosaickit-<UUID>.<ext>` written first (in the destination folder, or in `MosaicKitStaging` for a share, or an iCloud folder with `coordinatedPublication`), then renamed or copied onto the final path | `OutputTransaction` |
| **Placeholder claim** | Zero-byte final file created with `fopen("wx")` before the rename. Since 2.5.0 the last fallback of `NoClobberMethod`, after `renamex_np(RENAME_EXCL)` and `link(2)`. Counts as absent and is unlinked if the rename fails (2.3.0) | `OutputTransaction.publishByClaiming` |
| **OutputStrategy** | How a destination is published to (2.5.0): `.localAtomic`, `.remoteStaged` (local encode, chunked copy, rename), `.coordinated` (iCloud, `NSFileCoordinator`; opt-in through `coordinatedPublication` since 2.5.1) | `OutputStrategy.swift` |
| **Staging sweep** | Deleting stale `.mosaickit-*` files: `OutputMaintenance.removeStaleStaging`, run by the coordinator batch methods (2.5.0, I-79) | `OutputMaintenance.swift` |
| **Preflight** | Writable-folder and free-space check before any work (2.5.0, I-80) | `OutputPreflight.swift` |
| **OutputLocation** | A folder plus a security-scoped bookmark, parallel to the plain URL properties (2.5.0, I-82) | `OutputLocation.swift` |
| **Export mode** | Preview encoder: `.native` (AVAssetExportSession), `.sjs` (SJSAssetExportSession / AVAssetWriter), `.ffmpeg` (passthrough + external ffmpeg) | `PreviewExportMode` |
| **Passthrough** | Export without re-encoding. It cannot apply a video composition or audio mix | presets, ffmpeg stage 1 |
| **Effective export preset** | `exportPresetName ?? format.exportPreset(quality:)` | `PreviewConfiguration.effectiveExportPreset` |
| **Export description** | Mode-agnostic "what will this export produce" summary for UIs | `PreviewExportDescription` |
| **Stall** | No export progress for 120 s (macOS) / 60 s (iOS). Triggers cancel and `exportStalled` | exporter watchdogs |
| **Foreground gate** | iOS-only wait for the app to return to the foreground before (re)trying an export | `AppLifecycleMonitor`, coordinator |
| **Tracked task** | Unstructured `Task` stored in a dictionary so `cancel(for:)` can reach it | generators, coordinators |
| **Attempt** | One execution of a job. Retries get a new attempt ID | `GenerationAttemptID` |
| **Batch epoch** | Counter bumped by `cancelAllGenerations()` so running batch loops stop dequeuing | coordinators |
| **Cancellation token** | Mutex-backed flag the preview pipeline polls; bridged from Task cancellation | `CancellationToken` |
| **Terminal latch** | Drops progress events that arrive after completed/failed/cancelled | `PreviewProgressDelivery` |
| **Barrier command buffer** | Empty Metal command buffer awaited to prove all earlier GPU work finished | `synchronizeGPU` |
| **Decode quality scale** | Multiplier on the decoded frame size relative to the cell size (1…4, default 1) | `ThumbnailProcessor.init` |
| **Suite mode** | `MOSAICKIT_SUITE_MODE` = `none` / `single` / `folder`; gates media-dependent tests | tests, CI |

### 5.2 Public API reference

#### 5.2.1 Entry points (actors & free functions)

| Symbol | Kind | Key members (all `async` unless noted) |
|---|---|---|
| `MetalMosaicGenerator` | `actor`, `MosaicGeneratorProtocol` | `init(layoutProcessor: LayoutProcessor = LayoutProcessor()) throws` (throws `MetalProcessorError` without Metal) · `generate(for:config:forIphone:) throws -> URL` · `generateReportingOutcome(for:config:forIphone:) async throws -> MosaicGenerationOutcome` (2.3.0; a `MosaicGeneratorProtocol` requirement with a default implementation) · `generateMosaicImage(for:config:forIphone:) throws -> CGImage` · `extractThumbnails(for:options:) throws -> [VideoThumbnail]` · `extractThumbnailImages(for:options:) throws -> [CGImage]` · `exportThumbnails(for:options:to:) throws -> ThumbnailExport` (thumbnail extraction, 1.14; not protocol requirements; run off the actor, reached by `cancel(for:)`/`cancelAll()`) · `cancel(for:)` · `cancelAll()` · `setProgressHandler(for:handler:)` (one-shot per generation) · `getPerformanceMetrics() -> [String: Any]` |
| `MosaicGeneratorProtocol` | `protocol …: Actor` | The mosaic requirements above, without thumbnail extraction (`forIphone` has no default at the protocol level; `generateallcombinations` removed in 2.0) |
| `MosaicGeneratorCoordinator<Generator: MosaicGeneratorProtocol>` | generic `actor` | `init(mosaicGenerator:concurrencyLimit: = 0)` · `setConcurrencyLimit(_:)` · `generateMosaic(for:config:forIphone:progressHandler:) throws -> MosaicGenerationResult` · `generateMosaicImage(…) throws -> MosaicGenerationImage` · `generateMosaicsforbatch(videos:config:forIphone:progressHandler:) throws -> [MosaicGenerationResult]` · `generateMosaicsForFiles(_:config:forIphone:progressHandler:) throws -> [MosaicGenerationResult]` · `cancelGeneration(for:)` · `cancelAllGenerations()`. Public stored: `logger`, `signposter`, `mosaicGenerator`, `concurrencyLimit`. Public computed: `activeTasks` (read-only view by video ID since S-3) |
| `createDefaultMosaicCoordinator(concurrencyLimit: = 0) throws` / `createMosaicCoordinatorWithMetal(…)` | free funcs | Return `MosaicGeneratorCoordinator<MetalMosaicGenerator>` |
| `PreviewVideoGenerator` | `actor` | `init()` · `generate(for:config:progressHandler:) throws -> URL` · `generateComposition(for:config:progressHandler:) throws -> AVPlayerItem` · `setProgressHandler(for:handler:)` · `cancel(for:)` · `cancelAll()` |
| `PreviewGeneratorCoordinator` | `actor` | `init(concurrencyLimit: = 0)` · `generatePreview(for:config:progressHandler:) throws -> URL` · `generatePreviewComposition(…) throws -> AVPlayerItem` · `generatePreviewsForBatch(videos:config:progressHandler:) throws -> [PreviewGenerationResult]` · `generatePreviewCompositionsForBatch(…) throws -> [PreviewCompositionResult]` · `cancelGeneration(for:)` · `cancelAllGenerations()` · `setConcurrencyLimit(_:)` · `getPerformanceMetrics()` |
| `AppLifecycleMonitor` | `actor`, singleton `.shared` | `isInBackground` · `waitUntilForeground()` (cancellation-aware) |
| `scanVideos(in:recursive:) -> [VideoInput]` | free func (non-throwing, legacy) | See F1. Like `discoverVideos` and `discoverVideosReportingFailures`, it records the scanned folder as each input's `sourceRoot` (2.4.0, I-74) |
| `discoverVideoSources(in:recursive:) throws -> [VideoSource]` | free func | No metadata I/O |
| `discoverVideos(in:recursive:metadataConcurrency: = 2) throws -> [VideoInput]` | free func | Inspects up to 1…64 files at a time. The first failure aborts the whole scan |
| `discoverVideosReportingFailures(in:recursive:metadataConcurrency: = 2) throws -> VideoDiscoveryReport` | free func | Same, but failures are collected: `report.videos` and `report.failures` (`url`, `error`) (F-8c) |
| `MosaicKitWebP.register()` | static func (product `MosaicKitWebP`) | Installs `DefaultMosaicKitWebPEncoder` into `MosaicKitWebPSupport.encoder` |
| `SceneAnalyzer` (`actor`, 2.1) : `SceneAnalysisProviding` | scene analysis | `init(cache:detectors: = .shared, progress: = nil)` · `static defaultCacheRoot` · `analysis(for: SceneSource) async throws -> SceneAnalysis` · `analysisResult(for:)` (adds `cacheHit`). Single-flight per key, cancellation-aware, videos under 5 s are one shot with no detector. With `DiskSceneCache`, trims the folder at init (200 MB, 365 days). Supporting types: `SceneSource`, `SceneDetector` (+ `SceneDetectorRegistry.shared.register(_:)`, `preferred()`), `SceneAnalysisCache` (`DiskSceneCache(root:)`, `InMemorySceneCache`), `FixedShotsProvider` (tests, tools), `SceneSidecar` / `SceneSidecarStore`, `cachedAnalysis(for:)`, `SceneAnalysis`, `SceneSegment`, `SceneOptions`, `SceneMarking`, `SceneReport`, `PreviewSceneMarker`, `SceneDetectionError`. Core ships no detector. |
| `PreviewVideoGenerator.generateReportingScenes(for:config:progressHandler:)` (2.1) | method | `→ PreviewOutcome { url, scenes: SceneReport?, markers: [PreviewSceneMarker], disposition: OutputDisposition (2.3.0) }`; `init(sceneCache:)` picks the analysis cache folder |
| `FFmpegFallback` (`enum`, 2.0, macOS) | static API | `enable(ffmpegBinaryPath:ffprobeBinaryPath: = nil, cacheDirectory: = nil, maximumCacheBytes: = defaultMaximumCacheBytes) throws` · `disable()` · `clearCache() throws` · `isEnabled` · `isSupported` · `route(for:) async throws -> FFmpegFallback.Route` (`.native`, `.remuxed`, `.ffmpeg`) · `defaultCacheDirectory` · `defaultMaximumCacheBytes` (20 GB). Process-wide opt-in (I-38, §F2). `enable` throws `MosaicError.invalidConfiguration` on iOS/Catalyst, for a non-executable binary or an unusable cache folder. Replaces `TransportStreamRemuxer` |

#### 5.2.2 Lower-level public components (usable directly, less stable)

| Symbol | Notes |
|---|---|
| `ErrorDiagnostic`, `ErrorDiagnostics`, `DiagnosableError`, `StageFailure`, `FailureStage`, `FFmpegCopyDiagnostic` (2.6.0) | Error chains and stage context: see §5.5 and `MIGRATING-TO-2.6.0.md`. `FFmpegFallback.lastCopyDiagnostic(for:)` reads why the last ffmpeg copy of a source was given up. |
| `LayoutProcessor` (`final class`) | `init(aspectRatio:)`, `mosaicAspectRatio`, `updateAspectRatio(_:)`, `calculateLayout(originalAspectRatio:mosaicAspectRatio:thumbnailCount:mosaicWidth:density:layoutType:grid:spacing:reservedHeight:overlayHeight:) -> MosaicLayout` (the last four default; for `.auto` `thumbnailCount` is the target, so read `thumbCount` from the result, and pass the header and strip height as `overlayHeight`, I-50), `calculateThumbnailCount(duration:width:density:layoutType:videoAR:grid:) -> Int`, `planFixedGrid(_:sourceAspectRatio:mosaicAspectRatio:mosaicWidth:spacing:reservedHeight:overlayHeight:) -> FixedGridPlan` (G-2, G-4: `overlayHeight` is the exact header + strip height for `.letterbox`/`.stretch`, from `ThumbnailProcessor.metadataHeaderHeight(for:width:height:thumbnailHeight:forIphone:headerConfig:)` and `ColorDNAConfig` for the width `LayoutProcessor.fixedGridCanvasWidth(requestedWidth:mosaicAspectRatio:)`; `.layout(MosaicLayout, effectiveWidth:, notes:)` or `.infeasible(FixedGridIssue, suggestions:)`; issues carry the numbers and an English `explanation`) |
| `ThumbnailProcessor` (`final class: Sendable`) | `init(config:decodeQualityScale:)`, `extractFramesForGif(…)`, `createMetadataHeader(for:width:height:thumbnailHeight:backgroundColor:forIphone:headerConfig:swatchColors:)`. Internal `extractFrames`/`forEachFrame(from:count:maximumSize:accurate:policy:duration:_:)`: the strict raw-frame decoder shared by animation frames and the public thumbnail extraction. Removed in 2.0: `extractThumbnails(…)`, `extractFramesStream(…)`, `extractThumbnailsUI(…)`, `generateMosaic(…)` (CG fallback), legacy `createMetadataHeader(metadata:…)` |
| `MetalImageProcessor` (`final class: @unchecked Sendable`) | `init() throws`, texture helpers (`createTexture(from: CVPixelBuffer / CGImage)`, `createCGImage(from:)`, `scaleTexture`, `compositeTexture`, `createFilledTexture`, `addBorder`), `generateMosaicStream(stream:…)`, `getPerformanceMetrics()` |
| `OverlayProcessor` (`enum`) | `averageColor(of:)`, `applyColorDNA(to:frameColors:config:) -> CGImage?`, `applyWatermark(to:config:) -> CGImage?` |
| `AnimatedGifGenerator` (`struct`) | `static save(frames:to:format: = .gif, frameDelay: = 0.1, overwrite: = true, loopCount: = 0) throws` (`loopCount`, 2.4.0: 0 = forever, 0…65 535) |
| `OutputNaming` (`enum`, 2.3.0) | `static isGeneratedOutput(_ url: URL) -> Bool`, `isGeneratedOutput(named:) -> Bool`: whether a file name is a default mosaic, preview or animation name (I-70; since 2.4.0 the animation's `_<size>_<fps>fps_` form and `*.mosaickit.json` manifests too) |
| `OutputManifest`, `OutputManifestStore`, `OutputManifestError`, `MosaicKitInfo` (2.4.0, I-78) | `OutputManifest` (`Codable`, `Sendable`): `formatVersion` (1, `currentFormatVersion`), `kind`, `configId`, `kitVersion`, `runDate`, `source: Source`, `outputs: [Output]` (`role`, `name`, `path`, and 2.5.0 `metadata: [String]`, `decodeIfPresent`), `mosaicConfiguration?`, `previewConfiguration?` (their bookmark data is stripped); `fileSuffix` `.mosaickit.json`. `OutputManifestStore`: `url(forOutput:)`, `read(forOutput:) throws -> OutputManifest?`, `decode(_:)`, `encode(_:)`. `OutputManifestError`: `unsupportedFormatVersion(found:supported:)`, `notAManifest`. `MosaicKitInfo.version` is the writer's release |
| `pinnedForBatch` (2.5.2, I-84) | `MosaicConfiguration.pinnedForBatch(_ videos: [VideoInput], runDate: Date = Date()) -> MosaicConfiguration`, `pinnedForBatch(sources: [URL], runDate: Date = Date())`; the same two on `PreviewConfiguration`. Sets the internal `runDate` and `batchRanks`; not persisted, not in `configId`. A video not in the list ranks 1. |
| `OutputLocation` (`Codable`, `Sendable`, `Hashable`, 2.5.0, I-82) | `url: URL`, `bookmarkData: Data?`, `init(url:bookmarkData:)`, `static bookmarking(_:) throws -> OutputLocation` (`.withSecurityScope` on macOS only), `refreshed() -> OutputLocation` (follows the bookmark; returns self when it does not resolve). Used by `MosaicConfiguration.outputLocation`, `PreviewConfiguration.outputLocation` and `.ffmpegTempLocation`; the generators resolve it and hold the grant for the run |
| `OutputFileMetadata`, `OutputMetadataKind` (2.5.0, I-81) | `OutputFileMetadata` (`Codable`, `Sendable`, `Hashable`): `copySourceDates`, `embedSourceInfo`, `includeSourcePath`, `finderTags: [String]`, `.none`, `isEmpty`; every key `decodeIfPresent`. `OutputMetadataKind` (`String`, `Codable`, `CaseIterable`): `sourceDates`, `sourceInfo`, `finderTags` |
| `OutputMaintenance`, `StagingSweepResult` (2.5.0, I-79) | `OutputMaintenance.removeStaleStaging(in:olderThan: = defaultStagingAge, recursive: = false) -> StagingSweepResult` (`@discardableResult`, synchronous), `defaultStagingAge` (24 h), `minimumStagingAge` (5 min), `localStagingDirectory`. `StagingSweepResult` (`Sendable`, `Hashable`): `removed: [URL]`, `removedBytes`, `skippedRecent`, `skippedInUse`, `removedCount`, `merging(_:)` |
| `ConfigurationConstraint` (`Codable`, `Sendable`, `Hashable`, `Identifiable`, 2.4.0, I-77) | `id`, `kind: Kind` (`range` `maximum` `exclusive` `requires` `unsupportedValue`), `fields` (JSON keys), `minimum?`, `maximum?`, `minimumIsExclusive`, `message`. Read through `MosaicConfiguration.constraints` and `PreviewConfiguration.constraints` |
| `NameSanitization`, `OutputFolderLayout` (`String` enums, `Codable`, `CaseIterable`, 2.4.0) | `NameSanitization`: `strict` `standard` `minimal` `none`, `apply(to:)`. `OutputFolderLayout`: `automatic` `baseFolder` `configurationSubfolder` `template`. Raw values are persisted |
| `RemoteReadLedger` (`final class: Sendable`), `RemoteReadRecord`, `RemoteReadFileTotal`, `RemoteSourceInfo` (`Processing/RemoteReadMetering.swift`) | Remote read metering. `RemoteSourceInfo.inspect(_:)` tells whether a source is remote (`http(s)`, or a file whose `URLResourceValues.volumeIsLocal` is false; `statfs` gives file-system type and mount source). `RemoteReadLedger.shared.records` / `.fileTotals` / `.reset()`. Internal `RemoteReadMeter.measure(url:operation:_:)` wraps `MetalMosaicGenerator.generate` / `generateMosaicImage`, `PreviewVideoGenerator.generate` and `VideoSource.inspect(preserving:)`; local sources pass straight through. Bytes come from system counters (64-bit interface `ifi_ibytes` via `sysctl NET_RT_IFLIST2`, `proc_pid_rusage` disk reads), split equally between overlapping operations: exact for a batch total, an estimate per file when files overlap; SMB/NFS reads are not in process disk I/O. Logs: OSLog `com.mosaicKit` / `remote-io`. `MOSAICKIT_REMOTE_IO=0` disables it |
| `MosaicKitWebPEncoding` / `MosaicKitWebPSupport` | Injection point for WebP encoding (`encodeStillWebP`, `encodeAnimatedWebP(frames:frameDelay:)`, and since 2.4.0 `encodeAnimatedWebP(frames:frameDelay:loopCount:)`, which has a default that refuses any count but 0; I-76) |

#### 5.2.3 Configuration models

**`MosaicConfiguration`** (struct, `Codable`, `Sendable`). Main init defaults:

| Property | Type | Default | Notes |
|---|---|---|---|
| `width` | `Int` | 2000 | 1…16384 enforced in generation |
| `density` | `DensityConfig` | `.m` | |
| `format` | `OutputFormat` | `.heif` | `.jpeg` `.png` `.heif` `.webp` |
| `layout` | `LayoutConfiguration` | `.default` (16:9, spacing −1 automatic, `.custom`, border off, shadow on) | |
| `includeMetadata` | `Bool` | `true` | header on/off |
| `useAccurateTimestamps` | `Bool` | `false` | 0 vs ±1 s decode tolerance |
| `reduceSourceReads` | `Bool` | `false` | Opt-in low-data reads (I-33): on-demand range loader for `http(s)` sources, keyframe-snapped frames. Not in `configurationHash`; invalid with `useAccurateTimestamps`. `minimal()` is a separate helper (no header, solid background, no ColorDNA) and doesn't reduce reads |
| `compressionQuality` | `Double` | 0.4 | 0…1; JPEG/HEIF/WebP still |
| `outputdirectory` | `URL?` | `nil` → video's folder | |
| `fullPathInName` | `Bool` | `false` | |
| `useMovieColorsForBg` / `backgroundColor` | `Bool` / `MosaicColor` | `true` / gray 0.5 | |
| `overlay` | `OverlayConfiguration` | `.default` | |
| `gifMode` / `gifSize` / `animatedFormat` / `gifFps` | enums / `Double` | `.disabled` / `.nochange` / `.webp` / 10 | see F6 |
| `existingOutputPolicy` | `ExistingOutputPolicy` | `.skip` | 2.3.0; always encoded, wins on decode (I-67). 2.4.0 adds `.skipIfUnchanged` (needs `writeManifest`); a payload with it is not readable before 2.4.0 |
| `overwrite` | `Bool` | `false` | derived: `existingOutputPolicy == .overwrite`; still encoded; setting `true` selects `.overwrite`, `false` selects `.skip` unless the policy is `.uniqueSuffix` or `.fail` |
| `planOutputs(for:runDate:)` | method → `OutputPlan` | | dry run of the folders, names, states and collisions (I-68) |
| `createOutputSubdirectory` | `Bool` | `true` | |
| `outputDirectoryTemplate` / `filenameTemplate` | `String?` | `nil` | token lists in F12 |
| `outputDirectory` | `URL?` | `nil` | 2.4.0 alias of `outputdirectory` (the saved key is unchanged) |
| `sourceRoot` | `URL?` | `nil` | 2.4.0 (I-74): the folder a scan started from; else the one recorded on `VideoInput.sourceRoot` |
| `mirrorSourceTree` | `Bool` | `false` | 2.4.0: copy the source's folders below the output folder; invalid with `fullPathInName` |
| `outputFolderLayout` | `OutputFolderLayout` | `.automatic` | 2.4.0: `.template` needs `outputDirectoryTemplate` |
| `nameSanitization` | `NameSanitization` | `.standard` | 2.4.0 (I-75): the historical mosaic rule |
| `animationFilenameTemplate` / `animationOutputDirectoryTemplate` | `String?` | `nil` | 2.4.0 (I-76); tokens in `animationFilenameTemplateTokens` / `animationDirectoryTemplateTokens` |
| `animationLoopCount` | `Int` | `0` | 2.4.0: 0 = forever, validated 0…65 535; in the pixel identity only when non-zero |
| `writeManifest` | `Bool` | `false` | 2.4.0 (I-78): write `<output>.mosaickit.json` |
| `staleStagingMaxAge` | `TimeInterval?` | 24 h | 2.5.0 (I-79): age before a batch sweeps `.mosaickit-*`; `nil` = off; floor 5 min. A saved `null` decodes to `nil`, a missing key to the default |
| `minimumFreeSpace` | `Int64?` | `nil` | 2.5.0 (I-80): bytes the output volume must have; `nil` checks only writability; negative is `invalidConfiguration` |
| `fileMetadata` | `OutputFileMetadata` | `.none` | 2.5.0 (I-81): source dates, source info, Finder tags; not in `configId` or the hash |
| `outputLocation` | `OutputLocation?` | `nil` | 2.5.0 (I-82): the output folder with a bookmark; wins over `outputdirectory` |
| `coordinatedPublication` | `Bool` | `false` | 2.5.1 (I-83): publish into an iCloud Drive / File Provider folder through `NSFileCoordinator`; off, such a folder is published as in 2.4; ignored for other volumes; not in `configId` or the hash |

Computed and methods: `configId` (2.4.0, 8 hex digits), static `constraints` (2.4.0), `configurationHash` (uses the internal `layoutToken`), `validate()`, `generateOutputDirectory(rootDirectory:videoInput:referenceDate:)`, `generateFilename(originalFilename:videoInput:)`, `animatedOutputURL(for:referenceDate:)`, `updateAspectRatio(new:)`, `static default`. Statics `directoryTemplateTokens` / `filenameTemplateTokens` (`[NamingToken]`, 2.2.1) and, since 2.4.0, `animationDirectoryTemplateTokens` / `animationFilenameTemplateTokens`: the tokens each template resolves; a test keeps them equal to the resolver dictionaries (`NamingTokenTests`, `NamingPhase2TokenTests`).

Other initializers and their deviations from the main init:
- the overlay init without `gifMode`: `gifSize .small`;
- the density-only init: width 2000, q 0.3, movie-color background on;
- the deprecated `forIphone:` init: `animatedFormat .gif`;
- `.default`: width 2000, density `.xl`.

**`PreviewConfiguration`** (struct, `Codable`, `Sendable`, `Hashable`):

| Property | Type | Default (`init`) | Notes |
|---|---|---|---|
| `targetDuration` | `TimeInterval` | 60 | `standardDurations` = 30…300 s in 30 s steps |
| `minimumExtractDuration` / `maximumPlaybackSpeed` | `TimeInterval?` / `Double?` | `nil` / `nil` | enable speed-up to honour a minimum clip length |
| `density` | `DensityConfig` | `.m` | |
| `format` | `VideoFormat` | `.mp4` | `.mp4` `.mov` `.m4v` |
| `includeAudio` | `Bool` | `true` | |
| `outputDirectory` / `fullPathInName` | `URL?` / `Bool` | `nil` / `false` | |
| `compressionQuality` | `Double` | 0.8 (clamped 0…1) | |
| `exportMode` | `PreviewExportMode` | `.native` | `useNativeExport` is a deprecated alias |
| `exportPresetName` | `nativeExportPreset?` | **`.AVAssetExportPresetHEVC1920x1080`** (decoded configs without the key: `nil`) | |
| `sJSExportPresetName` | `SjSExportPreset?` | `.hevc` (also on decode) | |
| `exportMaxResolution` | `ExportMaxResolution?` (stored as a raw string) | `"1080p"` (`defaultExportMaxResolutionRaw`) | Decision D3; README corrected in S-5 (I-13) |
| `ffmpegBinaryPath` / `ffmpegTempFolder` / `ffmpegEncodingOptions` | `String?` / `URL?` / `FFmpegEncodingOptions?` | `nil` | |
| `existingOutputPolicy` | `ExistingOutputPolicy` | `.skip` | 2.3.0; a preview's default name carries no setting, so `.skip` treats any earlier preview of the video in the folder as done. 2.4.0: `.skipIfUnchanged` compares the manifest (needs `writeManifest`) |
| `overwrite` | `Bool` | `false` | derived like the mosaic's; still encoded |
| `planOutputs(for:runDate:)` | method → `OutputPlan` | | as for mosaics |
| `enableAppLifecycleMonitor` / `enableExportRetry` | `Bool` | `true` / `true` | set both `false` for daemons / CLIs |
| `showTimestampOverlay` | `Bool` | `false` | native / SJS only |
| `enableResumableExport` / `resumableExportDirectory` | `Bool` / `URL?` | `false` / `nil` | OS 27, `.native`, normal speed, not passthrough. `ResumablePreviewExports.removeAll(in:)` discards checkpoints |
| `outputDirectoryTemplate` / `filenameTemplate` | `String?` | `nil` | |
| `sourceRoot` / `mirrorSourceTree` | `URL?` / `Bool` | `nil` / `false` | 2.4.0 (I-74), as for mosaics; `mirrorSourceTree` is invalid with `fullPathInName` |
| `outputFolderLayout` | `OutputFolderLayout` | `.automatic` | 2.4.0; a preview has no configuration subfolder (`.configurationSubfolder` is rejected) |
| `nameSanitization` | `NameSanitization` | `.strict` | 2.4.0 (I-75): the historical preview rule |
| `writeManifest` | `Bool` | `false` | 2.4.0 (I-78) |
| `staleStagingMaxAge` | `TimeInterval?` | 24 h | 2.5.0 (I-79), as for mosaics |
| `minimumFreeSpace` | `Int64?` | `nil` = 500 MiB | 2.5.0 (I-80): applies to every export mode; `0` turns it off; also the ffmpeg temp-folder check |
| `fileMetadata` | `OutputFileMetadata` | `.none` | 2.5.0 (I-81) |
| `outputLocation` / `ffmpegTempLocation` | `OutputLocation?` | `nil` | 2.5.0 (I-82): win over `outputDirectory` / `ffmpegTempFolder` |
| `coordinatedPublication` | `Bool` | `false` | 2.5.1 (I-83): as for mosaics |

Computed and methods: `configId` (2.4.0), static `constraints` (2.4.0), `effectiveExportPreset`, `exportDescription`, `baseExtractCount`, `extractCount(forVideoDuration:)`, `calculateExtractParameters(forVideoDuration:)`, `generateOutputDirectory(for:)`, `generateFilename(for:)`, `validate()`, statics `exterEtractCount(density:)`, `extractCountExt(…)`, `durationLabel(for:)`. Statics `directoryTemplateTokens` / `filenameTemplateTokens` (`[NamingToken]`, 2.2.1). `NamingToken` (`Sendable`, `Hashable`, `Identifiable`): `name`, `placeholder` (`{name}`), `summary`.

**`FFmpegEncodingOptions`**:

| Property | Default |
|---|---|
| `videoCodec` | `.hevc` (libx265); also `.h264`, `.copy`, `.hevcVideoToolbox`, `.h264VideoToolbox` |
| `crf` | 22 |
| `videoBitrate` | `nil` |
| `speedPreset` | `.medium` |
| `maxResolution` | `._1080p` |
| `audioCodec` | `.aac` |
| `audioBitrate` | `"128k"` |
| `extraArgs` | `[]` |

Factory: `from(quality:format:)` (see F9; `forPreview(quality:)` was removed in 2.0).

**Other enums** (raw values are persisted):

| Enum | Cases (raw values) |
|---|---|
| `DensityConfig` (struct presets) | `xxl`(0.25, ×0.125) `xl`(0.5, ×0.25) `l`(0.75, ×0.5) `m`(1.0, ×1.0) `s`(2.0, ×2.0) `xs`(3.0, ×4.0) `xxs`(4.0, ×8.0). Format: factor, extractsMultiplier |
| `LayoutType` | `auto` `custom` `classic` `iphone` (deprecated in 2.0.1: still decodes, not in `allCases`) `fixedGrid` `uneven` (tiles in several sizes; no extra options) (`fixedGrid` needs `LayoutConfiguration.grid: GridSpecification?`; every `fit`: `.adaptCanvas`, `.letterbox`, `.stretch`, `.crop`). `auto` fills the largest screen and ignores `width` and `aspectRatio` (I-50, 2.0.4). `dynamic` was removed in 2.0; a stored `"dynamic"` decodes as `custom` |
| `AspectRatio` | `16:9` `4:3` `1:1` `21:9` `9:16` `3:4` |
| `BorderColor` | `white` `black` `gray` |
| `OutputFormat` | `jpeg`(jpg) `png` `heif`(heic) `webp` |
| `AnimatedFormat` | `gif` `heic`(heics) `webp` |
| `GifCreationMode` | `disabled` `withMosaic` `gifOnly` |
| `GifSize` | `nochange` `large`(≤ 1280×720) `small`(≤ 960×540) |
| `FrameLabelFormat` / `FrameLabelPosition` / `FrameLabelBackground` | `timestamp` `frameIndex` `none` / `topLeft` `topRight` `bottomLeft` `bottomRight` `center` / `pill` `none` `fullWidth` |
| `WatermarkPosition` | `topLeft` `topRight` `bottomLeft` `bottomRight` `center` |
| `ColorDNAPosition` / `ColorDNAStyle` | `top` `bottom` / `barcode` `gradient` |
| `PreviewExportMode` | `native` `sjs` `ffmpeg` |
| `VideoFormat` | `mp4` `mov` `m4v` |
| `nativeExportPreset` | `AVAssetExportPresetPassthrough` `…HEVCHighestQuality` `…HEVC1920x1080` `…HighestQuality` `…MediumQuality` `…LowQuality` `…960x540` |
| `SjSExportPreset` | `hevc`("HEVC") `h264_HighAutoLevel`("HEVC High" ⚠ H.264) `h264_lowAutoLevel`("H264 LOW") |
| `ExportMaxResolution` | `1080p` `4K` `720p` `SD`(640×480) |
| `FFmpegEncodingOptions.SpeedPreset` | `ultrafast` … `veryslow` (→ VideoToolbox `-q:v` 40…90) |
| `ExistingOutputPolicy` (2.3.0, `String`, `Codable`, `CaseIterable`) | `skip` `overwrite` `uniqueSuffix` `fail`, and `skipIfUnchanged` (2.4.0; MosaicKit before 2.4.0 cannot decode it) (raw values persisted) |
| `NameSanitization` (2.4.0) | `strict` `standard` `minimal` `none` (raw values persisted) |
| `OutputFolderLayout` (2.4.0) | `automatic` `baseFolder` `configurationSubfolder` `template` (raw values persisted) |
| `OutputDisposition` (2.3.0) | `generated` `skipped` `overwritten` `renamed` |
| `OutputMetadataKind` (2.5.0) | `sourceDates` `sourceInfo` `finderTags` (raw values persisted in manifests) |

#### 5.2.4 Input, output, progress & job types

| Type | Fields |
|---|---|
| `VideoSource` | `url`, `title?`. `inspect(id:)`, `inspect(preserving:)` |
| `VideoInput` | `id: UUID`, `url`, `title` (defaults to the filename), `duration?`, `width?`, `height?`, `frameRate?`, `fileSize?`, `metadata: VideoMetadata`, and since 2.4.0 `sourceRoot: URL?` (the scanned folder; stored, so part of the synthesized `Codable` and `Hashable`; `withSourceRoot(_:)` copies it). Computed `resolution`, `aspectRatio`, `outputBaseName` (the name outputs are built from; I-30). `validate()`, `withID(_:)` |
| `VideoMetadata` | `codec?`, `bitrate?` (bits/s, computed from file size), `custom: [String: String]` |
| `MosaicLayout` / `Position` | `rows`, `cols`, `thumbnailSize`, `positions: [Position(x, y)]`, `thumbCount`, `thumbnailSizes`, `mosaicSize`. `description()` (`drawMosaicASCIIArt()` removed in 2.0) |
| `ThumbnailExtractionOptions` (`Codable`, every key optional on decode) | `count` (1…`maximumCount` = 10 000, default 10), `maximumSize: CGSize?` (`nil` = display size), `sampling: ThumbnailSampling` (`.uniform` default = `FrameSamplingPolicy.uniform`; `.weighted` = the mosaic 20/60/20 split), `accurate` (default `false`, ±1 s), `format: OutputFormat` (default `.jpeg`, files only), `compressionQuality` (0.8), `existingOutputPolicy` (default `.overwrite`, 2.3.0, I-69). `validate()` in `ConfigurationValidation.swift` |
| `VideoThumbnail` / `ThumbnailExport` (+ `.File`) | `index`, `time` (s, decoded), `image` / `directory`, `files: [File(index, time, url)]`. Export names `<video name>_<NNNN>.<ext>` from 1, each published through `OutputTransaction` under `options.existingOutputPolicy` (default overwrite; `.uniqueSuffix` gives `<name>_0001_2.jpg`) |
| `MosaicGenerationProgress` | `video`, `progress` (0…1), `status: MosaicGenerationStatus`, `outputURL?`, `error?` |
| `MosaicGenerationResult` / `MosaicGenerationImage` | `video`, `outputURL?` / `image?`, `error?`, `isSuccess`; the result also has `disposition: OutputDisposition?` (2.3.0; `nil` on failure) |
| `MosaicGenerationOutcome` (2.3.0, `Sendable`) | `url` (the mosaic, or with `.gifOnly` the animation; after a skip, the file that was there), `disposition`. Returned by `generateReportingOutcome(for:config:forIphone:)`, a `MosaicGeneratorProtocol` requirement with a default implementation |
| `OutputPlan` and parts (2.3.0, all `Sendable`) | `OutputPlan`: `kind` (`.mosaic`/`.preview`), `runDate`, `existingOutputPolicy`, `entries: [OutputPlanEntry]`, `collisions: [OutputCollision]`, `warnings`, `entry(for:)`. `OutputPlanEntry`: `video`, `directory`, `outputs: [PlannedOutput]`, `warnings`, `primary`, `output(_:)`. `PlannedOutput`: `role` (`.mosaic` `.animation` `.preview` `.sceneSidecar` `.manifest`), `url`, `requestedURL`, `existingURL?`, `state: PlannedOutputState` (`willGenerate` `willSkip` `willOverwrite` `willRename` `willFail`). `OutputCollision`: `url`, `entryIndexes`. `OutputWarning`: `absoluteDirectoryTemplate(String)`, `extensionCorrected(literal:appended:)`, `parentDirectorySegment`, `nameTooLong(name:bytes:)`, `directoryTemplateIgnored(reason:)` and `sourceRootUnavailable` (2.4.0), and 2.5.0: `folderNotWritable(URL)`, `lowFreeSpace(folder:availableBytes:requiredBytes:)`, `sourceDatesUnavailable`, `sourceInfoNotEmbedded(format:)`, `finderTagsUnavailable`. `PlannedOutput.metadata: [OutputMetadataKind]` (2.5.0) |
| `PreviewGenerationProgress` | `video`, `progress`, `status: PreviewGenerationStatus`, `outputURL?`, `error?`, `message?`. Statics `.queued/.completed/.failed/.cancelled(for:)` |
| `PreviewGenerationResult` / `PreviewCompositionResult` | `video`, `outputURL?` / `playerItem?`, `error?`, `isSuccess`, statics `.success/.failure`; the result also has `disposition: OutputDisposition?` (2.3.0). `PreviewOutcome` (from `generateReportingScenes`) has `disposition` too |
| `PreviewExportDescription` | `exportMode`, `presetName`, `videoCodec?`, `videoProfile?`, `videoLevel?`, `maxResolution?`, `resolutionDescription`, `audioCodec?`, `audioBitrate?`, `additionalDetail?` |

### 5.3 Model relationship diagram (the persisted "schema")

```mermaid
classDiagram
  class MosaicConfiguration
  class PreviewConfiguration
  class DensityConfig
  class LayoutConfiguration
  class VisualSettings
  class ShadowSettings
  class OverlayConfiguration
  class FrameLabelConfig
  class HeaderConfig
  class MetadataField
  class WatermarkConfig
  class ColorDNAConfig
  class MosaicColor
  class FFmpegEncodingOptions
  class VideoSource
  class VideoInput
  class VideoMetadata
  class MosaicLayout
  class Position
  class OutputFileMetadata
  class OutputLocation
  MosaicConfiguration --> DensityConfig
  MosaicConfiguration --> LayoutConfiguration
  MosaicConfiguration --> OverlayConfiguration
  MosaicConfiguration --> MosaicColor : backgroundColor
  MosaicConfiguration --> OutputFileMetadata
  MosaicConfiguration --> OutputLocation
  PreviewConfiguration --> OutputFileMetadata
  PreviewConfiguration --> OutputLocation : outputLocation, ffmpegTempLocation
  LayoutConfiguration --> VisualSettings
  VisualSettings --> ShadowSettings
  OverlayConfiguration --> FrameLabelConfig
  OverlayConfiguration --> HeaderConfig
  OverlayConfiguration --> WatermarkConfig
  OverlayConfiguration --> ColorDNAConfig
  HeaderConfig --> MetadataField
  FrameLabelConfig --> MosaicColor
  PreviewConfiguration --> DensityConfig
  PreviewConfiguration --> FFmpegEncodingOptions
  VideoSource ..> VideoInput : inspect()
  VideoInput --> VideoMetadata
  MosaicLayout --> Position
```

Enum-typed fields are omitted for readability (see §5.2.3). The source is
`codebase-analysis-docs/assets/model-schema.mmd`.

**Codable behavior per type** (what breaks persisted configs):

| Type | Decoder | Missing key → | Notes |
|---|---|---|---|
| `MosaicConfiguration` | custom | **throws** for everything except `outputdirectory`, `createOutputSubdirectory` (→ `true`), and the two templates | Rule 2 in §4.1. `coordinatedPublication` (2.5.1, I-83) is `decodeIfPresent`, missing → `false`, and always encoded |
| `PreviewConfiguration` | custom, tolerant | defaults (`exportMode` falls back to legacy `useNativeExport`, then `.native`; `sJSExportPresetName` → `.hevc`; resolution → `"1080p"`; flags → defaults) | Required: `targetDuration`, `density`, `format`, `includeAudio`, `fullPathInName`, `compressionQuality`. `coordinatedPublication` (2.5.1, I-83): missing → `false`, always encoded |
| `DensityConfig` | custom | only `factor` is required; the other fields come from the matching preset or `"Custom"` | Validates on decode |
| `LayoutConfiguration`, `VisualSettings`, `ShadowSettings`, `FrameLabelConfig`, `WatermarkConfig`, `ColorDNAConfig`, `OverlayConfiguration`, `FFmpegEncodingOptions`, `VideoInput`, `VideoSource`, `VideoMetadata`, `MosaicColor` | synthesized | non-optional keys are **required**; optionals may be absent | Synthesized decoding **bypasses init clamps** (`WatermarkConfig` opacity/scale, `ColorDNAConfig` min height 8) |
| `HeaderConfig` | custom | `fields` and `height` are required; `textColor`, `backgroundColor` optional; `filePathShowsFileNameOnly` (added in 1.13) → `false` when absent | Configs saved before the option existed still decode (I-29) |
| `OutputFileMetadata` (2.5.0) | custom | every key `decodeIfPresent`: the three flags `false`, `finderTags` `[]` | `kinds` raw values (`OutputMetadataKind`) are persisted in manifests |
| `OutputLocation` (2.5.0) | synthesized | `url` required, `bookmarkData` optional | Device-private data: never written to a manifest (`strippingBookmarks()`), never share a saved configuration across machines with it |
| `HeaderHeight`, `MetadataField`, `WatermarkContent` | custom, tagged by `"type"` | unknown `HeaderHeight` type → `.auto`; unknown `MetadataField`/`WatermarkContent` type → `.custom` / `.text` | see JSON below |
| `MosaicLayout` | custom | required | positions encode as `{x, y}` |
| String-raw enums | synthesized | **unknown raw value throws** | never rename raw values |

**Example JSON** (JSONEncoder; `URL`s encode as strings, and `CGSize` encodes as `[w, h]`):

```json
{
  "width": 5120,
  "density": { "factor": 1, "name": "M", "extractsMultiplier": 1, "thumbnailCountDescription": "high" },
  "format": "heif",
  "layout": { "aspectRatio": "16:9", "spacing": -1, "layoutType": "custom",
              "visual": { "addBorder": false, "borderColor": "white", "borderWidth": 1, "addShadow": true,
                          "shadowSettings": { "opacity": 0.5, "radius": 4, "offset": [0, -2] } } },
  "includeMetadata": true, "useAccurateTimestamps": false, "compressionQuality": 0.4,
  "fullPathInName": false, "useMovieColorsForBg": true,
  "backgroundColor": { "red": 0.5, "green": 0.5, "blue": 0.5, "alpha": 1 },
  "overlay": {
    "frameLabel": { "show": true, "format": "timestamp", "position": "bottomRight",
                    "textColor": { "red": 1, "green": 1, "blue": 1, "alpha": 1 }, "backgroundStyle": "pill" },
    "header": { "fields": [ { "type": "title" }, { "type": "colorPalette", "swatchCount": 8 },
                            { "type": "custom", "label": "Director", "value": "Jane Doe" } ],
                "height": { "type": "fixed", "value": 80 } },
    "watermark": { "content": { "type": "text", "text": "© Studio" }, "position": "bottomRight",
                   "opacity": 0.35, "scale": 0.12 },
    "colorDNA": { "show": false, "height": 24, "position": "bottom", "style": "barcode" }
  },
  "gifMode": "disabled", "gifSize": "nochange", "animatedFormat": "webp", "gifFps": 10,
  "overwrite": false, "existingOutputPolicy": "skip", "createOutputSubdirectory": true,
  "mirrorSourceTree": false, "outputFolderLayout": "automatic", "nameSanitization": "standard",
  "animationLoopCount": 0, "writeManifest": false
}
```

### 5.4 Progress & status reference

| Status | Emitted by | Progress value | Notes |
|---|---|---|---|
| `MosaicGenerationStatus.queued` | coordinator (single & batch) | 0 | |
| `.inProgress` | coordinator (single) | 0 | |
| `.countingThumbnails`, `.computingLayout` | generator | 0 | |
| `.extractingThumbnails` | **never** (only inside commented-out code) | — | |
| `.creatingMosaic` | generator (GPU callback) | 0.02 → 0.9 (monotonic; I-28) | |
| `.savingMosaic` | generator | 0.9, then 0.999 | continues from `.creatingMosaic` without going backwards |
| `.completed` | coordinator; `generateMosaicImage` | 1.0 | `generate` itself doesn't emit `.completed` |
| `.failed` / `.cancelled` | coordinator | 0 | `.cancelled` for `CancellationError`, `MetalProcessorError.cancelled`, `VideoError.cancelled` |
| `PreviewGenerationStatus.queued` | coordinator batch; native `.pending`/`.waiting` states | 0 | |
| `.analyzing` | logic | 0 → 0.05 | |
| `.extracting`, `.saving` | **never** | — | declared for UI completeness |
| `.composing` | logic | 0.05 → 0.10 (composition path: 0.20) | |
| `.encoding` | exporters | 0.10 → 1.0 (ffmpeg: passthrough 0.10–0.30, transcode 0.30–1.0) | |
| `.completed` / `.failed` / `.cancelled` | generator / coordinator | 1 / – / – | the terminal latch drops later events |

`displayLabel` strings: "Queued", "Analyzing video...", "Extracting segments...",
"Composing preview...", "Encoding video...", "Saving...", "Completed", "Failed",
"Cancelled".

### 5.5 Error catalog

| Error | Case → `errorDescription` | Thrown when |
|---|---|---|
| `MosaicError` | `invalidVideo(msg)` → "Invalid video: msg" | inspection failed; duration < 5 s ("video too short"); invalid dimensions |
| | `invalidConfiguration(msg)` → "Invalid mosaic configuration: msg" | `validate()`, layout/texture limits, WebP timing |
| | `processingFailed(msg)` → "Processing failed: msg" | missing/duplicate frames; "Empty mosaic layout"; missing animation frames; empty encoder output; publish errno |
| | `saveFailed(url, err)` → "Failed to save mosaic image at …" | `CGImageDestination` creation/finalize failed |
| | `fileExists(url)` → "File already exists at …" | an exclusive publish lost the race, or `ExistingOutputPolicy.fail` found the file before decoding (also thrown by a thumbnail export with `.fail`) |
| | `outputCollision(url, firstSource:)` → "Output … is also the output of <name> in this batch; …" (2.3.0) | a coordinator batch has two videos that claim one output file; the second and later fail, the first runs. Never thrown with `.uniqueSuffix`. **Previews throw `MosaicError` here too** (`PreviewGeneratorCoordinator`), and `PreviewVideoGenerator` throws `MosaicError.fileExists` for `.fail`, not a `PreviewError` |
| | `outputNotWritable(url)` → "The output folder … is not writable" (2.5.0, I-80) | the folder, or the nearest existing ancestor that would hold it, is not a writable directory; thrown before any decoding (`generate`, `validateOutputLocation(for:)`) |
| | `insufficientDiskSpace(url, availableBytes:, requiredBytes:)` → "Not enough free space for the output at …" (2.5.0, I-80) | the output volume (or, for a destination that stages locally, the temporary volume) has less than `minimumFreeSpace`; never thrown when it is `nil` |
| | `stageFailed(StageFailure)` (2.6.0) | an ffmpeg or ffprobe run that can't start, can't make its temp files or times out (stderr tail attached), and a failed ffmpeg frame read (exit code, stderr tail, last copy diagnostic) |
| | `layoutCreationFailed`, `imageGenerationFailed`, `invalidDimensions`, `generationFailed`, `contextCreationFailed`, `imageCreationFailed`, `metalNotSupported` | declared; rarely or never thrown |
| `OutputManifestError` (`LocalizedError`, 2.4.0) | `unsupportedFormatVersion(found:supported:)`, `notAManifest` | `OutputManifestStore.read` / `decode` for a manifest from a newer release, or a file that is not one. `.skipIfUnchanged` treats either as "changed" |
| `MetalProcessorError` (not `LocalizedError`) | `deviceNotAvailable`, `commandQueueCreationFailed`, `libraryCreationFailed`, `textureCacheCreationFailed`, `functionNotFound`, `pipelineCreationFailed`, `textureCreationFailed`, `contextCreationFailed`, `commandBufferCreationFailed`, `dataProviderCreationFailed`, `cgImageCreationFailed`, `cancelled`, `commandBufferExecutionFailed(context:underlying:)` | generator `init`; GPU work |
| `MosaicKitWebPError` | `encoderNotRegistered` → "WebP output requires linking the MosaicKitWebP product and calling MosaicKitWebP.register() at startup." | validation / save without registration |
| `PreviewError` (`LocalizedError` with reason + suggestion) | `invalidConfiguration(msg)` | `validate()`, ffmpeg path missing, invalid timing / geometry |
| | `videoLoadFailed(url, err)` | declared |
| | `insufficientVideoDuration(required:actual:)` → "Video too short: requires at least Ns, but video is only Ms" | source shorter than count × extract duration |
| | `noVideoTracks` | no video track |
| | `compositionFailed(msg, err?)` | segment insertion/validation failed |
| | `stageFailed(StageFailure)` (2.6.0) | native/SJS export error or missing output, passthrough export, ffmpeg encode with no output, an ffmpeg extract that failed: carries stage, source, output, exit code, stderr tail and the nested error (see `ErrorDiagnostics.swift`) |
| | `encodingFailed(msg, err?)` | no export path throws it since 2.6.0 (they throw `stageFailed`); `ExportWatchdog.failure` still returns it when called without a `stage` |
| | `exportStalled(elapsedSeconds:)` → "Export stalled: no progress for N seconds" | watchdog; triggers coordinator retry |
| | `ffmpegNotFound(path:)` | preflight |
| | `ffmpegEncodingFailed(exitCode:output:)` → "FFmpeg exited with code N: <last 8 KB stderr>" | non-zero exit |
| | `outputDirectoryCreationFailed(url, err)` | `prepareOutputURL` |
| | `outputNotWritable(url)` (2.5.0, I-80) | the output folder is not writable; thrown before composing, for a preview that will be written (a skipped preview does not check) |
| | `insufficientDiskSpace(url, availableBytes:, requiredBytes:)` (2.5.0, I-80) | under `minimumFreeSpace` (default 500 MiB, `0` = off), in any export mode, or in the ffmpeg temp folder (it was `invalidConfiguration` before 2.5.0) |
| | `cancelled` → "Preview generation was cancelled" | token or task cancelled |
| | `extractionFailed`, `saveFailed`, `audioProcessingFailed` | declared; rarely or never thrown |
| `VideoError`, `LibraryError` | full `LocalizedError` implementations | `LibraryError` and most `VideoError` cases are **never thrown** (legacy); `VideoError.unsupportedCodec` is (F-6, I-22; also unreadable TS, I-38, and an `.ffmpeg`-route source handed to an AVFoundation-only reader, 2.0), and `processingFailed` wraps ffmpeg copy failures (2.0) |
| `ErrorDiagnostics` (2.6.0) | `ErrorDiagnostic` (domain, code, message, nested), `DiagnosableError` (`underlyingError`, `diagnostics`, `underlyingErrors`), `StageFailure`, `FailureStage`, `FFmpegCopyDiagnostic` | `VideoError`, `MosaicError`, `PreviewError`, `StageFailure` and `SceneDetectionError` conform; `errorDescription` appends the `NSError` domain and code of system errors. `SceneDetectionError` gained `detectorFailed(ErrorDiagnostic)` and `caused(by:_:)`. `SourceRouter.copyStreams` records its last exit code and stderr tail (`FFmpegFallback.lastCopyDiagnostic(for:)`, logged at error level) |
| `DecodingError` | — | invalid persisted `DensityConfig` / enums / missing keys |
| `CancellationError` | — | cooperative cancellation; batch cancelled via epoch |

### 5.6 Usage cookbook

These snippets are validated against the current signatures in `Sources/` (they match
`Examples/*.swift`).

```swift
import MosaicKit

// 1) One mosaic, default look
let video = try await VideoInput(from: url)                 // throws on unreadable input
var cfg = MosaicConfiguration(width: 5120, density: .m, format: .heif)
cfg.outputdirectory = outDir
let mosaicURL = try await MetalMosaicGenerator().generate(for: video, config: cfg)

// 2) Annotated mosaic + animated WebP teaser (WebP needs the MosaicKitWebP product)
MosaicKitWebP.register()
cfg.overlay = OverlayConfiguration(
    frameLabel: FrameLabelConfig(format: .timestamp, position: .bottomRight),
    header: HeaderConfig(fields: [.title, .duration, .resolution, .codec, .filePath],
                         filePathShowsFileNameOnly: true),  // "Path: clip.mov" instead of the full path
    watermark: WatermarkConfig(content: .text("© Studio"), position: .bottomRight),
    colorDNA: ColorDNAConfig(show: true, style: .gradient))
cfg.gifMode = .withMosaic; cfg.animatedFormat = .webp; cfg.gifSize = .small
_ = try await MetalMosaicGenerator().generate(for: video, config: cfg)

// 3) Library batch with progress, then cancel everything
let inputs = try await discoverVideos(in: folder, recursive: true)
let coordinator = try createDefaultMosaicCoordinator()      // 0 = auto concurrency
let results = try await coordinator.generateMosaicsforbatch(videos: inputs, config: cfg) { p in
    print(p.video.title, p.status, p.progress)
}
// elsewhere: await coordinator.cancelAllGenerations()      // batch call throws CancellationError

// 4) Preview: instant playback, then file export
let pcfg = PreviewConfiguration(targetDuration: 60, density: .m, includeAudio: true,
                                outputDirectory: outDir)    // native HEVC 1920x1080 by default
let item = try await PreviewVideoGenerator().generateComposition(for: video, config: pcfg)
let previewURL = try await PreviewGeneratorCoordinator().generatePreview(for: video, config: pcfg) { p in
    print(p.status.displayLabel, p.progress)
}

// 5) ffmpeg export (macOS) for a daemon/CLI
var fcfg = PreviewConfiguration(exportMode: .ffmpeg, ffmpegBinaryPath: "/opt/homebrew/bin/ffmpeg",
                                enableAppLifecycleMonitor: false, enableExportRetry: false)
fcfg.ffmpegEncodingOptions = FFmpegEncodingOptions(videoCodec: .hevcVideoToolbox, crf: nil,
                                                   speedPreset: .fast, maxResolution: ._1080p)

// 7) Fixed 4 × 6 grid: plan it for a live preview, then generate the same grid
let grid = GridSpecification(rows: 4, columns: 6, fit: .letterbox)
switch LayoutProcessor().planFixedGrid(grid, sourceAspectRatio: CGFloat(video.aspectRatio ?? 16.0 / 9.0),
                                       mosaicAspectRatio: .widescreen, mosaicWidth: 5120,
                                       overlayHeight: 0) {   // exact header + strip height when shown
case .layout(let layout, let width, let notes): print(layout.positions.count, width, notes)
case .infeasible(let issue, let suggestions): print(issue.explanation, suggestions)
}
cfg.layout = .fixedGrid(rows: 4, columns: 6, fit: .letterbox)
_ = try await MetalMosaicGenerator().generate(for: video, config: cfg)   // infeasible → invalidConfiguration; video can't fill it → invalidVideo

// 9) Tiles in several sizes (bento grid, nothing cropped)
cfg.layout = LayoutConfiguration(layoutType: .uneven)        // largest tile from density; < 12 frames → classic

// 10) Individual thumbnails, no mosaic: in memory, or one file each in a new temp directory
let topts = ThumbnailExtractionOptions(count: 12, maximumSize: CGSize(width: 640, height: 640))
let frames = try await MetalMosaicGenerator().extractThumbnailImages(for: video, options: topts)   // [CGImage]
let export = try await MetalMosaicGenerator().exportThumbnails(for: video, options: topts)       // caller removes export.directory

// 11) Remote download link (no extension, served as application/octet-stream)
let remote = try await VideoSource(url: downloadLink, title: "Holiday").inspect()  // title names the outputs
cfg.outputdirectory = outDir                                // required: a remote URL has no folder
_ = try await MetalMosaicGenerator().generate(for: remote, config: cfg)  // → outDir/<hash>/Holiday_mosaic_<timestamp>.heic

// 12) Download less from a remote source (I-33): range loader + nearest-keyframe frames
var lowData = cfg
lowData.reduceSourceReads = true            // invalid with useAccurateTimestamps; server must honor Range
lowData.useAccurateTimestamps = false
_ = try await MetalMosaicGenerator().generate(for: remote, config: lowData)  // same output path as cfg

// 13) Output with nothing drawn from metadata (no header, solid background, no ColorDNA)
_ = try await MetalMosaicGenerator().generate(for: remote, config: cfg.minimal())

// 14) AVI, WMV, FLV, MKV, WebM, HEVC in TS (macOS): opt-in ffmpeg fallback (2.0, I-38)
try FFmpegFallback.enable(ffmpegBinaryPath: "/opt/homebrew/bin/ffmpeg")   // ffprobe next to it
let route = try await FFmpegFallback.route(for: wmvURL)                   // .native / .remuxed / .ffmpeg
let wmv = try await VideoInput(from: wmvURL)                              // never remuxes
_ = try await MetalMosaicGenerator().generate(for: wmv, config: cfg)

// 15) Reruns, dry runs and collisions (2.3.0, I-67, I-68, I-70)
cfg.existingOutputPolicy = .skip                  // default: an earlier run's `<name>_mosaic_*` counts as done
let plan = cfg.planOutputs(for: videos)           // no decoding; one runDate for the whole batch
for entry in plan.entries where entry.primary.state == .willGenerate { print(entry.primary.url) }
if !plan.collisions.isEmpty { print("videos share an output file") }   // the coordinator fails the later ones
plan.warnings.forEach { print($0) }               // absolute template, extension added, `..`, name over 255 bytes
let outcome = try await MetalMosaicGenerator().generateReportingOutcome(for: video, config: cfg)
print(outcome.url, outcome.disposition)           // .generated / .skipped / .overwritten / .renamed
let sources = try await discoverVideos(in: folder, recursive: true)
    .filter { !OutputNaming.isGeneratedOutput($0.url) }                // keep MosaicKit's own outputs out of the scan

// 16) Naming, phase 2 (2.4.0, I-73 … I-78)
cfg.mirrorSourceTree = true                       // <output>/<hash>/Show/Season_1/…; the scan recorded each video's sourceRoot
cfg.filenameTemplate = "{name}_{sourceResolution}_{date:yyyyMMdd}_{index}"   // new tokens
cfg.nameSanitization = .minimal                   // keep spaces and accents in {name}
cfg.gifMode = .withMosaic; cfg.animationLoopCount = 3          // 0 (default) loops forever; players differ on what 1 means
cfg.animationFilenameTemplate = "{gifSize} -{name}_mosaic_{date:yyyy-MM-dd_HH-mm-ss}"   // the pre-2.4.0 animation name
cfg.writeManifest = true                          // <output>.mosaickit.json beside the output
cfg.existingOutputPolicy = .skipIfUnchanged       // needs writeManifest; replaces in place when the source or configId changed
print(cfg.configId)                               // 8 hex digits, also the {configId} token
for rule in MosaicConfiguration.constraints { print(rule.id, rule.fields, rule.message) }   // validate() rules as data
let manifest = try OutputManifestStore.read(forOutput: outputURL)    // nil when absent; throws for a newer formatVersion

// 17) Publication, preflight, metadata and bookmarks (2.5.0, I-4, I-79 … I-82)
cfg.minimumFreeSpace = 2 * 1_073_741_824          // fail in a moment with .insufficientDiskSpace, not after the encode
cfg.fileMetadata = OutputFileMetadata(copySourceDates: true, embedSourceInfo: true, finderTags: ["MosaicKit"])
cfg.outputLocation = try OutputLocation.bookmarking(chosenFolder)   // from an open panel; save it with the configuration
cfg.coordinatedPublication = true                                   // 2.5.1, I-83: opt in to NSFileCoordinator publication for iCloud / File Provider folders (unmeasured, Q14)
do { try cfg.validateOutputLocation(for: video) }                   // .outputNotWritable / .insufficientDiskSpace
catch MosaicError.insufficientDiskSpace(let folder, let free, let need) { print(folder.path, free, need) }
for warning in cfg.planOutputs(for: videos).warnings { print(warning) }   // .folderNotWritable, .lowFreeSpace, .sourceInfoNotEmbedded, …
let swept = OutputMaintenance.removeStaleStaging(in: folder, olderThan: 6 * 3600)  // batches already do this every 24 h
print(swept.removedCount, swept.removedBytes, swept.skippedInUse)
```

```swift
// 8) How much data came over the network for remote sources
let records = RemoteReadLedger.shared.records       // per operation
for total in RemoteReadLedger.shared.fileTotals {   // per file
    print(total.fileName, total.networkBytesIn, total.source.transport)
}
```

### 5.7 Output artifact naming reference

| Artifact | Default path (no templates) | Example |
|---|---|---|
| Mosaic | `<outputdirectory or video folder>/<configurationHash>/<name>_mosaic_<yyyy-MM-dd_HH-mm-ss>.<ext>` (📁 2.0.5: the timestamp is the batch start, set once by the coordinator through the internal `MosaicConfiguration.runDate`; `.auto` hash is `<density>_auto-<W>x<H>[@<scale>x]`) (`name` = `VideoInput.outputBaseName`; for an extensionless remote URL, the title or `<stem>-<sha8>`, I-30) | `…/5120_M_16-9_custom/holiday_mosaic_2026-12-02_09-30-00.heic`; `.auto`: `5120_M_16-9_auto-5120x2880` (I-50) |
| Mosaic (`createOutputSubdirectory = false`) | `<root>/<name>_mosaic_<timestamp>.<ext>` | `…/holiday_mosaic_2026-12-02_09-30-00.heic` |
| Animation | 📁 2.4.0 (I-76): the mosaic's folder, `<name>_<gifSize>_<fps>fps_<timestamp>[_N].<ext>` (`gifSize` is `nochange`, `large` or `small`; name, timestamp and `_N` are the mosaic's; a mosaic named by a template gives `<mosaic name>_<gifSize>_<fps>fps.<ext>`; `ext` is `gif`, `heics` or `webp`). Before 2.4.0: `<gifSize> -<mosaic base name>.<ext>`, reproduced by `animationFilenameTemplate = "{gifSize} -{name}_mosaic_{date:yyyy-MM-dd_HH-mm-ss}"` | `…/holiday_small_10fps_2026-12-02_09-30-00.webp` (before: `…/small -holiday_mosaic_2026-12-02_09-30-00.webp`) |
| Manifest (2.4.0, `writeManifest`) | `<output file name>.mosaickit.json` beside the primary output (planned as role `.manifest`); not the scene sidecar | `…/holiday_mosaic_2026-12-02_09-30-00.heic.mosaickit.json` |
| Preview | `<outputDirectory or video folder>/<name>_preview_<yyyy-MM-dd_HH-mm-ss>.<ext>` (📁 2.0.6; one timestamp per batch) | `…/holiday_preview_2026-12-02_09-30-00.mp4` |
| Preview (`fullPathInName`) | `<dir>/<sanitized path>_<name>_preview_<timestamp>.<ext>` | |
| `.uniqueSuffix` (2.3.0) | the exact name that is taken (a template name, or a same-named video of the batch), with a free `_N` before the extension; the animation follows its mosaic. Default timestamped names rarely clash, so they are rarely suffixed | `…/holiday_2.heic` |
| Thumbnail export | `<dir>/<video name>_<NNNN>.<ext>`; `.uniqueSuffix` gives `<video name>_<NNNN>_2.<ext>` | `…/holiday_0001.jpg` |
| Scene sidecar | `<output file name>.scenes.json` beside the output (planned as role `.sceneSidecar`) | |

**Rules (2.3.0).**
- **Folder template:** a template that starts with `/` and has no `{root}` replaces the root (📁 I-63); `{root}` anywhere keeps the root as the base; `{date}`/`{time}` read the batch run date; the preview folder template has `{time}` too (I-66).
- **File name template:** the format's extension is appended unless the resolved name ends in it (`jpg` = `jpeg`, `heic` = `heif`) (📁 I-64); preview `{name}` honors `fullPathInName` (📁 I-65). A segment `..` or a name over 255 UTF-8 bytes is reported by `planOutputs` (I-71); the length also fails `validateOutputLocation(for:)`.
- **Existing files:** by `existingOutputPolicy`. `.overwrite` and `.uniqueSuffix` act on the exact name only (with a timestamped default name they never touch an earlier run's file). With a timestamped default name `.skip` and `.fail` look in the resolved folder for `<stem>_mosaic_*.<ext>` / `<stem>_preview_*.<ext>` of earlier runs (newest wins; zero-byte files and `.mosaickit-*` ignored). A `filenameTemplate` is looked up by exact name. Caveats: a preview name carries no settings, so any earlier preview of the video in the folder counts as done; mosaics of different settings in one folder (`createOutputSubdirectory == false` or a template without `{hash}`) count too; the search covers the resolved folder only, so a `{date}` folder never finds an earlier day.
- **Recognizing outputs:** `OutputNaming.isGeneratedOutput(_:)` matches `<stem>_mosaic_<yyyy-MM-dd_HH-mm-ss>[_N].<ext>`, `<stem>_preview_…`, the animation's `<stem>_<size>_<fps>fps_<timestamp>[_N].<ext>` (2.4.0) or earlier `<size> -<mosaic name>.<ext>`, and any `*.mosaickit.json` manifest, with a written extension (`heic jpg png webp gif heics mp4 mov m4v`).

**Rules (2.4.0, Nommage).**
- **Tokens (I-73):** `{parent}` `{relativeDir}` `{sourceExt}` `{sourceId}` `{sourceResolution}` `{index}` `{year}` `{month}` `{day}` `{frames}` `{quality}` `{configId}` in every folder and file name template; `{date:<pattern>}` (a `/` is a folder separator in a folder template and `-` in a file name; `:` is always `-`); `{time}` in the mosaic file name; `{name}` and `{scenes}` in the mosaic folder template. `{frames}` is the requested count, not necessarily the final cell count. Unknown tokens stay as typed.
- **Source tree (I-74):** `mirrorSourceTree` appends the video's folders below `sourceRoot` (or the scanned folder) to the output folder unless the folder template has `{relativeDir}`. `outputFolderLayout` says where the folder comes from; `automatic` is the 2.3.0 rule. `planOutputs` warns `directoryTemplateIgnored` and `sourceRootUnavailable`.
- **Sanitization (I-75):** `nameSanitization` (mosaic `.standard`, preview `.strict`) on name parts, never on literal template text.
- **Existing files:** `.skipIfUnchanged` finds the file like `.skip` and keeps it only if its manifest matches the source and `configId`; otherwise it replaces it under its own name.
| Staging (transient) | `<final dir>/.mosaickit-<UUID>.<ext>` | |
| ffmpeg intermediate (transient) | `<ffmpegTempFolder or $TMPDIR/MosaicKitFFmpeg/<UUID>>/<UUID>_passthrough.mov` | |

### 5.8 Documentation map

| Need | Go to |
|---|---|
| First use | `README.md` Quick Start; DocC `GettingStarted.md`, `QuickStart.md` |
| Layout details | DocC `LayoutAlgorithms.md` + §F4 (`.dynamic` removed in 2.0, I-8; `.auto` fills the screen, I-50; fixed grid and its live preview, `Examples/FixedGridPreviewExample.swift`) |
| Architecture | §Part 2 (authoritative); DocC `Architecture.md` (accurate) |
| Performance | §4.3; DocC `PerformanceGuide.md` (benchmarks unverified) |
| Preview export modes & stalls | §F8/F9; DocC `PreviewExporting.md` |
| Background execution (iOS) | DocC `BackgroundProcessing.md`; §4.9 (resumable export) |
| History / rationale | §4.6; `spec.md` (design intent, partly implemented) |
| Don't use | `MosaicKit-DeepDive.md` (describes the removed dual-engine architecture) |

### 5.9 Phase 5 wrap-up

**Decisions / findings**
- **Correction:** the preview init defaults are `exportPresetName = .AVAssetExportPresetHEVC1920x1080`
  and `sJSExportPresetName = .hevc`. The exact-float quality mappings (I-5, I-6, I-7) therefore
  only affect `nil` presets. I-5 matters for configs decoded without the key; I-6 and I-7 only
  when a caller sets `nil` explicitly. Severities were downgraded, and §2.12, F9, and §4 were
  corrected.
- `PreviewConfiguration` decoding is tolerant, while `MosaicConfiguration` decoding is strict.
  *(Corrected in S-5: `MosaicConfiguration` decoding is now tolerant for every post-1.0 key.)*
  Synthesized decoders bypass init clamps. Unknown enum raw values throw.
- **Unused status cases:** preview `.extracting` and `.saving`, and mosaic `.extractingThumbnails`.
- The examples in `Examples/` match the current API.

**Open questions (unchanged):** Q11, Q13, Q14, Q16, Q17 (see the state block).

**Next step (Phase 6):** final assembly. Cross-check terminology and links, refresh the file
index hashes if sources changed, add an executive summary, and do a final consistency pass.


---

## Part 6 — Consolidated Findings, Roadmap & Maintenance

### 6.1 Recommended roadmap (prioritized)

The executable version of this roadmap, with PR-sized steps, gates and dependencies, is
`codebase-analysis-docs/IMPLEMENTATION_PLAN.md`, based on the decisions in §6.4.

Each item references the §4.2 register. Effort estimates are rough, for one engineer familiar
with the code.

| # | Work item | Issues | Why now | Effort |
|---|---|---|---|---|
| 1 | ~~Merge **#33** (iOS CI) and **#34** (ffmpeg watchdog)~~ **Done**: #32–#36 merged; CI green on both platforms | I-16, I-21, I-22 (CI) | Restores a green, meaningful CI on both platforms | done |
| 2 | ~~Apply `preferredTransform` to the dimensions in `VideoMetadataExtractor`; add a rotated-video fixture test~~ **Done** (F-1) | I-1 | Portrait phone videos are the most common source on iOS | done |
| 3 | ~~Fix the ffmpeg scale filter (aspect-preserving, even dimensions) and drop the forced `-r 30` / wrong `pix_fmt` for libx265~~ **Done** (F-2, which also fixed the `runFFmpeg` exit hang it uncovered) | I-2, I-3, I-27 | Wrong output for common sources in the ffmpeg mode | done |
| 4 | ~~Make preview default filenames deterministic (drop the run timestamp or make it a token)~~ **Done** (F-3, with I-11) | I-12, I-11 | Enables incremental preview runs (skip-if-exists) | done |
| 5 | ~~Destination-aware output publication: local `renamex_np(RENAME_EXCL)`, remote staging, iCloud coordination~~ **Done in code** (2.5.0, F-4): `OutputStrategy`; iCloud coordination is opt-in since 2.5.1 (I-83); ~~ignore zero-byte outputs in skip-if-exists~~ (done in 2.3.0). **The manual SMB and iCloud run is still to do** (§F12 protocol, Q14) | I-4 | Correctness on NAS and iCloud; maintainer-planned (§F12) | done (unmeasured) |
| 6 | Opt-in **resumable preview export** (iOS/macOS 27) with a stable per-job temp directory | §4.9 | Big win for long exports interrupted in the background | M |
| 7 | ~~Fail fast on undecodable sources (10-bit H.264 on iOS, …) at inspection time~~ **Done** (F-6) | I-22 | A clear error instead of "Frame extraction failed" | S |
| 8 | Stream animated-export frames into the encoder instead of `[CGImage]` | I-20 | Memory safety for `.nochange` / long videos | M |
| 9 | ~~Fix or deprecate `.dynamic`; fix `.auto` units~~ **Done** (F-7; case removed in 2.0; `.auto` reworked again in I-50) | I-8, I-9 | Broken layout options that are advertised in the README | done |
| 10 | Housekeeping: ~~`decodeIfPresent` for new keys~~ (done in S-5), ~~remove dead code and swift-log, unify the log subsystem~~ (done in S-1, #38), ~~render or remove `.colorPalette`~~ (done in F-8d), and ~~resolve I-13 (4K vs 1080p docs)~~ (done in S-5), ~~deprecate unused public API~~ (done in S-6); private helper and shader cleanup continued on the quality branch | I-10, I-13, I-14, I-23, I-24, I-25 | Lower maintenance cost and fewer surprises | S each |
| 11 | Performance exploration (always benchmark against the batched path): CVPixelBuffer → Metal zero-copy path, GPU-side frame treatment, moving encoding off the generator actor, the VideoToolbox constant-quality factor for SJS | §4.3, §4.9 | Throughput is a hard requirement | L |
| 12 | ~~Root-cause the intermittent native export stall~~ (done: macOS background scheduling, #46). Remaining: have the macOS stall retry wait until the app is active again, as iOS waits for foreground, and document background exporting for apps | I-26 | A stalled export fails after 120 s and retries while still throttled | S |
| 13 | **Fixed rows × columns layout** (`LayoutType.fixedGrid`): spec merged (#66); G-1 model, validation and hash, G-2 `.adaptCanvas` layout, G-3 sampling/overlays ⚡ and G-4 `.letterbox`/`.stretch`, G-5 `.crop` ⚡ and G-6 docs and examples done; released in 1.11.0; G-7 (saliency crop) optional | — (feature) | Maintainer request 2026-10-15; [specs/SPEC_FIXED_GRID_LAYOUT.md](specs/SPEC_FIXED_GRID_LAYOUT.md) | M each |
| 14 | **Uneven tiles layout** (`LayoutType.uneven`): spec merged (#67, all Q-U recommendations agreed); U-1 packer (#77), U-2 layout type (#78) and U-3 per-size extraction ⚡ (#79) done; released in 1.12.0; U-4 and U-5 optional. See `IMPLEMENTATION_PLAN.md` §8 | — | Maintainer request | M |
| 15 | ~~Monotonic per-item progress; header `.filePath` as file name only~~ **Done** (`composeMosaic` maps `.creatingMosaic` onto 0.02 → 0.9; `HeaderConfig.filePathShowsFileNameOnly`) | I-28, I-29 | Tessera's iOS progress view and header needed both | S |
| 16 | ~~Remote download links (no extension, `application/octet-stream`): MIME override, distinct output names, local output folder required, remote file size~~ **Done** | I-30 | Tessera users start mosaics from cloud-drive links | S |
| 17 | ~~`.ffmpeg` export hangs in terminal (CLI) runs: give ffmpeg `/dev/null` stdin and `-nostdin`~~ **Done** | I-32 | The Tessera CLI froze every `.ffmpeg` preview at ~30 % | done |
| 18 | Opt-in **low-data reads** for remote sources: on-demand range loader + keyframe snapping (`reduceSourceReads`) **Done**; next: palette swatches on the plan asset (I-34), no re-inspection on batch failure (I-35), preview request count (I-36) | I-33, I-34, I-35, I-36 | Tessera reads cloud-drive and NAS-over-HTTP sources; a mosaic downloaded ~3× what it decodes | done / S / S / M |
| 19 | ~~MPEG-TS behind download links / extensionless files: container sniffing, clear error for unreadable TS codecs; other containers and codecs through the opt-in ffmpeg fallback on macOS (`FFmpegFallback`, 2.0; replaces `TransportStreamRemuxer`)~~ **Done** | I-38 | Tessera users open HEVC TS download links and AVI/WMV/MKV files | done |
| 20 | ~~Layout fixes: `.classic` row search, `.custom` monotonic counts, `.auto` honoring width/density; deprecate `.iphone`~~ **Done** (2.0.1; the `.auto` part superseded by I-50, #24) | I-39, I-40, I-41, I-42 | Wrong or surprising layouts | done |
| 21 | Header bitrate unit (bits/s shown as bytes/s), after 2.0 | I-43 | Wrong header text | S |
| 22 | ffmpeg fallback follow-ups: ~~cache limit for player extracts~~ **Done**, waiter bookkeeping, cancellation tests | I-45, I-46 | Left from the 2.0 review | S |
| 23 | ~~Movie colors on by default; opaque background; mesh background from the middle of the movie~~ **Done** (2.0.3) | I-47, I-48 | Maintainer request | done |
| 24 | ~~`.auto` fills the screen with readable frames (replaces the 2.0.1 behavior)~~ **Done** (ships in 2.0.4) | I-50 | The 2.0.1 behavior was approved by mistake | done |
| 25 | ~~`.auto` rows from the real cell width; base width from the screen~~ **Done** (ships in 2.0.7) | I-51 | Portrait phones got blank cells; frame counts off on phones and 5K | done |
| 26 | ~~`.auto` counts from width, density and duration; centered grid~~ **Done** (2.0.9) | I-52 | Same grid for any duration | done |
| 27 | ~~`.classic` counts and `.custom` 1.19 grids~~ **Done** (2.0.9) | I-53 | Unbalanced mosaics | done |
| 28 | ~~Automatic spacing~~ **Done** (2.0.9); `.fixedGrid`/`.uneven` open | I-54 | Wasted margins | done |
| 29 | ~~WebP color swap; replace `webp.swift`~~ **Done** (2.0.10) | I-55 | Wrong colors for direct encoder callers | done |
| 30 | **Reliable outputs, phase 1** (2.3.0, unreleased): one path resolver (📁 absolute folder template, extension, preview `{name}`, run date, preview `{time}`), `ExistingOutputPolicy` with resume by pattern, `planOutputs(for:)` with collisions and warnings, `OutputDisposition`, thumbnail policy, `OutputNaming.isGeneratedOutput`, 255-byte early failure. See plan §8 (O-1 to O-3) | I-63 … I-72 (I-72 found in review, fixed) | Tessera reruns and shared output folders overwrote or mis-skipped files | done |
| 31 | **Reliable outputs, phase 2, "Nommage"** (2.4.0, unreleased): shared naming tokens, `sourceRoot`/`mirrorSourceTree`/`OutputFolderLayout` with warnings, `NameSanitization`, 📁 animation names + templates + loop count, `configId`, `constraints`, `outputDirectory` alias, output manifest and `ExistingOutputPolicy.skipIfUnchanged`. Caveats: `{frames}` is the requested count; `.skipIfUnchanged` regenerates in place; loop-count semantics differ between players; `configId` can change between releases. See plan §8 (O-4) | I-73 … I-78 | Tessera libraries need source-aware names and a skip that follows the settings | done |
| 32 | **Reliable outputs, phase 3, "Publication et métadonnées"** (2.5.0, unreleased): `OutputStrategy` per destination (I-4, D6), `OutputMaintenance` and the batch staging sweep (I-79), preflight and `minimumFreeSpace` (I-80), opt-in `OutputFileMetadata` (I-81), `OutputLocation` bookmarks (I-82). Behavior changes: a 500 MiB free-space floor for every preview export mode, the ffmpeg low-space error type, an automatic sweep at batch start, `validateOutputLocation` checks writability and space, the scene sidecar is written through `OutputTransaction`. **Caveats: the SMB and iCloud paths are not measured (Q14); no benchmark was run.** See plan §8 (O-5) | I-4, I-79 … I-82 | Tessera libraries live on NAS and iCloud, in a sandbox | done in code, manual run pending |
| 33 | **iCloud publication opt-in** (2.5.1, unreleased): `coordinatedPublication` (default `false`) on both configurations; without it an iCloud or File Provider folder is published as in 2.4 (`.localAtomic`), with it as `.coordinated`. **Behavior change from 2.5.0** (`MIGRATING-TO-2.5.1.md`). Thumbnail export always publishes locally. The SMB path is unchanged. **The iCloud path is still unmeasured (Q14); it stays opt-in until the manual protocol is run.** See plan §8 (O-5) | I-83 | The unmeasured iCloud path should not be the default (maintainer decision, 2026-12-16) | done in code |
| 34 | **Public batch pinning** (2.5.2, unreleased, I-84): `pinnedForBatch(_:runDate:)` / `pinnedForBatch(sources:runDate:)` on `MosaicConfiguration` and `PreviewConfiguration` pin `runDate` and `batchRanks` for a caller that generates a batch one video at a time; `withBatch` keeps a pinned order. Additive. No benchmark: no frame, composition or encode code changed. |

### 6.2 Open questions (still unresolved)

| ID | Question | How to answer |
|---|---|---|
| Q11 | How much does actor serialization of encode and overlays limit batch throughput? | Instruments (`OSSignposter` intervals already exist) with 1/2/4 concurrent jobs |
| Q13 | ~~Does `-pix_fmt p010le` with libx265 warn, convert, or fail?~~ **Answered (F-2)**: ffmpeg 9 warns and auto-selects `yuv420p10le`; F-2 now passes `yuv420p10le` explicitly | ~~Run the ffmpeg export on a 10-bit-capable build and inspect the output~~ |
| Q14 | How do iCloud Drive and SMB shares behave with the 2.5.0 strategies (`.coordinated`, `.remoteStaged`, and the claim fallback)? **Open: implemented, never run on a real volume; the iCloud path is opt-in since 2.5.1 (`coordinatedPublication`, I-83) until it is.** | Run the "Manual test protocol: SMB and iCloud (Q14)" in §F12 (for iCloud, with `coordinatedPublication = true`; staging location, no-clobber method, conflict copies in `brctl log`, kill mid-copy and the sweep, timings) |
| Q16 | Which configurations does `configureForResumableExport()` accept? | Probe with the native presets ± video composition, animation tool, and audio mix on OS 27 |
| Q17 | Is AVIF (still/sequence) writable on iOS 27? | `CGImageDestinationCopyTypeIdentifiers()` on device |

### 6.3 Keeping this document current

- **After changing code**, run
  `python3 codebase-analysis-docs/assets/doc_check.py`. It verifies internal links, table
  shapes, and code fences, and it re-hashes every `[[F:path#range#hash8]]` anchor against the
  working tree. Every mismatch it reports is a claim to re-verify; then update the hash.
- **When fixing an issue**, update its row in §4.2 (status column) and the matching Part 6
  roadmap line. Keep IDs stable and never renumber.
- **When adding public API**, update §5.2 and §5.6. Follow the checklists in §4.8.
- **Don't edit the per-phase wrap-ups** except to mark corrections inline. They are the audit
  trail.
- **When working from the plan**, update the PR's row in
  `codebase-analysis-docs/IMPLEMENTATION_PLAN.md` §8 as well.

### 6.4 Maintainer decisions (2026-09-26)

These answer the product questions raised before planning. They are binding for
`IMPLEMENTATION_PLAN.md` unless the maintainer changes them.

| ID | Question | Decision | Affects |
|---|---|---|---|
| D1 | Unused public API (`ThumbnailProcessor.generateMosaic` & extraction helpers, `MetalImageProcessor.generateMosaic`, `generateallcombinations`, `GenerationJobController`, …) | Deprecate now; remove in the next major release (**removed in 2.0**) | S-6, I-14, I-25 |
| D2 | Preview default file name contains the run timestamp | Drop it from the default; keep it as an opt-in `{time}` token; changelog entry | I-12 (F-3) |
| D3 | Default `exportMaxResolution`: code says 1080p, README says 4K | Keep **1080p**; fix the README and comments | I-13 (S-5) |
| D4 | `.dynamic` layout is broken | Deprecate it; it still decodes and is laid out as `custom` (**case removed in 2.0**; still decodes) | I-8 (F-7) |
| D5 | `{aspectRatio}` template token inserts `:` | Render it as `16-9` (moves outputs for users of the token) | I-11 (F-3) |
| D6 | Output publication on remote volumes | Local: atomic `renamex_np(RENAME_EXCL)`. Remote (SMB/NFS): stage locally, copy under a hidden temporary name, then rename; non-atomic is acceptable. iCloud: deferred until Q14 is measured. *(2.5.0: the iCloud strategy `.coordinated` was built too, ahead of that measurement, and was automatic; the SMB and iCloud paths are unmeasured. Plan F-4. 2.5.1, I-83: `.coordinated` is now opt-in through `coordinatedPublication`, which keeps the "deferred" spirit of this decision.)* | I-4 (F-4) |
| D7 | Throughput validation for pipeline changes | Add an opt-in benchmark suite (P-1); the maintainer runs it before merging ⚡ PRs | all ⚡ PRs |
| D8 | `.iphone` layout (2026-11-28) | To be deprecated, after 2.0 (**done in 2.0.1**) | I-42 |
| D9 | `.auto` layout (2026-12-01) | The 2.0.1 behavior (I-41) was approved by mistake. `.auto` is fire-and-forget: exactly the screen's size, filled with as many frames as stay readable; ignores `width` and aspect; no new setting; release 2.0.4 with a migration note | I-50 |
| D10 | `.auto` counts (2026-12-04) | Count from screen width, density and duration; one step down past 30 min, moving gradually to 50 min; fast timestamps ≤ 1 frame per second with `HH:MM:SS`; accurate ones uncapped with tenths | I-52 |
| D11 | `.classic` and `.custom` (2026-12-04) | `.classic` follows the `.auto` principles; `.custom` returns to the 1.19 results, accepting aspect error and duplicates, then is fitted to the aspect | I-53 |
| D12 | Spacing (2026-12-04) | Default −1 automatic: ideal 2 %, maximum 5 % of the thumbnail; a set value is enforced | I-54 |

## Appendix A — File Index

`(#) PRIORITY | PATH | TYPE | LINES | HASH8 | NOTES`. Priority: P0 = entry point / backbone,
P1 = core feature, P2 = supporting, P3 = docs/infra.

| # | Pri | Path | Type | Lines | Hash8 | Notes |
|---|---|---|---|---|---|---|
| 1 | P0 | `Package.swift` | config | 53 | a2cdb0a9 | Products, targets, deps, platforms |
| 2 | P0 | `Sources/Processing/MetalMosaicGenerator.swift` | code | 1168 | d223cf31 | Mosaic entry actor; pipeline orchestration; shared `planMosaic`/`composeMosaic`/`exportAnimation`; `saveMosaic` |
| 3 | P0 | `Sources/Processing/MosaicGeneratorProtocol.swift` | code | 46 | 8b3cc16e | Actor protocol |
| 4 | P0 | `Sources/Processing/MosaicGeneratorCoordinator.swift` | code | 850 | 65876728 | Batch actor (per-attempt tracking, `runBatch`), progress/result/status types, factory funcs at the end |
| 5 | P0 | `Sources/Processing/Preview/PreviewVideoGenerator.swift` | code | 1907 | e1bd44b7 | Preview actor + `PreviewGenerationLogic` (compose, export paths) |
| 6 | P0 | `Sources/Processing/Preview/PreviewGeneratorCoordinator.swift` | code | 543 | 7fd8048c | Preview batch (`runBatch`), concurrency cap 2, retry |
| 7 | P0 | `Sources/Models/MosaicConfiguration.swift` | model | 707 | f3550432 | Config + format enums (path templating moved to `MosaicConfiguration+Naming.swift` in 2.4.0) |
| 8 | P0 | `Sources/Models/PreviewConfiguration.swift` | model | 903 | 40b64392 | Config + extract math + path templating |
| 9 | P1 | `Sources/Processing/ThumbnailProcessor.swift` | code | 1573 | 9f9efa33 | Frame stream, GIF frames, header |
| 10 | P1 | `Sources/Processing/MetalImageProcessor.swift` | code | 1146 | 17415f17 | Metal pipeline, `renderMosaic`, mesh background |
| 11 | P1 | `Sources/Processing/LayoutProcessor.swift` | code | 282 | 02b321c1 | Layout algorithms, cache |
| 12 | P1 | `Sources/Models/VideoInput.swift` | model | 145 | 18904538 | Unit of work |
| 13 | P1 | `Sources/Models/VideoSource.swift` | model | 63 | b599cdcf | Lazy source + inspect + validate |
| 14 | P1 | `Sources/Processing/GenerationJobs.swift` | code | 0 | — | **Removed in 2.0** (job controller) |
| 15 | P1 | `Sources/Processing/OutputTransaction.swift` | code | 364 | 63a6116b | Staging file + commit, a strategy per destination (2.5.0) |
| 16 | P1 | `Sources/Processing/MosaicFrameSource.swift` | code | 0 | — | **Removed in S-1 (#38)** (reverted 1.7.0 pull-based frame source) |
| 17 | P1 | `Sources/Models/ConfigurationValidation.swift` | model | 322 | 022ad82d | All `validate()` |
| 18 | P1 | `Sources/Processing/Preview/FFmpegEncoder.swift` | code | 422 | d99fd279 | ffmpeg pipeline (macOS) |
| 19 | P1 | `Sources/Processing/OverlayProcessor.swift` | code | 303 | 417dd3da | DNA strip, watermark |
| 20 | P1 | `Sources/Models/OverlayConfiguration.swift` | model | 360 | 49b96e9c | Overlay configs |
| 21 | P1 | `Sources/Processing/AnimatedGifGenerator.swift` | code | 190 | fe5d796b | Animated writer |
| 22 | P1 | `Sources/Processing/WebPSupport.swift` | code | 58 | 06c2f616 | WebP injection |
| 23 | P1 | `SourcesWebP/MosaicKitWebP.swift` | code | 182 | c723d73b | WebP encoder impl |
| 24 | P2 | `Sources/Models/DensityConfig.swift` | model | 84 | 5f791dc8 | Density presets |
| 25 | P2 | `Sources/Models/LayoutConfiguration.swift` | model | 247 | b625109d | LayoutType, AspectRatio, visuals |
| 26 | P2 | `Sources/Models/MosaicLayout.swift` | model | 138 | 9d50566c | Layout result |
| 27 | P2 | `Sources/Models/VideoFormat.swift` | model | 430 | 9f808905 | Preview containers & presets |
| 28 | P2 | `Sources/Models/FFmpegEncodingOptions.swift` | model | 283 | 44e4cb92 | ffmpeg options |
| 29 | P2 | `Sources/Models/PreviewExportDescription.swift` | model | 202 | de6b2658 | Export description |
| 30 | P2 | `Sources/Models/PreviewGenerationProgress.swift` | model | 201 | 0318e5ee | Preview progress/results |
| 31 | P2 | `Sources/Processing/Preview/AppLifecycleMonitor.swift` | code | 80 | 8af44e3d | Foreground gate |
| 32 | P2 | `Sources/Processing/Preview/PreviewError.swift` | code | 171 | e4cd3827 | Preview errors |
| 33 | P2 | `Sources/Processing/ProcessingError.swift` | code | 120 | 8f8ede8b | MosaicError, LibraryError |
| 34 | P2 | `Sources/Processing/VideoError.swift` | code | 169 | 49827fa2 | VideoError (incl. `unsupportedCodec`, F-6) |
| 35 | P2 | `Sources/Processing/VideoMetadataExtractor.swift` | code | 220 | c5f24084 | Metadata actor |
| 36 | P2 | `Sources/VideoInputScanner.swift` | code | 184 | 049237b0 | Discovery |
| 37 | P2 | `Sources/Shaders/MetalShaders.metal` | shader | 160 | 69c46806 | 5 kernels |
| 38 | P2 | `Tests/MosaicKitTests/CombinationTests.swift` | test | 705 | d38ae15a | Serialized mosaic matrix |
| 39 | P2 | `Tests/MosaicKitTests/PreviewCombinationTests.swift` | test | 686 | 7bdd7237 | Serialized preview matrix |
| 40 | P2 | `Tests/MosaicKitTests/MosaicCancellationTests.swift` | test | 375 | 125fb448 | Cancellation semantics |
| 41 | P2 | `Tests/MosaicKitTests/PreviewCancellationTests.swift` | test | 371 | a144428d | Skipped when `MOSAICKIT_SUITE_MODE=none` |
| 42 | P2 | `Tests/MosaicKitTests/InputValidationRegressionTests.swift` | test | 129 | 1f41f0d4 | Validation regressions |
| 43 | P2 | `Tests/MosaicKitTests/OutputTransactionTests.swift` | test | 43 | cd1a7e9a | Atomic commit |
| 44 | P3 | `.github/workflows/swift.yml` | ci | 151 | 58dee9db | macOS `swift test` + iOS Sim `xcodebuild`; skipped for docs-only changes; animated tests nightly only |
| 45 | P3 | `README.md` | doc | 1304 | fff65bfc | Changelog + usage |
| 46 | P3 | `spec.md` | doc | 78 | 4508df31 | Reliability spec (partially implemented) |
| 47 | P3 | `MosaicKit-DeepDive.md` | doc | 199 | 1e67bef6 | Stale architecture |
| 48 | P3 | `CLAUDE.md` | doc | 459 | aa7368b7 | Agent guide (rewritten 2026-09-26; points to this doc; keep mirrored) |
| 49 | P3 | `AGENTS.md` | doc | 459 | 299cf643 | Agent guide (rewritten 2026-09-26; points to this doc; keep mirrored) |
| 50 | P2 | `Tests/MosaicKitTests/BenchmarkTests.swift` | test | 263 | bbb82fad | Opt-in throughput benchmark (`MOSAICKIT_BENCHMARK`); gate for ⚡ plan steps |
| 51 | P2 | `Tests/MosaicKitTests/LegacyConfigurationDecodingTests.swift` | test | 199 | fc113746 | Pinned 1.0.0, 1.3.2, 1.7.0 + minimal config payloads (I-24 guard) |
| 52 | P2 | `Tests/MosaicKitTests/RotatedSourceTests.swift` | test | 57 | ecc0463c | Rotated portrait fixture; I-1 regression test |
| 53 | P2 | `Tests/MosaicKitTests/PreviewExportSmokeTests.swift` | test | 109 | 8b5a4333 | Only end-to-end preview export in CI (native) |
| 54 | P2 | `Tests/MosaicKitTests/MosaicCompositionPathTests.swift` | test | 62 | c8ec289f | `generate` vs `generateMosaicImage` equivalence (S-2) |
| 55 | P2 | `Tests/MosaicKitTests/BatchRunnerTests.swift` | test | 189 | a9e1715d | Batch runners (fake mosaic generator) + I-15 + preview composition batch (S-3) |
| 56 | P1 | `Sources/Processing/Preview/ExportWatchdog.swift` | code | 139 | bbdf71b8 | Shared stall/cancel watchdog + outcome mapper for native, SJS and passthrough exports (S-4) |
| 57 | P2 | `Tests/MosaicKitTests/ExportWatchdogTests.swift` | test | 164 | 1ddbd7ee | Watchdog stall/cancel/invalidate + outcome mapping order (S-4) |
| 58 | P2 | `Tests/MosaicKitTests/ConfigurationInitializerTests.swift` | test | 90 | 2b40144c | Secondary/deprecated config initializers keep their values; 1080p default (S-5) |
| 59 | P2 | `Tests/MosaicKitTests/ExportStressTests.swift` | test | 150 | 96d6633d | Opt-in export stress (`MOSAICKIT_STRESS`); found the I-26 cause |
| 60 | P2 | `Tests/MosaicKitTests/ProcessScheduling.swift` | test | 54 | e051e059 | Test helper: detect/leave macOS background scheduling (I-26) |
| 61 | P1 | `Sources/Processing/VideoCodecSupport.swift` | code | 61 | f82ab846 | Detects H.264 profiles iOS cannot decode (F-6, I-22) |
| 62 | P2 | `Tests/MosaicKitTests/VideoCodecSupportTests.swift` | test | 103 | 2ff12cf6 | avcC profile detection, format descriptions, error text (F-6) |
| 63 | P1 | `Sources/Models/PreviewQualityTier.swift` | model | 33 | a4405fda | Quality to SJS codec tier, shared by the exporter and the description (F-8b, I-6) |
| 64 | P1 | `Sources/Models/VideoDiscoveryReport.swift` | model | 29 | 44651536 | `VideoDiscoveryReport` / `VideoDiscoveryFailure` (F-8c, I-17) |
| 65 | P2 | `Tests/MosaicKitTests/VideoDiscoveryReportTests.swift` | test | 75 | 15d7489c | Discovery that reports per-file failures (F-8c) |
| 66 | P2 | `Tests/MosaicKitTests/ColorPaletteSwatchTests.swift` | test | 126 | 123b4f96 | Palette sampling and the header's swatches (F-8d) |
| 67 | P1 | `Sources/Models/GridSpecification.swift` | model | 75 | 59e8e8a8 | `GridFitMode`, `GridSpecification` (G-1) |
| 68 | P2 | `Tests/MosaicKitTests/FixedGridConfigurationTests.swift` | test | 232 | 49c58f73 | fixedGrid model, validation, hash (G-1) |
| 69 | P1 | `Sources/Models/FixedGridPlan.swift` | model | 71 | 3bee5cf8 | `FixedGridPlan`, `FixedGridIssue`, `FixedGridNote` (G-2) |
| 70 | P1 | `Sources/Processing/LayoutProcessor+FixedGrid.swift` | code | 279 | a4e1d070 | `planFixedGrid`, the `.adaptCanvas` planner (G-2) and the fixed-aspect planner (G-4) |
| 71 | P2 | `Tests/MosaicKitTests/FixedGridLayoutTests.swift` | test | 409 | 6b815822 | fixedGrid planner properties, goldens and integration (G-2) |
| 72 | P2 | `Tests/MosaicKitTests/FixedGridFixedAspectTests.swift` | test | 278 | 5a8cd65d | Letterbox, stretch and crop geometry, rejections, final aspect (G-4, G-5) |
| 73 | P1 | `Sources/Processing/UnevenTilePacker.swift` | code | 338 | 8a0b8cef | Uneven-tiles bento packer (internal, pure; U-1) |
| 74 | P2 | `Tests/MosaicKitTests/UnevenTilePackerTests.swift` | test | 304 | ca2d0309 | Packer coverage, gutters, aspect, counts, goldens, limits (U-1) |
| 75 | P1 | `Sources/Processing/LayoutProcessor+Uneven.swift` | code | 64 | f7adfb39 | `calculateUnevenLayout`, fallbacks, density → span table, span cap (U-2) |
| 76 | P2 | `Tests/MosaicKitTests/UnevenLayoutTests.swift` | test | 178 | 6765b8bd | `.uneven` Codable, hash, density table, extraction groups, fallbacks, reserve, end-to-end (U-2, U-3) |
| 77 | P1 | `Sources/Processing/FFmpeg/FFmpegCache.swift` | code | 239 | 361236ea | Fallback cache: LRU limit, leases, 48 h expiry |
| 78 | P1 | `Sources/Processing/FFmpeg/FFmpegExtracts.swift` | code | 154 | f78b57ce | Preview extracts for `.ffmpeg`-route sources (2.0) |
| 79 | P1 | `Sources/Processing/FFmpeg/FFmpegFallback.swift` | code | 120 | 74f3d74a | Public opt-in API and `Route` (2.0) |
| 80 | P1 | `Sources/Processing/FFmpeg/FFmpegFrames.swift` | code | 111 | 4533ce22 | Frames for `.ffmpeg`-route sources (2.0) |
| 81 | P1 | `Sources/Processing/FFmpeg/FFmpegRunner.swift` | code | 108 | c0b560c6 | ffmpeg/ffprobe process runner (2.0) |
| 82 | P1 | `Sources/Processing/FFmpeg/MediaInfo.swift` | code | 101 | a164d591 | `ffprobe` description (2.0) |
| 83 | P1 | `Sources/Processing/FFmpeg/RemuxJobs.swift` | code | 70 | 0d2fb5cd | Shares one ffmpeg run between readers (2.0) |
| 84 | P1 | `Sources/Processing/FFmpeg/SourceRouter.swift` | code | 333 | d50e8bea | Route detection, remux, seekable copy (2.0) |
| 85 | P2 | `Tests/MosaicKitTests/FFmpegFallbackTests.swift` | test | 116 | 247a19f8 | Fallback routes (2.0) |
| 86 | P1 | `Sources/Processing/LayoutProcessor+Grids.swift` | code | 105 | b5dd003b | `.classic` and `.custom` grids, 50 px cell floor (2.0.1) |
| 87 | P2 | `Tests/MosaicKitTests/LayoutCoherenceTests.swift` | test | 99 | a43a05a7 | Monotonic counts, honored settings, aspect (I-39, I-40) |
| 88 | P1 | `Sources/Processing/LayoutProcessor+Auto.swift` | code | 143 | 0c8e188e | `planAutoGrid`: the screen-sized `.auto` count and grid (I-50, I-52) |
| 89 | P1 | `Sources/Processing/AutoScreen.swift` | code | 54 | 2a65f484 | Largest screen in pixels and the no-screen canvas (I-50) |
| 90 | P2 | `Tests/MosaicKitTests/AutoLayoutTests.swift` | test | 220 | 4434c0dc | `.auto` grid, output size, file name, sampling, labels (I-50, I-52) |
| 91 | P1 | `Sources/Processing/OutputPathResolver.swift` | code | 194 | dfa2e338 | One folder/file-name resolver, extension rule, 255-byte warnings (2.3.0; I-63…I-66, I-71) |
| 92 | P1 | `Sources/Processing/ExistingOutputResolver.swift` | code | 188 | de875b9d | `ExistingOutputPolicy` decision, resume by pattern, suffix names (2.3.0; I-67) |
| 93 | P1 | `Sources/Processing/OutputNaming.swift` | code | 122 | ce8a30f6 | Default-name grammar, `isGeneratedOutput` (2.3.0; I-70) |
| 94 | P1 | `Sources/Processing/OutputPlanning.swift` | code | 363 | 96515660 | `planOutputs(for:runDate:)` for both configs, collisions (2.3.0; I-68) |
| 95 | P1 | `Sources/Models/ExistingOutputPolicy.swift` | model | 50 | 23026bfa | `ExistingOutputPolicy`, `OutputDisposition` (2.3.0) |
| 96 | P1 | `Sources/Models/OutputPlan.swift` | model | 186 | ebd4583b | `OutputPlan`, `OutputPlanEntry`, `PlannedOutput`, `OutputCollision`, `OutputWarning` (2.3.0) |
| 97 | P2 | `Tests/MosaicKitTests/ExistingOutputPolicyTests.swift` | test | 318 | ac5b80e7 | Policies, resume by pattern, empty files, suffix races, thumbnails, `isGeneratedOutput` |
| 98 | P2 | `Tests/MosaicKitTests/OutputPlanTests.swift` | test | 402 | af63b519 | Plan states, collisions, warnings, sidecars, coordinator failures |
| 99 | P2 | `Tests/MosaicKitTests/OutputPathCorrectionTests.swift` | test | 245 | b9222c93 | I-63…I-66, I-71 |
| 100 | P2 | `Tests/MosaicKitTests/OutputPathCharacterizationTests.swift` | test | 242 | a448bddc | Pins the 2.2 names and folders before the resolver refactor |
| 101 | P1 | `Sources/Models/NameSanitization.swift` | model | 55 | 62b0eef3 | `NameSanitization`: strict, standard, minimal, none (2.4.0; I-75) |
| 102 | P1 | `Sources/Models/OutputFolderLayout.swift` | model | 38 | 96fd20f4 | `OutputFolderLayout`, internal `BatchRanks` for `{index}` (2.4.0; I-74) |
| 103 | P1 | `Sources/Models/MosaicConfiguration+Naming.swift` | model | 391 | a04eb966 | Mosaic and animation folder and file names, token values, `resolvedAnimation` (2.4.0; I-73, I-74, I-76) |
| 104 | P1 | `Sources/Models/ConfigurationIdentity.swift` | model | 100 | 88423fce | `configId` of both configs (2.4.0; I-77) |
| 105 | P1 | `Sources/Models/ConfigurationConstraint.swift` | model | 151 | 970950f6 | `ConfigurationConstraint`, `constraints` of both configs (2.4.0; I-77) |
| 106 | P1 | `Sources/Models/OutputManifest.swift` | model | 320 | e77150df | `OutputManifest`, `OutputManifestStore`, `OutputManifestError`, `MosaicKitInfo` (2.4.0; I-78) |
| 107 | P1 | `Sources/Processing/OutputNamingContext.swift` | code | 103 | 16e7fd44 | Source, rank and run-date values of the shared tokens, `withSourceRoot` (2.4.0; I-73, I-74) |
| 108 | P2 | `Tests/MosaicKitTests/NamingPhase2Tests.swift` | test | 963 | b655be8b | Six suites: tokens, mirror and layouts, sanitization, animation, identity and constraints, manifest (2.4.0; I-73 to I-78) |
| 109 | P1 | `Sources/Processing/OutputStrategy.swift` | code | 148 | 0cbbe3a8 | `OutputStrategy`, `VolumeCapabilities`, `NoClobberMethod`, `OutputStaging` (2.5.0; I-4) |
| 110 | P1 | `Sources/Processing/OutputMaintenance.swift` | code | 194 | 7882c258 | `OutputMaintenance.removeStaleStaging`, `StagingSweepResult`, the batch sweep (2.5.0; I-79) |
| 111 | P1 | `Sources/Processing/OutputPreflight.swift` | code | 141 | 54bdd9c6 | Writable folder and free-space checks, `preflightOffActor` (2.5.0; I-80) |
| 112 | P1 | `Sources/Processing/OutputFileMetadataApplier.swift` | code | 209 | ff1f215e | `SourceStamp`, dates and Finder tags, `PublishedOutput` (2.5.0; I-81) |
| 113 | P1 | `Sources/Models/OutputFileMetadata.swift` | model | 79 | e0e9919b | `OutputFileMetadata`, `OutputMetadataKind` (2.5.0; I-81) |
| 114 | P1 | `Sources/Models/OutputLocation.swift` | model | 180 | 1926a7b9 | `OutputLocation`, `OutputLocationAccess`, `OutputGrants` (2.5.0; I-82) |
| 115 | P2 | `Tests/MosaicKitTests/OutputStrategyTests.swift` | test | 289 | 3bbce5ef | Decision table, no-clobber fallbacks, remote staging, coordinated, animation (2.5.0; I-4) |
| 116 | P2 | `Tests/MosaicKitTests/OutputMaintenanceTests.swift` | test | 193 | 68f5bba8 | Sweep rules, live registry, config default, batch sweep (2.5.0; I-79) |
| 117 | P2 | `Tests/MosaicKitTests/OutputPreflightTests.swift` | test | 230 | 5a1dee94 | Read-only folder, `minimumFreeSpace`, preview floor, plan warnings (2.5.0; I-80) |
| 118 | P2 | `Tests/MosaicKitTests/OutputFileMetadataTests.swift` | test | 278 | 92209253 | Defaults, plan, XMP, dates, skipped output, movie items (2.5.0; I-81) |
| 119 | P2 | `Tests/MosaicKitTests/OutputLocationTests.swift` | test | 172 | 57140a3d | Codable, bookmark following, fallback, manifest without bookmark (2.5.0; I-82) |
| 120 | P2 | `Tests/MosaicKitTests/BatchPinningTests.swift` | test | 107 | 3a2f3516 | `pinnedForBatch` names equal `planOutputs` for mosaic, animation and preview; unpinned unchanged; batch entry points keep the pin (2.5.2; I-84) |

Excluded or low value: `Media.xcassets/**` (binary fixture), `Tests/MosaicKitTests/embeddedAsset/test_video.mp4`
(87 s 8-bit H.264 video-only fixture), `scripts/**` + `Makefile` (xcodebuild agent scaffold for a
non-existent `.xcodeproj`), `tasks/TASKS.md` (empty backlog).

## Appendix B — Assumptions

| # | Assumption | Confidence | How to confirm |
|---|---|---|---|
| A1 | The original host app organized videos by service/creator/post (explains `custom` and the removed fields, `postID` among them) | Medium | README 1.3.0 notes; git history |
| A2 | `Examples/*.swift` were once executable targets and were removed from `Package.swift` | Low | `git log -S SimpleExample -- Package.swift` finds nothing in the available (84-commit) history, so the examples may never have been wired up |
| A3 | `Makefile`/`scripts/` come from a generic multi-agent template and are unused for this package | High | The Makefile targets a `MosaicKit.xcodeproj` that doesn't exist (`scripts/xcbuild.sh` itself is present) |
| A4 | The `spec.md` stages beyond what is present (plans, handles, ledger) were deferred, not dropped | Low | Ask maintainer / PR history (#29, #30 and earlier) |

## Appendix C — State Block

```
INDEX_VERSION: 7 (all phases complete; maintenance refresh 2026-09-26)
SNAPSHOT: main@eae1cde (after #36); Appendix A rows re-hashed for every file changed since 8f0c82f;
          20/20 file anchors pass doc_check.py
RELATED PRs (merged): #32 this doc (+README unreleased note); #33 iOS CI scheme + 8-bit fixture;
             #34 ffmpeg watchdog (I-16); #35 review path filter; #36 fast animated tests;
             #31 closed (duplicate of #33). Open: #37 CLAUDE.md/AGENTS.md rewrite + this refresh

FILE_MAP_SUMMARY: Appendix A (71 files; P0 = 8, P1 = 21)
ISSUE REGISTER:   §4.2 I-1 … I-84 (I-58 … I-61: scene limits, open by design; I-63 … I-72: reliable outputs, 2.3.0; I-73 … I-78: naming, 2.4.0; I-79 … I-82 and I-4: publication and metadata, 2.5.0 (SMB and iCloud unmeasured, Q14); I-83: iCloud publication opt-in, 2.5.1; I-84: public batch pinning, 2.5.2; all fixed)   (High: I-1, I-2; Medium: I-3 I-4 I-8 I-12 I-16 I-20 I-22 I-24 I-26 I-27; fixed: I-1 I-2 I-3 I-9 I-11 I-12 I-5 I-6 I-7 I-10 I-15 I-17 I-18 I-19 I-22 I-16 I-23 I-24 I-27 I-28 I-29)
ROADMAP:          §6.1 → IMPLEMENTATION_PLAN.md (decisions §6.4)
OPEN_QUESTIONS:   §6.2 (Q11 Q14 Q16 Q17; Q13 answered in F-2)
GLOSSARY:         §5.1
MAINTENANCE:      §6.3 + codebase-analysis-docs/assets/doc_check.py
```
