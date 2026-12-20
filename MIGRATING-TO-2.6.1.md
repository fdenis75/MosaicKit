# Migrating to MosaicKit 2.6.1

No API break. **Behavior change** in the size of the metadata header; saved configurations keep decoding and
`configId` / `configurationHash` do not move.

## Header sizing with few thumbnails and on vertical outputs

A very short video at the minimum number of thumbnails (4), or any mosaic with few, large cells, got a wrongly sized
header, mostly on vertical (9:16) outputs and sources: the text was far too big and the header a third of the canvas high
(a 9:16 mosaic at 2,000 px wide got a header of about 1,070 px with 250 pt text). An auto header on a vertical output was the
opposite: a thin strip (about 4 % of the canvas height) with small text.

- The density-based minimum height is now measured against `min(cell height, width / 20)` for every layout. Before, only
  the fixed-aspect modes (auto, custom, fixed grid with fit other than adapt canvas) capped the reference; classic and
  dynamic layouts used the whole cell, which is huge with few thumbnails.
- When the header is raised to that minimum, its text grows to fill it but never past 1.5 times the width-based size.
- An auto header on a vertical output keeps at least 4 % of the canvas height (`width / aspect ratio`).
  `.fixed(Int)` heights are untouched.
- `metadataHeaderHeight(...)` and `makeMetadataHeader` use the same rules, so the fixed-aspect grid planner still subtracts
  exactly the header that is drawn.

Results change for classic and dynamic layouts at low thumbnail counts (shorter header, smaller text) and for vertical
outputs (a header that is proportionate to the canvas). Landscape mosaics with many thumbnails are unchanged: their cells
were already smaller than `width / 20`.
