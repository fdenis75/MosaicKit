import Foundation

/// What to do when an output's file already exists (2.3.0).
///
/// It replaces the two-state `overwrite` flag, which stays: `overwrite == true` is
/// ``overwrite``, `false` is ``skip``. A configuration saved before 2.3.0 has only `overwrite`
/// and decodes to one of those two.
///
/// "Exists" means a file of at least one byte. An empty file at the final path, which an
/// interrupted publication can leave, counts as absent and is replaced. The hidden
/// `.mosaickit-*` staging files are never an output.
///
/// With the default file name, which holds the run's timestamp, a later run never writes the same
/// name again, so ``skip`` and ``fail`` look for `<name>_mosaic_<timestamp>.<ext>` (or
/// `_preview_`) in the folder instead of the exact name. That is how a library is processed
/// incrementally with the default names. A `filenameTemplate` without `{date}` or `{time}` keeps
/// the exact-name check.
public enum ExistingOutputPolicy: String, Codable, Sendable, CaseIterable, Hashable {
  /// Leave the existing file alone and report it (the default). Nothing is decoded.
  case skip
  /// Replace the existing file atomically.
  case overwrite
  /// Write next to it under a free name: `name_2.heic`, `name_3.heic`, and so on. The name is
  /// claimed exclusively when the file is published, so concurrent runs get different names.
  case uniqueSuffix
  /// Throw ``MosaicError/fileExists(_:)`` before any decoding.
  case fail
  /// Leave an existing output only when its `<output>.mosaickit.json` manifest says it was made from
  /// the same source with the same ``MosaicConfiguration/configId``; otherwise make it again,
  /// replacing the file in place (2.4.0). A file with no readable manifest counts as changed.
  /// It needs `writeManifest`, which `validate()` enforces. A plan reports an unchanged output as
  /// ``PlannedOutputState/willSkip`` and a changed one as ``PlannedOutputState/willOverwrite``.
  ///
  /// Found like ``skip`` finds files: the exact name, or with a default name an earlier run's. A
  /// payload with this value is not readable by MosaicKit before 2.4.0.
  case skipIfUnchanged
}

/// What a generation did with the file at its output path.
public enum OutputDisposition: String, Codable, Sendable, CaseIterable, Hashable {
  /// A new file was written.
  case generated
  /// The file existed and was left as it was (``ExistingOutputPolicy/skip``). The result's URL
  /// is the existing file, which can have an earlier run's timestamp in its name.
  case skipped
  /// An earlier file was replaced (``ExistingOutputPolicy/overwrite``).
  case overwritten
  /// A file existed, so the output got a numeric suffix (``ExistingOutputPolicy/uniqueSuffix``).
  case renamed
}
