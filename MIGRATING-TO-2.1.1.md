# Migrating to MosaicKit 2.1.1

Additive. No source breaks, no behaviour change: nothing to do when upgrading from 2.1.0.

## Choose the scene cache folder on the coordinators

2.1.0 let `PreviewVideoGenerator` and `MetalMosaicGenerator` keep scene analyses in a folder of your choice, but
`PreviewGeneratorCoordinator` built its own generator and always used `SceneAnalyzer.defaultCacheRoot`. It now has:

```swift
PreviewGeneratorCoordinator(concurrencyLimit: 2, sceneCache: myCache)        // any SceneAnalysisCache
PreviewGeneratorCoordinator(concurrencyLimit: 2, sceneCacheRoot: folderURL)  // a DiskSceneCache there
```

`init(concurrencyLimit:)` is unchanged and still uses `~/Library/Caches/MosaicKit/Scenes`.

`MosaicGeneratorCoordinator` already takes any generator, so build the generator with its cache and pass it in. The
convenience factory gained the same two parameters:

```swift
let coordinator = try createMosaicCoordinatorWithMetal(concurrencyLimit: 2, sceneCacheRoot: folderURL)
```
