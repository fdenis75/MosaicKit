# Migrating to MosaicKit 2.3.0

Reliable outputs, phase 1. Three things matter when you upgrade from 2.2.1:

1. **Reruns now skip finished work** (the `.skip` default), including with the default timestamped names.
   **A preview carries no setting in its name, so any earlier preview of the same video in the same folder counts
   as done.**
2. **Four output-location changes** (📁) for apps that set templates: an absolute folder template is honored, a
   template file name always ends in the format's extension, preview `{name}` honors `fullPathInName`, and
   `{date}`/`{time}` read the run date.
3. **One new `MosaicError` case**, `outputCollision`, which breaks exhaustive switches.

Everything else is additive. Saved configurations keep decoding. The frame, composition and encode pipeline is
unchanged.

## Output-location changes (📁)

| Change | Before | Now |
|---|---|---|
| Absolute folder template (I-63) | `outputDirectoryTemplate = "/Volumes/Exports/{date}"` landed *under* the output folder | It replaces the output folder: `/Volumes/Exports/2026-12-16`. `{root}` anywhere in the template still wins and keeps the root as the base. Mosaics and previews. |
| File name extension (I-64) | `.ext` was appended only when the template had no extension at all | The format's extension is appended unless the resolved name already ends in it. `jpg`/`jpeg` and `heic`/`heif` count as the same. `clip` becomes `clip.heic` (as before), `clip.2020` becomes `clip.2020.heic`, and `x.jpg` for a HEIC mosaic becomes `x.jpg.heic`. |
| Preview `{name}` (I-65) | Ignored `fullPathInName` | With `fullPathInName`, `{name}` is `<sanitized folder path>_<name>`, trimmed from the front to 200 bytes (as for mosaics). |
| `{date}` and `{time}` (I-66) | Some tokens read the clock when the name was built (the mosaic file name `{date}`, the preview folder `{date}`), so a run across midnight or a slow batch could disagree | Every token and the default names' timestamp read the batch's run date. The preview **folder** template also accepts `{time}` (`HH-mm-ss`), listed in `PreviewConfiguration.directoryTemplateTokens`. The mosaic file name template has no `{time}` yet. |

Outputs written with these templates before 2.3.0 are not found under the new names. If your app saved such a
template, either accept one regeneration or keep the old names by adjusting the template (for example, add the
extension yourself).

`planOutputs(for:)` (below) reports each of these as an `OutputWarning` (`.absoluteDirectoryTemplate`,
`.extensionCorrected`), so a settings screen can show them before a run.

## `ExistingOutputPolicy`

```swift
public enum ExistingOutputPolicy: String, Codable, Sendable, CaseIterable, Hashable {
  case skip         // default: leave the file, return its URL
  case overwrite    // replace atomically
  case uniqueSuffix // write a free name_N.heic (name_2.heic, …), claimed exclusively
  case fail         // throw MosaicError.fileExists before any decoding
}
```

`existingOutputPolicy` is a property of both `MosaicConfiguration` and `PreviewConfiguration`, and (default
`.overwrite`, so its behavior is unchanged) of `ThumbnailExtractionOptions`.

### `overwrite` and the saved payload

- `overwrite: Bool` stays. It is now derived: `overwrite == (existingOutputPolicy == .overwrite)`. Setting it `true`
  selects `.overwrite`; setting it `false` selects `.skip`, unless the policy is `.uniqueSuffix` or `.fail`, which
  it leaves alone.
- Both keys are written: `overwrite` (kept so older readers still work) and `existingOutputPolicy` (always encoded).
  When decoding, `existingOutputPolicy` wins if present. A payload from before 2.3.0 has only `overwrite`: `true`
  decodes to `.overwrite`, anything else to `.skip`. A 2.2.1 reader of a payload with `.uniqueSuffix` or `.fail`
  sees `overwrite: false` and skips.
- Persist `existingOutputPolicy` in new code; read `overwrite` only for old code paths.

### Skipping and failing find earlier runs by pattern (behavior change)

The default file names hold the run's timestamp (`<name>_mosaic_2026-12-16_09-30-00.heic`), so before 2.3.0 a
rerun never found its earlier output and wrote a new file. Now `.skip` and `.fail` look in the resolved output
folder for `<name>_mosaic_*.<ext>` (previews: `<name>_preview_*.<ext>`) of the same video, newest first, and use
it:

- `.skip` returns that earlier file with `disposition == .skipped`. The returned URL can have another timestamp
  than the run you are in.
- `.fail` throws `MosaicError.fileExists(_:)` with that file, before decoding.
- A zero-byte file and the hidden `.mosaickit-*` staging files are never an output.
- A `filenameTemplate` is looked up by its exact name. One without `{date}`/`{time}` therefore resumes; one with
  them does not.
- The search covers the resolved folder only. A `{date}` folder never finds an earlier day's file.

**Caveats to check in your app:**

- **Previews.** A preview's folder and name carry nothing of its settings (duration, density, format, export mode).
  Any earlier preview of the same video in the folder counts as done, whatever its settings. To tell them apart, put
  the setting in `outputDirectoryTemplate` (`{duration}`, `{density}`, `{format}`, `{exportMode}`) or in
  `filenameTemplate`. To write a preview again on purpose, set `.overwrite` (with the default names that is a new
  timestamped file next to the old one; see below).
- **Mosaics sharing a folder.** With `createOutputSubdirectory = false`, or a folder template without `{hash}`,
  mosaics of different settings share one folder. An earlier mosaic with the same stem and extension counts as
  done. The default layout (`<root>/<configurationHash>/`) is not affected.
- **Apps that relied on a rerun producing a new file** (a new timestamp each time) must now set `.overwrite` (or
  `.uniqueSuffix`): with the default names both write a new timestamped file, as before.

### `.overwrite` and `.uniqueSuffix` act on the exact name

Only `.skip` and `.fail` look for earlier runs by pattern. With the default names (they hold the run's timestamp),
`.overwrite` does **not** find an earlier run's file: it writes a new file next to it, and `planOutputs` reports
`.willGenerate`, not `.willOverwrite`. Likewise `.uniqueSuffix` adds `_N` only when the exact name is taken: a
`filenameTemplate` name that exists, or two same-named videos of one batch. An app that wants "regenerate" to replace
the same file on every run needs a `filenameTemplate` without `{date}`/`{time}` (and then `.overwrite` replaces it).
Before 2.3.0 `overwrite = true` behaved the same way with default names, so nothing changes here; it is only more
visible now.

### `.uniqueSuffix`

With a name that exists, `holiday.heic` becomes `holiday_2.heic`, then `holiday_3.heic`. The name is claimed
exclusively when the file is published, so concurrent runs get different names; a lost race under the other
policies stays `MosaicError.fileExists`. A `.withMosaic` animation follows its mosaic's name. Thumbnail files are
named `<name>_0001_2.jpg`.

### Interrupted publication

An empty file at the final path (what an interrupted publication leaves) counts as absent and is replaced. A failed
rename removes its claim. Nothing is skipped forever.

## `planOutputs(for:)`: dry run and collisions

```swift
let plan = config.planOutputs(for: videos)            // MosaicConfiguration or PreviewConfiguration
for entry in plan.entries {
  let primary = entry.primary                         // the mosaic, preview, or the animation of .gifOnly
  print(primary.url, primary.state)                   // .willGenerate / .willSkip / .willOverwrite / .willRename / .willFail
}
for collision in plan.collisions {                    // videos that would write one file
  print(collision.url, collision.entryIndexes)
}
plan.warnings.forEach { print($0) }
```

- No decoding or writing happens, and `VideoInput`s need only `url` and `title`. The generators plan with the same
  code, so the URLs are the ones a run uses (unless a file appears or goes away in between).
- Pass one `runDate` to every call that belongs to one run (`{date}`, `{time}` and the default timestamp read it).
- `entry.output(.sceneSidecar)` is the `<output>.scenes.json` of scene-aware runs; it follows its output's state.
- `plan.collisions` is empty with `.uniqueSuffix`, which resolves them by renaming. Paths are compared
  case-insensitively, as on a default macOS volume.
- Warnings: `.absoluteDirectoryTemplate(String)`, `.extensionCorrected(literal:appended:)`,
  `.parentDirectorySegment` (a `..` segment is allowed, but the output leaves the template's folder) and
  `.nameTooLong(name:bytes:)`.
- **Names over 255 UTF-8 bytes** also fail early: `validateOutputLocation(for:)` (called by `generate`) throws
  `invalidConfiguration` before any decoding.

For Tessera: show the plan before a batch (counts of `willGenerate` and `willSkip`, the warnings), and block or warn
on collisions when the user chooses a shared output folder over a recursive scan.

## New `MosaicError` case (source break)

Add a case, or a `default:`, to every exhaustive `switch` over `MosaicError`:

| Type | New case |
|---|---|
| `MosaicError` | `.outputCollision(URL, firstSource: URL)` |

Previews throw `MosaicError` here, not `PreviewError`: `PreviewVideoGenerator` throws `MosaicError.fileExists` for
`.fail`, and `PreviewGeneratorCoordinator` fails a collision with `MosaicError.outputCollision`. Code that catches
only `PreviewError` around a preview run misses both.

Both batch coordinators (`MosaicGeneratorCoordinator.generateMosaicsforbatch` / `generateMosaicsForFiles`,
`PreviewGeneratorCoordinator.generatePreviewsForBatch`) fail the second and later videos that would write a file an
earlier video of the batch writes, with that error in the result and a `.failed` progress event. The first runs.
Before, the second overwrote it (`.overwrite`) or was handed the first's file as its own (`.skip`).

`.fileExists` is now also thrown by `.fail` before decoding, not only by a lost publication race.

## New result fields (additive)

| Type | New |
|---|---|
| `OutputDisposition` | `.generated`, `.skipped`, `.overwritten`, `.renamed` |
| `MosaicGenerationResult`, `PreviewGenerationResult` | `disposition: OutputDisposition?` (`nil` on failure). The initializers gained a defaulted parameter. |
| `PreviewOutcome` | `disposition` (default `.generated`) |
| `MosaicGenerationOutcome` | `url`, `disposition` |
| `MetalMosaicGenerator` | `generateReportingOutcome(for:config:forIphone:) -> MosaicGenerationOutcome` |

`generate(for:config:forIphone:)` is unchanged and returns the URL (`generateReportingOutcome(...).url`).

`MosaicGeneratorProtocol` gained the requirement `generateReportingOutcome(for:config:forIphone:)` **with a default
implementation** (it calls `generate` and reports `.generated`), so existing conformers, such as test fakes, compile
unchanged.

## Recognizing MosaicKit's own outputs

```swift
OutputNaming.isGeneratedOutput(url)             // or isGeneratedOutput(named: "holiday_mosaic_2026-12-16_09-30-00.heic")
```

True for the default names: `<name>_mosaic_<yyyy-MM-dd_HH-mm-ss>[_N].<ext>`, `<name>_preview_…`, and the animation's
`<size> -<mosaic name>.<ext>`, with an extension MosaicKit writes (`heic jpg png webp gif heics mp4 mov m4v`). Use it
to keep a library scan from feeding mosaics and previews back in as sources:

```swift
let sources = try await discoverVideos(in: folder, recursive: true)
  .filter { !OutputNaming.isGeneratedOutput($0.url) }
```

A name that comes from a `filenameTemplate` is yours and can't be recognized. `discoverVideos` itself is unchanged.

## Thumbnails

`ThumbnailExtractionOptions.existingOutputPolicy` (default `.overwrite`) applies to each file separately. `.skip`
keeps and lists an existing file, `.uniqueSuffix` writes `<name>_0001_2.jpg` beside it, `.fail` throws before
decoding when any file is there. A failed export removes only the files it wrote.

## Updating Tessera

After the 2.3.0 tag is available, update the MosaicKit version in Tessera's `project.yml`, then:

1. Add `.outputCollision` to every exhaustive `switch` over `MosaicError`.
2. Decide the policy for rerun buttons: keep the default `.skip` for "process what's new". For "regenerate", `.overwrite`
   replaces the exact name only: with the default timestamped names it writes a new file next to the old one, so
   delete the old output first or use a stable `filenameTemplate`. Persist `existingOutputPolicy`.
3. Check saved folder and file name templates for an absolute folder path, a name without the format's extension,
   preview `{name}` with `fullPathInName`, and `{date}`/`{time}` assumptions (the changes above).
4. Check preview runs that rely on regenerating with other settings into the same folder: they are now skipped.
5. Use `planOutputs(for:)` for the dry run and the collision check, and `isGeneratedOutput` in the library scan.
