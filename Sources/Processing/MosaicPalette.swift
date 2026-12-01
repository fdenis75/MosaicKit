import CoreGraphics
import Foundation
import simd

/// The movie-color background: which frames count, which colors represent the movie, and the
/// mesh gradient painted from them. Pure functions; colors are sRGB `0...1`, pixels `0...255`.
enum MosaicPalette {

    private static let colorCount = 5
    private static let sampleSize = (width: 24, height: 14)
    private static let maximumPixels = 20_000
    private static let clusterCount = 12
    private static let iterations = 10
    private static let mergeDistance: Float = 8      // ΔE in CIELAB
    private static let lightnessRange: ClosedRange<Float> = 15...90
    /// Below this share of mid tones, a movie is its dark and light tones.
    private static let minimumMidShare = 0.1
    private static let center = SIMD2<Float>(0.45, 0.55)

    // MARK: - Samples

    /// A few hundred pixels standing for one frame.
    static func samples(of image: CGImage) -> [SIMD3<UInt8>] {
        let (width, height) = sampleSize
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return [] }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return [] }
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        return (0..<(width * height)).map { SIMD3(bytes[$0 * 4], bytes[$0 * 4 + 1], bytes[$0 * 4 + 2]) }
    }

    /// The tiles taken between 25 % and 75 % of the movie; every tile when none is, or when the
    /// duration is unknown.
    static func windowIndices(times: [Double], duration: Double?) -> Set<Int> {
        let all = Set(times.indices)
        guard let duration, duration > 0 else { return all }
        let window = (duration * 0.25)...(duration * 0.75)
        let inside = all.filter { window.contains(times[$0]) }
        return inside.isEmpty ? all : inside
    }

    // MARK: - Dominant colors

    /// Five colors by largest share, used as found. Very dark and very light tones are left out
    /// unless the dark ones, or the light ones, together cover more than half of the pixels, or
    /// there is hardly anything else. Fewer distinct colors are repeated.
    static func dominantColors(from pixels: [SIMD3<UInt8>]) -> [SIMD3<Float>] {
        guard !pixels.isEmpty else { return [] }
        let step = (pixels.count + maximumPixels - 1) / maximumPixels
        let points = stride(from: 0, to: pixels.count, by: step).map { index -> SIMD3<Float> in
            let pixel = pixels[index]
            return lab(SIMD3(Float(pixel.x), Float(pixel.y), Float(pixel.z)) / 255)
        }

        let groups = merged(clusters(points))
        // By tone, not by group: dark scenes often split into several groups.
        func share(_ isTone: (Float) -> Bool) -> Double {
            Double(groups.filter { isTone($0.color.x) }.reduce(0) { $0 + $1.count }) / Double(points.count)
        }
        let isDark = { (lightness: Float) in lightness < lightnessRange.lowerBound }
        let isLight = { (lightness: Float) in lightness > lightnessRange.upperBound }
        let keepAll = share(lightnessRange.contains) < minimumMidShare
        let keepDark = share(isDark) > 0.5, keepLight = share(isLight) > 0.5
        let kept = keepAll ? groups : groups.filter {
            lightnessRange.contains($0.color.x)
                || (keepDark && isDark($0.color.x)) || (keepLight && isLight($0.color.x))
        }
        let ranked = kept.sorted { a, b in
            if a.count != b.count { return a.count > b.count }
            return (a.color.x, a.color.y, a.color.z) < (b.color.x, b.color.y, b.color.z)
        }
        return (0..<colorCount).map { srgb(ranked[$0 % min(ranked.count, colorCount)].color) }
    }

    private struct Group {
        var color: SIMD3<Float>   // CIELAB
        var count: Int
    }

    /// k-means with farthest-point seeding, so the same pixels always give the same groups.
    private static func clusters(_ points: [SIMD3<Float>]) -> [Group] {
        let mean = points.reduce(SIMD3<Float>.zero, +) / Float(points.count)
        var centers = [points.min { simd_distance_squared($0, mean) < simd_distance_squared($1, mean) } ?? mean]
        var nearest = points.map { simd_distance_squared($0, centers[0]) }
        while centers.count < clusterCount {
            guard let farthest = nearest.indices.max(by: { nearest[$0] < nearest[$1] }), nearest[farthest] > 0 else { break }
            centers.append(points[farthest])
            for i in points.indices {
                nearest[i] = min(nearest[i], simd_distance_squared(points[i], points[farthest]))
            }
        }

        var counts = [Int](repeating: 0, count: centers.count)
        for _ in 0..<iterations {
            var sums = [SIMD3<Float>](repeating: .zero, count: centers.count)
            counts = [Int](repeating: 0, count: centers.count)
            for point in points {
                var best = 0
                var bestDistance = Float.greatestFiniteMagnitude
                for (i, center) in centers.enumerated() {
                    let distance = simd_distance_squared(point, center)
                    if distance < bestDistance { (best, bestDistance) = (i, distance) }
                }
                sums[best] += point
                counts[best] += 1
            }
            for i in centers.indices where counts[i] > 0 {
                centers[i] = sums[i] / Float(counts[i])
            }
        }
        return zip(centers, counts).compactMap { $1 > 0 ? Group(color: $0, count: $1) : nil }
    }

    /// Joins groups too close to be seen as different colors, largest first.
    private static func merged(_ groups: [Group]) -> [Group] {
        var result: [Group] = []
        for group in groups.sorted(by: { $0.count > $1.count }) {
            if let i = result.firstIndex(where: { simd_distance($0.color, group.color) < mergeDistance }) {
                let total = result[i].count + group.count
                result[i].color = (result[i].color * Float(result[i].count) + group.color * Float(group.count)) / Float(total)
                result[i].count = total
            } else {
                result.append(group)
            }
        }
        return result
    }

    // MARK: - Mesh

    /// A 3 × 3 mesh: the first color slightly off center, the other four at the corners ordered by
    /// hue, edge midpoints blending their corners. Interpolated in CIELAB, fully opaque.
    static func meshImage(colors: [SIMD3<Float>], side: Int) -> CGImage? {
        guard colors.count == colorCount, side > 1,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let points = colors.map(lab)
        let corners = points.dropFirst().sorted { atan2($0.z, $0.y) < atan2($1.z, $1.y) }
        let (topLeft, topRight, bottomRight, bottomLeft) = (corners[0], corners[1], corners[2], corners[3])
        let rows: [[SIMD3<Float>]] = [
            [topLeft, (topLeft + topRight) / 2, topRight],
            [(topLeft + bottomLeft) / 2, points[0], (topRight + bottomRight) / 2],
            [bottomLeft, (bottomLeft + bottomRight) / 2, bottomRight]
        ]

        // Quadratic Lagrange weights, after moving `middle` to the halfway point of the axis.
        func weights(_ t: Float, middle: Float) -> SIMD3<Float> {
            let u = pow(t, log(0.5) / log(middle))
            return SIMD3(2 * (u - 0.5) * (u - 1), -4 * u * (u - 1), 2 * u * (u - 0.5))
        }

        let columns = (0..<side).map { weights(Float($0) / Float(side - 1), middle: center.x) }
        var bytes = [UInt8](repeating: 255, count: side * side * 4)
        for y in 0..<side {
            let v = weights(Float(y) / Float(side - 1), middle: center.y)
            let column = (0..<3).map { c in rows[0][c] * v.x + rows[1][c] * v.y + rows[2][c] * v.z }
            for x in 0..<side {
                let u = columns[x]
                let color = srgb(column[0] * u.x + column[1] * u.y + column[2] * u.z) * 255
                let offset = (y * side + x) * 4
                bytes[offset] = UInt8(color.x.rounded())
                bytes[offset + 1] = UInt8(color.y.rounded())
                bytes[offset + 2] = UInt8(color.z.rounded())
            }
        }

        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: - Text

    /// Whether white text contrasts better than black over `background` under `tint` (RGBA).
    static func prefersLightText(over background: SIMD3<Float>, tint: SIMD4<Float>) -> Bool {
        let color = background + (SIMD3(tint.x, tint.y, tint.z) - background) * tint.w
        let luminance = simd_dot(linear(color), SIMD3<Float>(0.2126, 0.7152, 0.0722))
        return 1.05 / (luminance + 0.05) > (luminance + 0.05) / 0.05
    }

    // MARK: - Color conversion (sRGB <-> CIELAB, D65)

    private static let whitePoint = SIMD3<Float>(0.95047, 1, 1.08883)

    private static func linear(_ color: SIMD3<Float>) -> SIMD3<Float> {
        func channel(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return SIMD3(channel(color.x), channel(color.y), channel(color.z))
    }

    private static func lab(_ color: SIMD3<Float>) -> SIMD3<Float> {
        let c = linear(color)
        let xyz = SIMD3<Float>(0.4124 * c.x + 0.3576 * c.y + 0.1805 * c.z,
                               0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z,
                               0.0193 * c.x + 0.1192 * c.y + 0.9505 * c.z) / whitePoint
        func f(_ t: Float) -> Float { t > 0.008856 ? cbrt(t) : 7.787 * t + 16.0 / 116 }
        let (x, y, z) = (f(xyz.x), f(xyz.y), f(xyz.z))
        return SIMD3(116 * y - 16, 500 * (x - y), 200 * (y - z))
    }

    private static func srgb(_ lab: SIMD3<Float>) -> SIMD3<Float> {
        let y = (lab.x + 16) / 116
        func inverse(_ f: Float) -> Float { f > 0.206893 ? f * f * f : (f - 16.0 / 116) / 7.787 }
        let xyz = SIMD3(inverse(y + lab.y / 500), inverse(y), inverse(y - lab.z / 200)) * whitePoint
        let rgb = SIMD3<Float>(3.2406 * xyz.x - 1.5372 * xyz.y - 0.4986 * xyz.z,
                               -0.9689 * xyz.x + 1.8758 * xyz.y + 0.0415 * xyz.z,
                               0.0557 * xyz.x - 0.2040 * xyz.y + 1.0570 * xyz.z)
        func gamma(_ c: Float) -> Float {
            let c = min(max(c, 0), 1)
            return c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
        }
        return SIMD3(gamma(rgb.x), gamma(rgb.y), gamma(rgb.z))
    }
}
