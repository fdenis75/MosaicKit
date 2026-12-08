# ``MosaicKitWebP``

Enable still and animated WebP output in MosaicKit.

Link the MosaicKitWebP product in the client target and register the encoder once at startup,
before requesting a WebP output.

```swift
import MosaicKitWebP

MosaicKitWebP.register()
```

## Topics

### Encoder registration

- ``MosaicKitWebP/register()``
