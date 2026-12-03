# Migrating to MosaicKit 2.0.7

No API is removed or added. `LayoutType.auto` plans a different number of frames (I-51).

## `.auto` frame counts and sizes

- **Rows follow the real cell width.** The columns round down, so each cell is wider than the minimum frame width. The
  planner used the minimum to size the rows, so on a portrait screen the cells were taller than their frames and mostly
  blank. The rows now fit the real cells.
- **The base frame width comes from the screen.** It was a fixed 200 points. It is now the screen's shorter side in
  points divided by 5, clamped to 100...300. A phone no longer gets 2-5 frames, and a 5K display at XXS no longer gets
  about 289.
- **The minimum frame width is `base / √(density.factor / 2) × scale`.** The density factor is halved, so each density
  level asks for larger frames than in 2.0.4 to 2.0.6 at the same base.
- The file name is unchanged (`auto-<W>x<H>[@<scale>x]`), so an existing mosaic is not renamed. Its frame count and
  frame size differ from earlier versions.
- New internal helper `LayoutProcessor.autoBaseFrameWidth(shortSidePoints:)`. It is not public.

## For Tessera

- No code change is needed. Screenshots or snapshot tests of `.auto` mosaics will differ.
- If Tessera shows an expected frame count for `.auto`, read it from the generated layout, not from the old `200 / √density.factor`
  rule.
