import CoreGraphics

/// EXPERIMENT: a colored border marking which scene a thumbnail comes from.
enum SceneBorder {
    /// Red, blue, green, yellow, magenta, cyan, orange, purple; then repeats.
    private static let palette: [(CGFloat, CGFloat, CGFloat)] = [
        (1, 0.15, 0.15), (0.15, 0.4, 1), (0.1, 0.8, 0.25), (1, 0.85, 0),
        (1, 0.2, 0.8), (0, 0.85, 0.9), (1, 0.55, 0), (0.6, 0.3, 1),
    ]

    /// Wraps a frame stream, bordering frame `index` with the color of `groups[index]`.
    static func apply(
        to stream: AsyncThrowingStream<(Int, CGImage), Error>, groups: [Int]
    ) -> AsyncThrowingStream<(Int, CGImage), Error> {
        guard !groups.isEmpty else { return stream }
        let (bordered, continuation) = AsyncThrowingStream<(Int, CGImage), Error>.makeStream()
        let task = Task {
            do {
                for try await (index, image) in stream {
                    try Task.checkCancellation()
                    let result = groups.indices.contains(index) ? draw(on: image, group: groups[index]) : image
                    continuation.yield((index, result))
                }
                try Task.checkCancellation()
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
        return bordered
    }

    private static func draw(on image: CGImage, group: Int) -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.draw(image, in: bounds)
        let width = max(3, (CGFloat(min(image.width, image.height)) * 0.04).rounded())
        let (red, green, blue) = palette[group % palette.count]
        context.setStrokeColor(red: red, green: green, blue: blue, alpha: 1)
        context.setLineWidth(width)
        context.stroke(bounds.insetBy(dx: width / 2, dy: width / 2))
        return context.makeImage() ?? image
    }
}
