// Throwaway probe of the OS 27 MediaIntelligence video requests (macOS 27).
// Build: swiftc -O mediaintel_probe.swift -o mediaintel_probe ; Usage: mediaintel_probe <video>
import CoreMedia
import Foundation
import MediaIntelligence

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let asset = MediaIntelligenceVideoAsset(id: .init("probe"), kind: .url(url))
let t0 = Date()
let (keys, highs) = try await VideoAnalyzer.shared.analyze(asset, for: KeyFrameAnalysisRequest(), HighlightAnalysisRequest())
print(String(format: "wall=%.2fs", Date().timeIntervalSince(t0)))
switch keys { case .success(let k): print("keyframe result:", k.timestamp.seconds); case .failure(let e): print("keyframe error:", e) }
switch highs {
case .success(let h): print("highlights:", h.highlights.map { ($0.start.seconds, $0.end.seconds) }, "levels:", h.levels.count)
case .failure(let e): print("highlight error:", e)
}
