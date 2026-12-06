# Scene / shot detector options for MosaicKit and Tessera

> **Superseded in part by [REPORT.md](REPORT.md) (2026-12-06):** the classical detector is not faster than the model (299 s on the 35 min 1440p file, 18 s on 87 s of 4K); its value is availability. On-Demand Resources is not a macOS mechanism [A].


Research note, 2026-12-06, branch `research/scene-detection`. Question: is OmniShotCutMLX the right detector for the
Mac App Store build, the direct-download app and CLI, iOS/iPadOS, and MosaicKit as a library (iOS + macOS 26)?

**Short answer: no. Use OmniShotCut through its Core ML port (`OmniShotCutCoreML`, fp16, Neural Engine), not MLX,
behind a `SceneDetector` protocol, in an opt-in `MosaicKitScenes` product. Keep a classical, dependency-free
detector in core as the default and as the fallback.** The "fast native first pass + model refinement" design does
not pay off on cost (see "Cost is decode-bound"), but it does pay off on availability and offline behaviour.

## What the experiment's dependency is

| | OmniShotCutMLX 0.2.0 | OmniShotCutCoreML 0.1.x (same author, same model) |
|---|---|---|
| Model | OmniShotCut v1.5 (52.8 M parameters), MIT code and weights | same checkpoint, converted |
| Runtime | MLX (`mlx-swift` 0.30.3..<0.33), GPU | Core ML, Neural Engine (fp16) or GPU (fp32), no dependencies |
| Platforms | package says macOS 14 / iOS 17, but MosaicKit's `Package.swift` pins macOS 27 only; MLX needs the Xcode-built metallib | macOS 14 / iOS 17 (model itself loads on macOS 13 / iOS 16), SwiftPM and Xcode both build it |
| Build | Needs `xcodebuild` (SwiftPM binaries die with "Failed to load the default metallib") | `swift build` works; its own Metal kernels are compiled at run time from source |
| Weights | 106 MB fp16 (67 MB 8-bit, 214/219 cuts) fetched from Hugging Face on first use (`Hub`, needs network and a writable cache) | 103-108 MB `.mlpackage`, loaded from a URL you choose, so it can be bundled or on-demand; compiled once into `Caches/` |
| Memory (author, M4) | 1.2-1.3 GB | 167 MB (+128 MB ANE program) |
| Memory (measured, M1 Pro) | 1.4-1.9 GB peak footprint (Debug build) | 176-234 MB peak footprint (fp16 ANE), 330-470 MB (fp32 GPU) |
| Speed per 100-frame window (author, M4) | 72 ms | 20 ms (ANE), 55 ms (fp32 GPU) |
| Transitive deps | mlx-swift, swift-transformers (Hub), Cmlx | none |

The `OmniShotCutCoreML` cache folder found on this Mac (`~/Library/Caches/OmniShotCutCoreML`) is that package's
compiled-model cache: one `.mlmodelc` per conversion (fp16 103 MB, fp32 198 MB). It was produced when the sibling
package was run on this machine; it is evidence that the Core ML build works here, nothing more.

## Candidates compared

Accuracy on cuts vs gradual transitions is from my synthetic test (below) for what I could run, and from the
projects' own documentation otherwise. "Measured" is marked; everything else is read or assumed.

| Candidate | Cuts | Dissolve / fade / wipe | iOS | MAS sandbox / offline | Licence | Maintenance risk | Determinism |
|---|---|---|---|---|---|---|---|
| **OmniShotCut Core ML fp16 (ANE)** | 7/7 on synthetic, frame-exact (measured) | 4/4 detected and typed (dissolve x2, fade, wipe), boundaries within 1-2 frames (measured) | iOS 17+ (README; not run on device by me); GPU kernels unusable in background | fine if weights are bundled (about 103 MB) or fetched with On-Demand Resources / Background Assets; no network at run time | MIT (code, weights; model script adapts DETR/VisTR, Apache-2.0) | One-person wrapper around a 2026 research model (arXiv 2604.24762); the wrapper is days old. Pinning a tag and vendoring a copy limits the risk | fp16 ANE can flip near-ties between chips; "exact mode" (fp32 verifier) reproduces the official output |
| OmniShotCut MLX | same output as Core ML on the synthetic clip (measured, Debug) | same | iOS 17 in the package, MosaicKit pins macOS 27 | needs HF download or `OmniShotCut(directory:)`; needs Xcode-built metallib | MIT | same, plus MLX version window, plus CLI packaging (`swift build` cannot ship it) | fp32 compute, matches PyTorch 218/219 (fp16 weights) |
| Native classical: low-res frame difference + luma histogram (my probe) | 3/3 hard cuts (measured); on the long file it agrees with the model on 60 of 65 boundaries | **misses all dissolves and the wipe** with consecutive-frame metrics; lagged diff fires near them but with false positives; fade-to-black gives a false cut | yes (AVFoundation, Accelerate/Metal) | no weights, no network | none (our code) | none | fully deterministic |
| ffmpeg `scene` score | 3/3 at threshold 0.2 (0.3 misses one), 59 of 65 agreement with the model at 0.2-0.3 (measured) | misses all gradual transitions | no (not on iOS or the MAS build) | direct build and CLI only; the repo already has the fallback plumbing | ffmpeg is LGPL/GPL by build, user-supplied binary | none | deterministic, but needs full software decode: 22.8 s for 87 s of 4K, 144 s CPU, 322 MB (measured) |
| Vision `VNGenerateImageFeaturePrintRequest` distance between samples | the three cuts and the wipe rank top-4 at 4 samples/s (measured), dissolves rank mid-table | weak without a tuned threshold | yes, iOS 13+ | system model, no download | system | Apple-owned, but the print revision can change between OS versions | deterministic per OS revision |
| Vision / AVFoundation / Core Image / Photos shot or scene APIs | none exist: headers and swiftinterfaces of the Xcode 27.2 SDK (macOS 27.2) contain no shot-boundary request. `VNGenerateOpticalFlowRequest` gives motion, not cuts | n/a | n/a | n/a | n/a | n/a | n/a |
| OS 27 `MediaIntelligence` (`VideoAnalyzer`, `KeyFrameAnalysisRequest`, `HighlightAnalysisRequest`) | **Not a shot detector.** Key frame returns one timestamp; highlights return quality-ranked time ranges (measured: 6.4 s for a 43 s 1080p clip, two ranges that do not follow the cuts) | n/a | iOS 27 / macOS 27 only | system | system | new API, may change | unknown |
| `VTHDRPerFrameMetadataGenerationSession` | a `sceneChange` *input* flag for HDR metadata, not a detector | n/a | | | | | |
| TransNet V2 | strong (F1: ClipShots 77.9, BBC 96.2, RAI 93.9 as reevaluated by the authors) | learns dissolves (it is a dilated 3D CNN trained on them) | No official Core ML; a third-party FP16 `.mlpackage` exists on Hugging Face (`starkdmi/TransNetV2`) that I did not verify | bundle the weights | MIT | original is TensorFlow/PyTorch, 2020, little activity; no Swift wrapper found | deterministic |
| AutoShot, PySceneDetect detectors | AutoShot: research code, not evaluated; PySceneDetect `ContentDetector` (HSV diff, default 27), `AdaptiveDetector`, `HistogramDetector` (YUV, 0.2), `HashDetector`, `ThresholdDetector` (fades only) are the classical family my native probe reimplements | Content/Adaptive: cuts only; Threshold: fades to black only | Python only | | BSD-3 (I could not confirm on the docs page; check the repo) | | |

## Measurements

Machine: MacBook Pro, Apple M1 Pro, macOS 27.2.1, Xcode 27.2. Sources: 13 drone clips (4K H.264 mostly, one HEVC,
one 1080p, one 1512p), one 60 s 1440p clip, one 6 min 720p vertical and one 35 min 1440p concatenation of clips.
Files are identified by position only; paths are not recorded. Numbers are single runs unless noted, thermals and
other load not controlled. Scripts: `docs/scene-detection/measurements/`.

### Cost is decode-bound

OmniShotCut Core ML, fp16, ANE, CLI built with `swift build -c release`, wall time including model load
(about 1 s when the ANE program is cached; the author reports 3.9-7.7 s for a first compile on an M4):

| Input | Duration | Wall | Realtime factor | CPU time | Peak footprint |
|---|---|---|---|---|---|
| 4K H.264, 13 files, 50-168 s | 50-168 s | 5.2-13.1 s (e.g. 87 s: 9.0 s; 168 s: 13.1 s) | 8-13x | 1.3-3.5 s | 176-234 MB |
| 1080p, 159 s | 159 s | 7.1 s | 22x | 1.9 s | 169 MB |
| 1440p, 60 s | 60 s | 4.1 s | 15x | 1.6 s | 191 MB |
| 720p, 357 s | 357 s | 8.6 s | 42x | 3.3 s | 97 MB |
| 1440p, 35 min (64,255 frames) | 2142 s | 61 s | 35x | 36 s | 226 MB |
| 4K, 87 s, **fp32 on GPU** | 87 s | 10.8 s | 8x | 4.6 s | 474 MB |
| 1440p, 35 min, fp32 on GPU | 2142 s | 59 s | 36x | 40 s | 465 MB |

Rule of thumb on this Mac: **about 0.03 s of wall time per second of 1440p video, 0.1 s per second of 4K**, with
a flat 100-230 MB. The model itself is cheap: the native-probe numbers below show decoding alone costs about as
much. One 4K file (a corrupt-looking file AVFoundation refuses with "media data could not be decoded", while
ffmpeg decodes it) failed; it fails for MosaicKit's AVFoundation path too.

Decode-only throughput of `AVAssetReader` on the 87 s 4K clip (`decode_bench.swift`): 186 fps full-size
biplanar YUV, 147 fps with VideoToolbox scaling to 160x90 (either BGRA or YUV), against about 290 fps overall for
OmniShotCutCoreML, whose own reader is better tuned than my probe. My native probe (decode to 160x90 BGRA plus
per-frame signals in unoptimised Swift) ran at 144 fps on that 4K clip (18.1 s) and 215 fps on the 35 min 1440p
file (299 s, 43 MB RSS). So **a "cheap native first pass" is not cheaper than the model**: both are limited by
decoding every frame, and the model adds only a few seconds. A first pass only saves time if it avoids the decode.

Avoiding the decode does not work either. `AVAssetImageGenerator` on the 87 s 4K clip at 2 samples/s took 19.2 s
with exact times and 10.4 s snapped to key frames (each request decodes a GOP), plus 13 ms per sample for
`VNGenerateImageFeaturePrintRequest`. Sequential decoding wins above roughly 0.1 sample/s. (The 1080p synthetic
clip at 4 samples/s: 16.9 s exact, 5.8 s snapped.) ffmpeg's scene filter with software decode on the same file: 22.8 s wall
but 145 s of CPU; on the 35 min file 166 s wall, 738 s CPU. `-hwaccel videotoolbox` did not run in my invocation
(not measured).

Comparison with MLX (Debug build, so speed is only indicative; both are decode-bound): 87 s 4K 8.5 s,
6 min 720p 9.3 s, footprint 1.41 GB and 1.89 GB, against 9.0 s / 8.6 s and 221 MB / 97 MB for Core ML. I did not build MLX in
Release.

### Accuracy

**Synthetic ground truth** (`make_synthetic.py`): 8 source clips, 6 s each, 1080p30, joined by 3 cuts, a 1 s dissolve,
a 1 s fade through black, a 0.5 s wipe and a 2 s dissolve (one-frame cross-fades stand in for cuts). Known boundaries:
6.0, 11.97, 16.9-17.9, 21.9-22.9, 27.9, 33.4-33.9, 37.4-39.4 s.

| Detector | Result |
|---|---|
| OmniShotCut Core ML fp16 (and MLX) | All 7: cuts at 6.000, 11.967, 27.933 labelled `Hard_Cut`; dissolve 16.967-17.933, fade 21.967-22.933, wipe 33.433-33.900, dissolve 37.433-39.400, labelled by type. Frame-exact. 1.3 s total. |
| Native consecutive-frame diff (mean abs RGB diff > 12, 160x90) | 3/3 cuts; 0/4 gradual; 4 false positives around the fade to black and the dissolves at 19.0 / 21.07 / 22.03 / 22.93. With a local-peak ratio filter: 3/3 cuts plus one false cut at 22.03. |
| Native luma histogram distance > 0.25 | 3/3 cuts, one false cut at 22.1 (fade through black), 0/4 gradual |
| ffmpeg `scene` > 0.2 | 3/3 cuts; at 0.3 only 2/3 (cut at 11.97 scores 0.28); 0/4 gradual |
| Feature-print distance, 4 samples/s | cuts and the wipe are the top 4 distances, along with the black fade; dissolves are not separable by threshold |

**Agreement on the 35 min concatenation** (no ground truth; the model says 65 boundaries, 5 of them labelled
`Padding`, which is the wrapper's documented quirk and probably not real cuts): ffmpeg scene 0.2-0.3 agrees on 59 of 65
(within 0.1 s) with no extra cuts; the native probe (mad > 10-30 or hist > 0.3) agrees on 60 of 65 and finds 0-6 extras.
So for hard-cut-only content a classical detector reproduces the model's cuts. The model's added value is
gradual transitions and typing; its cost is a 100 MB weight file and a lower-level dependency.

**Caveats.** The test set is aerial footage: no dissolves in real edited material, no sports or animation, no flashes,
screen recordings, or low-light noise. The synthetic transitions are ffmpeg `xfade` ones (the easy case). The
model flagged one 'Wipes' segment of 346 frames at the end of a single-take 4K clip and two segments in three other
single-take clips; I did not verify whether those are false positives. No iOS run, no ANE run on an A-series
chip, no thermal soak, no concurrency test.

## Constraints that decide it

* **iOS support.** MosaicKit supports iOS and macOS 26. MLX version is out for iOS in practice (macOS 27 pin in the
  experiment, Xcode-only metallib, 1.4-1.9 GB footprint, which jetsam will kill on iPhone). Core ML fp16 on the ANE at 170-230 MB is plausible on iOS.
  README: the frame scaler uses the GPU, which iOS forbids in the background (the call fails with `decodingFailed`), so
  scene detection would have to run foreground only. This clashes with the background preview runs MosaicKit/Tessera recently added.
* **macOS 26.** The Core ML package builds for macOS 14, so MosaicKit's deployment target can stay at 26. The experiment's `.macOS("27.0")` pin comes from
  something else in the branch (check; it is not required by OmniShotCutCoreML).
* **Mac App Store sandbox.** No network entitlement is needed if the weights are bundled (about 103 MB in the app, or an
  on-demand resource). The MLX route's first-use Hugging Face download needs `com.apple.security.network.client` and a container cache.
  `OmniShotCut(directory:)` avoids that for MLX too, but MLX still cannot be shipped by `swift build`.
* **CLI / direct download.** `install.sh` and `bundle.sh` use `swift build`; the Core ML package builds that way. The model can sit
  in `Contents/Resources` or `~/.swiftpm/bin` next to the CLI. No change to the packaging model beyond copying one directory.
* **Licence.** MIT for code and weights (checked on the GitHub page and the Hugging Face card; the HF card repeats it for the conversion). Include
  the licence texts; DETR/VisTR (Apache-2.0) is used in the conversion script, not in the shipped package.
* **Determinism.** fp16 ANE can differ from fp32 on a near-tie by chip generation. For mosaic timestamps this is a sub-second effect. Use `exact` mode only if
  the output hash must match across machines, at +31% time and two models in memory.
* **API ergonomics.** `segments(in:)` is async, throws `CancellationError` at the next frame, has no progress callback in the Core ML package
  (the MLX CLI prints progress; not in the library API I read), handles one video at a time per detector, and returns `start`/`end` seconds plus `kind` and `boundary`.
  MosaicKit would need to wrap it for progress (frames decoded / total, derivable from the track's frame count and the time reached).

## Recommendation

1. **Core (no dependency): `ClassicalSceneDetector`**, in MosaicKit, used when no model detector is registered. Decode sequentially with
   `AVAssetReader` to 160x90 biplanar, compute luma-histogram distance plus mean abs diff on the luma plane, adaptive threshold (ratio to a 1 s rolling
   median) and a minimum scene length of about 0.5 s. Finds hard cuts only, and reports `confidence`, so the caller knows it is
   `.cutsOnly`. Cost equals one decode pass (about 0.03-0.1 s per video second). This makes scene-aware sampling available on iOS, macOS 26, and
   the MAS build with no 100 MB payload. On cut-only material it agrees with the model on about 92% of the boundaries.
2. **Opt-in `MosaicKitScenes` product**, in the `MosaicKitWebP` pattern: depends on `OmniShotCutCoreML` (pinned tag, or a vendored fork given the wrapper's age), registers
   an `OmniShotCutDetector` (Core ML, fp16 ANE, fp32 GPU fallback when no ANE) with the protocol below. It adds dissolves, fades, wipes and transition typing.
   Weights are supplied by the host app through a `ModelProvider` closure (bundle URL or on-demand download), never fetched by the library.
3. **Not recommended:** OmniShotCutMLX (1.4-1.9 GB, Xcode-only metallib, no iOS path, 5x slower per window than Core ML on the author's M4), TransNet V2 (no maintained Core ML, no Swift wrapper,
   would mean owning a conversion), MediaIntelligence/Vision (no shot API), ffmpeg as a primary detector (not on iOS/MAS, 145 s of CPU for 87 s of 4K).
4. **Two-stage "fast pass then model" design:** only worth it if the first pass avoids decoding, and I measured that it does not (random access costs more than sequential decode above about 0.1 sample/s). What does work
   is **one decode pass feeding both**: a single `AVAssetReader` loop that computes the classical signals and, if a model detector is present, hands the same frames to the model. The model already ships its own reader,
   so the simple version is "model detector replaces the classical one when registered and the OS supports it, classical otherwise", and the result carries `kind` so the sampler can treat transitions as non-shot ranges.
5. **Cache by file identity** (path, size, mtime, track duration, detector id and version) so a mosaic and a preview of the same video detect once. Detection is the dominant added cost; put it in `MosaicGenerationStatus` as its own phase with progress.

## Risks

* The Core ML wrapper is brand new and single-author; the model is from a 2026 paper. Mitigation: pin by tag, vendor the converted weights hash, keep the classical fallback, make the protocol the stable surface.
* The model's `Padding` segments and my unverified false 'Wipes' on drone footage: filter transitions shorter than 2 frames, and treat `Padding` as "not a shot" only if validated on more material.
* ANE availability: iPhone and iPad targets all have an ANE, but Mac Intel does not; fall back to fp32 GPU (2x memory) or classical.
* iOS background execution: the frame scaler needs the GPU. Detection must be foreground-only on iOS, or the classical path must be used in the background.
* 103 MB added to the app binary or an on-demand download for the MAS build; consider palettised or 8-bit weights (the MLX 8-bit lost 5 of 219 cuts; the Core ML equivalent is untested).
* Corrupt or unusual files: AVFoundation can refuse files ffmpeg decodes; detection should degrade to time-based sampling with a typed error, not silently.
* HDR and 10-bit sources: the package says frames differ from the official ffmpeg reader for 10-bit and 4:2:2 input (8-16% of values), so accuracy is "close, not exact". Not tested on the HDR clips here.

## Suggested protocol

```swift
public struct SceneSegment: Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Codable { case shot, dissolve, fade, wipe, otherTransition, unknown }
    public var start: Double          // seconds, presentation time
    public var end: Double
    public var kind: Kind
    public var boundary: Boundary     // .hardCut, .transition, .jump, .start
    public var confidence: Float?     // nil when the detector has none
}

public struct SceneDetectionCapabilities: OptionSet, Sendable {
    public static let hardCuts, gradualTransitions, transitionTyping, deterministic: SceneDetectionCapabilities
}

public struct SceneDetectionProgress: Sendable {
    public var processedSeconds: Double
    public var totalSeconds: Double
}

public protocol SceneDetector: Sendable {
    /// Stable identifier plus version; part of the cache key and of `configurationHash`.
    var identifier: String { get }
    var capabilities: SceneDetectionCapabilities { get }
    /// True when the platform, weights and compute units are available (cheap, no I/O beyond file existence).
    func isAvailable() async -> Bool
    /// Segments cover [0, duration) in order without gaps. Throws `CancellationError` promptly.
    func detect(in asset: AVAsset,
                progress: (@Sendable (SceneDetectionProgress) -> Void)?) async throws -> [SceneSegment]
}

public enum SceneDetectorRegistry {
    public static func register(_ detector: any SceneDetector)   // MosaicKitScenes.register() calls this
    public static var preferred: any SceneDetector { get }       // model detector if registered and available, else classical
}
```

Detector errors use a typed `SceneDetectionError` (`.unsupportedSource`, `.weightsMissing`, `.decodingFailed`, `.cancelled`); the caller decides whether to fall
back, and logs which detector produced the segments.

## Open questions

* Behaviour on real edited material (films, sport, screen recordings): the test footage had no real dissolves. A 20-30 minute labelled sample would settle the classical-vs-model gap.
* Neural Engine run on an iPhone/iPad (peak memory, thermal, first-load compile time, behaviour on app suspension).
* Why the experiment branch pins macOS 27: if it comes from MLX only, the Core ML route restores macOS 26.
* Whether Tessera wants transition typing (it affects the per-shot border) or only cuts: if only cuts, item 1 alone may be enough and the model becomes a quality option.
* Release-build MLX numbers, and 8-bit / palettised Core ML weights.

## Measurement scripts

* `measurements/run_omnishotcut.sh` runs the OmniShotCutCoreML CLI on videos and prints time, RSS, peak footprint and segment counts, labelled by position.
* `measurements/make_synthetic.py` builds the synthetic ground-truth clip from 8 clips with ffmpeg `xfade`.
* `measurements/native_probe.swift`, `analyse_signals.py`, `decode_bench.swift`, `sparse_probe.swift`, `mediaintel_probe.swift` are the throwaway probes used above (they take paths as arguments).
