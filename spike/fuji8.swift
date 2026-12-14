import AVFoundation; import ImageIO; import UniformTypeIdentifiers
let longSides = [1024, 724, 512, 362]; let strides = [16, 8, 4, 2]
let asset = AVURLAsset(url: URL(fileURLWithPath: CommandLine.arguments[1]))
let d = try await asset.load(.duration).seconds
let times = (0..<1024).map { 0.05*d + (Double($0)+0.5)*0.9*d/1024 }
func to8(_ i: CGImage) -> CGImage {
  let c = CGContext(data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
  c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height)); return c.makeImage()!
}
func heif(_ imgs: [CGImage], _ q: Double) -> (Int, Double) {
  let t = CFAbsoluteTimeGetCurrent(); let m = NSMutableData()
  let dst = CGImageDestinationCreateWithData(m, UTType.heic.identifier as CFString, imgs.count, nil)!
  for i in imgs { CGImageDestinationAddImage(dst, i, [kCGImageDestinationLossyCompressionQuality: q] as CFDictionary) }
  _ = CGImageDestinationFinalize(dst); return (m.length, CFAbsoluteTimeGetCurrent() - t)
}
var tot = [0.5: 0, 0.6: 0]; var enc = 0.0
for k in 0..<4 {
  let idx = (0..<1024).filter { i in i % 2 == 0 && strides.firstIndex(where: { i % $0 == 0 }) == k }
  let g = AVAssetImageGenerator(asset: asset); g.appliesPreferredTrackTransform = true
  g.maximumSize = CGSize(width: longSides[k], height: longSides[k])
  g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
  var imgs: [CGImage] = []
  for await r in g.images(for: idx.map { CMTime(seconds: times[$0], preferredTimescale: 600) }) { if case .success(_, let i, _) = r { imgs.append(to8(i)) } }
  for q in [0.5, 0.6] { let (b, s) = heif(imgs, q); tot[q]! += b; if q == 0.5 { enc += s }; print("T\(k) q\(q): \(imgs.count) frames, \(b/1024/max(imgs.count,1)) KB/frame") }
}
print(String(format: "8-bit standard document: q0.5 %.2f MB, q0.6 %.2f MB, multi-image encode q0.5 %.1f s", Double(tot[0.5]!)/1048576, Double(tot[0.6]!)/1048576, enc))
