# Migrating to MosaicKit 2.0.4

No API is removed or added. `LayoutType.auto` behaves differently (I-50).

## `.auto` fills the screen

- The mosaic is exactly the pixel size of the screen with the most pixels (full screen, menu bar and
  Dock included), header and ColorDNA strip included.
- It is a letterboxed grid: no frame is cropped or distorted.
- It has as many columns and rows as fit while each frame stays at least the minimum width:

| Density | XXL | XL | L | M (default) | S | XS | XXS |
|---|---|---|---|---|---|---|---|
| Minimum frame width (points) | 400 | 283 | 231 | 200 | 141 | 115 | 100 |

- `width` and `layout.aspectRatio` are ignored, except without a screen: then the canvas is the
  configured width in the configured aspect, at scale 1.
- Frames are spread uniformly in time, as in `.fixedGrid`.
- A video without enough distinct frames gets fewer, larger frames. With
  `useAccurateTimestamps` off, that means at most one frame per half second.
- A header too tall for the screen makes the image taller than the screen.
- On a phone held upright, `.m` gives a single column (about 7 frames for 16:9 video).
- On iOS the screen size follows the interface orientation, so portrait and landscape give
  different mosaics and names.
- Frame counts change, usually upwards (144 on a 5120 × 2880 screen at `.m` for 16:9 video).
  Animations (`gifMode`) use the same count, so they are longer and larger.

## Output names change

The layout part of `configurationHash` and `{layout}` is now `auto-<width>x<height>`, the screen's
pixel size, plus `@<scale>x` when the scale isn't 1, for example `5120_M_16-9_auto-5120x2880@2x`. The leading width and aspect are still the
configured values. Existing `.auto` mosaics are not recognised as existing output and are generated
again. Other layouts keep their names.

## `calculateLayout` and `calculateThumbnailCount`

For `.auto`, `calculateLayout` ignores `thumbnailCount`: read `thumbCount` from the result. The value
of `calculateThumbnailCount` is meaningless for `.auto`. Pass the header and strip height as
`overlayHeight`.

## For Tessera

- Hide or disable the width and aspect-ratio controls when the layout is `auto`.
- Label density as frame size for `auto` (denser means smaller frames).
- Don't predict the frame count from `calculateThumbnailCount` for `auto`.
