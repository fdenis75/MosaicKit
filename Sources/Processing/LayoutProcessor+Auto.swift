import CoreGraphics

extension LayoutProcessor {

    /// Minimum frame width of ``LayoutType/auto`` at density `.m`, in points.
    static let autoBaseFrameWidth: Double = 200

    /// A letterboxed grid that fills `screen` with as many frames as stay at least
    /// `200 / √density.factor` points wide (I-50).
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
        let factor = density.factor.isFinite && density.factor > 0 ? density.factor : 1
        let overlay = max(overlayHeight, 0)
        var canvasHeight = screen.pixelHeight
        var areaHeight = canvasHeight - overlay
        // The planner also needs both sides of a frame to reach its own minimum.
        var minimum = max(Self.autoBaseFrameWidth / factor.squareRoot() * Double(screen.scale),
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
            let slotHeight = Int((minimum / aspect).rounded(.up)) + inset + gutter
            columns = min(max((screen.pixelWidth + gutter) / slotWidth, 1), GridSpecification.maximumAxisCount)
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
