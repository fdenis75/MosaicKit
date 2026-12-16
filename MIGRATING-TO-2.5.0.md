# Migrating to MosaicKit 2.5.0

> **2.5.1 update:** the `.coordinated` (iCloud) strategy described below is **off by default since 2.5.1**; see
> [MIGRATING-TO-2.5.1.md](MIGRATING-TO-2.5.1.md). 2.5.0 itself had it on.

Publication and metadata, phase 3 of the reliable-outputs plan. Five things matter when you upgrade from 2.4.0:

1. **Preflight checks run before any work** (I-80): a folder that can't be written to, or a volume with
   too little free space, now fails at once with a typed error instead of after the decoding. A preview has
   a **500 MiB floor by default**.
2. **Publication depends on the destination** (I-4): a network share or an iCloud folder is no longer
   written the way a local folder is. Local folders behave as before.
3. **A sweep of stale staging files runs at the start of every batch** (I-79), on the folders the batch writes to.
4. **Public enums and structs gained cases and members** (source break for exhaustive `switch`es): see the table below.
5. **`validateOutputLocation(for:)` now reads the disk** (writability, free space), as the generators do.

Everything else is additive and opt-in. Saved configurations keep decoding (every new key is read with
`decodeIfPresent`), file names are unchanged, and `configId` and `configurationHash` do not move: a
`.skipIfUnchanged` library is not invalidated. The frame, composition and encode pipeline is unchanged, so no
throughput benchmark is needed.

## Preflight (I-80)

| | Before | 2.5.0 |
|---|---|---|
| Folder not writable | A write error after the work | `outputNotWritable(URL)` before any work |
| Not enough room | A write error, or a partial file | `insufficientDiskSpace(URL, availableBytes:, requiredBytes:)` before any work |
| ffmpeg preview, low temp space | `PreviewError.invalidConfiguration` | `PreviewError.insufficientDiskSpace` (behavior change: catch the new case) |

```swift
config.minimumFreeSpace = 2_000_000_000   // Int64?, bytes
```

- **Mosaic:** `nil` (the default) checks nothing about space; the folder is still checked for writability.
- **Preview:** `nil` is a **500 MiB floor** (the number the ffmpeg path always used, now for every export mode).
  Set `0` to turn the space check off, or a larger number.
- The check runs **after** the skip decision, so `.skip` over a read-only folder of finished outputs still works.
- `planOutputs(for:)` reports the same findings as `OutputWarning.folderNotWritable(_:)` and
  `.lowFreeSpace(folder:availableBytes:requiredBytes:)`, and `validateOutputLocation(for:)` throws them.
- With a destination that stages locally (see below), the local temp volume is checked too.

## Destination-aware publication (I-4, D6)

`OutputTransaction` picks a strategy once per destination folder, from the volume's properties, before encoding:

| Strategy | Chosen for | What it does |
|---|---|---|
| `.localAtomic` | A local volume | Stages in the destination folder. Without overwrite it publishes with `renamex_np(RENAME_EXCL)` (atomic, no placeholder), falling back to `link(2)`, then to the exclusive claim of 2.3.0. With overwrite it renames. |
| `.remoteStaged` | SMB, NFS, other network volumes | Encodes in a local temporary folder, copies it in 4 MiB chunks (cancellable, `fsync`ed) to a hidden name in the destination, then renames. A failed rename removes the hidden copy. Not atomic over the network: the final name appears only when the copy is complete. |
| `.coordinated` | iCloud Drive and `~/Library/CloudStorage` providers | Encodes outside the synced folder and publishes inside `NSFileCoordinator(.forReplacing)`. **Not measured on a real iCloud volume** (open question Q14). |

- `ExistingOutputPolicy` is unchanged: `.skip`, `.overwrite`, `.uniqueSuffix`, `.fail` and `.skipIfUnchanged` mean
  what they meant, and `MosaicError.fileExists` still means a lost race for the name.
- Every producer goes through it: mosaic, animation, the three preview exports, thumbnails, the manifest and,
  new in 2.5.0, **the scene sidecar** (it was written in place; it is now staged and renamed like the rest).
- For a remote destination, expect the copy to take time after the encode (the status stays on saving while the
  file is copied).

## Stale staging files (I-79)

```swift
let result = OutputMaintenance.removeStaleStaging(in: folder, olderThan: 86_400, recursive: true)
print(result.removedCount, result.removedBytes)
```

- Public, for an app that wants the sweep outside a batch. It removes `.mosaickit-*` files older than the age
  given (never less than 5 minutes), **never a file this process is writing and never one another process
  holds open**.
- Batches call it for you on the folders they write to, with `staleStagingMaxAge` (default 24 hours). Set
  `config.staleStagingMaxAge = nil` to turn the automatic sweep off. The local staging folder is swept too.

## File metadata (I-81, opt-in)

```swift
config.fileMetadata = OutputFileMetadata(
  copySourceDates: true,          // the output gets the source's creation and modification dates
  embedSourceInfo: true,          // source file name and "MosaicKit <version>" inside the file
  includeSourcePath: false,       // true: the full path instead of the name (off: a shared mosaic should not tell where the video lives)
  finderTags: ["MosaicKit"])      // macOS only
```

Everything is off by default; an output is exactly what it was. On `MosaicConfiguration` and `PreviewConfiguration`.

| Output | Dates | Source info |
|---|---|---|
| HEIC, JPEG, PNG mosaic | yes | XMP (`xmp:CreatorTool`, `dc:source`) and the TIFF `Software` tag |
| WebP mosaic | yes | **no** (the injected encoder writes pixels only) |
| GIF | yes | XMP on the first frame |
| HEICS, animated WebP | yes | **no** |
| Preview movie (`.native`, `.sjs`, `.ffmpeg`) | yes | a software item and a `Source: <name>` description item (ffmpeg: the container `comment`) |

- Dates and tags are set on the **published** file, after it is in place. A skipped output is left alone.
- A remote source has no dates to copy, a WebP/HEICS output has nowhere for the info, and iOS has no Finder tags:
  `planOutputs(for:)` says so with `OutputWarning.sourceDatesUnavailable`, `.sourceInfoNotEmbedded(format:)` and
  `.finderTagsUnavailable`, and lists what will be applied in `PlannedOutput.metadata`.
- The manifest records what was applied per file (`OutputManifest.Output.metadata`: `sourceDates`, `sourceInfo`,
  `finderTags`). `formatVersion` stays 1; 2.4.0 readers ignore the new key.
- A failure to set a date or tag is logged and never fails a generation.

## Security-scoped bookmarks (I-82)

A plain `URL` saved in a configuration loses its sandbox grant when the app quits. New, parallel to the plain URLs
(which are unchanged):

```swift
config.outputLocation = try OutputLocation.bookmarking(folderFromOpenPanel)   // macOS: security-scoped
// persist `config` as before: bookmarkData is saved with it

previewConfig.outputLocation = ...        // instead of outputDirectory
previewConfig.ffmpegTempLocation = ...    // instead of ffmpegTempFolder
```

- When set, `outputLocation` **replaces** `outputdirectory` / `outputDirectory` (same for `ffmpegTempLocation`).
- Every generator, coordinator batch, `planOutputs(for:)` and `validateOutputLocation(for:)` resolves the bookmark,
  holds the grant for the run and releases it. A renamed or moved folder is followed; a bookmark that no longer
  resolves falls back to `url`. `OutputLocation.refreshed()` does the same on demand, and returns fresh bookmark
  data when the old data was stale (store it).
- The manifest never stores the bookmark data.
- An app that does not use it changes nothing.

## New cases and members (source break)

Add a case, or a `default:`, to every exhaustive `switch`:

| Type | New |
|---|---|
| `MosaicError` | `.outputNotWritable(URL)`, `.insufficientDiskSpace(URL, availableBytes:, requiredBytes:)` |
| `PreviewError` | the same two cases (with `errorDescription`, `failureReason`, `recoverySuggestion`) |
| `OutputWarning` | `.folderNotWritable(URL)`, `.lowFreeSpace(folder:availableBytes:requiredBytes:)`, `.sourceDatesUnavailable`, `.sourceInfoNotEmbedded(format:)`, `.finderTagsUnavailable` |
| `PlannedOutput` | `metadata: [OutputMetadataKind]` (a stored property: a memberwise `init` call needs it) |
| `OutputManifest.Output` | `metadata: [String]` (defaults to `[]`) |

New public types: `OutputLocation`, `OutputFileMetadata`, `OutputMetadataKind`, `OutputMaintenance`,
`StagingSweepResult`. New configuration fields (both configs unless noted): `minimumFreeSpace`,
`staleStagingMaxAge`, `fileMetadata`, `outputLocation`, and `ffmpegTempLocation` (preview only). The published
`constraints` lists gained `mosaic.minimumFreeSpace`, `mosaic.staleStagingMaxAge`, `preview.minimumFreeSpace` and
`preview.staleStagingMaxAge`.

## What to check in your app

1. Catch `outputNotWritable` and `insufficientDiskSpace` where you show generation errors, and for the ffmpeg
   export catch `PreviewError.insufficientDiskSpace` instead of `invalidConfiguration`.
2. If you generate previews onto a nearly full disk, expect the 500 MiB floor to refuse them: lower
   `minimumFreeSpace` (or set `0`).
3. If you keep files named `.mosaickit-*` in a folder for your own use, rename them: the sweep removes stale ones.
4. Sandboxed app: store `OutputLocation` instead of a bare `URL` for the output folder.
5. Test a batch to a network share and to an iCloud folder before shipping: these two paths were built from the
   platform's documented behavior and **were not measured on real volumes** (see the manual protocol in the
   knowledge base, open question Q14).
