// Sparse probe: AVAssetImageGenerator at N samples per second + Vision feature-print distance.
// Build: swiftc -O sparse_probe.swift -o sparse_probe ; Usage: sparse_probe <video> <fps> <snap:0|1> [csv]
import AVFoundation
import Foundation
import Vision

let a = CommandLine.arguments
let asset = AVURLAsset(url: URL(fileURLWithPath: a[1]))
let fps = Double(a[2])!, snap = a[3] == "1"
let duration = try await asset.load(.duration).seconds
let gen = AVAssetImageGenerator(asset: asset)
gen.appliesPreferredTrackTransform = true
gen.maximumSize = CGSize(width: 320, height: 320)
if snap { gen.requestedTimeToleranceBefore = .positiveInfinity; gen.requestedTimeToleranceAfter = .positiveInfinity }
else { gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero }
let times = stride(from: 0.0, to: duration, by: 1 / fps).map { CMTime(seconds: $0, preferredTimescale: 600) }
var tGen = 0.0, tVis = 0.0, prev: VNFeaturePrintObservation? = nil
var csv = "t,actual,dist\n"; var n = 0
let tStart = Date()
for t in times {
    let g0 = Date()
    guard let r = try? await gen.image(at: t) else { continue }
    tGen += Date().timeIntervalSince(g0)
    let v0 = Date()
    let req = VNGenerateImageFeaturePrintRequest()
    try VNImageRequestHandler(cgImage: r.image).perform([req])
    let fp = req.results!.first!
    var d: Float = 0
    if let p = prev { try fp.computeDistance(&d, to: p) }
    prev = fp; tVis += Date().timeIntervalSince(v0); n += 1
    csv += "\(t.seconds),\(r.actualTime.seconds),\(d)\n"
}
print(String(format: "samples=%d total=%.2fs gen=%.2fs vision=%.2fs (%.1f ms/sample vision)", n, Date().timeIntervalSince(tStart), tGen, tVis, tVis / Double(n) * 1000))
if a.count > 4 { try csv.write(toFile: a[4], atomically: true, encoding: .utf8) }
