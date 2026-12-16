import Foundation

/// A problem with an output path that is not an error: the output is still written, but where or
/// how the caller probably did not mean. ``MosaicConfiguration/planOutputs(for:runDate:)`` and
/// ``PreviewConfiguration/planOutputs(for:runDate:)`` report them before anything runs.
public enum OutputWarning: Sendable, Hashable, CustomStringConvertible {
  /// `outputDirectoryTemplate` starts with `/`, so it replaces the output folder instead of
  /// going under it (I-63). The associated value is the resolved folder.
  case absoluteDirectoryTemplate(String)
  /// The file name's own extension isn't the format's, so the format's was added after it (I-64):
  /// `clip.2020` becomes `clip.2020.heic`, `x.jpg` for a HEIC mosaic becomes `x.jpg.heic`.
  case extensionCorrected(literal: String, appended: String)
  /// A folder or file name segment is `..`: the output leaves the folder the template names.
  case parentDirectorySegment
  /// A folder or file name is over 255 UTF-8 bytes, which APFS and most volumes refuse.
  case nameTooLong(name: String, bytes: Int)

  public var description: String {
    switch self {
    case .absoluteDirectoryTemplate(let folder):
      return "The folder template is absolute: outputs go to \(folder), not under the output folder"
    case .extensionCorrected(let literal, let appended):
      return "The file name ends in .\(literal), not the format's .\(appended): .\(appended) was added"
    case .parentDirectorySegment:
      return "A path segment is '..': the output leaves the folder the template names"
    case .nameTooLong(let name, let bytes):
      return "\"\(name)\" is \(bytes) bytes long; file names are limited to 255"
    }
  }
}

/// The one place that turns a folder or file name template into a path (2.3.0).
///
/// `MosaicConfiguration`, `PreviewConfiguration`, the animation name and the thumbnail export all
/// resolve through it, so a rule (the `{root}` base, an absolute template, the extension, the
/// 255-byte limit) is written once. Token *values* stay with the configurations, because each
/// output kind has its own token set (`NamingToken`) and its own name sanitizer.
internal enum OutputPathResolver {
  /// The longest file or folder name that APFS, HFS+ and most network volumes accept, in UTF-8 bytes.
  static let maximumNameBytes = 255

  // MARK: Tokens

  /// Substitute `{token}` placeholders in `input` using the provided value map. Tokens whose value
  /// is `nil` resolve to an empty string. Unknown tokens are left untouched.
  static func applyTokens(to input: String, values: [String: String?]) -> String {
    var output = input
    for (key, value) in values {
      let placeholder = "{\(key)}"
      guard output.contains(placeholder) else { continue }
      output = output.replacingOccurrences(of: placeholder, with: value ?? "")
    }
    return output
  }

  // MARK: Dates

  /// `date` as `yyyy-MM-dd`: the `{date}` token.
  static func dateString(_ date: Date) -> String { format(date, "yyyy-MM-dd") }

  /// `date` as `HH-mm-ss` (filesystem-safe, no colons): the `{time}` token.
  static func timeString(_ date: Date) -> String { format(date, "HH-mm-ss") }

  /// `date` as `yyyy-MM-dd_HH-mm-ss`: the run timestamp in every default name.
  static func timestampString(_ date: Date) -> String { format(date, "yyyy-MM-dd_HH-mm-ss") }

  private static func format(_ date: Date, _ pattern: String) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = pattern
    return formatter.string(from: date)
  }

  // MARK: Folder

  /// Resolves a folder template under `root`.
  ///
  /// - The template is split on `/`; a component that resolves to nothing (a `nil` token) is
  ///   dropped.
  /// - `{root}` is the base wherever it appears; literal text around it is appended as a sub-path.
  /// - A template that starts with `/` and has no `{root}` is absolute: its first component
  ///   replaces `root` (I-63). Before 2.3.0 the empty first component was skipped before the
  ///   absolute test, so `/Volumes/Exports/{date}` landed *under* the root.
  /// - Unknown tokens stay as typed.
  static func directory(
    template: String, root: URL, values: [String: String?]
  ) -> (url: URL, warnings: [OutputWarning]) {
    let components = template.split(separator: "/", omittingEmptySubsequences: false).map(
      String.init)
    let isAbsolute = template.hasPrefix("/") && !components.contains { $0.contains("{root}") }

    var base: URL = root
    var trailing: [String] = []
    var sawRoot = false

    for component in components {
      // Replace tokens in this component; skip the component if it resolves to an empty string
      // (e.g. a nil token).
      let resolved = applyTokens(to: component, values: values)

      if !sawRoot && component.contains("{root}") {
        // Use the root itself; any literal text around {root} is appended as a sub-path.
        base = root
        let extra = resolved.replacingOccurrences(of: root.path, with: "")
        let trimmed = extra.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !trimmed.isEmpty { trailing.append(trimmed) }
        sawRoot = true
        continue
      }
      if resolved.isEmpty { continue }
      trailing.append(resolved)
    }

    var warnings: [OutputWarning] = []
    if isAbsolute { base = URL(fileURLWithPath: "/") }
    var result = base
    for part in trailing { result = result.appendingPathComponent(part) }
    if isAbsolute { warnings.append(.absoluteDirectoryTemplate(result.path)) }
    warnings.append(contentsOf: segmentWarnings(in: trailing))
    return (result, warnings)
  }

  // MARK: File name

  /// Resolves a file name template and makes sure the name ends in the format's extension.
  ///
  /// A template that ends in the format's extension (`jpg` and `jpeg`, `heic` and `heif` count as
  /// the same) is kept. Anything else gets `.<ext>` appended (I-64): no extension at all (the
  /// documented case), or one that is not the format's, which includes a dot inside the name
  /// (`clip.2020`) and a wrong literal (`x.jpg` for a HEIC mosaic). The file then always opens
  /// as what it holds.
  static func filename(
    template: String, values: [String: String?], fileExtension: String
  ) -> (name: String, warnings: [OutputWarning]) {
    var resolved = applyTokens(to: template, values: values)
    var warnings: [OutputWarning] = []
    let literal = (resolved as NSString).pathExtension
    if !extensionsMatch(literal, fileExtension) {
      if !literal.isEmpty {
        warnings.append(.extensionCorrected(literal: literal, appended: fileExtension))
      }
      resolved += ".\(fileExtension)"
    }
    warnings.append(contentsOf: segmentWarnings(in: [resolved]))
    return (resolved, warnings)
  }

  /// Whether two file extensions name the same format: case-insensitive, with the spellings
  /// `jpg`/`jpeg` and `heic`/`heif` the same.
  static func extensionsMatch(_ lhs: String, _ rhs: String) -> Bool {
    canonicalExtension(lhs) == canonicalExtension(rhs)
  }

  private static func canonicalExtension(_ value: String) -> String {
    switch value.lowercased() {
    case "jpeg": return "jpg"
    case "heif": return "heic"
    case let other: return other
    }
  }

  /// Warnings for `..` segments and over-long names among `names`.
  static func segmentWarnings(in names: [String]) -> [OutputWarning] {
    var warnings: [OutputWarning] = []
    for name in names {
      for segment in name.split(separator: "/", omittingEmptySubsequences: true) {
        if segment == ".." {
          if !warnings.contains(.parentDirectorySegment) {
            warnings.append(.parentDirectorySegment)
          }
        } else if segment.utf8.count > maximumNameBytes {
          warnings.append(.nameTooLong(name: String(segment), bytes: segment.utf8.count))
        }
      }
    }
    return warnings
  }

  // MARK: Names from the source

  /// Trims `name` from the front until it is at most `maximumBytes` UTF-8 bytes, so the video's
  /// own name (the end) survives and the front of a deep folder path goes first.
  static func trimmedFromFront(_ name: String, toBytes maximumBytes: Int) -> String {
    var result = name
    while result.utf8.count > maximumBytes { result.removeFirst() }
    return result
  }
}
