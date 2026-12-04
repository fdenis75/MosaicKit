import Foundation
import CoreGraphics
import OSLog
import Synchronization

/// Handles mosaic layout calculations and optimization
// @available(macOS 26, iOS 26, *)
public final class LayoutProcessor {
    let logger = Logger(subsystem: "com.mosaicKit", category: "layout-processing")
    let signposter = OSSignposter(subsystem: "com.mosaicKit", category: "layout-processor")
    private let stateLock = NSRecursiveLock()
    private var storedAspectRatio: CGFloat
    public var mosaicAspectRatio: CGFloat {
        get { stateLock.withLock { storedAspectRatio } }
        set { stateLock.withLock { storedAspectRatio = newValue.isFinite && newValue > 0 ? newValue : 16.0 / 9.0 } }
    }
    private var layoutCache: [String: MosaicLayout] = [:]

    
    /// Initialize a new layout processor
    public init(aspectRatio: CGFloat = 16.0 / 9.0) {
        let state = signposter.beginInterval("Initialize Layout Processor")
        defer { signposter.endInterval("Initialize Layout Processor", state) }
        
        self.storedAspectRatio = aspectRatio.isFinite && aspectRatio > 0 ? aspectRatio : 16.0 / 9.0
    }
    
    /// Update the mosaic aspect ratio
    /// - Parameter ratio: New aspect ratio to use
    public func updateAspectRatio(_ ratio: CGFloat) {
        let state = signposter.beginInterval("Update Aspect Ratio")
        defer { signposter.endInterval("Update Aspect Ratio", state) }
        
        self.mosaicAspectRatio = ratio
        stateLock.withLock { layoutCache.removeAll() }
    }
    
    /// Calculate optimal mosaic layout
    /// - Parameters:
    ///   - originalAspectRatio: Aspect ratio of the original video
    ///   - mosaicAspectRatio: The mosaic's aspect preset
    ///   - thumbnailCount: Number of thumbnails to include
    ///   - mosaicWidth: Desired width of the mosaic
    ///   - density: Density configuration; for ``LayoutType/auto`` it sets the minimum frame width
    ///   - layoutType: The layout algorithm
    ///   - grid: The rows, columns and fit mode for ``LayoutType/fixedGrid``; ignored otherwise
    ///   - spacing: `LayoutConfiguration.spacing`, read by ``LayoutType/fixedGrid``
    ///   - reservedHeight: ``LayoutType/fixedGrid`` with ``GridFitMode/adaptCanvas``, and
    ///     ``LayoutType/uneven``: upper bound of the header and ColorDNA strip height
    ///   - overlayHeight: ``LayoutType/fixedGrid`` in a fixed-aspect mode, and ``LayoutType/auto``:
    ///     exact header and ColorDNA strip height
    /// - Returns: Optimal layout for the mosaic; an empty layout when a grid cannot be laid out
    ///   (``planFixedGrid(_:sourceAspectRatio:mosaicAspectRatio:mosaicWidth:spacing:reservedHeight:overlayHeight:)`` says why)
    public func calculateLayout(
        originalAspectRatio: CGFloat,
        mosaicAspectRatio: AspectRatio,
        thumbnailCount: Int,
        mosaicWidth: Int,
        density: DensityConfig,
        layoutType: LayoutType,
        grid: GridSpecification? = nil,
        spacing: CGFloat = LayoutConfiguration.default.spacing,
        reservedHeight: Int = 0,
        overlayHeight: Int = 0
    ) -> MosaicLayout {
        calculateLayout(originalAspectRatio: originalAspectRatio, mosaicAspectRatio: mosaicAspectRatio, thumbnailCount: thumbnailCount, mosaicWidth: mosaicWidth, density: density, layoutType: layoutType, grid: grid, spacing: spacing, reservedHeight: reservedHeight, overlayHeight: overlayHeight, maximumCount: nil)
    }

    /// The public `calculateLayout` with the video's frame budget, which only `.classic`
    /// applies here.
    func calculateLayout(
        originalAspectRatio: CGFloat,
        mosaicAspectRatio: AspectRatio,
        thumbnailCount: Int,
        mosaicWidth: Int,
        density: DensityConfig,
        layoutType: LayoutType,
        grid: GridSpecification? = nil,
        spacing: CGFloat = LayoutConfiguration.default.spacing,
        reservedHeight: Int = 0,
        overlayHeight: Int = 0,
        maximumCount: Int?
    ) -> MosaicLayout {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard originalAspectRatio.isFinite, originalAspectRatio >= 0.01, originalAspectRatio <= 100,
              thumbnailCount > 0, thumbnailCount <= 100_000, mosaicWidth > 0, mosaicWidth <= 16_384 else {
            return MosaicLayout(rows: 0, cols: 0, thumbnailSize: .zero, positions: [], thumbCount: 0,
                                thumbnailSizes: [], mosaicSize: .zero)
        }
        storedAspectRatio = mosaicAspectRatio.ratio
        logger.debug("🎯 Starting layout calculation - AR: \(originalAspectRatio), Count: \(thumbnailCount), Width: \(mosaicWidth), target AR: \(self.mosaicAspectRatio)")
        logger.debug("⚙️ Layout mode: \(layoutType.rawValue), Density: \(density.name)")

        var cacheKey = "\(mosaicAspectRatio.rawValue)-\(originalAspectRatio)-\(thumbnailCount)-\(mosaicWidth)-\(density.name)-\(layoutType.rawValue)"
        if layoutType == .fixedGrid {
            // The grid result depends on all of these, none of which the key above has. Existing
            // layouts keep their keys byte for byte.
            if let grid {
                cacheKey += "-grid=\(grid.rows)x\(grid.columns)-\(grid.fit.rawValue)-\(grid.aspectTolerance)-\(grid.minimumFill)-sp=\(spacing)-rh=\(reservedHeight)-oh=\(overlayHeight)"
            } else {
                cacheKey += "-grid=none"
            }
        }
        if layoutType == .uneven {
            // The height limit depends on the reserve; existing layouts keep their keys.
            cacheKey += "-rh=\(reservedHeight)"
        }
        if let maximumCount { cacheKey += "-max=\(maximumCount)" }
        if layoutType == .custom { cacheKey += "-oh=\(overlayHeight)" }
        if layoutType == .custom || layoutType == .classic { cacheKey += "-sp=\(spacing)" }
        if layoutType != .auto, let cached = layoutCache[cacheKey] { return cached }

        let layout: MosaicLayout

        switch layoutType {
        case .auto:
            // The screen gives the canvas and `thumbnailCount` the target; `mosaicWidth` and
            // `mosaicAspectRatio` only matter without a screen (I-50, I-52).
            guard case .layout(let planned, _, _) = planAutoGrid(
                screen: AutoScreen.resolve(width: mosaicWidth, aspectRatio: mosaicAspectRatio),
                sourceAspect: originalAspectRatio, targetCount: thumbnailCount, spacing: spacing,
                overlayHeight: overlayHeight
            ) else {
                return MosaicLayout(rows: 0, cols: 0, thumbnailSize: .zero, positions: [], thumbCount: 0,
                                    thumbnailSizes: [], mosaicSize: .zero)
            }
            layout = planned
        case .classic:
            layout = fittedClassicLayout(
                originalAspectRatio: originalAspectRatio,
                thumbnailCount: thumbnailCount,
                mosaicWidth: mosaicWidth,
                aspect: mosaicAspectRatio.ratio,
                maximumCount: maximumCount,
                spacing: Self.explicitSpacing(spacing)
            )
        case .fixedGrid:
            // Explicit, so it can never fall through to `.custom`. Without a grid, or when the
            // grid cannot be laid out, this is the empty layout like other invalid input; the
            // generator plans with `planFixedGrid` first and reports the reason.
            guard let grid, case .layout(let planned, _, _) = planFixedGrid(
                grid, sourceAspectRatio: originalAspectRatio, mosaicAspectRatio: mosaicAspectRatio,
                mosaicWidth: mosaicWidth, spacing: spacing, reservedHeight: reservedHeight,
                overlayHeight: overlayHeight
            ) else {
                return MosaicLayout(rows: 0, cols: 0, thumbnailSize: .zero, positions: [], thumbCount: 0,
                                    thumbnailSizes: [], mosaicSize: .zero)
            }
            layout = planned
        case .uneven:
            layout = calculateUnevenLayout(
                originalAspectRatio: originalAspectRatio,
                mosaicAspectRatio: mosaicAspectRatio,
                thumbnailCount: thumbnailCount,
                mosaicWidth: mosaicWidth,
                density: density,
                reservedHeight: reservedHeight,
                spacing: spacing
            )
        case .custom:
            layout = calculateCustomLayout(
                originalAspectRatio: originalAspectRatio,
                thumbnailCount: thumbnailCount,
                mosaicWidth: mosaicWidth,
                mosaicAspectRatio: mosaicAspectRatio,
                spacing: Self.explicitSpacing(spacing)
            )
        default:
            // Only the deprecated `.iphone` is left (not named, to keep this file warning-free).
            layout = calculateiPhoneLayout(
                originalAspectRatio: originalAspectRatio,
                thumbnailCount: thumbnailCount,
                mosaicWidth: mosaicWidth
            )
        }

        // The finished `.custom` image, header and ColorDNA strip included, gets the mosaic aspect (I-53).
        let finished = layoutType == .custom && layout.thumbCount > 0
            ? fitted(layout, toHeight: Int((Double(mosaicWidth) / Double(mosaicAspectRatio.ratio)).rounded()) - max(overlayHeight, 0),
                     spacing: Self.explicitSpacing(spacing))
            : layout

        if layoutCache.count >= 64 { layoutCache.removeAll(keepingCapacity: true) }
        if layoutType != .auto { layoutCache[cacheKey] = finished }
        return finished
    }






    func calculateClassicLayout(
        originalAspectRatio: CGFloat,
        thumbnailCount: Int,
        mosaicWidth: Int,
        spacing: CGFloat
    ) -> MosaicLayout {
        // Under `.uneven` the renderer insets a set spacing, so the grid keeps its 5 px there.
        fittedClassicLayout(originalAspectRatio: originalAspectRatio, thumbnailCount: thumbnailCount,
                            mosaicWidth: mosaicWidth, aspect: mosaicAspectRatio,
                            spacing: Self.explicitSpacing(spacing) == nil ? nil : 5)
    }
    
    // MARK: - Helper Methods

    /// Calculate thumbnail count based on video duration and width
    /// - Parameters:
    ///   - duration: Video duration in seconds
    ///   - width: Mosaic width
    ///   - density: Density configuration
    ///   - layoutType: The layout algorithm. ``LayoutType/auto`` ignores `width` when a screen
    ///     is connected: the count comes from that screen's size, the density and the duration
    ///   - videoAR: The video's aspect ratio (width / height)
    ///   - grid: For ``LayoutType/fixedGrid``, the count is exactly `rows × columns`
    /// - Returns: Optimal number of thumbnails
    public func calculateThumbnailCount(
        duration: Double,
        width: Int,
        density: DensityConfig,
        layoutType: LayoutType = .custom,
        videoAR: Double,
        grid: GridSpecification? = nil
    ) -> Int {
        logger.debug("🔢 Calculating thumbnail count - Duration: \(duration)s, Width: \(width)")
        
        guard duration.isFinite, duration > 0, width > 0, width <= 16_384, videoAR.isFinite, videoAR >= 0.01, videoAR <= 100 else { return 0 }
        // A grid asks for exactly rows × columns frames, whatever the density. Checked before the
        // short-video rule below, which would answer 4.
        if layoutType == .fixedGrid {
            guard let grid,
                  (1...GridSpecification.maximumAxisCount).contains(grid.rows),
                  (1...GridSpecification.maximumAxisCount).contains(grid.columns) else { return 0 }
            let cells = grid.rows * grid.columns
            return cells <= GridSpecification.maximumCellCount ? cells : 0
        }
        if layoutType == .auto {
            return Self.autoTargetCount(
                screen: AutoScreen.resolve(width: width, aspectRatio: .widescreen),
                sourceAspect: videoAR, density: density, duration: duration, overlayHeight: 0)
        }
        if duration < 5 { return 4 }
        if layoutType == .classic {
            return max(4, Self.gridTargetCount(width: width, mosaicAspect: mosaicAspectRatio, sourceAspect: videoAR,
                                        density: density, duration: duration))
        }
        
        let base = Double(width) / 200.0
        let k = 10.0
        let rawCount = base + k * log(duration)
        let totalCount = Int(min(max(rawCount * density.factor, 4), 800))
        logger.debug("📊 Calculated count: \(totalCount) (raw: \(rawCount))")
        return totalCount
    
    }
    
    
    private func calculateiPhoneLayout(
        originalAspectRatio: CGFloat,
        thumbnailCount: Int,
        mosaicWidth: Int // Parameter kept for signature consistency, but fixed internally
    ) -> MosaicLayout {
        let state = signposter.beginInterval("Calculate iPhone Layout")
        defer { signposter.endInterval("Calculate iPhone Layout", state) }
        logger.debug("📱 Calculating specific iPhone layout")

        let fixedWidth: CGFloat = 1200.0
        let maxHeight: CGFloat = 8000.0
        let cols: Int = 1
        let spacing: CGFloat = 4.0

        // Calculate thumbnail dimensions based on fixed width and 2 columns
        let availableWidth = fixedWidth - (spacing * CGFloat(cols - 1))
        let thumbWidth = availableWidth / CGFloat(cols)
        let thumbHeight = thumbWidth / originalAspectRatio

        // Calculate max rows that fit within maxHeight
        let maxRows = Int(floor((maxHeight + spacing) / (thumbHeight + spacing)))

        // Determine actual thumbnail count based on input and max height
        let maxPossibleThumbs = maxRows * cols
        let actualThumbCount = min(thumbnailCount, maxPossibleThumbs)

        // Calculate actual rows needed
        let actualRows = Int(ceil(Double(actualThumbCount) / Double(cols)))

        // Calculate final mosaic height
        let finalMosaicHeight = (CGFloat(actualRows) * thumbHeight) + (spacing * CGFloat(max(0, actualRows - 1)))

        // Generate positions and sizes
        var positions: [(x: Int, y: Int)] = []
        var thumbnailSizes: [CGSize] = []
        positions.reserveCapacity(actualThumbCount)
        thumbnailSizes.reserveCapacity(actualThumbCount)
        let singleThumbSize = CGSize(width: thumbWidth, height: thumbHeight)

        for i in 0..<actualThumbCount {
            let row = i / cols
            let col = i % cols

            let xPos = CGFloat(col) * (thumbWidth + spacing)
            let yPos = CGFloat(row) * (thumbHeight + spacing)

            positions.append((x: Int(xPos), y: Int(yPos)))
            thumbnailSizes.append(singleThumbSize)
        }

        logger.debug("✅ iPhone layout complete - Size: \(fixedWidth)x\(finalMosaicHeight), Grid: \(actualRows)x\(cols), Thumbs: \(actualThumbCount)")

        return MosaicLayout(
            rows: actualRows,
            cols: cols,
            thumbnailSize: singleThumbSize,
            positions: positions,
            thumbCount: actualThumbCount,
            thumbnailSizes: thumbnailSizes,
            mosaicSize: CGSize(width: fixedWidth, height: finalMosaicHeight)
        )
    }
} 
