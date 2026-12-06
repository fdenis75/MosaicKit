# Experiment: scene-aware sampling (OmniShotCutMLX)

> **Superseded.** The experiment code (`SceneSampling`, `SceneBorder`, the OmniShotCutMLX dependency and the macOS 27 pin) was removed on `feature/scene-aware-2.1`. Kept as a record of what was tried; the design is in `docs/scene-detection/REPORT.md`.

> The study in `docs/scene-detection/` supersedes the "What a real feature needs" section: use Core ML, not MLX, and revert the macOS 27 platform pin.


Branch `experiment/scene-detection`. A throwaway proof of concept, **not mergeable as is**. It skips the
repo's usual process on purpose (knowledge base, issue register, benchmark, migration note, iOS check).

## What it does

[OmniShotCutMLX](https://github.com/starkdmi/OmniShotCutMLX) (0.2.0, MLX, 106 MB fp16 weights fetched
from Hugging Face on first use) splits a local video into shots and transitions. Only shots are used.

- **Mosaics:** the thumbnail count is `rate × minutes of shots`, clamped to 4…800, then given to the
  layout. The layout may change it (`.custom` gave 4 for a request of 6; `.fixedGrid` keeps rows ×
  columns). The cells actually laid out are shared between the shots by duration (largest remainder)
  and placed at the middle of equal slices of each shot.
- **Previews:** same count and allocation. One extract per sample, centered on it, never crossing the
  shot's boundaries. Extract duration and playback speed come from the new count
  (`calculateExtractParameters(forVideoDuration:count:)`).
- **Mosaic borders:** each thumbnail gets a colored border by shot (red, blue, green, yellow, magenta,
  cyan, orange, purple, repeating). Colors are numbered over the shots that got a thumbnail.
- **Rates, per minute of shot:** XXL 0.5, XL 1, L 1.5, M 2, S 2.5, XS 3, XXS 4. The ends come from the
  request; the middle values are a guess.
- **Off switch:** `MOSAICKIT_NO_SCENES=1`. Detection runs on by default, for local files read by
  AVFoundation only. Remote and ffmpeg sources, and any detection error, fall back to the old sampling.
- A `[scenes] …` line goes to stderr on every run, for the experiment only.

Files: `Sources/Processing/SceneSampling.swift` (detection, rates, allocation),
`SceneBorder.swift`, `FrameSamplingPolicy.explicit` in `ThumbnailProcessor`, the hooks in
`MetalMosaicGenerator.planMosaic` / `makeLayout` and `PreviewVideoGenerator.previewSource`.
Test: `SceneSamplingTests` (allocation only; nothing launches MLX).

Tried on the 87 s fixture (2 shots) and one 66 MB drone clip (1 shot): MLX ran, counts and borders were
as expected. Not tried: many-shot films, long or 4K files (detection time), concurrent batches.

## Using it from Tessera-CLI

`Package.swift` is now `.macOS("27.0")` only. MPGen2 branch `experiment/scene-detection` (worktree
`~/Dev/00-Worktrees/mpgen2-scene-experiment`) points `MPGen` and `MPGenCore` at MosaicKit by absolute
path. Build with `xcodebuild -scheme mpgen -configuration Release -destination 'platform=macOS,arch=arm64'
-derivedDataPath build ENABLE_CODE_COVERAGE=NO build`. **`swift build` makes a binary that dies at the
first kernel** ("Failed to load the default metallib"): MLX's Metal library is only built by Xcode. So
`install.sh` and `bundle.sh` (both `swift build`) cannot ship this. The binary must stay beside
`mlx-swift_Cmlx.bundle`, `MosaicKit_MosaicKit.bundle` and the other `.bundle`s.

## What a real feature needs

1. **Packaging.** Don't make core depend on MLX. Follow the `MosaicKitWebP` pattern: a `MosaicKitScenes`
   product that depends on OmniShotCutMLX and registers a `SceneDetector` protocol with core
   (`MosaicKitScenes.register()`). Core keeps iOS, macCatalyst and macOS 26 support and its build
   times; only clients that opt in compile MLX. Pin OmniShotCutMLX by tag (0.2.0; its mlx-swift range
   is `0.30.3..<0.33.0`) and check it against Tessera's other dependencies.
2. **Build and CI.** Decide how SwiftPM-only consumers get the metallib: document "build with Xcode",
   or ship a precompiled library. `swift test` can't run the detector, so test it with `xcodebuild test`
   in CI (a macOS 27 runner) and keep the pure allocation tests in the normal suite. Tessera's CLI
   packaging (`bundle.sh`, `install.sh`, the app's "Bundle tessera-cli" phase) must move to xcodebuild
   and copy the extra bundles. macOS-only: guard with `#if os(macOS)` or leave it to the product.
3. **Configuration.** Opt-in, default off: `sceneDetection` on `MosaicConfiguration` and
   `PreviewConfiguration` (`decodeIfPresent` + default; validate; not silently on), plus a switch for
   the borders and for the rates (a table or a per-minute value, not a density-name `switch`). Add it
   to `configurationHash` and the output name, since the output changes (📁 naming → changelog). Decide
   whether the rates replace `DensityConfig` or sit beside it, and what happens at the 4…800 clamp.
4. **Behavior to settle.** A minimum of one thumbnail per shot, or the current proportional share (the
   current one leaves very short shots empty). How `.fixedGrid`, `.auto` and `.uneven` use the count.
   Whether the border is drawn on the thumbnail, as here, or by the renderer with the layout's
   spacing and rounded corners. Animated export (GIF/HEICS/WebP) already reuses the mosaic times;
   decide whether it should. Shot-aware `validateDuration` for previews.
5. **Cost and robustness.** Detection decodes every frame at the source rate. Measure it on long and
   4K files and give it a progress status (`MosaicGenerationStatus` / `PreviewGenerationStatus`), real
   cancellation (the tracked-task rules) and a cache keyed by file identity so a mosaic and a preview
   of one video detect once. The shared detector actor serializes batches: limit or document it. The
   weights download needs network access and a place to live (Tessera's sandbox for the App Store
   build; offline use; a `OmniShotCut(directory:)` path for bundled weights). Errors should use the typed
   errors, not a silent fallback and a log line.
6. **Process.** Benchmark (⚡: this adds detection time to every run), a knowledge base entry
   (new feature, rules card, interaction matrix, an `I-n` issue for the fallbacks), DocC and README,
   a `MIGRATING-TO-<version>.md` note (and a minor version bump), tests for the config's Codable
   round trip against the pinned payloads, then the Tessera and CLI changes (flags, UI, `project.yml`).
7. **Licence.** OmniShotCut code and weights are MIT; check the weights' licence before shipping them.
