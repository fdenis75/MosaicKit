# Migrating to MosaicKit 2.0.8

## New: `AspectRatio.standardVertical` (3:4)

- Stored value `"3:4"`; written `3-4` in output names. Included in `AspectRatio.allCases` (last).
- A client with an exhaustive `switch` over `AspectRatio` must add the case.
- An older MosaicKit cannot decode a configuration that stores `"3:4"`.

## Behavior change

After layout, the generator relabels the configuration with the preset nearest to the finished mosaic's shape
(`AspectRatio.findNearest`). Shapes between about 0.66 and 0.87 (width / height) now give 3:4 instead of 9:16 or 1:1.
This can change header sizing for those mosaics.

## For Tessera

`GenerationDraft.aspectRatios` uses `AspectRatio.allCases`, so the picker shows 3:4 after the bump. Add it to
`RequestAspect`, `IntentAspectRatio` and `KeywordInterpreter` if intents and natural-language requests should offer it.
