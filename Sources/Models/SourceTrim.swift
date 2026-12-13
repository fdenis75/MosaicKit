import Foundation

/// Requested exclusions, in whole seconds on the source timeline.
internal struct SourceTrim: Sendable {
  let first: Int
  let last: Int

  var isActive: Bool { first != 0 || last != 0 }
  var isValid: Bool { first >= 0 && last >= 0 }
  var token: String { isActive ? "trim-\(first)-\(last)" : "" }
  var nameSuffix: String { isActive ? "_\(token)" : "" }

  func distinguishingFilename(_ resolved: String) -> String {
    let filename = resolved as NSString
    let extensionSuffix = filename.pathExtension.isEmpty ? "" : "." + filename.pathExtension
    return filename.deletingPathExtension + nameSuffix + extensionSuffix
  }

  func window(in duration: Double) -> Range<Double>? {
    let start = Double(first)
    let end = duration - Double(last)
    guard isValid, end.isFinite, start < end else { return nil }
    return start..<end
  }
}
