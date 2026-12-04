import Foundation
import CoreGraphics

/// A structure that defines the configuration for video mosaic layout settings.
public struct LayoutConfiguration: Codable, Sendable {
    /// The aspect ratio of the mosaic (e.g., 16:9, 4:3).
    public var aspectRatio: AspectRatio

    /// The spacing between frames in pixels, or ``automaticSpacing`` (the default).
    ///
    /// A value of 0 or more is used as given by ``LayoutType/auto``, ``LayoutType/classic`` and
    /// ``LayoutType/custom``. Automatic spacing is 2 % of the frame's width (between columns) or
    /// height (between rows), and `.auto` and `.custom` widen it up to 5 % to take up blank space.
    ///
    /// ``LayoutType/fixedGrid`` and ``LayoutType/uneven`` keep 4 px gutters, plus an inset for
    /// values above 4; automatic means 4 there.
    public var spacing: CGFloat

    /// The ``spacing`` value that lets the layout choose its gaps.
    public static let automaticSpacing: CGFloat = -1

    /// The type of layout to use.
    public var layoutType: LayoutType

    /// The visual settings for the layout.
    public var visual: VisualSettings

    /// The rows and columns of a ``LayoutType/fixedGrid`` layout. Required when `layoutType` is
    /// `.fixedGrid`, ignored otherwise.
    public var grid: GridSpecification?

    /// Creates a new layout configuration with the specified settings.
    ///
    /// - Parameters:
    ///   - aspectRatio: The target aspect ratio of the mosaic.
    ///   - spacing: The spacing in pixels between thumbnails.
    ///   - layoutType: The layout algorithm to apply.
    ///   - visual: Visual enhancements like borders and shadows.
    ///   - grid: The rows and columns for a ``LayoutType/fixedGrid`` layout.
    public init(
        aspectRatio: AspectRatio = .widescreen,
        spacing: CGFloat = LayoutConfiguration.automaticSpacing,
        layoutType: LayoutType = .custom,
        visual: VisualSettings = .default,
        grid: GridSpecification? = nil
    ) {
        self.aspectRatio = aspectRatio
        self.spacing = spacing
        self.layoutType = layoutType
        self.visual = visual
        self.grid = grid
    }

    /// A ``LayoutType/fixedGrid`` layout with `rows` × `columns` cells, for example
    /// `LayoutConfiguration.fixedGrid(rows: 4, columns: 6)`.
    public static func fixedGrid(
        rows: Int,
        columns: Int,
        fit: GridFitMode = .adaptCanvas,
        aspectRatio: AspectRatio = .widescreen,
        spacing: CGFloat = LayoutConfiguration.automaticSpacing
    ) -> LayoutConfiguration {
        LayoutConfiguration(
            aspectRatio: aspectRatio,
            spacing: spacing,
            layoutType: .fixedGrid,
            grid: GridSpecification(rows: rows, columns: columns, fit: fit)
        )
    }

   
    /// The default layout configuration.
    public static let `default` = LayoutConfiguration()
}

/// An enumeration representing the available layout types for video mosaic generation.
public enum LayoutType: String, Codable, Sendable {
    /// An automatic layout based on screen size and content.
    case auto
    /// A custom layout with specific zone-based arrangements.
    case custom
    /// A classic uniform grid layout.
    case classic
    /// One 1200 px column of frames, capped at 8000 px high; the width and density are ignored.
    ///
    /// Deprecated in 2.0.1: it still decodes and is laid out as before.
    @available(*, deprecated, message: "Unused. Use .custom or .classic.")
    case iphone
    /// A grid with a caller-chosen number of rows and columns. Requires
    /// ``LayoutConfiguration/grid``. A grid that cannot be laid out fails with
    /// ``MosaicError/invalidConfiguration(_:)`` before any frame is decoded; plan it first with
    /// ``LayoutProcessor/planFixedGrid(_:sourceAspectRatio:mosaicAspectRatio:mosaicWidth:spacing:reservedHeight:overlayHeight:)``.
    case fixedGrid
    /// Tiles in several sizes: a bento grid where every larger tile is a whole multiple of the
    /// smallest (2×2, 3×3 … unit tiles), so no frame is cropped or distorted. The largest size
    /// grows with density. Fewer than 12 frames, or a source aspect outside 0.2…5, use the
    /// ``classic`` layout. Ignored when generating `forIphone`.
    case uneven

    /// Decodes a raw value. `"dynamic"`, removed in 2.0, decodes as ``custom``, which is how it
    /// was laid out since 1.x, so saved configurations keep loading.
    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        if value == "dynamic" {
            self = .custom
        } else if let type = LayoutType(rawValue: value) {
            self = type
        } else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Unknown layout type \(value)"))
        }
    }

    /// An array of all available layout types.
    public static let allCases: [LayoutType] = [.auto, .custom, .classic, .fixedGrid, .uneven]

    /// The deprecated ``iphone``, for the code that still lays it out (`forIphone`).
    static var phone: LayoutType { LayoutType(rawValue: "iphone") ?? .custom }
}

/// An enumeration representing the predefined aspect ratios for a mosaic layout.
public enum AspectRatio: String, Codable, Sendable {
    /// A 16:9 widescreen aspect ratio.
    case widescreen = "16:9"
    /// A 4:3 standard television/monitor aspect ratio.
    case standard = "4:3"
    /// A 1:1 square aspect ratio.
    case square = "1:1"
    /// A 21:9 ultrawide cinematic aspect ratio.
    case ultrawide = "21:9"
    /// A 9:16 vertical/portrait aspect ratio.
    case vertical = "9:16"
    /// A 3:4 vertical/portrait aspect ratio.
    case standardVertical = "3:4"

    /// The numerical value of the aspect ratio (width divided by height).
    public var ratio: CGFloat {
        switch self {
        case .widescreen: return 16.0 / 9.0
        case .standard: return 4.0 / 3.0
        case .square: return 1.0
        case .ultrawide: return 21.0 / 9.0
        case .vertical: return 9.0 / 16.0
        case .standardVertical: return 3.0 / 4.0
        }
    }
    
    /// Finds the nearest predefined aspect ratio for a given size.
    ///
    /// - Parameter to: The target dimensions.
    /// - Returns: The closest predefined aspect ratio.
    public static func findNearest(to: CGSize) -> AspectRatio {
        let targetRatio = to.width / to.height
        return Self.allCases.min(by: {
            let a = $0.ratio
            let b = $1.ratio
            return abs(a - targetRatio) < abs(b - targetRatio)
        })!
    }

    /// An array of all available aspect ratios.
    public static let allCases: [AspectRatio] = [.widescreen, .standard, .square, .ultrawide, .vertical, .standardVertical]
}

/// A structure that defines the visual settings for a mosaic layout.
public struct VisualSettings: Codable, Sendable {
    /// A boolean value indicating whether to add borders around thumbnails.
    public var addBorder: Bool

    /// The border color configuration.
    public var borderColor: BorderColor

    /// The border width in pixels.
    public var borderWidth: CGFloat

    /// A boolean value indicating whether to apply shadows to thumbnails.
    public var addShadow: Bool

    /// The shadow settings used if shadow drawing is enabled.
    public var shadowSettings: ShadowSettings?

    /// Creates a new visual settings configuration with the specified properties.
    ///
    /// - Parameters:
    ///   - addBorder: Whether to draw borders.
    ///   - borderColor: The color of the borders.
    ///   - borderWidth: The width of the borders in pixels.
    ///   - addShadow: Whether to draw shadows.
    ///   - shadowSettings: The configuration for the shadows, or `nil` to use default shadow settings.
    public init(
        addBorder: Bool = false,
        borderColor: BorderColor = .white,
        borderWidth: CGFloat = 1,
        addShadow: Bool = true,
        shadowSettings: ShadowSettings? = .default
    ) {
        self.addBorder = addBorder
        self.borderColor = borderColor
        self.borderWidth = borderWidth
        self.addShadow = addShadow
        self.shadowSettings = shadowSettings
    }

    /// The default visual settings.
    public static let `default` = VisualSettings()
}

/// An enumeration representing the available border color options.
public enum BorderColor: String, Codable, Sendable {
    /// A white border.
    case white
    /// A black border.
    case black
    /// A gray border.
    case gray

    /// Returns the grayscale intensity (0.0 to 1.0) for this color.
    ///
    /// - Parameter opacity: The target opacity (ignored in the current implementation).
    /// - Returns: A `CGFloat` representing the grayscale value.
    public func withOpacity(_ opacity: CGFloat) -> CGFloat {
        switch self {
        case .white: return 1.0
        case .black: return 0.0
        case .gray: return 0.5
        }
    }
}

/// A structure that defines the shadow settings for mosaic frames.
public struct ShadowSettings: Codable, Sendable {
    /// The shadow opacity (ranging from 0.0 to 1.0).
    public let opacity: CGFloat

    /// The shadow blur radius in pixels.
    public let radius: CGFloat

    /// The offset of the shadow relative to the thumbnail frame.
    public let offset: CGSize

    /// Creates a new shadow configuration with the specified parameters.
    ///
    /// - Parameters:
    ///   - opacity: The opacity of the shadow.
    ///   - radius: The blur radius in pixels.
    ///   - offset: The directional offset of the shadow.
    public init(
        opacity: CGFloat = 0.5,
        radius: CGFloat = 4,
        offset: CGSize = CGSize(width: 0, height: -2)
    ) {
        self.opacity = opacity
        self.radius = radius
        self.offset = offset
    }

    /// The default shadow settings.
    public static let `default` = ShadowSettings()
}

