# `LayoutType.auto`: a screen-sized, readable grid (I-50)

## Intent

The 2.0.1 behaviour of `.auto` (screen shape only; width and count from the settings, I-41) was
approved by mistake. `.auto` is meant to be a fire-and-forget mode: an image exactly the size of
the screen, filled with as many readable frames as fit.

## Goals

- The output (header and ColorDNA strip included) is exactly the pixel size of the screen.
  One exception (added after review): a header that leaves no room for a frame makes the image
  taller than the screen.
- No frame is cropped or distorted: a fixed grid in `.letterbox` fit.
- The most columns and rows that keep every frame at least the minimum width.
- No setting has to be chosen.

## Non-goals and anti-goals

- No new public setting, `LayoutType` case or persisted value.
- Not a revert of the pre-2.0.1 code: it stretched cells away from the source aspect, reserved no
  header space and did not maximise the count.
- `.auto` must never fail a video that other layouts accept.

## Rules

- **Screen:** the one with the most pixels, full screen (menu bar and Dock included).
- **Minimum frame width:** `200 / √density.factor` points × the screen's scale. `.m` is 200 pt;
  a denser setting gives narrower frames and more of them.
- **Grid:** columns and rows are each the maximum that keeps the letterboxed frame at least that
  wide, within the fixed-grid limits (50 per axis, 1000 cells).
- **Ignored by `.auto`:** `width` and `layout.aspectRatio`.
- **No screen:** the canvas is the configured width in the configured aspect, at scale 1.
- **Short videos:** fewer, larger cells when there are not enough distinct frames.
- **File name:** the layout token is `auto-<pixelWidth>x<pixelHeight>`, plus `@<scale>x` when the
  scale is not 1 (added after review: the same pixels at another scale give another picture).
- **Sampling:** frames are spread uniformly in time, as in a fixed grid.
- **Release:** 2.0.4, with a migration note for Tessera.

## Approaches

1. **Inside `.auto`, on the fixed-grid planner (picked).** Rows and columns depend on the screen,
   the video's aspect and the header height, which only the generator knows together.
2. Callers configure `.fixedGrid` themselves: not fire-and-forget, and the canvas aspect is
   limited to the five `AspectRatio` presets.
3. Revert the pre-2.0.1 code: fails the goals above.

For the minimum width: a fixed width (a wrong guess needs a release), a new parameter (not
"auto" any more) and two `auto-*` layout names (two persisted names for two steps) were rejected
in favour of reusing density.

## Decided from samples

200 pt, chosen over 120 and 160 from renders of a real video on a 5120×2880 screen.

## Left to the builder

Names of internal types, where the screen lookup lives, and how the frame budget shrinks the grid.
