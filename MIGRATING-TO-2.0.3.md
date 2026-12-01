# Migrating to MosaicKit 2.0.3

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
bare name. A very long value is trimmed from the front to 200 bytes.

## The movie-color background looks different

- It is a mesh gradient of five dominant colors from 25 % to 75 % of the video, not a blurred
  gradient from the first frames.
- Header text is white or black to suit it. Set `overlay.header.textColor` to keep a fixed color.
- Output names don't change, so existing mosaics are kept until regenerated with `overwrite`.
- MosaicKit no longer depends on `DominantColors`. An app that used it through MosaicKit must
  declare it.

## Frame labels (already in 2.0.2)

For apps coming from 2.0.1 or earlier:

- Label text spans about a quarter of its thumbnail at every mosaic width.
- Positions match their names: top positions used to be drawn at the bottom and the other way round.
  A configuration that relied on this should swap its position.

## Movie colors are on by default

`MosaicConfiguration()` and `MosaicConfiguration(density:)` used to give a solid gray background.
Set `useMovieColorsForBg = false` to keep it.

## The ffmpeg cache expires files

- A cached file unused for 48 hours is deleted while a process uses the fallback. `enable` deletes
  expired files in its folder.
- Files being written count toward `maximumCacheBytes`, and the folder is trimmed again when a file
  is written or released. A file larger than the limit is deleted as soon as nothing reads it, so
  the next run makes it again.
- Files read by this process are not deleted, so the folder can exceed the limit while they are. A
  player item from `generateComposition` keeps its files until it is released.
- No API change.
