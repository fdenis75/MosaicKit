# Scene detection study (MosaicKit + Tessera)

Branch `research/scene-detection`, from `experiment/scene-detection`. Research only: no source was changed.

**Summary.** Scene detection should change *where* mosaic cells and preview extracts come from, not how many there are.
One pure shot planner serves both, fed by one cached scene analysis. Use the Core ML port of OmniShotCut (not MLX) in an
opt-in product, with a classical hard-cut detector in core as the fallback. Detection is decode-bound and cheap enough
(about 0.03 to 0.1 s per video second) for a simple separate analysis step with a range-then-point ETA.

| Read | For |
|---|---|
| [REPORT.md](REPORT.md) | decisions, reconciled design, risks, what is measured |
| [IMPLEMENTATION-PLAN.md](IMPLEMENTATION-PLAN.md) | phases, gates, tests, rollout |
| [SPEC-SceneAnalysis.md](SPEC-SceneAnalysis.md) | types, config, cache, naming |
| [mosaic-design.md](mosaic-design.md), [mosaic-test-matrix.md](mosaic-test-matrix.md) | mosaic study |
| [preview-design.md](preview-design.md), [preview-test-matrix.md](preview-test-matrix.md) | preview study |
| [detector-options.md](detector-options.md), [measurements/](measurements/) | detector comparison and scripts |
| [tessera-integration.md](tessera-integration.md), [predictability.md](predictability.md) | app integration |

Where a sub-report disagrees with REPORT.md (MLX, macOS-only, packaging, agglomerative merge, borders by default, per-shot
minimums, cache keys, checkpoints), REPORT.md is current.
