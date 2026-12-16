import Foundation
import CoreGraphics
import ImageIO
import OSLog

/// Creates animated image files from a sequence of `CGImage` frames using Core Graphics / ImageIO.
///
/// Supports GIF, animated HEIC (HEICS), and animated WebP via `CGImageDestination`.
public struct AnimatedGifGenerator: Sendable {

  private static let logger = Logger(subsystem: "com.mosaicKit", category: "gif-generator")

  /// Saves an animated image to disk from an ordered array of frames.
  /// - Parameters:
  ///   - frames: Ordered sequence of frames (no timestamp overlay).
  ///   - url: Destination file URL; the parent directory must already exist.
  ///   - format: Container format (`gif`, `heic`, or `webp`). Defaults to `.gif`.
  ///   - frameDelay: Duration each frame is displayed, in seconds.
  ///   - overwrite: Whether publication may replace an existing output.
  ///   - loopCount: How many times the animation repeats; `0` (the default) is forever (2.4.0).
  public static func save(
    frames: [CGImage],
    to url: URL,
    format: AnimatedFormat = .gif,
    frameDelay: Double = 1.0 / 10.0,
    overwrite: Bool = true,
    loopCount: Int = 0
  ) throws {
    try save(
      frames: frames, to: url, format: format, frameDelay: frameDelay,
      policy: overwrite ? .overwrite : .skip, loopCount: loopCount)
  }

  /// ``save(frames:to:format:frameDelay:overwrite:)`` with an ``ExistingOutputPolicy``; returns
  /// the URL it published, which is `url` unless the policy is ``ExistingOutputPolicy/uniqueSuffix``.
  @discardableResult
  internal static func save(
    frames: [CGImage],
    to url: URL,
    format: AnimatedFormat,
    frameDelay: Double,
    policy: ExistingOutputPolicy,
    loopCount: Int = 0,
    stamp: SourceStamp? = nil,
    allowCoordinated: Bool = false
  ) throws -> URL {
    let transaction = try encode(
      frames: frames, to: url, format: format, frameDelay: frameDelay, policy: policy,
      loopCount: loopCount, stamp: stamp, allowCoordinated: allowCoordinated)
    defer { transaction.discard() }
    let published = try transaction.commit()
    log(format: format, frames: frames.count, frameDelay: frameDelay, published: published)
    return published
  }

  /// ``save(frames:to:format:frameDelay:policy:loopCount:)`` for async code: publication to a
  /// network share or an iCloud folder runs off the caller's actor (``OutputTransaction/commitAsync()``).
  @discardableResult
  internal static func saveAsync(
    frames: [CGImage],
    to url: URL,
    format: AnimatedFormat,
    frameDelay: Double,
    policy: ExistingOutputPolicy,
    loopCount: Int = 0,
    stamp: SourceStamp? = nil,
    allowCoordinated: Bool = false
  ) async throws -> URL {
    let transaction = try encode(
      frames: frames, to: url, format: format, frameDelay: frameDelay, policy: policy,
      loopCount: loopCount, stamp: stamp, allowCoordinated: allowCoordinated)
    defer { transaction.discard() }
    let published = try await transaction.commitAsync()
    log(format: format, frames: frames.count, frameDelay: frameDelay, published: published)
    return published
  }

  private static func log(format: AnimatedFormat, frames: Int, frameDelay: Double, published: URL) {
    logger.debug(
      "✅ \(format.rawValue.uppercased()) saved — \(frames) frames at \(String(format: "%.3f", frameDelay))s/frame → \(published.lastPathComponent)"
    )
  }

  /// Encodes the frames into a new transaction's staging file. The caller commits and discards it;
  /// a failure here discards it.
  private static func encode(
    frames: [CGImage],
    to url: URL,
    format: AnimatedFormat,
    frameDelay: Double,
    policy: ExistingOutputPolicy,
    loopCount: Int,
    stamp: SourceStamp?,
    allowCoordinated: Bool
  ) throws -> OutputTransaction {
    guard !frames.isEmpty, frameDelay.isFinite, frameDelay > 0 else {
      throw MosaicError.processingFailed("Animation requires frames and a finite positive delay")
    }
    guard (0...Int(UInt16.max)).contains(loopCount) else {
      throw MosaicError.invalidConfiguration("The animation loop count must be between 0 and 65535")
    }
    try Task.checkCancellation()
    let transaction = try OutputTransaction(
      finalURL: url, policy: policy, allowCoordinated: allowCoordinated)
    do {
      try encode(
        frames: frames, into: transaction.stagingURL, finalURL: url, format: format,
        frameDelay: frameDelay, loopCount: loopCount, stamp: stamp)
      return transaction
    } catch {
      transaction.discard()
      throw error
    }
  }

  private static func encode(
    frames: [CGImage], into staging: URL, finalURL url: URL, format: AnimatedFormat,
    frameDelay: Double, loopCount: Int, stamp: SourceStamp?
  ) throws {
    if format == .webp {
      try saveWebP(frames: frames, to: staging, frameDelay: frameDelay, loopCount: loopCount)
      return
    }

    guard format.isWritable else {
      throw MosaicError.saveFailed(
        url,
        NSError(
          domain: "com.mosaicKit",
          code: -1,
          userInfo: [
            NSLocalizedDescriptionKey:
              "\(format.rawValue.uppercased()) animated writing is not supported by CGImageDestination on this platform"
          ]
        ))
    }

    guard
      let destination = CGImageDestinationCreateWithURL(
        staging as CFURL,
        format.uti as CFString,
        frames.count,
        nil
      )
    else {
      throw MosaicError.saveFailed(
        url,
        NSError(
          domain: "com.mosaicKit",
          code: -1,
          userInfo: [
            NSLocalizedDescriptionKey:
              "Could not create \(format.rawValue.uppercased()) image destination"
          ]
        ))
    }

    CGImageDestinationSetProperties(
      destination, containerProperties(for: format, loopCount: loopCount) as CFDictionary)

    let frameProps = frameProperties(for: format, delay: frameDelay)
    for (index, frame) in frames.enumerated() {
      // Respects cancellation of the surrounding task when called from an
      // async context; a no-op when there is no task.
      try Task.checkCancellation()
      if index == 0, let stamp, format == .gif {
        // The stamp sits on the first frame: a GIF carries it as XMP, a HEICS sequence has nowhere
        // for it (the plan says so).
        CGImageDestinationAddImageAndMetadata(
          destination, frame, stamp.xmp(), frameProps as CFDictionary)
      } else {
        CGImageDestinationAddImage(destination, frame, frameProps as CFDictionary)
      }
    }

    guard CGImageDestinationFinalize(destination) else {
      throw MosaicError.saveFailed(
        url,
        NSError(
          domain: "com.mosaicKit",
          code: -1,
          userInfo: [
            NSLocalizedDescriptionKey:
              "CGImageDestinationFinalize failed for \(format.rawValue.uppercased())"
          ]
        ))
    }
  }

  // MARK: - Private helpers

  private static func saveWebP(
    frames: [CGImage], to url: URL, frameDelay: Double, loopCount: Int
  ) throws {
    guard let encoder = MosaicKitWebPSupport.encoder else {
      throw MosaicKitWebPError.encoderNotRegistered
    }
    let data = try encoder.encodeAnimatedWebP(
      frames: frames, frameDelay: frameDelay, loopCount: loopCount)
    try data.write(to: url)
    logger.debug(
      "✅ WEBP saved — \(frames.count) frames at \(String(format: "%.3f", frameDelay))s/frame → \(url.lastPathComponent)"
    )
  }

  /// `loopCount` 0 is forever, as ImageIO's loop count is.
  private static func containerProperties(for format: AnimatedFormat, loopCount: Int) -> [String:
    Any]
  {
    switch format {
    case .gif:
      return [
        kCGImagePropertyGIFDictionary as String: [
          kCGImagePropertyGIFLoopCount as String: loopCount  // 0 = loop forever
        ]
      ]
    case .heic:
      return [
        kCGImagePropertyHEICSDictionary as String: [
          kCGImagePropertyHEICSLoopCount as String: loopCount
        ]
      ]
    case .webp:
      return [
        kCGImagePropertyWebPDictionary as String: [
          kCGImagePropertyWebPLoopCount as String: loopCount
        ]
      ]
    }
  }

  private static func frameProperties(for format: AnimatedFormat, delay: Double) -> [String: Any] {
    switch format {
    case .gif:
      return [
        kCGImagePropertyGIFDictionary as String: [
          kCGImagePropertyGIFDelayTime as String: delay,
          kCGImagePropertyGIFUnclampedDelayTime as String: delay,
        ]
      ]
    case .heic:
      return [
        kCGImagePropertyHEICSDictionary as String: [
          kCGImagePropertyHEICSDelayTime as String: delay,
          kCGImagePropertyHEICSUnclampedDelayTime as String: delay,
        ]
      ]
    case .webp:
      return [
        kCGImagePropertyWebPDictionary as String: [
          kCGImagePropertyWebPDelayTime as String: delay,
          kCGImagePropertyWebPUnclampedDelayTime as String: delay,
        ]
      ]
    }
  }
}
