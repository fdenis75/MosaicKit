# Migrating to MosaicKit 2.4.0

Output naming, phase 2 of the reliable-outputs plan. Four things matter when you upgrade from 2.3.0:

1. **The animation's default file name changed** (📁): `small -film_mosaic_<stamp>.gif` is now
   `film_small_10fps_<stamp>.gif`. A template reproduces the old name.
2. **Three public enums gained a case** (source break for exhaustive `switch`es): `OutputWarning`,
   `PlannedOutput.Role` and `ExistingOutputPolicy`.
3. **`createOutputSubdirectory = false` with a folder template now says so**: `planOutputs` reports an
   `OutputWarning.directoryTemplateIgnored`. The folder is the same as before.
4. **`MosaicKitWebPEncoding` has a new requirement** (with a default), if your app implements its own encoder.

Everything else is additive and opt-in. Saved configurations keep decoding, and the default mosaic and preview
names (`<name>_mosaic_<timestamp>.<ext>`, `<name>_preview_<timestamp>.<ext>`) are unchanged. The frame, composition
and encode pipeline is unchanged, and no throughput benchmark is needed.

## Animation names (📁, I-76)

| | Name |
|---|---|
| 2.3.0 and before | `small -film_mosaic_2026-12-16_01-10-36.gif` (`<gifSize> -<mosaic file name>`) |
| 2.4.0 | `film_small_10fps_2026-12-16_01-10-36.gif` (`<name>_<gifSize>_<fps>fps_<timestamp>[_N].<ext>`) |

- The name and the timestamp are the mosaic's, so a mosaic that is named by a `filenameTemplate` gives
  `<mosaic name>_<gifSize>_<fps>fps.<ext>`. `<fps>` is `10` for 10 and `7.5` for 7.5.
- The extension is the real format's (`gif`, `heics`, `webp`), as before.
- The old name is reproduced by a template:

  ```swift
  config.animationFilenameTemplate = "{gifSize} -{name}_mosaic_{date:yyyy-MM-dd_HH-mm-ss}"
  ```

- `OutputNaming.isGeneratedOutput` and the resume-by-pattern search (`.skip`, `.fail`) recognize **both** forms, so a
  library with old animations is still detected as generated, and a rerun with `.skip` still finds them.
- Animations written under the old name are not renamed. If your app looked an animation up by its old name,
  use `config.animatedOutputURL(for:)`, which returns the new one.

New on the animation (both opt-in, both on `MosaicConfiguration`):

| Field | Default | What |
|---|---|---|
| `animationFilenameTemplate` | `nil` | Tokens of a mosaic file name plus `{fps}` `{gifSize}` `{animatedFormat}`; `{ext}` is the animation's real extension. Listed in `animationFilenameTemplateTokens`. |
| `animationOutputDirectoryTemplate` | `nil` | Same tokens, for the folder (`animationDirectoryTemplateTokens`). `nil` keeps the mosaic's folder. |
| `animationLoopCount` | `0` | `0` loops forever; `N` is written to the GIF, HEICS and WebP containers. Validated `0…65535`. |

Players read the loop count differently (a GIF's `N` is *N plays* in some, *N repeats* in others), so check the
result in the player you target.

## New enum cases (source break)

Add a case, or a `default:`, to every exhaustive `switch`:

| Type | New case |
|---|---|
| `OutputWarning` | `.directoryTemplateIgnored(reason:)`, `.sourceRootUnavailable` |
| `PlannedOutput.Role` | `.manifest` |
| `ExistingOutputPolicy` | `.skipIfUnchanged` |

A payload that holds `existingOutputPolicy: "skipIfUnchanged"` can't be read by 2.3.x.

## New tokens

Mosaic file name, mosaic folder, preview file name and preview folder all read these (listed in
`filenameTemplateTokens` / `directoryTemplateTokens`; the published lists and their equality test were updated):

| Token | Value |
|---|---|
| `{parent}` | The source's immediate folder name (sanitized). Empty for a remote source. |
| `{relativeDir}` | The folders between the source root and the video (`Shows/Season_1` in a folder template, `Shows_Season_1` in a file name). Empty without a root. |
| `{sourceExt}` | The source's extension, lowercased. |
| `{sourceId}` | 8 hex digits of a hash of the source's address: stable while the file stays put. |
| `{sourceResolution}` | `1920x1080`; empty when unknown. |
| `{index}` | The video's rank in the batch, zero-padded to at least three digits (`001`; `0001` for a batch of 1000 or more). A lone video is `001`. `planOutputs` and the run agree. |
| `{year}` `{month}` `{day}` | The run date's parts. |
| `{date:<pattern>}` | The run date with a `DateFormatter` pattern (`{date:yyyyMMdd}`). A `/` in the pattern makes folders in a folder template and `-` in a file name. |
| `{frames}` | The frame count the density asks for. It is the requested count, not always the number of cells in the finished layout. Empty when the duration or size is unknown. |
| `{quality}` | `compressionQuality` as a percentage (`80`). |
| `{configId}` | See below. Never in a default name. |

Also new: `{time}` in the mosaic **file name** (it was folder-only), and `{name}` and `{scenes}` in the mosaic
**folder** template.

An empty token (an unknown size, a missing root) resolves to the empty string; in a folder template its segment is
dropped, in a file name nothing is added, so write templates that read well with the token missing.

## Source root and mirrored tree (I-74)

```swift
config.sourceRoot = folder            // MosaicConfiguration and PreviewConfiguration; optional
config.mirrorSourceTree = true        // output folder = <resolved folder>/<source's tree below sourceRoot>
config.outputFolderLayout = .template // .automatic (default), .baseFolder, .configurationSubfolder, .template
```

- `scanVideos(in:recursive:)` and `discoverAndInspect` record the scanned folder on each `VideoInput`
  (`sourceRoot`), so a library scan mirrors with no extra setup. `config.sourceRoot` wins when both are set.
- `.automatic` is the historical rule (`createOutputSubdirectory` and the template decide). The explicit layouts
  ignore `createOutputSubdirectory` and say which of the template fields they leave unused.
- A mirror with no root, or a source outside it, keeps the plain folder and plans `.sourceRootUnavailable`.
- A template that already contains `{relativeDir}` is not mirrored a second time.
- `fullPathInName` and `mirrorSourceTree` both carry the source's folders: `validate()` rejects both on.
- `VideoInput` gained `sourceRoot: URL?` (a defaulted last initializer parameter).
- A preview has no configuration subfolder: `.configurationSubfolder` is rejected there.

## Name sanitization (I-75)

`nameSanitization` (`.strict`, `.standard`, `.minimal`, `.none`) applies to `{name}`, `{parent}`, `{relativeDir}`,
the default names and the `fullPathInName` prefix. The defaults keep today's output: **mosaic `.standard`, preview
`.strict`**. Every level replaces `/` and NUL; the 255-byte limit applies to all.

## `{configId}` (opt-in) and published constraints (I-77)

- `config.configId` (mosaic and preview): 8 hex digits fingerprinting every setting that changes the pixels
  (size, density, layout, format, quality, overlays, scenes, animation settings), and nothing about where or
  under what name it writes. `{configId}` puts it in a name. It does not touch `configurationHash`, and it
  can change when a release adds a pixel-affecting option, so compare ids from one release only.
- `MosaicConfiguration.constraints` and `PreviewConfiguration.constraints` list the rules `validate()` enforces
  as `ConfigurationConstraint` values (id, kind, JSON field keys, bounds, message), so a settings screen or a CLI
  doesn't copy them. A test runs every rule against a configuration that breaks it.
- `MosaicConfiguration.outputDirectory` is a Swift alias of `outputdirectory` (the saved JSON key is unchanged).

## Output manifest and `.skipIfUnchanged` (I-78)

```swift
config.writeManifest = true                       // <output file name>.mosaickit.json, next to the output
config.existingOutputPolicy = .skipIfUnchanged   // needs writeManifest (validate() throws otherwise)
```

- The manifest (`OutputManifest`, `formatVersion` 1) holds the source (name, path, size, duration, resolution, in raw
  units, never formatted strings), `configId`, the full configuration, the MosaicKit version, the run date and
  the output paths. Read it with `OutputManifestStore.read(forOutput:)`. Only `formatVersion`, `kind` and
  `configId` are required; unknown keys are ignored; a higher `formatVersion` throws
  `OutputManifestError.unsupportedFormatVersion`. It is written through `OutputTransaction`; a failure is logged and
  never fails the generation.
- `.skipIfUnchanged` finds the earlier output like `.skip` does, then skips only when its manifest has the same
  `configId` and the same source (path, and size and duration where both sides know them). Otherwise it regenerates
  **in place**, replacing that file and its manifest (`.willOverwrite`, `disposition == .overwritten`), not a new
  timestamped one. A file with no manifest counts as changed.
- A skipped mosaic keeps its manifest as it is: an animation added next to it later (the mosaic was there, the animation wasn't) is not listed in that manifest's `outputs`.
- The manifest is a separate file from the `.scenes.json` sidecar. `planOutputs` lists it as
  `PlannedOutput.Role.manifest`, and `OutputNaming.isGeneratedOutput` recognizes the name.
- It is a standalone file: it doesn't depend on a `.mosaic` document format.

## Other API notes

- `MosaicKitWebPEncoding` gained `encodeAnimatedWebP(frames:frameDelay:loopCount:)` **with a default
  implementation** that throws `invalidConfiguration` for a loop count other than `0`. An encoder that doesn't
  implement it still compiles and works with the default. `DefaultMosaicKitWebPEncoder` writes the count.
- `AnimatedGifGenerator.save` gained a defaulted `loopCount` parameter.
- `MosaicKitInfo.version` is `"2.4.0"`.

## Updating Tessera

After the 2.4.0 tag is available, bump MosaicKit in Tessera's `project.yml`, then:

1. Add the three new cases to every exhaustive `switch` over `OutputWarning`, `PlannedOutput.Role` and
   `ExistingOutputPolicy`.
2. Decide on the animation name: accept `<name>_<gifSize>_<fps>fps_<timestamp>`, or set
   `animationFilenameTemplate = "{gifSize} -{name}_mosaic_{date:yyyy-MM-dd_HH-mm-ss}"` to keep the old one.
   Look animations up with `animatedOutputURL(for:)`, not by the old pattern.
3. For a library scan, pass the folder scan's `VideoInput`s through unchanged to get `{relativeDir}` and
   `mirrorSourceTree`; surface `.sourceRootUnavailable` and `.directoryTemplateIgnored` in the plan view.
4. Build the template pickers from `filenameTemplateTokens`, `directoryTemplateTokens` and the two new
   `animation…TemplateTokens` lists; read `constraints` for the setting limits.
5. Offer `writeManifest` and `.skipIfUnchanged` for "process what changed", and `nameSanitization` where the
   source names are known to be safe.
