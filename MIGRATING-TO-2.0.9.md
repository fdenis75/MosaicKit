# Migrating to MosaicKit 2.0.9

No public API is removed or added. `LayoutType.auto` produces different mosaics (I-52). Other layouts are unchanged.

## `.auto` thumbnail counts

- The count now depends on the video's duration, as for `.classic` and `.custom`, with its own formula: a Medium
  thumbnail of a 30-minute video is `300 × √(width / 2500)` wide, kept within 100...400. Density and duration (cube root,
  0.4×...1.6×) multiply the count. A phone (short side under 500 points) is measured in points, other screens in pixels.
- Past 30 minutes the densities move one step down, fully from 50 minutes, so a 40-minute video can get slightly fewer
  thumbnails than a 30-minute one.
- Frames keep the source shape and the grid is centered. Margins are equal on opposite sides.
- `calculateLayout` now uses `thumbnailCount` as the target for `.auto` (it was ignored), and
  `calculateThumbnailCount(... layoutType: .auto ...)` returns that target for the largest screen. It does not know the
  header height, so it can differ slightly from the generator's count.

## `.auto` timestamps

- Fast timestamps (the default): at most one thumbnail per second of video (it was about two).
- `useAccurateTimestamps`: no per-second limit, and every label shows tenths (`HH:MM:SS.t`).

## Existing files

File names are unchanged (`auto-<W>x<H>[@<scale>x]`), so with `overwrite == false` and a file name template without the
date, existing `.auto` mosaics are kept as they are. Set `overwrite` to regenerate them.

## For Tessera

- No code change is needed. Snapshot tests of `.auto` mosaics will differ.
- Help text that says the density sets the `.auto` frame size should say it sets the thumbnail count.
