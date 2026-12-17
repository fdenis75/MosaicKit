# Migrating to MosaicKit 2.5.2

Additive, no API break and no behavior change unless you call the new method. Saved configurations keep decoding;
`configId` / `configurationHash` do not move (the pin is not persisted).

## Pin a batch you generate video by video (I-84)

`generateMosaicsforbatch`, `generateMosaicsForFiles` and the preview batch methods fix the run date and the order of the
batch once. A client that calls `MosaicGeneratorCoordinator.generateMosaic(for:config:progressHandler:)` (or
`PreviewVideoGenerator.generate`) per video, for per-file cancellation or live concurrency control, did not get that: every
file had `{index}` = 001 and its own start time for `{date}`, `{date:FORMAT}`, `{time}`, `{year}`, `{month}`, `{day}` and the
default names' timestamp, in the folder, file and animation templates.

```swift
let pinned = config.pinnedForBatch(videos, runDate: Date())   // or pinnedForBatch(sources: urls, runDate:)
for video in videos {
  _ = try await coordinator.generateMosaic(for: video, config: pinned) { _ in }
}
```

- `MosaicConfiguration` and `PreviewConfiguration` both get `pinnedForBatch(_ videos: [VideoInput], runDate: Date = Date())`
  and `pinnedForBatch(sources: [URL], runDate: Date = Date())`.
- With the pinned configuration, names equal what `planOutputs(for: videos, runDate:)` reports for the same list and date.
- A video that is not in the list ranks 1.
- The batch entry points and `planOutputs(for:)` keep a pinned date and order instead of replacing them with their own
  list (before, `withBatch` always overwrote the order; an unpinned configuration behaves as before).
- Pin once per batch, generate every video with the same pinned copy. Pinning is not persisted and is not part of `configId`.
