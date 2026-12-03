import CoreGraphics

extension LayoutProcessor {

    /// The screen's shorter side is this many base frame widths (I-51).
    static let autoBaseWidthDivisor: Double = 5
    /// Bounds of the base frame width, in points (I-51).
    static let autoBaseWidthRange: ClosedRange<Double> = 100...300

    /// Minimum frame width of ``LayoutType/auto`` at density `.m` for a screen whose shorter
    /// side is `shortSidePoints` points: a fifth of it, between 100 and 300 points (I-51), so
    /// a phone and a 5K display both get a readable number of frames.
    static func autoBaseFrameWidth(shortSidePoints: Double) -> Double {
        min(max(shortSidePoints / autoBaseWidthDivisor, autoBaseWidthRange.lowerBound), autoBaseWidthRange.upperBound)
    }

    /// A letterboxed grid that fills `screen` with as many frames as stay at least
    /// `base / √(density.factor / 2)` points wide, where `base` is
    /// ``autoBaseFrameWidth(shortSidePoints:)`` (I-50, I-51).
    ///
    /// - Parameter maximumCells: The most cells the video can fill with distinct frames; the
    ///   frames grow until the grid fits.
    func planAutoGrid(
        screen: AutoScreen,
        sourceAspect: CGFloat,
        density: DensityConfig,
        spacing: CGFloat,
        overlayHeight: Int,
        maximumCells: Int? = nil
    ) -> FixedGridPlan {
        guard sourceAspect.isFinite, sourceAspect >= 0.01, sourceAspect <= 100 else {
            return .infeasible(.unknownSourceAspect, suggestions: [])
        }
        let gutter = Self.fixedGridGutter
        let usableSpacing = spacing.isFinite ? min(max(spacing.rounded(), 0), 1_000_000) : CGFloat(gutter)
        let inset = max(0, Int(usableSpacing) - gutter)
        let aspect = Double(sourceAspect)
        let factor = density.factor.isFinite && density.factor > 0 ? density.factor * 0.5 : 1
        let overlay = max(overlayHeight, 0)
        var canvasHeight = screen.pixelHeight
        var areaHeight = canvasHeight - overlay
        // The planner also needs both sides of a frame to reach its own minimum.
        let scale = max(Double(screen.scale), 1)
        let shortSidePoints = Double(min(screen.pixelWidth, screen.pixelHeight)) / scale
        var minimum = max(Self.autoBaseFrameWidth(shortSidePoints: shortSidePoints) / factor.squareRoot() * Double(screen.scale),
                          Double(GridSpecification.minimumFrameSide) * max(1, aspect))
        // A header that leaves no room for the smallest frame makes the image taller than the
        // screen instead of failing the video.
        let smallestSide = Double(GridSpecification.minimumFrameSide) * max(1, 1 / aspect)
        if areaHeight < Int(smallestSide.rounded(.up)) + inset {
            areaHeight = Int((minimum / aspect).rounded(.up)) + inset
            canvasHeight = overlay + areaHeight
        }
        var columns = 1
        var rows = 1
        while true {
            let slotWidth = Int(minimum.rounded(.up)) + inset + gutter
            columns = min(max((screen.pixelWidth + gutter) / slotWidth, 1), GridSpecification.maximumAxisCount)
            // Rows follow the real cell width, which is wider than the minimum once the columns
            // are rounded down: a frame that tall must fit, or the cells are mostly blank (I-51).
            let cellWidth = Double(screen.pixelWidth + gutter) / Double(columns) - Double(inset + gutter)
            let slotHeight = Int((max(cellWidth, minimum) / aspect).rounded(.up)) + inset + gutter
            rows = min(max((areaHeight + gutter) / slotHeight, 1),
                       GridSpecification.maximumAxisCount, GridSpecification.maximumCellCount / columns)
            guard let maximumCells, rows * columns > max(maximumCells, 1) else { break }
            minimum *= 1.1
        }
        return planFixedGrid(
            GridSpecification(rows: rows, columns: columns, fit: .letterbox, aspectTolerance: 0, minimumFill: 0),
            sourceAspectRatio: sourceAspect,
            mosaicAspectRatio: .widescreen,
            mosaicWidth: screen.pixelWidth,
            spacing: spacing,
            overlayHeight: overlayHeight,
            canvasAspect: Double(screen.pixelWidth) / Double(canvasHeight)
        )
    }
}
