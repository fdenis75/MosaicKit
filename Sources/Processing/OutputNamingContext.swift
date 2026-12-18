import CryptoKit
import Foundation

/// What a name template can read about one video in one batch: the values of the source tokens
/// (`{parent}`, `{relativeDir}`, `{sourceExt}`, `{sourceId}`, `{sourceResolution}`), the batch
/// rank (`{index}`) and the run date (`{year}`, `{month}`, `{day}`, `{date:...}`).
///
/// Mosaic, animation and preview share it, so a token has one definition (2.4.0).
internal struct OutputNamingContext: Sendable {
  let video: VideoInput
  /// The run date: `{date}`, `{time}`, `{year}`, `{month}`, `{day}` and the default timestamp.
  let date: Date
  /// The folder the scan started from, when known: the configuration's `sourceRoot`, else the one the
  /// scan recorded on the video. `{relativeDir}` and the tree mirror read it.
  let sourceRoot: URL?
  /// 1-based position of the video in its batch, and the batch size (both 1 for a lone video).
  let rank: Int
  let batchSize: Int

  init(video: VideoInput, date: Date, sourceRoot: URL?, rank: Int = 1, batchSize: Int = 1) {
    self.video = video
    self.date = date
    self.sourceRoot = sourceRoot ?? video.sourceRoot
    self.rank = max(rank, 1)
    self.batchSize = max(batchSize, 1)
  }

  // MARK: Source

  /// The name of the video's immediate folder, sanitized; empty for a remote source.
  func parent(_ sanitization: NameSanitization) -> String {
    guard video.url.isFileURL else { return "" }
    let name = video.url.deletingLastPathComponent().lastPathComponent
    return name == "/" ? "" : sanitization.apply(to: name)
  }

  /// The folders between the source root and the video, outermost first, each sanitized;
  /// `nil` when there is no root, the source is remote, or the video is outside the root.
  func relativeComponents(_ sanitization: NameSanitization) -> [String]? {
    guard let root = sourceRoot, root.isFileURL, video.url.isFileURL else { return nil }
    let rootParts = root.standardizedFileURL.pathComponents
    let folderParts = video.url.deletingLastPathComponent().standardizedFileURL.pathComponents
    guard folderParts.count >= rootParts.count,
      Array(folderParts.prefix(rootParts.count)) == rootParts
    else { return nil }
    return folderParts.dropFirst(rootParts.count).map { sanitization.apply(to: $0) }
  }

  /// The source's file extension, lowercased and reduced to letters and digits.
  var sourceExtension: String {
    NameSanitization.strict.apply(to: video.url.pathExtension.lowercased())
  }

  /// 8 hex digits of the SHA-256 of the source's address: short, and stable while the source
  /// stays where it is. A file URL is standardized first.
  var sourceID: String {
    let address =
      video.url.isFileURL ? video.url.standardizedFileURL.absoluteString : video.url.absoluteString
    return SHA256.hash(data: Data(address.utf8)).prefix(4)
      .map { String(format: "%02x", $0) }.joined()
  }

  /// `1920x1080`, or `nil` when the dimensions are unknown.
  var sourceResolution: String? {
    guard let width = video.width, let height = video.height, width.isFinite, height.isFinite,
      width > 0, height > 0, width < 1e6, height < 1e6
    else { return nil }
    return "\(Int(width.rounded()))x\(Int(height.rounded()))"
  }

  /// The batch rank, zero-padded to at least three digits: `007`, and `0007` in a batch of 1000.
  var paddedRank: String {
    let width = max(3, String(batchSize).count)
    let digits = String(rank)
    return String(repeating: "0", count: max(0, width - digits.count)) + digits
  }

  // MARK: Values

  /// The values of the tokens that mosaic and preview templates share. `joiner` separates the
  /// folders of `{relativeDir}`: `/` in a folder template, `_` in a file name.
  func sharedValues(sanitization: NameSanitization, joiner: String) -> [String: String?] {
    [
      "parent": parent(sanitization),
      "relativeDir": relativeComponents(sanitization)?.joined(separator: joiner),
      "sourceExt": sourceExtension,
      "sourceId": sourceID,
      "sourceResolution": sourceResolution,
      "index": paddedRank,
      "year": OutputPathResolver.format(date, "yyyy"),
      "month": OutputPathResolver.format(date, "MM"),
      "day": OutputPathResolver.format(date, "dd"),
    ]
  }
}

extension VideoInput {
  /// A copy that remembers the folder a scan started from (`nil` forgets it).
  public func withSourceRoot(_ root: URL?) -> VideoInput {
    VideoInput(
      canonicalID: id, url: url, title: title, duration: duration, width: width, height: height,
      frameRate: frameRate, fileSize: fileSize, metadata: metadata, sourceRoot: root)
  }
}
