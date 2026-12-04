import CoreGraphics

/// The `classic` and `custom` grids (I-53). `auto` is in `LayoutProcessor+Auto.swift`.
extension LayoutProcessor {
    /// The narrowest thumbnail these layouts draw. A request that doesn't fit gets fewer frames.
    static let minimumThumbnailWidth: CGFloat = 50

    /// `spacing` as a gap to enforce, or `nil` for automatic spacing.
    static func explicitSpacing(_ spacing: CGFloat) -> CGFloat? {
        spacing.isFinite && spacing >= 0 ? min(spacing.rounded(), 1_000_000) : nil
    }

    /// The automatic gap beside a frame side of this length: 2 %, at least 1 px.
    static func automaticGap(_ side: CGFloat) -> CGFloat {
        max((side * 0.02).rounded(), 1)
    }

    /// The widest automatic gap beside a frame side of this length: 5 %.
    static func maximumGap(_ side: CGFloat) -> CGFloat {
        max((side * 0.05).rounded(.down), automaticGap(side))
    }

    /// `.classic`: the uniform grid of source-shaped cells, `mosaicWidth` wide, that is closest to
    /// both `thumbnailCount` and `aspect` (I-53).
    ///
    /// - Parameters:
    ///   - maximumCount: The most cells the video can fill with distinct frames.
    ///   - spacing: The gap to enforce; `nil` for automatic.
    func fittedClassicLayout(originalAspectRatio: CGFloat, thumbnailCount: Int, mosaicWidth: Int,
                             aspect: CGFloat, maximumCount: Int? = nil, spacing: CGFloat? = nil) -> MosaicLayout {
        func cell(_ columns: Int) -> (width: CGFloat, height: CGFloat, gapX: CGFloat, gapY: CGFloat) {
            let gapX = spacing ?? Self.automaticGap(CGFloat(mosaicWidth) / (CGFloat(columns) + 0.02 * CGFloat(columns - 1)))
            let width = (CGFloat(mosaicWidth) - gapX * CGFloat(columns - 1)) / CGFloat(columns)
            let height = width / originalAspectRatio
            return (width, height, gapX, spacing ?? Self.automaticGap(height))
        }
        let budget = max(maximumCount ?? Int.max, 1)
        let target = min(max(thumbnailCount, 1), budget)
        let widest = max(Int(CGFloat(mosaicWidth) / Self.minimumThumbnailWidth), 1)
        var best: (columns: Int, rows: Int, score: CGFloat)?
        for columns in 1...widest {
            let (width, height, _, gapY) = cell(columns)
            if columns > 1, width < Self.minimumThumbnailWidth { break }
            let ideal = CGFloat(columns) * originalAspectRatio / aspect
            for rows in Set([Int(ideal.rounded(.down)), Int(ideal.rounded(.up)), budget / columns].map { max($0, 1) })
            where rows <= budget / columns {
                let canvasHeight = CGFloat(rows) * height + gapY * CGFloat(rows - 1)
                let aspectError = abs(CGFloat(mosaicWidth) / canvasHeight / aspect - 1)
                let countError = abs(CGFloat(rows * columns - target)) / CGFloat(target)
                let score = 2 * aspectError + countError
                if best.map({ (score, columns, rows) < ($0.score, $0.columns, $0.rows) }) ?? true {
                    best = (columns, rows, score)
                }
            }
        }
        let (columns, rows) = best.map { ($0.columns, $0.rows) } ?? (1, 1)
        let (width, height, gapX, gapY) = cell(columns)
        let size = CGSize(width: width, height: height)
        var positions: [(x: Int, y: Int)] = []
        positions.reserveCapacity(rows * columns)
        for row in 0..<rows {
            for column in 0..<columns {
                positions.append((x: Int(CGFloat(column) * (size.width + gapX)),
                                  y: Int(CGFloat(row) * (size.height + gapY))))
            }
        }
        return MosaicLayout(
            rows: rows, cols: columns, thumbnailSize: size, positions: positions, thumbCount: positions.count,
            thumbnailSizes: Array(repeating: size, count: positions.count),
            mosaicSize: CGSize(width: CGFloat(mosaicWidth),
                               height: CGFloat(rows) * size.height + gapY * CGFloat(rows - 1)))
    }

    /// `.custom`, the MosaicKit 1.19 algorithm (I-53): small tiles, a centered band of large
    /// ones, small tiles again, each about a third of the mosaic height. Of the grids holding
    /// 0.5× to 2.5× the requested count, the closest wins; without one the request shrinks.
        func calculateCustomLayout(
        originalAspectRatio: CGFloat,
        thumbnailCount: Int,
        mosaicWidth: Int,
        mosaicAspectRatio: AspectRatio,
        spacing: CGFloat? = nil
    ) -> MosaicLayout {
        
        let targetCountRange = Int(Double(thumbnailCount) * 0.5)...Int(Double(thumbnailCount) * 2.5)
        let mosaicWidthF = CGFloat(mosaicWidth)
        let mosaicHeightF = mosaicWidthF / mosaicAspectRatio.ratio
        let zoneHeight = mosaicHeightF / 3.0

        // Padding between thumbnails
        // The grid is chosen with 1.19's 4 px when spacing is automatic.
        let horizontalPadding: CGFloat = spacing ?? 4
        let verticalPadding: CGFloat = spacing ?? 4

        // Ratio between large and small thumbs based on mosaic A/R
        func sizeRatio(for aspect: CGFloat) -> CGFloat {
            switch aspect {
            case let a where a >= 2.0: return 2.0
            case let a where a >= 1.6: return 1.6
            case let a where a >= 1.33: return 1.33
            default: return 1.25
            }
        }

        let sizeRatio = sizeRatio(for: mosaicAspectRatio.ratio)

        var bestLayout: MosaicLayout?
        var bestThumbDiff: Int = Int.max
        let maxSmallRows = max(8, Int(thumbnailCount/10))
        for smallRows in 1...maxSmallRows {
            let smallThumbHeight = (zoneHeight - verticalPadding * CGFloat(smallRows - 1)) / CGFloat(smallRows)
            let largeThumbHeight = smallThumbHeight * sizeRatio

            // Guard added to 1.19: with the gaps filling the zone, `midRows` was 0/0 and trapped.
            guard smallThumbHeight > 0 else { continue }
            let midRows = Int((zoneHeight - verticalPadding * CGFloat(smallRows - 1)) / largeThumbHeight)
            // Guards added to 1.19: these inputs trapped.
            guard midRows >= 0 else { continue }
            // Compute how many thumbs fit per row, adjusting for padding
            let smallThumbWidth = smallThumbHeight * originalAspectRatio
            let maxSmallCols = Int((mosaicWidthF + horizontalPadding) / (smallThumbWidth + horizontalPadding))
            guard maxSmallCols >= 1 else { continue }
            let exactSmallThumbWidth = (mosaicWidthF - (CGFloat(maxSmallCols - 1) * horizontalPadding)) / CGFloat(maxSmallCols)
            let exactSmallThumbHeight = exactSmallThumbWidth / originalAspectRatio
            let largeThumbWidth = exactSmallThumbWidth * sizeRatio
            let exactLargeThumbHeight = largeThumbWidth / originalAspectRatio
            let maxLargeCols = Int((mosaicWidthF + horizontalPadding) / (largeThumbWidth + horizontalPadding))
            // Total thumbnails
            let smallThumbCount = maxSmallCols * smallRows * 2
            let largeThumbCount = maxLargeCols * midRows
            let totalCount = smallThumbCount + largeThumbCount
            if !targetCountRange.contains(totalCount) { continue }
            var positions: [Position] = []
            var sizes: [CGSize] = []
            positions.reserveCapacity(totalCount)
            sizes.reserveCapacity(totalCount)

            var yCursor: CGFloat = 0

            // Top small rows
            for _ in 0..<smallRows {
                for col in 0..<maxSmallCols {
                    let x = CGFloat(col) * (exactSmallThumbWidth + horizontalPadding)
                    positions.append(Position(x: Int(x), y: Int(yCursor)))
                    sizes.append(CGSize(width: exactSmallThumbWidth, height: exactSmallThumbHeight))
                }
                yCursor += exactSmallThumbHeight + verticalPadding
            }

            // Middle large rows
            for _ in 0..<midRows {
                // Calculate total width of large thumbnails in this row
                let totalLargeWidth = largeThumbWidth * CGFloat(maxLargeCols)
                // Calculate starting x position to center the row
                let startX = (mosaicWidthF - totalLargeWidth - (CGFloat(maxLargeCols - 1) * horizontalPadding)) / 2
                var currentX = startX
                
                for _ in 0..<maxLargeCols {
                    positions.append(Position(x: Int(currentX), y: Int(yCursor)))
                    sizes.append(CGSize(width: largeThumbWidth, height: exactLargeThumbHeight))
                    currentX += largeThumbWidth + horizontalPadding
                }
                yCursor += exactLargeThumbHeight + verticalPadding
            }

            // Bottom small rows
            for _ in 0..<smallRows {
                for col in 0..<maxSmallCols {
                    let x = CGFloat(col) * (exactSmallThumbWidth + horizontalPadding)
                        positions.append(Position(x: Int(x), y: Int(yCursor)))
                    sizes.append(CGSize(width: exactSmallThumbWidth, height: exactSmallThumbHeight))
                }
                yCursor += exactSmallThumbHeight + verticalPadding
            }

            let thumbDiff = abs(totalCount - thumbnailCount)
            if thumbDiff < bestThumbDiff {
                bestThumbDiff = thumbDiff

                bestLayout = MosaicLayout(
                    rows: smallRows * 2 + midRows,
                    cols: max(maxSmallCols, maxLargeCols),
                    thumbnailSize: CGSize(width: exactSmallThumbWidth, height: exactSmallThumbHeight),
                    positions: positions.map {(x: $0.x, y: $0.y) },
                    thumbCount: totalCount,
                    thumbnailSizes: sizes,
                    mosaicSize: CGSize(width: CGFloat(Int(mosaicWidthF)), height: CGFloat(Int(yCursor - verticalPadding)))
                )
            }
        }
        if (bestLayout == nil)
        {
            logger.debug("Staring another round")
            let newThumbCount = Int(Double(thumbnailCount) * 0.8)
            if newThumbCount <= 4
            {
                return fittedClassicLayout(originalAspectRatio: originalAspectRatio, thumbnailCount: 4,
                                           mosaicWidth: mosaicWidth, aspect: mosaicAspectRatio.ratio, spacing: spacing)
            }
            return calculateCustomLayout(originalAspectRatio: originalAspectRatio, thumbnailCount: newThumbCount, mosaicWidth: mosaicWidth, mosaicAspectRatio: mosaicAspectRatio, spacing: spacing)
        }
        return bestLayout!
    }

    /// Fits the grid of a `.custom` layout into a canvas of its width and `height` pixels (I-53).
    ///
    /// The grid is scaled to fit. With automatic spacing, blank space then goes into the gaps:
    /// each row's own up to 5 % of its frame width, and the gaps between rows up to 5 % of the
    /// small frame height. What remains is split into equal margins, and rows stay centered.
    ///
    /// - Parameter spacing: The gap to enforce; `nil` for automatic.
    func fitted(_ layout: MosaicLayout, toHeight height: Int, spacing: CGFloat? = nil) -> MosaicLayout {
        // The grid's rows, top to bottom, as ranges of tile indices.
        var rows: [Range<Int>] = []
        for index in layout.positions.indices where index == 0 || layout.positions[index].y != layout.positions[index - 1].y {
            let end = layout.positions[index...].firstIndex { $0.y != layout.positions[index].y } ?? layout.positions.count
            rows.append(index..<end)
        }
        guard height > 0, let first = rows.first else { return layout }
        let width = layout.mosaicSize.width
        let target = CGFloat(height)
        let rowHeights = rows.map { layout.thumbnailSizes[$0.lowerBound].height }
        let tilesHeight = rowHeights.reduce(0, +)
        let rowGaps = CGFloat(rows.count - 1)
        let columnGap = spacing ?? Self.automaticGap(layout.thumbnailSize.width)
        let rowGapBase = spacing ?? Self.automaticGap(layout.thumbnailSize.height)
        var scale = (target - rowGaps * rowGapBase) / tilesHeight
        for row in rows {
            let tiles = row.reduce(0) { $0 + layout.thumbnailSizes[$1].width }
            scale = min(scale, (width - CGFloat(row.count - 1) * columnGap) / tiles)
        }
        guard scale > 0, scale.isFinite else { return layout }
        /// `base` widened to take up `free` pixels over `count` gaps, within 5 % of `side`.
        func opened(_ base: CGFloat, free: CGFloat, over count: CGFloat, side: CGFloat) -> CGFloat {
            guard spacing == nil, count > 0 else { return base }
            return max(min(base + (max(free, 0) / count).rounded(.down), Self.maximumGap(side)), base)
        }
        let rowGap = opened(rowGapBase, free: target - tilesHeight * scale - rowGaps * rowGapBase,
                            over: rowGaps, side: layout.thumbnailSize.height * scale)

        var positions: [(x: Int, y: Int)] = []
        positions.reserveCapacity(layout.positions.count)
        var y = max((target - tilesHeight * scale - rowGaps * rowGap) / 2, 0)
        for (row, rowHeight) in zip(rows, rowHeights) {
            let tiles = row.reduce(0) { $0 + layout.thumbnailSizes[$1].width } * scale
            let gaps = CGFloat(row.count - 1)
            let gap = opened(columnGap, free: width - tiles - gaps * columnGap, over: gaps,
                             side: layout.thumbnailSizes[row.lowerBound].width * scale)
            var x = max((width - tiles - gaps * gap) / 2, 0)
            for index in row {
                positions.append((x: Int(x), y: Int(y)))
                x += layout.thumbnailSizes[index].width * scale + gap
            }
            y += rowHeight * scale + rowGap
        }
        func scaled(_ size: CGSize) -> CGSize { CGSize(width: size.width * scale, height: size.height * scale) }
        return MosaicLayout(
            rows: layout.rows, cols: layout.cols, thumbnailSize: scaled(layout.thumbnailSize),
            positions: positions, thumbCount: layout.thumbCount,
            thumbnailSizes: layout.thumbnailSizes.map(scaled),
            mosaicSize: CGSize(width: width, height: target))
    }
}
