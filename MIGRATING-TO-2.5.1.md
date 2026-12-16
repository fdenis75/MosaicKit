# Migrating to MosaicKit 2.5.1

One behavior change, no API break. Saved configurations keep decoding and `configId` / `configurationHash` do not move.

## iCloud and File Provider publication is opt-in (I-83)

MosaicKit 2.5.0 chose a publication strategy per destination, and published into **iCloud Drive and
`~/Library/CloudStorage` (File Provider) folders through `NSFileCoordinator`** by default. That path was built from the
platform documentation and has not been measured on a real iCloud volume (open question Q14 in the knowledge base), so
2.5.1 makes it opt-in.

| | 2.5.0 | 2.5.1 (default) | 2.5.1 with `coordinatedPublication = true` |
|---|---|---|---|
| Local volume | rename in place | same | same |
| Network share (SMB, NFS) | local temp, chunked copy, rename | same | same |
| iCloud Drive, `~/Library/CloudStorage` | encode outside the folder, publish inside `NSFileCoordinator` | **as in 2.4**: staged in the folder, then renamed | as 2.5.0 |

```swift
config.coordinatedPublication = true   // MosaicConfiguration and PreviewConfiguration; default false
```

- It applies to the mosaic, the animation, the three preview exports, the manifest and the scene sidecar. Thumbnail
  export has no configuration and always publishes locally.
- An iCloud folder is recognized by its path (`~/Library/Mobile Documents`, `~/Library/CloudStorage`) or by the volume
  reporting a ubiquitous item. Without the option such a folder is treated as a local one even if the volume says it
  is not local.
- The setting is read with `decodeIfPresent` and defaults to `false`; it is always encoded; it is not part of
  `configId`, so a `.skipIfUnchanged` library is not invalidated.
- If you shipped 2.5.0 and your users write to iCloud folders, nothing breaks by upgrading: those users go back to the
  2.4 publication. Set `coordinatedPublication = true` only after running the manual iCloud protocol of the knowledge
  base (§F12, "Manual test protocol: SMB and iCloud") on a real iCloud Drive.
- API: `SceneSidecarStore.write(_:forOutput:allowCoordinated:)` gains a defaulted `allowCoordinated: Bool = false`
  parameter. Existing calls compile unchanged.
