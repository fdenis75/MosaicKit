# Scene-Aware Sampling

Choose frames and extracts from the shots of a video instead of from even time slices.

## Overview

By default a mosaic takes its frames, and a preview its extracts, from evenly spread times. With scenes on, MosaicKit
analyses the video once into shots and spreads the same number of cells or extracts over them: one slot per shot while
there are no more shots than slots, the spare slots shared by the square root of each shot's duration, and at most
half of the slots in one shot when there are three shots or more. With more shots than slots, the slots are equal time
bins and the longest shot in each bin wins. Dissolves, fades and wipes are never sampled.

The count never changes. A video shorter than 5 seconds, a video with one shot, and a video with no cut give exactly the
output of scenes off.

```swift
var config = MosaicConfiguration.default
config.scenes = SceneOptions(mode: .on)
```

MosaicKit contains no detector. Register a ``SceneDetector`` in ``SceneDetectorRegistry`` before the first run; with
none registered, a run throws `sceneDetectionFailed(.noDetectorAvailable)` and does not fall back to legacy sampling.
Cancelling a run during detection reports a cancellation, not an error.

## Marking the shots

A mosaic draws a divider where the shot changes between neighbouring cells and a number badge on the first cell of each
shot (``SceneMarking``), and its header says `N shots (M shown)`. A preview shows `shot i/N` next to the timestamp pill
and ramps the audio for 30 ms at each join. ``PreviewVideoGenerator/generateReportingScenes(for:config:progressHandler:)``
returns a ``PreviewOutcome`` with the ``SceneReport`` and the ``PreviewSceneMarker`` list for the output timeline.

## Caching

``SceneAnalyzer`` keeps each analysis in a ``SceneAnalysisCache``, keyed by the content of the file (size, modification
time, duration and a hash of its first and last 64 KiB) and by the detector, never by its path. A moved or renamed file
is a hit; an edited one is a miss. ``DiskSceneCache`` stores one JSON file per analysis and trims itself at 200 MB or
365 days. Pass your own folder to keep scanned videos scanned: ``PreviewGeneratorCoordinator/init(concurrencyLimit:sceneCacheRoot:)``,
``PreviewVideoGenerator/init(sceneCache:)`` and ``MetalMosaicGenerator/init(layoutProcessor:sceneCacheRoot:)`` take it.

With ``SceneOptions/writeSidecar`` on, each output gets a `<name>.scenes.json` file with the report and the markers.
It is for reading without the video; it is never used to plan a run.


## Excluding the start and end

Set `ignoreFirstSeconds` and `ignoreLastSeconds` on the mosaic or preview configuration to
restrict sampling to the retained portion. Scene detection can still use the cached analysis of
the original video. Planning clips shots to the retained interval and reports source timestamps.
