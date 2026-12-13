// S-0 (b): builds a test .mosaic file = baseline JPEG preview + store-only ZIP whose offsets
// include the JPEG prefix. Usage: swift make_mosaic.swift <video> <out.mosaic>
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count == 3 else { fatalError("usage: make_mosaic <video> <out.mosaic>") }
let videoURL = URL(fileURLWithPath: args[1])
let outURL = URL(fileURLWithPath: args[2])

// MARK: CRC-32 (IEEE)
let crcTable: [UInt32] = (0..<256).map { n in
  var c = UInt32(n)
  for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
  return c
}
func crc32(_ data: Data) -> UInt32 {
  var c: UInt32 = 0xFFFF_FFFF
  for b in data { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
  return c ^ 0xFFFF_FFFF
}

extension Data {
  mutating func le16(_ v: Int) { var x = UInt16(v).littleEndian; append(Data(bytes: &x, count: 2)) }
  mutating func le32(_ v: UInt32) { var x = v.littleEndian; append(Data(bytes: &x, count: 4)) }
}

// MARK: Frames
func encode(_ image: CGImage, _ type: UTType, _ q: Double) -> Data {
  let d = NSMutableData()
  let dest = CGImageDestinationCreateWithData(d, type.identifier as CFString, 1, nil)!
  CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: q] as CFDictionary)
  precondition(CGImageDestinationFinalize(dest))
  return d as Data
}

let asset = AVURLAsset(url: videoURL)
let duration = try await asset.load(.duration).seconds
let count = 64
let times = (0..<count).map { CMTime(seconds: 0.05 * duration + (Double($0) + 0.5) * 0.9 * duration / Double(count), preferredTimescale: 600) }
let gen = AVAssetImageGenerator(asset: asset)
gen.appliesPreferredTrackTransform = true
gen.maximumSize = CGSize(width: 512, height: 512)
var frames: [(Double, CGImage)] = []
for await r in gen.images(for: times) {
  if case .success(_, let image, let actual) = r { frames.append((actual.seconds, image)) }
}
frames.sort { $0.0 < $1.0 }

// MARK: Preview: 8×8 grid, 2560 px wide, baseline JPEG q0.8
let fw = frames[0].1.width, fh = frames[0].1.height
let cols = 8, rows = (frames.count + cols - 1) / cols
let tileW = 2560 / cols, tileH = tileW * fh / fw
let ctx = CGContext(data: nil, width: 2560, height: tileH * rows, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
for (i, (_, img)) in frames.enumerated() {
  let x = (i % cols) * tileW, y = (rows - 1 - i / cols) * tileH
  ctx.draw(img, in: CGRect(x: x, y: y, width: tileW, height: tileH))
}
let preview = encode(ctx.makeImage()!, .jpeg, 0.8)

// MARK: Entries
var entries: [(String, Data)] = []
var manifestFrames: [[String: Any]] = []
for (i, (t, img)) in frames.enumerated() {
  let name = String(format: "frames/t0/%04d.heic", i)
  entries.append((name, encode(img, .heic, 0.6)))
  manifestFrames.append(["id": i, "time": t, "tier": 0, "blob": name, "width": img.width, "height": img.height])
}
let manifest: [String: Any] = [
  "format": "com.mosaickit.document", "formatVersion": 1,
  "generator": ["name": "MosaicKit-S0-spike"],
  "preview": ["offset": 0, "length": preview.count],
  "frames": manifestFrames,
]
entries.insert(("manifest.json", try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])), at: 0)

// MARK: Write JPEG + store-only ZIP, 64-byte aligned data, absolute offsets
var out = preview
var central = Data()
for (name, data) in entries {
  let offset = out.count
  let nameData = name.data(using: .utf8)!
  let fixed = 30 + nameData.count
  var pad = (64 - (offset + fixed + 4) % 64) % 64  // extra field header is 4 bytes
  let extraLen = 4 + pad
  pad = extraLen - 4
  let crc = crc32(data)
  out.le32(0x0403_4B50); out.le16(10); out.le16(0); out.le16(0); out.le16(0); out.le16(0x21)
  out.le32(crc); out.le32(UInt32(data.count)); out.le32(UInt32(data.count))
  out.le16(nameData.count); out.le16(extraLen)
  out.append(nameData)
  out.le16(0xA220); out.le16(pad); out.append(Data(count: pad))  // padding extra field
  precondition(out.count % 64 == 0)
  out.append(data)
  central.le32(0x0201_4B50); central.le16(10); central.le16(10); central.le16(0); central.le16(0)
  central.le16(0); central.le16(0x21); central.le32(crc); central.le32(UInt32(data.count)); central.le32(UInt32(data.count))
  central.le16(nameData.count); central.le16(0); central.le16(0); central.le16(0); central.le16(0)
  central.le32(0); central.le32(UInt32(offset)); central.append(nameData)
}
let cdOffset = out.count
out.append(central)
out.le32(0x0605_4B50); out.le16(0); out.le16(0); out.le16(entries.count); out.le16(entries.count)
out.le32(UInt32(central.count)); out.le32(UInt32(cdOffset)); out.le16(0)
try out.write(to: outURL)
print("wrote \(outURL.path): \(out.count) bytes, preview \(preview.count), \(entries.count) entries")
