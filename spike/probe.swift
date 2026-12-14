import AVFoundation; import ImageIO; import UniformTypeIdentifiers
func now() -> Double { CFAbsoluteTimeGetCurrent() }
let longSides = [1024, 724, 512, 362]; let strides = [16, 8, 4, 2]
for path in CommandLine.arguments.dropFirst() {
  let asset = AVURLAsset(url: URL(fileURLWithPath: path))
  let d = try await asset.load(.duration).seconds
  let accurate = d / 512 < 2
  let times = (0..<1024).map { 0.05*d + (Double($0)+0.5)*0.9*d/1024 }
  // bit depth of one decoded frame and of its HEIC
  let g0 = AVAssetImageGenerator(asset: asset); g0.appliesPreferredTrackTransform = true; g0.maximumSize = CGSize(width: 1024, height: 1024)
  let (img, _) = try await g0.image(at: CMTime(seconds: times[512], preferredTimescale: 600))
  let m = NSMutableData(); let dst = CGImageDestinationCreateWithData(m, UTType.heic.identifier as CFString, 1, nil)!
  CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: 0.5] as CFDictionary); _ = CGImageDestinationFinalize(dst)
  let props = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(m, nil)!, 0, nil) as? [CFString: Any]
  // T0–T3 extracted concurrently
  let t = now()
  try await withThrowingTaskGroup(of: Int.self) { group in
    for k in 0..<4 {
      group.addTask {
        let idx = (0..<1024).filter { i in i % 2 == 0 && strides.firstIndex(where: { i % $0 == 0 }) == k }
        let g = AVAssetImageGenerator(asset: asset); g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: longSides[k], height: longSides[k])
        let tol = accurate ? CMTime.zero : CMTime(seconds: 1, preferredTimescale: 600)
        g.requestedTimeToleranceBefore = tol; g.requestedTimeToleranceAfter = tol
        var n = 0
        for await r in g.images(for: idx.map { CMTime(seconds: times[$0], preferredTimescale: 600) }) { if case .success = r { n += 1 } }
        return n
      }
    }
    var total = 0; for try await n in group { total += n }; print("  frames:", total)
  }
  print(URL(fileURLWithPath: path).lastPathComponent, "| frame bpc:", img.bitsPerComponent, "bpp:", img.bitsPerPixel, "| HEIC depth:", props?[kCGImagePropertyDepth] ?? "?", "| concurrent T0–T3 s:", String(format: "%.1f", now() - t))
}
