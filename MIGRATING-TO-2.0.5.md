# Migrating to MosaicKit 2.0.5

No API is removed. Three behaviours change, and all three change output names (📁).

## Default width is 2000 px

Every `MosaicConfiguration` initializer, and `.default`, now gives `width == 2000`. It was 5120
(designated and deprecated initializers), 2500 (density-only initializer) and 4000 (`.default`).
Pass `width:` to keep the old size. Because the width is part of the folder hash, a configuration
that relied on the default writes to a new folder.

## Default file name

Without a `filenameTemplate`, a mosaic is named

    <name>_mosaic_<yyyy-MM-dd_HH-mm-ss>.<ext>

for example `holiday_mosaic_2026-12-02_09-30-00.heic`. Animations keep their
`"<gifSize> -"` prefix and the same base name.

- The folder is still `<root>/<configurationHash>/`.
- All files of one batch (`generateMosaicsforbatch`, `generateMosaicsForFiles`) share the timestamp of
  the batch start. A single generation uses its own start time.
- `fullPathInName` still prefixes the path.
- **With `overwrite == false`, an earlier mosaic is no longer found and skipped**: the name holds the
  time, so each run writes a new file. Set a `filenameTemplate` (for example `{name}_{hash}.{ext}`)
  to keep a stable name and the skip behaviour.
- `generateFilename(originalFilename:videoInput:referenceDate:)` takes an optional date for tests.

## `.auto` names

`.auto` ignores width and aspect ratio, so its hash leaves them out: the folder is
`<density>_auto-<W>x<H>[@<scale>x]` (`M_auto-5120x2880@2x`), not
`5120_M_16-9_auto-5120x2880@2x`. Existing `.auto` mosaics are generated again.

## Releases

Pushing a tag `x.y.z` on `main` now publishes the GitHub release
(`.github/workflows/release.yml`), with this note first.
