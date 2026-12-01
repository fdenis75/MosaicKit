import CoreGraphics
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// The screen ``LayoutType/auto`` fills: its size in pixels and its pixels per point (I-50).
struct AutoScreen: Sendable, Equatable, Hashable {
    let pixelWidth: Int
    let pixelHeight: Int
    let scale: CGFloat

    /// The connected screen with the most pixels (full screen, menu bar and Dock included),
    /// or `nil` without one.
    static func largest() -> AutoScreen? {
        #if canImport(AppKit)
        return NSScreen.screens
            .map { AutoScreen(points: $0.frame.size, scale: $0.backingScaleFactor) }
            .filter { $0.pixelWidth > 0 && $0.pixelHeight > 0 }
            .max { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }
        #elseif canImport(UIKit)
        let screen = UIScreen.main
        let result = AutoScreen(points: screen.bounds.size, scale: screen.scale)
        return result.pixelWidth > 0 && result.pixelHeight > 0 ? result : nil
        #else
        return nil
        #endif
    }

    /// The canvas without a screen: `width` in `aspectRatio`, at scale 1.
    static func fallback(width: Int, aspectRatio: AspectRatio) -> AutoScreen {
        let canvasWidth = LayoutProcessor.fixedGridCanvasWidth(requestedWidth: width, mosaicAspectRatio: aspectRatio)
        return AutoScreen(pixelWidth: canvasWidth,
                          pixelHeight: Int((Double(canvasWidth) / Double(aspectRatio.ratio)).rounded()),
                          scale: 1)
    }

    static func resolve(width: Int, aspectRatio: AspectRatio) -> AutoScreen {
        largest() ?? fallback(width: width, aspectRatio: aspectRatio)
    }

    init(pixelWidth: Int, pixelHeight: Int, scale: CGFloat) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.scale = scale
    }

    private init(points: CGSize, scale: CGFloat) {
        self.init(pixelWidth: Int((points.width * scale).rounded()),
                  pixelHeight: Int((points.height * scale).rounded()),
                  scale: scale)
    }
}
