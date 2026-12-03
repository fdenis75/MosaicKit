import CoreGraphics

extension LayoutProcessor {

    /// The most thumbnails ``LayoutType/auto`` asks for.
    private static let autoMaximumCount = GridSpecification.maximumCellCount

    /// What ``DensityConfig/allCases`` (XXL…XXS) count as for a long video: one step down.
    private static let autoLongVideoFactors = [0.125, 0.25, 0.5, 0.75, 1, 2, 3]

    /// `density`'s factor for a video this long. Up to 30 minutes it is the density's own; from
    /// 50 minutes it is one step down; in between it moves evenly from one to the other. A
    /// custom density keeps the proportion of the step at or below its factor.
    private static func autoFactor(_ density: DensityConfig, duration: Double) -> Double {
        let step = DensityConfig.allCases.lastIndex { $0.factor <= density.factor } ?? 0
        let ratio = autoLongVideoFactors[step] / DensityConfig.allCases[step].factor
        let weight = duration.isFinite ? min(max((duration - 1800) / 1200, 0), 1) : 0
        return density.factor * (1 - weight * (1 - ratio))
    }

    /// The thumbnails ``LayoutType/auto`` aims for on `screen` (I-52).
    ///
    /// A Medium thumbnail of a 30-minute video is `300 × √(width / 2500)` wide, kept within
    /// 100…400. Density and duration (cube root, 0.4×…1.6×) then multiply the number of
    /// thumbnails, so their width shrinks by the square root. The target is how many such
    /// thumbnails cover the area below the header. Past 30 minutes the densities move one step
    /// down, so counts level off or dip a little before rising again. A phone (short side under 500 points) is
    /// measured in points, any other screen in pixels.
    static func autoTargetCount(
        screen: AutoScreen,
        sourceAspect: CGFloat,
        density: DensityConfig,
        duration: Double,
        overlayHeight: Int
    ) -> Int {
        guard sourceAspect.isFinite, sourceAspect > 0 else { return 1 }
        let scale = max(Double(screen.scale), 1)
        let shortSide = Double(min(screen.pixelWidth, screen.pixelHeight))
        let unit = shortSide / scale < 500 ? scale : 1
        let width = Double(screen.pixelWidth) / unit
        let height = Double(max(screen.pixelHeight - max(overlayHeight, 0), 0)) / unit
        let base = min(max(300 * (width / 2500).squareRoot(), 100), 400)
        let time = duration.isFinite ? min(max(cbrt(max(duration, 0) / 1800), 0.4), 1.6) : 1
        let thumbWidth = base / (autoFactor(density, duration: duration) * time).squareRoot()
        let count = width * height / (thumbWidth * thumbWidth / Double(sourceAspect))
        guard count.isFinite else { return 1 }
        return Int(min(max(count.rounded(), 1), Double(autoMaximumCount)))
    }

    /// A grid of source-shaped frames, centered on a canvas the size of `screen`, with as close
    /// to `targetCount` frames as an even grid allows (I-50, I-52).
    ///
    /// Frames may be up to 10 % smaller or larger than the size at which `targetCount` of them
    /// would cover the screen. Among those grids the one nearest the count wins, then the one
    /// with the least blank area. When none is that close, every grid competes. Grids leaving
    /// more than about a third of the area blank come last. What is left over is split evenly
    /// between opposite sides.
    ///
    /// A header that leaves no room for a frame makes the image taller than the screen.
    ///
    /// - Parameter maximumCells: The most cells the video can fill with distinct frames.
    func planAutoGrid(
        screen: AutoScreen,
        sourceAspect: CGFloat,
        targetCount: Int,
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
        let width = screen.pixelWidth
        let minimumSide = GridSpecification.minimumFrameSide
        let budget = min(max(maximumCells ?? Self.autoMaximumCount, 1), Self.autoMaximumCount)
        let target = min(max(targetCount, 1), budget)

        var areaHeight = screen.pixelHeight - max(overlayHeight, 0)
        let smallestHeight = Int((Double(minimumSide) * max(1, 1 / aspect)).rounded(.up)) + inset
        if areaHeight < smallestHeight {
            let screenArea = Double(width) * Double(screen.pixelHeight)
            let frameWidth = min((screenArea * aspect / Double(target)).squareRoot(), Double(width - inset))
            areaHeight = max(Int((frameWidth / aspect).rounded(.up)) + inset, smallestHeight)
        }
        let area = Double(width) * Double(areaHeight)
        let idealWidth = (area * aspect / Double(target)).squareRoot()

        struct Candidate {
            let rows, columns, frameWidth, frameHeight: Int
            /// Smallest wins: within 10 % of the ideal size, then not more than about a third
            /// blank, then nearest the count, then least blank.
            let rank: (Int, Int, Int, Double)
        }
        var best: Candidate?
        for rows in 1...GridSpecification.maximumAxisCount {
            for columns in 1...GridSpecification.maximumAxisCount where rows * columns <= budget {
                let cellWidth = (width - (columns - 1) * gutter) / columns - inset
                let cellHeight = (areaHeight - (rows - 1) * gutter) / rows - inset
                let frameWidth = min(cellWidth, Int(Double(cellHeight) * aspect))
                let frameHeight = min(cellHeight, Int((Double(frameWidth) / aspect).rounded()))
                guard frameWidth >= minimumSide, frameHeight >= minimumSide else { continue }
                let gridWidth = columns * (frameWidth + inset) + (columns - 1) * gutter
                let gridHeight = rows * (frameHeight + inset) + (rows - 1) * gutter
                let blank = 1 - Double(gridWidth) * Double(gridHeight) / area
                let rank = (abs(Double(frameWidth) - idealWidth) <= 0.1 * idealWidth ? 0 : 1,
                            blank <= 0.35 ? 0 : 1,
                            abs(rows * columns - target),
                            blank)
                if let current = best, current.rank <= rank { continue }
                best = Candidate(rows: rows, columns: columns, frameWidth: frameWidth,
                                 frameHeight: frameHeight, rank: rank)
            }
        }
        guard let grid = best else {
            return .infeasible(.cellsTooSmall(shortSide: 0, minimum: minimumSide), suggestions: [])
        }

        // The renderer insets every rect by `inset / 2` per side.
        let size = CGSize(width: grid.frameWidth + inset, height: grid.frameHeight + inset)
        let stepX = grid.frameWidth + inset + gutter
        let stepY = grid.frameHeight + inset + gutter
        let originX = (width - (grid.columns * stepX - gutter)) / 2
        let originY = (areaHeight - (grid.rows * stepY - gutter)) / 2
        var positions: [(x: Int, y: Int)] = []
        positions.reserveCapacity(grid.rows * grid.columns)
        for row in 0..<grid.rows {
            for column in 0..<grid.columns {
                positions.append((x: originX + column * stepX, y: originY + row * stepY))
            }
        }
        let layout = MosaicLayout(
            rows: grid.rows, cols: grid.columns, thumbnailSize: size, positions: positions,
            thumbCount: grid.rows * grid.columns,
            thumbnailSizes: [CGSize](repeating: size, count: grid.rows * grid.columns),
            mosaicSize: CGSize(width: width, height: areaHeight)
        )
        return .layout(layout, effectiveWidth: width, notes: [])
    }
}
