import Foundation

/// How the parts of a name that come from the source (the video's name, its folders) are made
/// safe to use in an output file or folder name (2.4.0).
///
/// Each configuration keeps the behavior it always had by default: a mosaic uses ``standard``, a
/// preview ``strict``. The setting applies to `{name}`, `{parent}`, `{relativeDir}`, to the
/// default names and to the folder path that ``MosaicConfiguration/fullPathInName`` puts in front.
/// It never touches the literal text of a template, which is yours.
///
/// Every level replaces `/` and the NUL character, because neither can be in a file name. The
/// 255-byte limit of a name applies at every level (`planOutputs` reports `.nameTooLong`).
public enum NameSanitization: String, Codable, Sendable, CaseIterable, Hashable {
  /// Keeps letters and digits (any script) and replaces every other character with `_`: spaces,
  /// dots, dashes and accents' marks included. `My Movie (2020).mp4` gives `My_Movie__2020_`.
  /// The preview default.
  case strict
  /// Replaces `/:@#$%^&*(){}[]|\<>?"'+,=!`~;` and spaces with `_`, and keeps dots, dashes and
  /// other letters. `My Movie (2020)` gives `My_Movie__2020_`; `clip-1.2` stays. The mosaic default.
  case standard
  /// Replaces only what a file name cannot hold on APFS, SMB and exFAT: `/ \ : * ? " < > |` and
  /// control characters. Spaces, dots, parentheses and non-ASCII letters stay: `My Movie (2020)`
  /// is unchanged.
  case minimal
  /// Replaces only `/` and NUL. The name is used as it is: use it when the source names are already
  /// known to be safe for the destination volume.
  case none

  private static let standardReplaced = CharacterSet(
    charactersIn: "/:@#$%^&*(){}[]|\\<>?\"'+,=!`~; ")
  private static let minimalReplaced = CharacterSet(charactersIn: "/\\:*?\"<>|")
    .union(.controlCharacters)

  /// `string` with this level's characters replaced by `_`.
  public func apply(to string: String) -> String {
    var result = String.UnicodeScalarView()
    for scalar in string.unicodeScalars {
      if replaces(scalar) {
        result.append("_")
      } else {
        result.append(scalar)
      }
    }
    return String(result)
  }

  private func replaces(_ scalar: Unicode.Scalar) -> Bool {
    if scalar == "/" || scalar.value == 0 { return true }
    switch self {
    case .strict: return !CharacterSet.alphanumerics.contains(scalar)
    case .standard: return Self.standardReplaced.contains(scalar)
    case .minimal: return Self.minimalReplaced.contains(scalar)
    case .none: return false
    }
  }
}
