// Throwaway measurement probe: AVAssetReader at 160x90 BGRA, per-frame change signals.
// Build: swiftc -O native_probe.swift -o native_probe
// Usage: native_probe <video> [csv-out]   prints decode+signal wall time; CSV: t,mad,lag,hist
import AVFoundation
import Foundation

let args = CommandLine.arguments
guard args.count >= 2 else { fatalError("usage") }
let asset = AVURLAsset(url: URL(fileURLWithPath: args[1]))
let track = try await asset.loadTracks(withMediaType: .video)[0]
let reader = try AVAssetReader(asset: asset)
let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: 160, kCVPixelBufferHeightKey as String: 90])
out.alwaysCopiesSampleData = false
reader.add(out)
let start = Date()
reader.startReading()
let lagN = 10, w = 160 * 90 * 4, bins = 64
var ring = [[UInt8]](repeating: [UInt8](repeating: 0, count: w), count: lagN)
var prev = [UInt8](repeating: 0, count: w), prevHist = [Float](repeating: 0, count: bins)
var n = 0
var csv = "t,mad,lag,hist\n"
while let sb = out.copyNextSampleBuffer() {
    guard let pb = CMSampleBufferGetImageBuffer(sb) else { continue }
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
    let bpr = CVPixelBufferGetBytesPerRow(pb)
    var cur = [UInt8](repeating: 0, count: w)
    for y in 0..<90 { memcpy(&cur[y * 640], base + y * bpr, 640) }
    CVPixelBufferUnlockBaseAddress(pb, .readOnly)
    var hist = [Float](repeating: 0, count: bins)
    var sMad = 0, sLag = 0
    let lagFrame = ring[n % lagN]
    for i in stride(from: 0, to: w, by: 4) {
        let l = (Int(cur[i]) * 29 + Int(cur[i + 1]) * 150 + Int(cur[i + 2]) * 77) >> 8   // luma
        hist[min(l >> 2, bins - 1)] += 1
        for c in 0..<3 {
            sMad += abs(Int(cur[i + c]) - Int(prev[i + c]))
            sLag += abs(Int(cur[i + c]) - Int(lagFrame[i + c]))
        }
    }
    let px = Float(160 * 90)
    var hd: Float = 0
    for b in 0..<bins { hd += abs(hist[b] - prevHist[b]) / px }
    if n > 0 {
        let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds
        csv += "\(t),\(Double(sMad) / Double(w / 4 * 3)),\(n >= lagN ? Double(sLag) / Double(w / 4 * 3) : 0),\(hd / 2)\n"
    }
    ring[n % lagN] = cur; prev = cur; prevHist = hist; n += 1
}
let dt = Date().timeIntervalSince(start)
print(String(format: "frames=%d wall=%.2fs (%.0f fps)", n, dt, Double(n) / dt))
if args.count > 2 { try csv.write(toFile: args[2], atomically: true, encoding: .utf8) }
