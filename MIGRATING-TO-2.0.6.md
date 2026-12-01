# Migrating to MosaicKit 2.0.6

No API is removed. The default preview file name changes (📁).

## Preview file name

Without a `filenameTemplate`, a preview is now named

    <name>_preview_<yyyy-MM-dd_HH-mm-ss>.<ext>

for example `holiday_preview_2026-12-02_09-30-00.mp4`. It was
`_preview_<name>_<duration>_<density>_<format>_<audio>_<export>_<resolution>.<ext>`.
This matches the mosaic pattern from 2.0.5.

- All previews of one `generatePreviewsForBatch` call share the timestamp of the batch start.
  A single `generate` uses its own start time.
- The folder is unchanged: `outputDirectory`, or the video's folder.
- `fullPathInName` still prefixes the sanitized path.
- The duration, density, format, audio and export settings are no longer in the name. Use a
  `filenameTemplate` to keep them.
- **With `overwrite == false`, an earlier preview is no longer found and skipped** (this reverses
  I-12 for the default name). A `filenameTemplate` without `{time}` keeps a stable name and the skip.
- Animations already follow the mosaic name, so they are unchanged.
- `generateFilename(for:referenceDate:)` now takes an optional date.
