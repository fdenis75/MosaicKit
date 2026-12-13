// S-0 spike for mosaic documents (PRD_MOSAIC_DOCUMENT_FORMAT.md). Not for merge.
//
// MOSAICKIT_SPIKE=/folder/of/videos  [MOSAICKIT_SPIKE_OUT=/folder]  [MOSAICKIT_SPIKE_BASELINE=1]
// swift test -c release --filter SpikeS0Tests

import AVFoundation
import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import MosaicKit

private let spikeFolder = TestEnvironment.string("MOSAICKIT_SPIKE")

@Suite(
  "S-0 spike (opt-in)", .serialized,
  .enabled(if: spikeFolder != nil, "Set MOSAICKIT_SPIKE=/path/to/videos"))
struct SpikeS0Tests {

  // MARK: - Plan

  /// Full grid of 1024 frames; tier k holds indices with i % stride[k] == 0 not in a coarser tier.
  static let gridCount = 1024
  static let strides = [16, 8, 4, 2, 1]
  static let longSides = [1024, 724, 512, 362, 256]
  static let tierQualities: [Double] = [0.6, 0.6, 0.55, 0.5, 0.5]

  static func tier(of index: Int) -> Int {
    strides.firstIndex { index % $0 == 0 } ?? (strides.count - 1)
  }

  static func gridTimes(duration: Double) -> [Double] {
    let start = 0.05 * duration
    let span = 0.9 * duration
    return (0..<gridCount).map { start + (Double($0) + 0.5) * span / Double(gridCount) }
  }

  // MARK: - Records

  struct FrameRecord: Codable {
    var index: Int
    var tier: Int
    var requested: Double
    var actual: Double
    var width: Int
    var height: Int
    var heicQ50: Int
    var heicQ60: Int
    var heicTier: Int
    var jpegQ50: Int
    var jpegQ70: Int
    var jpegQ85: Int
    var psnrHeicQ50: Double
    var psnrHeicQ60: Double
    var psnrJpegQ50: Double
    var psnrJpegQ70: Double
    var psnrJpegQ85: Double
    var encodeMsHeicTier: Double
    var decodeMsHeicTier: Double
  }

  struct VideoRecord: Codable {
    var file: String
    var duration: Double
    var displayWidth: Int
    var displayHeight: Int
    var codec: String
    var bitsPerComponent: Int?
    var transferFunction: String?
    var accurate: Bool
    var extractSecondsPerTier: [Double]
    var frames: [FrameRecord]
    var distinctActualTimes512: Int
    var distinctActualTimes1024: Int
    var dedupe512: DedupeRecord
    var compose300: ComposeRecord?
    var parallelEncodeSeconds512: Double
    var baselineSMosaicSeconds: Double?
  }

  struct DedupeRecord: Codable {
    var hashCandidates: Int
    var confirmedDuplicates: Int
    var exactTimeDuplicates: Int
  }

  struct ComposeRecord: Codable {
    var tiles: Int
    var canvasWidth: Int
    var decodeColdMs: Double
    var composeMs: Double
    var composeWarmMs: Double
    var composePlainMs: Double
    var outputWidth: Int
    var outputHeight: Int
  }

  // MARK: - Test

  @Test("Measure tiers, codecs, collisions, dedupe and compose")
  func measure() async throws {
    let folder = URL(fileURLWithPath: try #require(spikeFolder))
    let outFolder = URL(
      fileURLWithPath: TestEnvironment.string("MOSAICKIT_SPIKE_OUT")
        ?? FileManager.default.temporaryDirectory.appendingPathComponent("MosaicKitSpikeS0").path)
    try FileManager.default.createDirectory(at: outFolder, withIntermediateDirectories: true)

    let videos = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil
    )
    .filter { ["mp4", "mov", "m4v", "mkv"].contains($0.pathExtension.lowercased()) }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }

    var records: [VideoRecord] = []
    for url in videos {
      print("[spike] \(url.lastPathComponent)")
      let record = try await measureVideo(url, outFolder: outFolder)
      records.append(record)
      let data = try JSONEncoder().encode(records)
      try data.write(to: outFolder.appendingPathComponent("spike-s0.json"))
      try Self.summary(records).write(
        to: outFolder.appendingPathComponent("spike-s0.md"), atomically: true, encoding: .utf8)
    }
    print(Self.summary(records))
  }

  // MARK: - Per video

  private func measureVideo(_ url: URL, outFolder: URL) async throws -> VideoRecord {
    let asset = AVURLAsset(url: url)
    let duration = try await asset.load(.duration).seconds
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let natural = try await track.load(.naturalSize)
    let transform = try await track.load(.preferredTransform)
    let display = natural.applying(transform)
    let displayW = Int(abs(display.width).rounded())
    let displayH = Int(abs(display.height).rounded())
    let descriptions = try await track.load(.formatDescriptions)
    var codec = "?"
    var bits: Int?
    var transfer: String?
    if let fd = descriptions.first {
      let sub = CMFormatDescriptionGetMediaSubType(fd)
      codec = String(
        bytes: [24, 16, 8, 0].map { UInt8((sub >> $0) & 0xFF) }, encoding: .ascii) ?? "?"
      bits =
        (CMFormatDescriptionGetExtension(
          fd, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? NSNumber)?.intValue
      transfer =
        CMFormatDescriptionGetExtension(
          fd, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
    }

    let accurate = duration / 512 < 2
    let times = Self.gridTimes(duration: duration)
    let displayLong = max(displayW, displayH)

    var frames: [FrameRecord] = []
    var extractSeconds: [Double] = []
    var heicData: [Int: Data] = [:]  // tier-quality HEIC, standard capacity (T0–T3)
    var thumbs: [Int: [Float]] = [:]  // 64×64 RGB for dedupe, standard capacity
    var hashes: [Int: UInt64] = [:]
    var sources: [Int: (CGImage, Double)] = [:]

    for tier in 0..<Self.strides.count {
      let indices = (0..<Self.gridCount).filter { Self.tier(of: $0) == tier }
      let longSide = min(Self.longSides[tier], displayLong)
      let generator = AVAssetImageGenerator(asset: asset)
      generator.appliesPreferredTrackTransform = true
      generator.maximumSize = CGSize(width: longSide, height: longSide)
      let tolerance = accurate ? CMTime.zero : CMTime(seconds: 1, preferredTimescale: 600)
      generator.requestedTimeToleranceBefore = tolerance
      generator.requestedTimeToleranceAfter = tolerance

      let requested = indices.map { CMTime(seconds: times[$0], preferredTimescale: 600) }
      var byTime: [Double: Int] = [:]
      for (i, t) in zip(indices, requested) { byTime[t.seconds] = i }

      let clock = ContinuousClock()
      let start = clock.now
      var decoded: [(Int, CGImage, Double)] = []
      for await result in generator.images(for: requested) {
        switch result {
        case .success(let req, let image, let actual):
          guard let index = byTime[req.seconds] else { continue }
          decoded.append((index, image, actual.seconds))
        case .failure(let req, let error):
          Issue.record("\(url.lastPathComponent) t=\(req.seconds): \(error)")
        }
      }
      let elapsed = start.duration(to: clock.now)
      extractSeconds.append(Self.seconds(elapsed))
      print("[spike]   tier \(tier): \(decoded.count) frames in \(Self.seconds(elapsed)) s")

      for (index, image, actual) in decoded {
        let quality = Self.tierQualities[tier]
        let (heicTier, encodeMs) = try Self.timed { try Self.encode(image, .heic, quality) }
        let (_, decodeMs) = try Self.timed { try Self.decode(heicTier) }
        let heic50 = try Self.encode(image, .heic, 0.5)
        let heic60 = try Self.encode(image, .heic, 0.6)
        let jpeg50 = try Self.encode(image, .jpeg, 0.5)
        let jpeg70 = try Self.encode(image, .jpeg, 0.7)
        let jpeg85 = try Self.encode(image, .jpeg, 0.85)
        let reference = try Self.rgba(image)
        frames.append(
          FrameRecord(
            index: index, tier: tier, requested: times[index], actual: actual,
            width: image.width, height: image.height,
            heicQ50: heic50.count, heicQ60: heic60.count, heicTier: heicTier.count,
            jpegQ50: jpeg50.count, jpegQ70: jpeg70.count, jpegQ85: jpeg85.count,
            psnrHeicQ50: try Self.psnr(reference, Self.rgba(Self.decode(heic50))),
            psnrHeicQ60: try Self.psnr(reference, Self.rgba(Self.decode(heic60))),
            psnrJpegQ50: try Self.psnr(reference, Self.rgba(Self.decode(jpeg50))),
            psnrJpegQ70: try Self.psnr(reference, Self.rgba(Self.decode(jpeg70))),
            psnrJpegQ85: try Self.psnr(reference, Self.rgba(Self.decode(jpeg85))),
            encodeMsHeicTier: encodeMs, decodeMsHeicTier: decodeMs))
        if tier <= 3 {
          heicData[index] = heicTier
          sources[index] = (image, Self.tierQualities[tier])
          thumbs[index] = try Self.thumbnail64(image)
          hashes[index] = try Self.pHash(image)
        }
      }
    }
    frames.sort { $0.index < $1.index }

    let encodeClock = ContinuousClock()
    let encodeStart = encodeClock.now
    let pending = Array(sources.values)
    try await withThrowingTaskGroup(of: Int.self) { group in
      for (image, quality) in pending {
        nonisolated(unsafe) let image = image
        group.addTask { try Self.encode(image, .heic, quality).count }
      }
      for try await _ in group {}
    }
    let parallelEncode = Self.seconds(encodeStart.duration(to: encodeClock.now))
    sources.removeAll()

    let standard = frames.filter { $0.tier <= 3 }
    let dedupe = Self.dedupe(
      order: standard.map(\.index), thumbs: thumbs, hashes: hashes,
      actual: Dictionary(uniqueKeysWithValues: standard.map { ($0.index, $0.actual) }))

    let compose = try await composeTest(
      standard: standard, heic: heicData, aspect: Double(displayW) / Double(displayH),
      outFolder: outFolder, name: url.deletingPathExtension().lastPathComponent)

    var baseline: Double?
    if TestEnvironment.flag("MOSAICKIT_SPIKE_BASELINE") {
      baseline = try await baselineSMosaic(url)
    }

    return VideoRecord(
      file: url.lastPathComponent, duration: duration, displayWidth: displayW,
      displayHeight: displayH, codec: codec, bitsPerComponent: bits, transferFunction: transfer,
      accurate: accurate, extractSecondsPerTier: extractSeconds, frames: frames,
      distinctActualTimes512: Set(standard.map(\.actual)).count,
      distinctActualTimes1024: Set(frames.map(\.actual)).count,
      dedupe512: dedupe, compose300: compose, parallelEncodeSeconds512: parallelEncode,
      baselineSMosaicSeconds: baseline)
  }

  // MARK: - (c) compose 300 tiles from stored HEICs, on a 6K canvas

  private func composeTest(
    standard: [FrameRecord], heic: [Int: Data], aspect: Double, outFolder: URL, name: String
  ) async throws -> ComposeRecord? {
    let canvasWidth = 6016
    let layout = LayoutProcessor().calculateLayout(
      originalAspectRatio: aspect, mosaicAspectRatio: .widescreen, thumbnailCount: 300,
      mosaicWidth: canvasWidth, density: .s, layoutType: .classic)
    let tiles = layout.positions.count
    // T0–T2 (256 frames) + T3 frames, evenly spread, up to the cell count.
    let base = standard.filter { $0.tier <= 2 }.map(\.index)
    let t3 = standard.filter { $0.tier == 3 }.map(\.index)
    let need = tiles - base.count
    guard need >= 0, need <= t3.count else { return nil }
    let extra = (0..<need).map { t3[$0 * t3.count / max(need, 1)] }
    let chosen = (base + extra).sorted()
    let clock = ContinuousClock()
    let decodeStart = clock.now
    let images: [CGImage] = try await withThrowingTaskGroup(of: (Int, CGImage).self) { group in
      for (slot, index) in chosen.enumerated() {
        let data = heic[index]!
        group.addTask { (slot, try Self.decode(data)) }
      }
      var out = [CGImage?](repeating: nil, count: tiles)
      for try await (slot, image) in group { out[slot] = image }
      return out.compactMap { $0 }
    }
    let decodeMs = Self.seconds(decodeStart.duration(to: clock.now)) * 1000

    var config = MosaicConfiguration()
    config.width = canvasWidth
    config.layout.layoutType = .classic
    config.includeMetadata = false
    let processor = try MetalImageProcessor()

    func run(_ config: MosaicConfiguration) async throws -> (CGImage, Double) {
      let stream = AsyncThrowingStream<(Int, CGImage), Error> { continuation in
        for (i, image) in images.enumerated() where i < layout.positions.count {
          continuation.yield((i, image))
        }
        continuation.finish()
      }
      let start = clock.now
      let image = try await processor.generateMosaicStream(
        stream: stream, layout: layout, metadata: VideoMetadata(), config: config)
      return (image, Self.seconds(start.duration(to: clock.now)) * 1000)
    }
    let (image, composeMs) = try await run(config)
    let (_, warmMs) = try await run(config)
    var plain = config
    plain.layout.visual.addShadow = false
    plain.useMovieColorsForBg = false
    let (_, plainMs) = try await run(plain)

    let jpeg = try Self.encode(image, .jpeg, 0.8)
    try jpeg.write(to: outFolder.appendingPathComponent("\(name)-300tiles.jpg"))
    return ComposeRecord(
      tiles: tiles, canvasWidth: canvasWidth, decodeColdMs: decodeMs,
      composeMs: composeMs, composeWarmMs: warmMs, composePlainMs: plainMs, outputWidth: image.width,
      outputHeight: image.height)
  }

  // MARK: - Baseline: an S-density mosaic of the same video

  private func baselineSMosaic(_ url: URL) async throws -> Double {
    let outputDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("MosaicKitSpikeBaseline-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: outputDir) }
    var config = MosaicConfiguration(
      width: 5120, density: .s, format: .heif,
      layout: LayoutConfiguration(aspectRatio: .widescreen, layoutType: .classic),
      includeMetadata: true, useAccurateTimestamps: false, compressionQuality: 0.4,
      outputdirectory: outputDir)
    config.overwrite = true
    let video = try await VideoInput(from: url)
    let generator = try MetalMosaicGenerator()
    let clock = ContinuousClock()
    let start = clock.now
    _ = try await generator.generate(for: video, config: config)
    return Self.seconds(start.duration(to: clock.now))
  }

  // MARK: - (d) Level 1 dedupe: pHash candidates in a ±4 window, PSNR ≥ 40 dB at 64×64

  static func dedupe(
    order: [Int], thumbs: [Int: [Float]], hashes: [Int: UInt64], actual: [Int: Double]
  ) -> DedupeRecord {
    let sorted = order.sorted()
    var candidates = 0
    var confirmed = Set<Int>()
    for (a, i) in sorted.enumerated() {
      for b in (a + 1)..<min(a + 5, sorted.count) {
        let j = sorted[b]
        guard let hi = hashes[i], let hj = hashes[j] else { continue }
        if (hi ^ hj).nonzeroBitCount <= 10 {
          candidates += 1
          if let ti = thumbs[i], let tj = thumbs[j], psnr(ti, tj) >= 40 { confirmed.insert(j) }
        }
      }
    }
    let times = sorted.compactMap { actual[$0] }
    return DedupeRecord(
      hashCandidates: candidates, confirmedDuplicates: confirmed.count,
      exactTimeDuplicates: times.count - Set(times).count)
  }

  // MARK: - Image helpers

  static func encode(_ image: CGImage, _ type: UTType, _ quality: Double) throws -> Data {
    let data = NSMutableData()
    let dest = try #require(
      CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(
      dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    try #require(CGImageDestinationFinalize(dest))
    return data as Data
  }

  static func decode(_ data: Data) throws -> CGImage {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    return try #require(
      CGImageSourceCreateImageAtIndex(
        source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary))
  }

  static func rgba(_ image: CGImage, width: Int? = nil, height: Int? = nil) throws -> [Float] {
    let w = width ?? image.width
    let h = height ?? image.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let ctx = CGContext(
          data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
          space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
      else { return false }
      ctx.interpolationQuality = .high
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    try #require(ok)
    var rgb = [Float]()
    rgb.reserveCapacity(w * h * 3)
    for p in stride(from: 0, to: bytes.count, by: 4) {
      rgb.append(Float(bytes[p]))
      rgb.append(Float(bytes[p + 1]))
      rgb.append(Float(bytes[p + 2]))
    }
    return rgb
  }

  static func thumbnail64(_ image: CGImage) throws -> [Float] {
    try rgba(image, width: 64, height: 64)
  }

  static func psnr(_ a: [Float], _ b: [Float]) -> Double {
    guard a.count == b.count, !a.isEmpty else { return 0 }
    let mse = Double(vDSP.distanceSquared(a, b)) / Double(a.count)
    return mse == 0 ? 99 : 10 * log10(255 * 255 / mse)
  }

  /// 64-bit pHash: 32×32 grayscale, 2-D DCT-II, signs of the 8×8 low frequencies vs their median.
  static func pHash(_ image: CGImage) throws -> UInt64 {
    let n = 32
    var gray = [UInt8](repeating: 0, count: n * n)
    let ok = gray.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let ctx = CGContext(
          data: buffer.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { return false }
      ctx.interpolationQuality = .high
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
      return true
    }
    try #require(ok)
    let dct = try #require(vDSP.DCT(count: n, transformType: .II))
    var rows = [Float](repeating: 0, count: n * n)
    for r in 0..<n {
      let row = gray[(r * n)..<(r * n + n)].map(Float.init)
      rows.replaceSubrange((r * n)..<(r * n + n), with: dct.transform(row))
    }
    var coeffs = [Float](repeating: 0, count: n * n)
    for c in 0..<n {
      let col = (0..<n).map { rows[$0 * n + c] }
      let out = dct.transform(col)
      for r in 0..<n { coeffs[r * n + c] = out[r] }
    }
    var low = [Float]()
    for r in 0..<8 { for c in 0..<8 { low.append(coeffs[r * n + c]) } }
    let median = low.dropFirst().sorted()[31]
    var hash: UInt64 = 0
    for (i, v) in low.enumerated() where v > median { hash |= 1 << UInt64(i) }
    return hash
  }

  static func timed<T>(_ body: () throws -> T) rethrows -> (T, Double) {
    let clock = ContinuousClock()
    let start = clock.now
    let value = try body()
    return (value, seconds(start.duration(to: clock.now)) * 1000)
  }

  static func seconds(_ d: Duration) -> Double {
    Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
  }

  // MARK: - Summary

  static func summary(_ records: [VideoRecord]) -> String {
    func f(_ v: Double, _ d: Int = 1) -> String { String(format: "%.\(d)f", v) }
    func mean(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count) }
    var s = "# S-0 spike results\n\n## Videos\n\n"
    s += "| File | Duration | Display | Codec | Bits | Transfer | Accurate |\n|---|---|---|---|---|---|---|\n"
    for r in records {
      s += "| \(r.file) | \(f(r.duration / 60)) min | \(r.displayWidth)×\(r.displayHeight) | \(r.codec) | \(r.bitsPerComponent.map(String.init) ?? "–") | \(r.transferFunction ?? "–") | \(r.accurate) |\n"
    }
    s += "\n## Bytes per frame by tier (KB, mean) and PSNR (dB)\n\n"
    s += "| File | Tier | Long side | n | HEIC tier q | HEIC q0.5 (dB) | HEIC q0.6 (dB) | JPEG q0.5 (dB) | JPEG q0.7 (dB) | JPEG q0.85 (dB) | enc ms | dec ms |\n|---|---|---|---|---|---|---|---|---|---|---|---|\n"
    for r in records {
      for t in 0..<strides.count {
        let fr = r.frames.filter { $0.tier == t }
        guard let first = fr.first else { continue }
        let kb: ([Int]) -> String = { f(Double($0.reduce(0, +)) / Double($0.count) / 1024) }
        s += "| \(r.file) | T\(t) | \(max(first.width, first.height)) | \(fr.count) | \(kb(fr.map(\.heicTier))) | \(kb(fr.map(\.heicQ50))) (\(f(mean(fr.map(\.psnrHeicQ50))))) | \(kb(fr.map(\.heicQ60))) (\(f(mean(fr.map(\.psnrHeicQ60))))) | \(kb(fr.map(\.jpegQ50))) (\(f(mean(fr.map(\.psnrJpegQ50))))) | \(kb(fr.map(\.jpegQ70))) (\(f(mean(fr.map(\.psnrJpegQ70))))) | \(kb(fr.map(\.jpegQ85))) (\(f(mean(fr.map(\.psnrJpegQ85))))) | \(f(mean(fr.map(\.encodeMsHeicTier)))) | \(f(mean(fr.map(\.decodeMsHeicTier)), 2)) |\n"
      }
    }
    s += "\n## Document size, creation, collisions, dedupe, compose\n\n"
    s += "| File | Standard 512 (MB) | Full 1024 (MB) | Extract s (T0–T3) | Encode s serial / parallel (T0–T3) | S mosaic s | Distinct times 512 / 1024 | Dedupe cand. / confirmed / same time | Tiles | Decode ms | Compose ms (warm; no shadow+bg) |\n|---|---|---|---|---|---|---|---|---|---|---|\n"
    for r in records {
      let std = r.frames.filter { $0.tier <= 3 }
      let mb: ([FrameRecord]) -> String = {
        f(Double($0.map(\.heicTier).reduce(0, +)) / 1_048_576, 2)
      }
      let extract = r.extractSecondsPerTier.prefix(4).reduce(0, +)
      let encode = std.map(\.encodeMsHeicTier).reduce(0, +) / 1000
      let c = r.compose300
      s += "| \(r.file) | \(mb(std)) | \(mb(r.frames)) | \(f(extract)) | \(f(encode)) / \(f(r.parallelEncodeSeconds512)) | \(r.baselineSMosaicSeconds.map { f($0) } ?? "–") | \(r.distinctActualTimes512) / \(r.distinctActualTimes1024) | \(r.dedupe512.hashCandidates) / \(r.dedupe512.confirmedDuplicates) / \(r.dedupe512.exactTimeDuplicates) | \(c.map { String($0.tiles) } ?? "–") | \(c.map { f($0.decodeColdMs, 0) } ?? "–") | \(c.map { "\(f($0.composeMs, 0)) (\(f($0.composeWarmMs, 0)); \(f($0.composePlainMs, 0)))" } ?? "–") |\n"
    }
    return s
  }
}
