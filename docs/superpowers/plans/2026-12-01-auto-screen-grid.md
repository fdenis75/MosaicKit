# Screen-sized `auto` Layout (I-50) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `LayoutType.auto` produces an image of the screen's exact pixel size, filled with a letterboxed grid of readable frames.

**Architecture:** A pure planner chooses rows and columns and hands them to the existing fixed-aspect planner, with the screen's own ratio as the canvas ratio. The screen is resolved once per attempt and pinned on an internal `MosaicConfiguration` property, so layout, header and file name agree.

**Tech Stack:** Swift 6.2, Swift Testing, Metal pipeline (unchanged).

**Spec:** `docs/superpowers/specs/2026-12-01-auto-screen-grid-design.md`

## Global Constraints

- Worktree `~/Dev/00-Worktrees/MosaicKit-auto`, branch `feat/auto-screen-grid`; cite `I-50` in commits and the PR.
- No new public API, `LayoutType` case, `Codable` key or dependency. Explicit access control; no force unwraps in production code.
- Tests must compile on iOS; no hard-coded media paths.
- Base frame width `200` pt; minimum = `200 / √density.factor × scale` pixels.
- Screen: most pixels, full frame (not `visibleFrame`). No screen: configured width in the configured aspect, scale 1.
- Grid limits: 50 per axis, 1000 cells, frame short side ≥ 40 px.
- `.auto` ignores `width` and `layout.aspectRatio`; frames are sampled uniformly.
- Layout token: `auto-<pixelWidth>x<pixelHeight>`. Every other token is byte-for-byte unchanged.
- Version 2.0.4.

## Review Focus

1. Short video (5 s at 30 fps, budget 135 < 144 cells): larger cells, no error. Test in Task 1.
2. Portrait source on a landscape screen, wide source on a portrait screen: frames keep their aspect and the canvas is exact. Test in Task 1.
3. Second run with `overwrite = false`: returns the same file; another screen size gives another name. Test in Task 2.
4. `forIphone: true` with `.auto`: still the iPhone layout, untouched. Test in Task 2.
5. No header and no ColorDNA, or header plus a tall ColorDNA strip: final height still equals the screen's. Test in Task 2.

---

### Task 1: Screen lookup and pure planner

**Files:**
- Create: `Sources/Processing/AutoScreen.swift`
- Create (replacing the spike file): `Sources/Processing/LayoutProcessor+Auto.swift`
- Modify: `Sources/Processing/LayoutProcessor+FixedGrid.swift` (the `canvasAspect:` entry), `Sources/Processing/LayoutProcessor.swift` (`getLargestScreen`, `case .auto`), `Sources/Processing/LayoutProcessor+Grids.swift` (delete `calculateAutoLayout`)
- Test: create `Tests/MosaicKitTests/AutoLayoutTests.swift`; modify `LayoutCoherenceTests.swift` (drop `.auto` from `layouts`, delete `autoScreenShape`), `LayoutProcessorTests.swift` (delete `autoLayoutOnIPhoneScreen`)

**Interfaces (produces):**
```swift
struct AutoScreen: Sendable, Equatable, Hashable {
    let pixelWidth: Int
    let pixelHeight: Int
    let scale: CGFloat
    /// The connected screen with the most pixels, or nil without one.
    static func largest() -> AutoScreen?
    /// `largest()`, else `width` in `aspectRatio` at scale 1.
    static func resolve(width: Int, aspectRatio: AspectRatio) -> AutoScreen
}

extension LayoutProcessor {
    static let autoBaseFrameWidth: Double   // 200
    func planAutoGrid(screen: AutoScreen, sourceAspect: CGFloat, density: DensityConfig,
                      spacing: CGFloat, overlayHeight: Int, maximumCells: Int? = nil) -> FixedGridPlan
}
```

- [ ] **Step 1: Discard the spike**

Run: `git checkout -- Sources && rm Sources/Processing/LayoutProcessor+Auto.swift Tests/MosaicKitTests/ZZAutoSampleSpike.swift && git status --short`
Expected: no output.

- [ ] **Step 2: Write the failing tests**

```swift
import CoreGraphics
import Testing
@testable import MosaicKit

@Suite("Auto layout (I-50)")
struct AutoLayoutTests {
    static let fiveK = AutoScreen(pixelWidth: 5120, pixelHeight: 2880, scale: 2)
    static let phone = AutoScreen(pixelWidth: 1179, pixelHeight: 2556, scale: 3)
    static let fullHD = AutoScreen(pixelWidth: 1920, pixelHeight: 1080, scale: 1)

    private func plan(_ screen: AutoScreen, source: CGFloat = 16.0 / 9.0, density: DensityConfig = .m,
                      overlay: Int = 120, maximumCells: Int? = nil) throws -> MosaicLayout {
        let result = LayoutProcessor().planAutoGrid(
            screen: screen, sourceAspect: source, density: density, spacing: 4,
            overlayHeight: overlay, maximumCells: maximumCells)
        guard case .layout(let layout, let width, _) = result else {
            Issue.record("infeasible: \(result)"); throw CancellationError()
        }
        #expect(width == screen.pixelWidth)
        #expect(Int(layout.mosaicSize.height) + overlay == screen.pixelHeight)
        return layout
    }

    @Test("Frames reach the minimum width, and one more row or column would break it",
          arguments: [fiveK, phone, fullHD], [16.0 / 9.0, 9.0 / 16.0, 4.0 / 3.0, 21.0 / 9.0] as [CGFloat])
    func maximalGrid(screen: AutoScreen, source: CGFloat) throws {
        let layout = try plan(screen, source: source)
        let minimum = 200 * screen.scale
        let frame = layout.thumbnailSize
        // A screen narrower than one minimum frame gets one column.
        if layout.cols > 1 { #expect(frame.width >= minimum.rounded(.down)) }
        #expect(abs(frame.width / frame.height - source) / source < 0.01)
        let nextSlotWidth = (screen.pixelWidth - layout.cols * 4) / (layout.cols + 1)
        #expect(CGFloat(nextSlotWidth) < minimum)
        let areaHeight = screen.pixelHeight - 120
        let nextSlotHeight = (areaHeight - layout.rows * 4) / (layout.rows + 1)
        #expect(CGFloat(nextSlotHeight) < (minimum / source).rounded(.up))
        #expect(layout.positions.count == layout.rows * layout.cols)
    }

    @Test("Denser settings never give fewer frames")
    func densityOrdersCounts() throws {
        let counts = try [DensityConfig.xxl, .xl, .l, .m, .s, .xs, .xxs].map {
            try plan(Self.fiveK, density: $0).thumbCount
        }
        #expect(counts == counts.sorted())
        #expect(counts.first != counts.last)
    }

    @Test("A frame budget enlarges the cells instead of failing")
    func frameBudget() throws {
        #expect(try plan(Self.fiveK, maximumCells: 135).thumbCount <= 135)
        #expect(try plan(Self.fiveK, maximumCells: 1).thumbCount == 1)
    }

    @Test("Without a screen the canvas is the configured width and aspect")
    func fallback() {
        let screen = AutoScreen.fallback(width: 1920, aspectRatio: .widescreen)
        #expect(screen == AutoScreen(pixelWidth: 1920, pixelHeight: 1080, scale: 1))
    }
}
```

`resolve` is `largest() ?? fallback(width:aspectRatio:)`; add `static func fallback(width: Int, aspectRatio: AspectRatio) -> AutoScreen`, using `LayoutProcessor.fixedGridCanvasWidth` for the width.

- [ ] **Step 3: Run** `swift test --filter AutoLayoutTests`. Expected: build failure, `cannot find 'AutoScreen'`.

- [ ] **Step 4: Implement**

- `largest()`: AppKit `NSScreen.screens` mapped to `frame.size × backingScaleFactor`, max by pixel area. UIKit `UIScreen.main.bounds.size × scale`. This replaces `getLargestScreen()`.
- `planAutoGrid`, with `g = 4` (`fixedGridGutter`) and `inset = max(0, Int(spacing.rounded()) − g)`:
  - `minimum = max(200 / √factor × scale, 40 × max(1, sourceAspect))`
  - `columns = clamp((W + g) / (⌈minimum⌉ + inset + g), 1...50)`
  - `rows = clamp((H − overlay + g) / (⌈minimum / sourceAspect⌉ + inset + g), 1...min(50, 1000 / columns))`
  - while `rows × columns > maximumCells` (and more than 1 cell): multiply `minimum` by 1.1 and recompute.
  - Plan with `GridSpecification(rows:columns:fit: .letterbox, aspectTolerance: 0, minimumFill: 0)` and `canvasAspect: W / H`.
- `planFixedGrid`: keep the public signature; it forwards to an internal overload with `canvasAspect: Double?` that replaces `mosaicAspectRatio.ratio` in the fixed-aspect branch.
- `calculateLayout`, `case .auto`: plan with `AutoScreen.resolve(width: mosaicWidth, aspectRatio: mosaicAspectRatio)`, the passed `density`, `spacing` and `overlayHeight`; `thumbnailCount` is ignored; infeasible returns the empty layout. `.auto` stays uncached.
- Update the doc comments of `calculateLayout` (`overlayHeight` and `density` now apply to `.auto`) and `calculateThumbnailCount` (its value is ignored for `.auto`).

- [ ] **Step 5: Run** `swift test --filter 'AutoLayoutTests|LayoutCoherenceTests|LayoutProcessorTests'`. Expected: PASS.

- [ ] **Step 6: Commit** `feat: plan auto as a screen-sized letterboxed grid (I-50)`

### Task 2: Generator, header, sampling and file name

**Files:**
- Modify: `Sources/Models/MosaicConfiguration.swift` (`layoutToken`, new internal property), `Sources/Processing/MetalMosaicGenerator.swift` (`generateUnmetered`, `generateMosaicImageUnmetered`, `makeLayout`, `fixedGridOverlayHeight`, `samplingPolicy`, `prepareMetadataHeader`), `Sources/Processing/MosaicGeneratorCoordinator.swift` (`initialConcurrencyLimit`)
- Test: `Tests/MosaicKitTests/AutoLayoutTests.swift`

**Interfaces:**
- Consumes: `AutoScreen`, `planAutoGrid` from Task 1.
- Produces: `var pinnedScreen: AutoScreen?` on `MosaicConfiguration` (internal, default `nil`, not in `CodingKeys`).

- [ ] **Step 1: Write the failing tests** (same suite)

```swift
private func config(screen: AutoScreen, density: DensityConfig = .xxl) -> MosaicConfiguration {
    var config = MosaicConfiguration(density: density, format: .jpeg,
                                     layout: LayoutConfiguration(layoutType: .auto))
    config.pinnedScreen = screen
    return config
}

@Test("The file name carries the screen size")
func token() {
    #expect(config(screen: Self.fullHD).configurationHash.hasSuffix("_auto-1920x1080"))
    #expect(config(screen: Self.fiveK).configurationHash.hasSuffix("_auto-5120x2880"))
}
```

Plus these end-to-end tests on `embeddedAsset/test_video.mp4` (load it as the other generator tests do), with `screen = fullHD` and a temporary output directory:

- `outputIsScreenSized`, arguments over `(includeMetadata, colorDNA.show, colorDNA.height)` = `(true, false, 24)`, `(false, false, 24)`, `(true, true, 80)`: `generateMosaicImage` returns an image of exactly 1920 × 1080.
- `secondRunReusesTheFile`: two `generate` calls with `overwrite = false` return the same URL, whose name contains `auto-1920x1080`.
- `forIphoneKeepsThePhoneLayout`: `generateMosaicImage(forIphone: true)` returns an image 1200 px wide.
- `autoSamplesUniformly`: `MetalMosaicGenerator.samplingPolicy(for: config) == .uniform`, and `.weighted` with `forIphone: true`.

- [ ] **Step 2: Run** `swift test --filter AutoLayoutTests`. Expected: build failure, no member `pinnedScreen`.

- [ ] **Step 3: Implement**

- `layoutToken`: for `.auto`, `auto-WxH` from `pinnedScreen ?? AutoScreen.resolve(width: width, aspectRatio: layout.aspectRatio)`.
- Both generation entry points: for `.auto`, copy the config and set `pinnedScreen` before the existence check and the task.
- `makeLayout`: when the effective type is `.auto`, compute the overlay height at `screen.pixelWidth` (give `fixedGridOverlayHeight` the canvas width), call `planAutoGrid` with `maximumCells: distinctFrameBudget(...)`, and return `(layout.thumbCount, layout)`. Report `.countingThumbnails` and `.computingLayout` as the other paths do. Infeasible throws `MosaicError.invalidConfiguration(issue.explanation)`.
- `samplingPolicy(for:forIphone:)` (default `false`): `.uniform` for `.fixedGrid`, and for `.auto` without `forIphone`. Pass `forIphone` from its three call sites.
- `prepareMetadataHeader`: `.auto` without `forIphone` sizes the header from `W/20`, like the fixed-aspect modes.
- `initialConcurrencyLimit`: for `.auto` use the screen's pixel width instead of `config.width`.

- [ ] **Step 4: Run** `swift test --filter AutoLayoutTests`. Expected: PASS.

- [ ] **Step 5: Run the full suite** `swift build --build-tests && swift test --skip-build`. Expected: all pass. A failure in a test that loops over `.auto` with another layout's assumptions is fixed by the test's expectation for `.auto`, not by weakening it for the others.

- [ ] **Step 6: Commit** `feat: generate screen-sized auto mosaics and name them by screen (I-50)`

### Task 3: Docs, checks and the real render

**Files:**
- Create: `MIGRATING-TO-2.0.4.md`
- Modify: `README.md` (Unreleased; `.auto` descriptions, including the stale text near line 253), `CLAUDE.md` and `AGENTS.md` (the `LayoutType` bullet), `Sources/MosaicKit.docc/Articles/LayoutAlgorithms.md`, `codebase-analysis-docs/CODEBASE_KNOWLEDGE.md` (add I-50, mark I-41's `.auto` behaviour superseded, F4, §5.2, §5.3, §6.1, §6.4)

- [ ] **Step 1: Write the docs.** The migration note must state: output is screen-sized; `width` and `aspectRatio` are ignored; density sets the minimum frame width (XXL 400, XL 283, L 231, M 200, S 141, XS 115, XXS 100 pt); file names change to `auto-WxH`, so old `auto` outputs are regenerated; frame counts change, animations included; sampling is uniform; `calculateThumbnailCount` is ignored for `.auto`.
- [ ] **Step 2: Run** `python3 codebase-analysis-docs/assets/doc_check.py`. Expected: no errors; re-verify any changed anchor before updating its hash.
- [ ] **Step 3: Check iOS** with the `ios-compat-checker` agent, and the diff with `rules-card-reviewer`.
- [ ] **Step 4: Render** `/Users/francois/Dev/testvids/concat_output.mp4` with `.auto` / `.m` through a temporary uncommitted test, copy it to `/Users/francois/Dev/testvids/auto-samples/auto-final.jpg`. Expected: 5120 × 2880, 12 × 12 grid. Delete the temporary test.
- [ ] **Step 5: Commit** `docs: describe the screen-sized auto layout (I-50)`, then delete the worktree's `.build`.

Push, PR, tag and the Tessera bump are not part of this plan; they wait for the maintainer.
