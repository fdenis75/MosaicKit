# Migrating to MosaicKit 3.0

## `postID` is removed (breaking)

- `VideoInput.postID` and `VideoSource.postID` no longer exist.
- Drop the `postID:` argument from `VideoInput(...)`, `VideoSource(url:title:postID:)` and
  `VideoInput(from:postID:)` (now `VideoInput(from:)`).
- Saved `VideoInput` and `VideoSource` payloads still decode; the old key is ignored.
- Default mosaic filenames are `<name>_<hash>.<ext>`. Files written with a `postID` prefix are not
  renamed, and are not recognized as existing output.
- The `{postID}` filename token is gone. A saved template that contains it now puts the literal text
  `{postID}` in the filename: remove it from saved templates and from any token picker.

## `{name}` follows `fullPathInName`

With `fullPathInName` set, `{name}` in a mosaic `filenameTemplate` is `_<folders>_<name>`, not the
bare name.

## Movie colors are on by default

`MosaicConfiguration()` and `MosaicConfiguration(density:)` used to give a solid gray background.
Set `useMovieColorsForBg = false` to keep it.
