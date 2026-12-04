# Migrating to MosaicKit 2.0.9

No public API is removed. `LayoutConfiguration.automaticSpacing` is added and is the new default
spacing (I-54). `.auto` (I-52), `.classic` and `.custom` (I-53) produce different mosaics.

## `.auto` thumbnail counts

- The count now depends on the video's duration, as for other layouts, with its own formula: a Medium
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

## `.classic`

- The count comes from the `.auto` formula, applied to a canvas of the configured width and aspect, so it
  depends on width, density and duration. It is at least 4.
- The grid is the one closest to both that count and the aspect. It can hold fewer thumbnails than the count,
  and it is not guaranteed to grow with width or duration.
- The timestamp rules of `.auto` apply: fast mode takes at most one frame per second, and accurate mode
  labels tenths.

## `.custom`

- The grids and counts are those of MosaicKit 1.19 again: small tiles, a centered band of large ones,
  small tiles. The 2.0.1 promises no longer hold here: more width, duration or density can give fewer
  thumbnails, and thumbnails can be under 50 px wide. A short video can repeat frames.
- The finished image, header and ColorDNA strip included, has exactly the configured aspect: the grid is
  scaled to fit, and what is left goes into the gaps and then into equal margins.
- The header is sized from `width / 20` rather than the thumbnail height, so large thumbnails no longer
  get an oversized header.

## Spacing

- The default of `LayoutConfiguration.spacing` is now `-1` (`LayoutConfiguration.automaticSpacing`).
  Other negative values are still rejected.
- Automatic, in `.auto`, `.classic` and `.custom`: gaps of 2 % of the frame width between columns and of
  its height between rows. `.auto` and `.custom` widen them up to 5 % to take up blank space.
- A value of 0 or more is now the actual gap in those three layouts. Before, values under 4 had no
  effect and values above 4 were added on top of the built-in gap.
- **Saved configurations store `4`** (the old default), so they keep 4 px gaps. Store `-1` to get automatic
  spacing.
- `.fixedGrid` and `.uneven` are unchanged, and treat `-1` as `4`.

## Existing files

File names and `configurationHash` are unchanged, so with `overwrite == false` and a file name template without the
date, existing mosaics are kept as they are. Set `overwrite` to regenerate them.

## For Tessera

- The code still compiles. Snapshot tests of `.auto`, `.classic` and `.custom` mosaics will differ.
- A spacing control needs an "Automatic" choice for `-1`, and should not show `-1` as a number.
- Move saved settings and templates from `4` to `-1` if users never chose 4 themselves. `mpgen --spacing`
  and its templates need the same.
- Help text that says the density sets the `.auto` frame size should say it sets the thumbnail count.
