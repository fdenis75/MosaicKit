import Foundation
import Testing

@testable import MosaicKit

/// `pinnedForBatch` (2.5.2, I-84): a client that generates a batch one video at a time gets the
/// names the batch entry points and `planOutputs(for:runDate:)` give. No decoding: the single
/// path derives every name from `plannedEntry(for:date:)` with `config.runDate`, which is what
/// these tests call.
struct BatchPinningTests {
  private let runDate = OutputPathCharacterizationTests.runDate
  private let root = URL(fileURLWithPath: "/Volumes/Out/Pin", isDirectory: true)

  private var batch: [VideoInput] {
    (1...12).map {
      VideoInput(canonicalID: UUID(), url: URL(fileURLWithPath: "/Movies/clip\($0).mp4"))
    }
  }

  private func mosaic() -> MosaicConfiguration {
    var config = MosaicConfiguration()
    config.outputdirectory = root
    config.outputDirectoryTemplate = "{year}-{month}-{day}/{index}/{time}"
    config.filenameTemplate = "{index}-{name}-{date:yyyyMMdd}-{time}"
    config.animationFilenameTemplate = "{index}-{name}-{date}-{time}"
    config.gifMode = .withMosaic
    return config
  }

  private func preview() -> PreviewConfiguration {
    var config = PreviewConfiguration()
    config.outputDirectory = root
    config.outputDirectoryTemplate = "{index}/{date}"
    config.filenameTemplate = "{index}-{name}-{time}"
    return config
  }

  @Test("A mosaic generated video by video with the pinned config is named as the batch plan")
  func mosaicMatchesPlan() {
    let videos = batch
    let plan = mosaic().planOutputs(for: videos, runDate: runDate)
    let pinned = mosaic().pinnedForBatch(videos, runDate: runDate)
    for (position, video) in videos.enumerated() {
      let single = pinned.plannedEntry(
        for: video, date: pinned.runDate ?? Date(), inspectDisk: false)
      let expected = plan.entries[position]
      #expect(single.outputs.map(\.url) == expected.outputs.map(\.url))
      #expect(single.output(.animation) != nil)
    }
    #expect(plan.entries[11].primary.url.lastPathComponent.hasPrefix("012-clip12-"))
  }

  @Test("The source-URL overload pins the same order as the video overload")
  func sourceOverload() {
    let videos = batch
    let byVideo = mosaic().pinnedForBatch(videos, runDate: runDate)
    let byURL = mosaic().pinnedForBatch(sources: videos.map(\.url), runDate: runDate)
    #expect(byURL.runDate == runDate)
    for video in videos {
      #expect(
        byVideo.resolvedFilename(
          originalFilename: video.outputBaseName, videoInput: video, referenceDate: nil)
          == byURL.resolvedFilename(
            originalFilename: video.outputBaseName, videoInput: video, referenceDate: nil))
    }
  }

  @Test("A preview generated video by video with the pinned config is named as the batch plan")
  func previewMatchesPlan() {
    let videos = batch
    let plan = preview().planOutputs(for: videos, runDate: runDate)
    let pinned = preview().pinnedForBatch(videos, runDate: runDate)
    for (position, video) in videos.enumerated() {
      let single = pinned.plannedEntry(
        for: video, date: pinned.runDate ?? Date(), inspectDisk: false)
      #expect(single.outputs.map(\.url) == plan.entries[position].outputs.map(\.url))
    }
  }

  @Test("Without pinning every file ranks 001 (today's behaviour)")
  func unpinnedKeepsBehaviour() {
    let videos = batch
    let config = mosaic()
    #expect(config.runDate == nil && config.batchRanks == nil)
    let last = config.plannedEntry(for: videos[11], date: runDate, inspectDisk: false)
    #expect(last.primary.url.lastPathComponent.hasPrefix("001-clip12-"))
  }

  @Test("The batch entry points keep a pinned date and order")
  func batchEntryPointsKeepPin() {
    let videos = batch
    let pinned = mosaic().pinnedForBatch(videos, runDate: runDate)
    let later = Array(videos.suffix(3))
    // What generateMosaicsforbatch does with the sub-list.
    let again = pinned.withRunDate().withBatch(later)
    #expect(again.runDate == runDate)
    #expect(again.batchRanks == pinned.batchRanks)
    let entry = again.plannedEntry(for: videos[11], date: again.runDate!, inspectDisk: false)
    #expect(entry.primary.url.lastPathComponent.hasPrefix("012-clip12-"))
    // An unpinned config still ranks by the list it is given.
    let fresh = mosaic().withRunDate().withBatch(later)
    #expect(fresh.batchRanks != pinned.batchRanks)
    let previewPinned = preview().pinnedForBatch(videos, runDate: runDate)
    #expect(previewPinned.withRunDate().withBatch(later).batchRanks == previewPinned.batchRanks)
    #expect(previewPinned.withRunDate().runDate == runDate)
  }
}
