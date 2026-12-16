import Foundation
import CoreGraphics
import Synchronization

/// Injected implementation of WebP encoding, provided by the separate
/// `MosaicKitWebP` product.
///
/// `MosaicKit`'s core target intentionally does **not** depend on libwebp, so
/// clients that don't write WebP don't compile or link it. Consumers that need
/// `.webp` output link the additional `MosaicKitWebP` product and call
/// `MosaicKitWebP.register()` once at startup.
public protocol MosaicKitWebPEncoding: Sendable {
  /// Encode a single still image as WebP.
  func encodeStillWebP(_ image: CGImage, quality: Float) throws -> Data
  /// Encode an ordered sequence of frames as an animated WebP.
  func encodeAnimatedWebP(frames: [CGImage], frameDelay: Double) throws -> Data
  /// Encode an ordered sequence of frames as an animated WebP that repeats `loopCount` times
  /// (`0`: forever). 2.4.0: an encoder written for an earlier release gets the default below,
  /// which refuses any count but `0` instead of writing an animation that loops forever.
  func encodeAnimatedWebP(frames: [CGImage], frameDelay: Double, loopCount: Int) throws -> Data
}

extension MosaicKitWebPEncoding {
  public func encodeAnimatedWebP(frames: [CGImage], frameDelay: Double, loopCount: Int) throws
    -> Data
  {
    guard loopCount == 0 else {
      throw MosaicError.invalidConfiguration(
        "This WebP encoder does not support animationLoopCount (it was written for MosaicKit before 2.4.0)"
      )
    }
    return try encodeAnimatedWebP(frames: frames, frameDelay: frameDelay)
  }
}

/// Registration point for the injected WebP encoder. Set by
/// `MosaicKitWebP.register()`; `nil` until then.
public enum MosaicKitWebPSupport {
  private static let storage = Mutex<(any MosaicKitWebPEncoding)?>(nil)

  /// Retrieves a stable encoder snapshot. Encoding runs outside the registry lock.
  public static var encoder: (any MosaicKitWebPEncoding)? {
    get { storage.withLock { $0 } }
    set { storage.withLock { $0 = newValue } }
  }
}

public enum MosaicKitWebPError: Error, LocalizedError {
  case encoderNotRegistered

  public var errorDescription: String? {
    switch self {
    case .encoderNotRegistered:
      return
        "WebP output requires linking the MosaicKitWebP product and calling MosaicKitWebP.register() at startup."
    }
  }
}
