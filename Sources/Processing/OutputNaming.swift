import Foundation

/// Recognizes the file names MosaicKit gives its outputs by default.
///
/// A library scan that walks a folder tree must not feed its own mosaics, previews and
/// animations back in as sources: ``isGeneratedOutput(_:)`` tells them apart. The same parser finds
/// an earlier run's output when ``ExistingOutputPolicy/skip`` resumes a batch.
///
/// Only the *default* names are recognized (`<name>_mosaic_<yyyy-MM-dd_HH-mm-ss>.<ext>`,
/// `<name>_preview_<timestamp>.<ext>`, and the animation's `<size> -<mosaic name>.<ext>`). A name
/// that comes from a `filenameTemplate` is the caller's own and can't be recognized.
public enum OutputNaming {
  /// Whether `url`'s file name is a default mosaic, preview or animation name: a
  /// `_mosaic_` or `_preview_` marker, a run timestamp, an optional `_2`-style counter from
  /// ``ExistingOutputPolicy/uniqueSuffix``, and the extension of an image, animation or video
  /// MosaicKit writes.
  public static func isGeneratedOutput(_ url: URL) -> Bool {
    isGeneratedOutput(named: url.lastPathComponent)
  }

  /// ``isGeneratedOutput(_:)`` for a bare file name.
  public static func isGeneratedOutput(named fileName: String) -> Bool {
    guard !fileName.hasPrefix(".mosaickit-"), let parsed = DefaultName(fileName) else {
      return false
    }
    return writtenExtensions.contains(parsed.fileExtension.lowercased())
  }

  /// Every extension MosaicKit writes: `OutputFormat`, `AnimatedFormat` and `VideoFormat`.
  private static let writtenExtensions: Set<String> = [
    "heic", "jpg", "png", "webp", "gif", "heics", "mp4", "mov", "m4v",
  ]

  /// A default output name taken apart: everything before the marker, the marker, the run
  /// timestamp, the uniqueness counter if any, and the extension.
  struct DefaultName: Equatable {
    /// `_mosaic_` or `_preview_`.
    let marker: String
    /// What precedes the marker: the sanitized source name, the `fullPathInName` path, an
    /// animation's `small -` prefix.
    let stem: String
    /// `yyyy-MM-dd_HH-mm-ss`.
    let timestamp: String
    /// The `_N` of ``ExistingOutputPolicy/uniqueSuffix``, `nil` for the bare name.
    let counter: Int?
    /// Without the dot, in the file's own case.
    let fileExtension: String

    init?(_ fileName: String) {
      let ns = fileName as NSString
      let ext = ns.pathExtension
      guard !ext.isEmpty else { return nil }
      let base = ns.deletingPathExtension
      var found: (marker: String, stem: String, timestamp: String, counter: Int?)?
      for marker in ["_mosaic_", "_preview_"] {
        guard let range = base.range(of: marker, options: .backwards) else { continue }
        let rest = String(base[range.upperBound...])
        guard let parts = Self.timestampAndCounter(rest) else { continue }
        found = (marker, String(base[..<range.lowerBound]), parts.timestamp, parts.counter)
        break
      }
      guard let found else { return nil }
      self.marker = found.marker
      self.stem = found.stem
      self.timestamp = found.timestamp
      self.counter = found.counter
      self.fileExtension = ext
    }

    /// `yyyy-MM-dd_HH-mm-ss` followed by nothing, or by `_` and digits.
    private static func timestampAndCounter(_ text: String) -> (timestamp: String, counter: Int?)? {
      let shape = Array("dddd-dd-dd_dd-dd-dd")
      let characters = Array(text)
      guard characters.count >= shape.count else { return nil }
      for (character, kind) in zip(characters, shape) {
        if kind == "d" {
          guard character.isASCII, character.isNumber else { return nil }
        } else if character != kind {
          return nil
        }
      }
      let timestamp = String(characters[..<shape.count])
      if characters.count == shape.count { return (timestamp, nil) }
      guard characters[shape.count] == "_" else { return nil }
      let digits = String(characters[(shape.count + 1)...])
      guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
        let counter = Int(digits)
      else { return nil }
      return (timestamp, counter)
    }

    /// Whether `other` is the same default name from another run: same stem, marker and
    /// extension (case-insensitive), whatever its timestamp and counter.
    func isSameOutput(as other: DefaultName) -> Bool {
      stem == other.stem && marker == other.marker
        && fileExtension.lowercased() == other.fileExtension.lowercased()
    }
  }
}
