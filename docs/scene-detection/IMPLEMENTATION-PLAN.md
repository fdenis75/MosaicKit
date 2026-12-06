# Implementation plan: scene-aware mosaics and previews

Effort: S <= 2 days, M 3 to 7 days, L 2 to 3 weeks [A]. Rationale and decisions: [REPORT.md](REPORT.md). Types: [SPEC-SceneAnalysis.md](SPEC-SceneAnalysis.md).
Both Tessera build workflows are disabled, so every gate below is local.

## Rollout order

MosaicKit 2.1.0 (P1 + P2) -> `mosaickit-bump` -> CLI (P3) -> macOS direct app, Experimental (P4) -> Mac App Store, classical only -> iOS (P5).

## Phases

| Phase | Work | Effort | Exit criteria |
|---|---|---|---|
| **P0 Spikes** | S1 to S7 in REPORT.md section 7. Needs the footage corpus from the owner | M | S4 passes; one detector meets S1/S2; otherwise ship P1 alone |
| **P1 MosaicKit core** (no detector dependency) | Types, `ShotPlanner`, `SceneAnalyzer` and cache; config, validation, naming; mosaic adapter (divider, badge, header) and preview adapter (shot pill, `PreviewSceneMarker`, audio ramps); status and error cases; delete experiment code (`SceneSampling.swift`, `SceneBorder.swift`, MLX dependency, macOS 27 pin); tests A1 to A11, P1 to P13, bins test; DocC, README, knowledge base (F3, F8, section 3.14, section 4.1 rules, section 5.2, new `I-n` rows), `doc_check.py`; `MIGRATING-TO-2.1.0.md` | L | `swift test` green; scenes off byte-identical to 2.0.11 outputs; benchmark (⚡) shows no regression with scenes off; iOS Simulator build |
| **P2a Classical detector** | `ClassicalSceneDetector` in core (hard cuts only), progress and cancel | M | S1/S2 gate for cuts; cancel <= 2 s |
| **P2b Core ML product** | `MosaicKitScenes` (WebP pattern), pinned Core ML port (vendored or forked) with a progress hook, model directory resolution (`MPGEN_SCENE_MODEL`, default dir) | M | S5; model tests skip unless `MOSAICKIT_SCENE_MODEL` is set |
| **P3 MPGenCore + CLI** | `--scenes off\|auto\|require`; `scenes analyse\|list\|clear-cache`; JSON progress; shared cache directory; "auto" = catch typed error, rerun with scenes off; bundling the model resources next to the binary (S) | M | CLI builds with `swift build`; `install.sh` unchanged |
| **P4 macOS app** | `GenerationDraft` fields (`decodeIfPresent`; start from a clean branch, the file has uncommitted user edits); analysis-phase state machine in `docs/state-machines.md` (no Bool flags); Recipe Advanced toggle; Library "Analyse scenes" with a scene-count chip; provenance line; Settings model install; confirm sheet over the cost threshold; `localizer` agent; `design-token-reviewer` | L | `tessera-build-check`; manual run on a batch; pause/resume snapshots decode |
| **P5 iOS** | Classical in the foreground; background grant check; model foreground-only | M | Simulator plus device check |
| **P6 Polish** | Scene edits (split/merge), similarity merge, header timeline strip, `.uneven` sizing, `.byShot` layout, CSV/JSON export | M each | per item |

## Per-phase checklist (MosaicKit rules)

- Update the knowledge base in the same change (CLAUDE.md section 6.3) and run `python3 codebase-analysis-docs/assets/doc_check.py`.
- Cancellation through tracked tasks; report `.cancelled`, never an error (rule #5).
- Long work off the main actor (rule #7); validation in `ConfigurationValidation.swift` (rule #8).
- Behaviour changes to outputs need a changelog and naming note; scenes off must not change any name.
- Versioning: new status/error cases break exhaustive switches, so 2.1.0 with a migration note.

## Tessera specifics

- State: new explicit machines for model state, analysis phase and per-file state; fold the run stage into `RunPhase`.
- Analysis is serialised and GPU-exclusive; cover a whole batch or queue before any generation, with dedupe across jobs.
- Honest fallbacks: every fallback to even sampling is typed and shown.
- Pause snapshots: new fields must `decodeIfPresent` so old snapshots still load.
- Background: no background GPU on iPhone; the model uses the GPU for scaling, so iOS stays foreground.

## Test plan

| Layer | Tests |
|---|---|
| Planner (pure) | allocation, bins, cap, minimums, one-shot identity; generated ffmpeg fixtures (no private videos), see the two test matrices |
| Cache | fingerprint stability across moves, key sensitivity, corrupt file, schema bump, eviction |
| Config | pinned-payload Codable round trips, validation, naming and hash with scenes off/on |
| Adapters | mosaic cells and markers per layout; preview extracts, pill, marker list, resumable-export eligibility |
| Detectors | model tests gated by env var; classical on fixtures; cancel latency; typed errors |
| Tessera | `swift test` in MPGenCore, then `tessera-build-check`; manual macOS batch; snapshot decode |

## First three steps

1. S4: in a throwaway copy of the worktree restore the platforms, remove MLX and the experiment files, build core for macOS
   and the iOS Simulator, run `swift test`.
2. Build the pure planner with its tests (no detector or media needed); can start before S1/S2.
3. Get the footage corpus, run S1/S2/S5, and fork the Core ML package to add progress.
