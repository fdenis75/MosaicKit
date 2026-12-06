# Migrating to MosaicKit 2.0.11

No API breaks. One opt-in addition.

## Resumable preview export (macOS and iOS 27)

Set `PreviewConfiguration.enableResumableExport = true` and an interrupted or cancelled
`.native` export continues where it stopped the next time the same source is exported with the
same settings. Off by default; ignored on earlier systems.

It applies only when extracts play at normal speed and the preset is not passthrough. Anything
else, a configuration the system rejects, or a resumed export that comes out short, is exported
the ordinary way.

While on:

- the export writes its data twice and, on macOS, is not parallelized;
- frame timing follows the source track (`sourceTrackIDForFrameTiming`) when a video
  composition is used;
- a cancel keeps the checkpoint. After a cancel that must not resume, call
  `ResumablePreviewExports.removeAll(in:)`.

Checkpoints live in `PreviewConfiguration.resumableExportDirectory`, by default
`Application Support/MosaicKit/ResumableExports`. They are removed on success, and swept after
7 days or above 2 GB.
