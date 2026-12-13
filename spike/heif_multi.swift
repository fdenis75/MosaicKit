import AVFoundation; import ImageIO; import UniformTypeIdentifiers
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let asset = AVURLAsset(url: url)
let d = try await asset.load(.duration).seconds
let g = AVAssetImageGenerator(asset: asset); g.appliesPreferredTrackTransform = true
g.maximumSize = CGSize(width: 512, height: 512)
let times = (0..<64).map { CMTime(seconds: 0.05*d + (Double($0)+0.5)*0.9*d/64, preferredTimescale: 600) }
var imgs: [CGImage] = []
for await r in g.images(for: times) { if case .success(_, let i, _) = r { imgs.append(i) } }
let opts = [kCGImageDestinationLossyCompressionQuality: 0.5] as CFDictionary
func now() -> Double { CFAbsoluteTimeGetCurrent() }
var t = now(); var single = 0
for i in imgs { let m = NSMutableData(); let dst = CGImageDestinationCreateWithData(m, UTType.heic.identifier as CFString, 1, nil)!; CGImageDestinationAddImage(dst, i, opts); _ = CGImageDestinationFinalize(dst); single += m.length }
let tSingle = now() - t
t = now(); let m = NSMutableData(); let dst = CGImageDestinationCreateWithData(m, UTType.heic.identifier as CFString, imgs.count, nil)!
for i in imgs { CGImageDestinationAddImage(dst, i, opts) }; _ = CGImageDestinationFinalize(dst)
let tMulti = now() - t
let src = CGImageSourceCreateWithData(m, nil)!
t = now(); for k in [0, 31, 63] { _ = CGImageSourceCreateImageAtIndex(src, k, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) }
let tDec = (now() - t) / 3
print(String(format: "64 frames @512: single files %.0f ms total (%.1f ms/frame), %d KB | one multi-image HEIF %.0f ms (%.1f ms/frame), %d KB, count=%d, random decode %.1f ms", tSingle*1000, tSingle*1000/64, single/1024, tMulti*1000, tMulti*1000/64, m.length/1024, CGImageSourceGetCount(src), tDec*1000))
