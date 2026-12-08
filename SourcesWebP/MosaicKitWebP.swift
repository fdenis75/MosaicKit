import Foundation
import Accelerate
import CoreGraphics
import MosaicKit
import libwebp

/// Default `MosaicKitWebPEncoding`, calling libwebp (`libwebp-Xcode`, built from source).
///
/// This target is the only one that depends on libwebp, so only clients that
/// need `.webp` output compile it. See `MosaicKit/Processing/WebPSupport.swift`.
public struct DefaultMosaicKitWebPEncoder: MosaicKitWebPEncoding {
    public init() {}

    public func encodeStillWebP(_ image: CGImage, quality: Float) throws -> Data {
        try Task.checkCancellation()
        guard quality.isFinite, (0...100).contains(quality) else {
            throw MosaicError.invalidConfiguration("WebP quality must be finite and between zero and 100")
        }
        var config = try makeConfig(quality: quality)
        var picture = try makePicture(from: image, useARGB: false)
        defer { WebPPictureFree(&picture) }

        var writer = WebPMemoryWriter()
        WebPMemoryWriterInit(&writer)
        defer { WebPMemoryWriterClear(&writer) }

        // The writer's address is only stable inside this closure.
        let encoded = withUnsafeMutablePointer(to: &writer) { writerPointer in
            picture.writer = WebPMemoryWrite
            picture.custom_ptr = UnsafeMutableRawPointer(writerPointer)
            return WebPEncode(&config, &picture) != 0
        }
        guard encoded, let bytes = writer.mem else {
            throw failure("encoding failed with libwebp error \(picture.error_code.rawValue)")
        }
        return Data(bytes: bytes, count: writer.size)
    }

    public func encodeAnimatedWebP(frames: [CGImage], frameDelay: Double) throws -> Data {
        try Task.checkCancellation()
        guard let first = frames.first else {
            throw MosaicError.invalidConfiguration("Animated WebP requires at least one frame")
        }
        let milliseconds = frameDelay * 1000
        guard milliseconds.isFinite, milliseconds >= 1, milliseconds < Double(Int32.max) else {
            throw MosaicError.invalidConfiguration("WebP frame delay must be representable as positive milliseconds")
        }
        guard frames.allSatisfy({ $0.width == first.width && $0.height == first.height }) else {
            throw MosaicError.invalidConfiguration("Animated WebP frames must have matching dimensions")
        }
        let duration = Int32(milliseconds.rounded())
        // Timestamps are 32-bit milliseconds.
        guard !Int(duration).multipliedReportingOverflow(by: frames.count).overflow,
              Int(duration) * frames.count <= Int(Int32.max) else {
            throw MosaicError.invalidConfiguration("Animated WebP is too long")
        }

        var options = WebPAnimEncoderOptions()
        guard WebPAnimEncoderOptionsInit(&options) != 0,
              let encoder = WebPAnimEncoderNew(Int32(first.width), Int32(first.height), &options) else {
            throw failure("could not create the animation encoder")
        }
        defer { WebPAnimEncoderDelete(encoder) }
        var config = try makeConfig(quality: 80)

        var timestamp: Int32 = 0
        for frame in frames {
            try Task.checkCancellation()
            var picture = try makePicture(from: frame, useARGB: true)
            defer { WebPPictureFree(&picture) }
            guard WebPAnimEncoderAdd(encoder, &picture, timestamp, &config) != 0 else {
                throw failure("could not add a frame")
            }
            timestamp += duration
        }

        // A final nil frame sets the duration of the last one. The loop count stays 0 (forever).
        var assembled = WebPData()
        WebPDataInit(&assembled)
        defer { WebPDataClear(&assembled) }
        guard WebPAnimEncoderAdd(encoder, nil, timestamp, nil) != 0,
              WebPAnimEncoderAssemble(encoder, &assembled) != 0,
              let bytes = assembled.bytes else {
            throw failure("could not assemble the animation")
        }
        return Data(bytes: bytes, count: assembled.size)
    }

    private func makeConfig(quality: Float) throws -> WebPConfig {
        var config = WebPConfig()
        guard WebPConfigPreset(&config, WEBP_PRESET_PICTURE, quality) != 0,
              WebPValidateConfig(&config) != 0 else {
            throw failure("invalid encoder configuration")
        }
        return config
    }

    /// Imports `image` into a new picture; the caller frees it with `WebPPictureFree`.
    ///
    /// The image is redrawn into a known sRGB RGBA layout first, so its own pixel format,
    /// row padding and color space don't matter.
    private func makePicture(from image: CGImage, useARGB: Bool) throws -> WebPPicture {
        guard image.width <= Int(WEBP_MAX_DIMENSION), image.height <= Int(WEBP_MAX_DIMENSION) else {
            throw MosaicError.invalidConfiguration("WebP images are limited to \(WEBP_MAX_DIMENSION) pixels per side")
        }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: image.width * 4, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw failure("could not create a pixel buffer")
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))

        guard let pixels = context.data else {
            throw failure("could not read the pixel buffer")
        }
        // libwebp expects straight alpha; CoreGraphics bitmaps are premultiplied.
        if ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) {
            var buffer = vImage_Buffer(data: pixels, height: vImagePixelCount(image.height),
                                       width: vImagePixelCount(image.width), rowBytes: context.bytesPerRow)
            guard vImageUnpremultiplyData_RGBA8888(&buffer, &buffer, vImage_Flags(kvImageNoFlags)) == kvImageNoError else {
                throw failure("could not convert the alpha channel")
            }
        }

        var picture = WebPPicture()
        guard WebPPictureInit(&picture) != 0 else {
            throw failure("could not create a picture")
        }
        picture.use_argb = useARGB ? 1 : 0
        picture.width = Int32(image.width)
        picture.height = Int32(image.height)
        guard WebPPictureImportRGBA(&picture, pixels.assumingMemoryBound(to: UInt8.self),
                                    Int32(context.bytesPerRow)) != 0 else {
            WebPPictureFree(&picture)
            throw failure("could not import the pixels")
        }
        return picture
    }

    private func failure(_ reason: String) -> MosaicError {
        .processingFailed("WebP: \(reason)")
    }
}

/// Registers the WebP encoder for still mosaics and animated previews.
public enum MosaicKitWebP {
    /// Enables `.webp` output for `MetalMosaicGenerator`/`AnimatedGifGenerator`.
    ///
    /// Call once at app/CLI startup.
    public static func register() {
        MosaicKitWebPSupport.encoder = DefaultMosaicKitWebPEncoder()
    }
}
