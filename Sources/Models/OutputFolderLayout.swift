import Foundation

/// Where an output's folder comes from (2.4.0).
///
/// ``automatic`` is the historical rule, so a configuration that doesn't set it behaves as before.
/// The others say it outright, which is what an app's settings screen wants to show.
public enum OutputFolderLayout: String, Codable, Sendable, CaseIterable, Hashable {
  /// A mosaic follows ``MosaicConfiguration/createOutputSubdirectory`` and
  /// ``MosaicConfiguration/outputDirectoryTemplate``: the base folder when the subdirectory is off,
  /// else the template, else `<base>/<configurationHash>`. A preview uses its template if it has
  /// one, else the base folder. A template that the rule ignores is reported by `planOutputs`.
  case automatic
  /// The base folder itself (`outputdirectory`, or the video's folder). Any folder template is ignored.
  case baseFolder
  /// `<base>/<configurationHash>`, the historical subfolder. Mosaics only. Any folder template is ignored.
  case configurationSubfolder
  /// The folder template, whatever ``MosaicConfiguration/createOutputSubdirectory`` says. It
  /// needs an `outputDirectoryTemplate`.
  case template
}

/// The rank of each source of a batch, for `{index}`. Keyed by the source's URL, so a plan made
/// from file URLs and the run that inspects them agree.
internal struct BatchRanks: Sendable, Hashable {
  private let ranks: [String: Int]
  let size: Int

  init(sources: [URL]) {
    var ranks: [String: Int] = [:]
    for (position, url) in sources.enumerated() where ranks[url.absoluteString] == nil {
      ranks[url.absoluteString] = position + 1
    }
    self.ranks = ranks
    self.size = sources.count
  }

  func rank(of url: URL) -> Int? { ranks[url.absoluteString] }
}
