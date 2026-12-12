# Migrating to MosaicKit 2.3.0

`MosaicConfiguration` and `PreviewConfiguration` accept `ignoreFirstSeconds` and
`ignoreLastSeconds`. Both are whole, nonnegative seconds and default to zero,
including when decoding configurations saved by earlier versions.

```swift
let mosaic = MosaicConfiguration(ignoreFirstSeconds: 10, ignoreLastSeconds: 15)
let preview = PreviewConfiguration(ignoreFirstSeconds: 10, ignoreLastSeconds: 15)
```

The retained interval is used for mosaic and animation frame sampling, metadata
palette swatches, and preview clip selection. Scene-aware planning clips cached shots
to that interval and keeps timestamps on the original timeline. A retained window
shorter than five seconds cannot generate a mosaic or animation. Previews must still
have enough retained video for their configured extracts.

A nonzero exclusion adds a `trim-<first>-<last>` token to output names and the
mosaic configuration hash. Filename templates can place the token with `{trim}`.
Mosaic filename templates using `{hash}` already include it. Names and hashes
with both settings at zero retain their prior form.

Tessera can update its MosaicKit dependency to 2.3.0 after publication.
