# Spec: mesh-gradient movie-color background

Status: **approved and implemented** (2026-11-30).

## Intent

The background of a mosaic should represent the whole movie, not its opening, and look like a
mesh gradient (similar to SwiftUI `MeshGradient`).

## Goals

- A mesh gradient built from 5 dominant colors of the middle of the movie (25 % to 75 % of its
  duration).
- Very dark and very light tones are left out unless they dominate.
- Colors are used **as found**: no brightening, muting or saturation change.
- Header text stays readable on dark and light results.
- Same video and settings give the same image.

## Non-goals and anti-goals

- No new configuration option. `useMovieColorsForBg` now means the mesh.
- No change to the solid-color path (`useMovieColorsForBg == false`).
- No change to output names or `configurationHash`.
- A measurable throughput regression would be a failure.

## Approaches

- **A. Reuse the thumbnails, paint the background last (chosen).** No extra decoding or remote
  reads, and many middle frames contribute. Costs a change of compositing order and one more
  mosaic-sized texture.
- **B. Pre-pass of about 8 frames, background first.** Smaller rendering change, but extra seeks
  and range reads on every mosaic, and a thinner color sample.
- **SwiftUI `MeshGradient` rendering (rejected).** `ImageRenderer` is main-actor bound, which is
  bad for batch and command-line hosts.

## Design

**Which frames.** Tiles whose sampling time is within 25 % to 75 % of the duration, computed
from `calculateExtractionTimes`. If a small grid has none there, all tiles are used. Colors are
taken from the unlabeled, cropped frame, through the existing `collectColor` hook (native and
ffmpeg paths), downsampled to a few hundred pixels per frame.

**Which colors.** The pooled pixels are grouped by similarity in a perceptual space (Lab or
OKLab) with a fixed starting point, so results repeat. Each group has a color and a share.

- Groups darker than L\* 15 or lighter than L\* 90 are dropped, unless the dark ones (or the
  light ones) together cover more than half of the sampled pixels, or the tones in between cover
  less than 10 % (then everything is kept).
- The 5 groups with the largest share are kept. Gray is no longer excluded.
- With fewer than 5 distinct colors, the ones found are repeated. No hue is invented. If every
  group was dropped, they are all kept.

**Mesh.** A 3 × 3 grid of points. The largest color sits at a slightly off-center middle point;
the other four take the corners, ordered by hue so neighbors are close. Edge midpoints blend
their two corners. The mesh is interpolated in CIELAB into a 256 × 256 opaque image (no new Metal
kernel) and upscaled with the existing scaling kernel.

**Compositing.** With movie colors on, header and tiles are drawn on a transparent canvas. The
mesh is rendered at the end and the canvas is composited over it. ColorDNA and the watermark
follow, as today.

**Header text.** When `overlay.header.textColor` is `nil`, text is white or black according to
the brightness of the mesh behind the header (including the header's own tint). An explicit
color is kept. The header is therefore drawn after the colors are known; its height is already
computable beforehand.

**Public API.** `generateMosaicStream` keeps its signature. A caller of it has no frame times,
so all frames contribute.

**Failures.** If no color can be computed, the background is the existing dark gray.

**Dependency.** `DominantColors` returns colors without their share. This feature was its only
user, so it was removed.

## Checks

- Tests: frame window selection; dark and light exclusion, including the dominant case; fewer
  than 5 colors; determinism; opaque output; header text color on dark and light.
- ⚡ Benchmark before and after (A/B/A).
- Visual comparison on real videos by the maintainer.
- Docs: README "Unreleased" and DocC, knowledge base §2.3 and §4.5, migration note at release
  (behavior change). Existing mosaics keep their old background unless `overwrite` is on.

## Left to the implementer

Grouping algorithm details, mesh point offsets, interpolation curve, and the internal way the
header is deferred.
