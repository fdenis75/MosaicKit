// Decode-only benchmark: AVAssetReader frame throughput for several output configurations.
// Build: swiftc -O decode_bench.swift -o decode_bench ; Usage: decode_bench <video> <mode>
// mode: bgra160 | yuv160 | yuvfull | native (no outputSettings: decoder default, usually full-size biplanar)
import AVFoundation
import Foundation

let url = URL(fileURLWithPath: CommandLine.arguments[1]); let mode = CommandLine.arguments[2]
let asset = AVURLAsset(url: url)
let track = try await asset.loadTracks(withMediaType: .video)[0]
let reader = try AVAssetReader(asset: asset)
var settings: [String: Any]? = nil
switch mode {
case "bgra160": settings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 160, kCVPixelBufferHeightKey as String: 90]
case "yuv160": settings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelBufferWidthKey as String: 160, kCVPixelBufferHeightKey as String: 90]
case "yuvfull": settings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
default: break
}
let out = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
reader.add(out)
let t0 = Date(); reader.startReading(); var n = 0
while let _ = out.copyNextSampleBuffer() { n += 1 }
let dt = Date().timeIntervalSince(t0)
print(String(format: "%@ frames=%d wall=%.2fs (%.0f fps)", mode, n, dt, Double(n) / dt))
