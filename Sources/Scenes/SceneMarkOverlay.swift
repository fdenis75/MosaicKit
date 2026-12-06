import Foundation
import CoreGraphics
import CoreText

/// Draws shot changes on a finished mosaic: a divider where the shot changes between consecutive
/// cells, a shot-number badge on the first cell of each shot, an optional cell border, and a header
/// line with the shot counts. Cell frames are in image pixels counted from the top-left.
enum SceneMarkOverlay {
    typealias CellFrame = CGRect

    /// `N shots (M shown)`.
    static func headerText(shotsTotal: Int, shotsShown: Int) -> String {
        "\(shotsTotal) shots (\(shotsShown) shown)"
    }

    /// The first cell of each run of cells showing one shot.
    static func badgeCells(shotIndexByCell: [Int]) -> [Int] {
        shotIndexByCell.indices.filter { $0 == 0 || shotIndexByCell[$0] != shotIndexByCell[$0 - 1] }
    }

    /// Thin rectangles centred on the edge where the shot changes between cell `i - 1` and `i`:
    /// a vertical line when both sit on one row, a horizontal one along the top of a cell that starts a row.
    static func dividerSegments(cells: [CellFrame], shotIndexByCell: [Int], thickness: CGFloat = 3) -> [CGRect] {
        guard cells.count == shotIndexByCell.count else { return [] }
        var segments: [CGRect] = []
        for i in cells.indices.dropFirst() where shotIndexByCell[i] != shotIndexByCell[i - 1] {
            let previous = cells[i - 1], next = cells[i]
            let sameRow = abs(next.minY - previous.minY) < min(previous.height, next.height) / 2 && next.minX >= previous.minX
            segments.append(sameRow
                ? CGRect(x: next.minX - thickness / 2, y: next.minY, width: thickness, height: next.height)
                : CGRect(x: next.minX, y: next.minY - thickness / 2, width: next.width, height: thickness))
        }
        return segments
    }

    /// The image with the marks drawn, or `nil` when there is nothing to mark (one shot or none, or no
    /// marking asked for), so callers keep the original untouched.
    static func apply(
        to image: CGImage,
        cells: [CellFrame],
        shotIndexByCell: [Int],
        marking: SceneMarking,
        headerText: String?,
        headerHeight: Int
    ) -> CGImage? {
        guard !marking.isEmpty, cells.count == shotIndexByCell.count, Set(shotIndexByCell).count > 1 else { return nil }
        let space = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let size = CGSize(width: image.width, height: image.height)
        context.draw(image, in: CGRect(origin: .zero, size: size))
        draw(on: context, size: size, cells: cells, shotIndexByCell: shotIndexByCell, marking: marking,
             headerText: headerText, headerHeight: headerHeight)
        return context.makeImage()
    }

    /// Draws the marks on `context`, a bitmap context of `size` with the usual bottom-left origin.
    static func draw(
        on context: CGContext,
        size: CGSize,
        cells: [CellFrame],
        shotIndexByCell: [Int],
        marking: SceneMarking,
        headerText: String? = nil,
        headerHeight: Int = 0
    ) {
        guard cells.count == shotIndexByCell.count, Set(shotIndexByCell).count > 1 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        // Work from the top-left like the layout does.
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

        if marking.contains(.border) {
            for (i, cell) in cells.enumerated() {
                let hue = CGFloat((shotIndexByCell[i] * 37) % 100) / 100
                context.setStrokeColor(color(hue: hue))
                context.setLineWidth(2)
                context.stroke(cell.insetBy(dx: 1, dy: 1))
            }
        }
        if marking.contains(.divider) {
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95))
            for segment in dividerSegments(cells: cells, shotIndexByCell: shotIndexByCell) { context.fill(segment) }
        }
        if marking.contains(.badge) {
            for i in badgeCells(shotIndexByCell: shotIndexByCell) {
                let cell = cells[i]
                let fontSize = min(max(cell.height * 0.12, 10), 28)
                drawPill("\(shotIndexByCell[i] + 1)", fontSize: fontSize, in: context,
                         anchor: CGPoint(x: cell.minX + 6, y: cell.minY + 6), fromRight: false)
            }
        }
        if let headerText, headerHeight > 0 {
            let fontSize = min(max(CGFloat(headerHeight) * 0.22, 10), 28)
            drawPill(headerText, fontSize: fontSize, in: context,
                     anchor: CGPoint(x: size.width - 6, y: 6), fromRight: true)
        }
    }

    private static func color(hue: CGFloat) -> CGColor {
        // A fixed-saturation hue wheel: neighbouring shots get clearly different borders.
        let h = hue * 6
        let x = 1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)
        let (r, g, b): (CGFloat, CGFloat, CGFloat) = switch Int(h) % 6 {
        case 0: (1, x, 0)
        case 1: (x, 1, 0)
        case 2: (0, 1, x)
        case 3: (0, x, 1)
        case 4: (x, 0, 1)
        default: (1, 0, x)
        }
        return CGColor(red: r, green: g, blue: b, alpha: 1)
    }

    /// A rounded dark pill with white text; `anchor` is its top-left, or its top-right when `fromRight`.
    private static func drawPill(_ text: String, fontSize: CGFloat, in context: CGContext, anchor: CGPoint, fromRight: Bool) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(red: 1, green: 1, blue: 1, alpha: 1),
        ]
        guard let attributed = CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary) else { return }
        let line = CTLineCreateWithAttributedString(attributed)
        let bounds = CTLineGetBoundsWithOptions(line, [])
        let padding = fontSize * 0.35
        let pill = CGRect(
            x: fromRight ? anchor.x - bounds.width - padding * 2 : anchor.x, y: anchor.y,
            width: bounds.width + padding * 2, height: fontSize + padding * 1.2)
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.65))
        context.addPath(CGPath(roundedRect: pill, cornerWidth: pill.height / 2, cornerHeight: pill.height / 2, transform: nil))
        context.fillPath()
        // Baseline: the text is centred on the pill's height.
        context.textPosition = CGPoint(x: pill.minX + padding - bounds.minX, y: pill.midY + fontSize * 0.35)
        CTLineDraw(line, context)
    }
}
