import Foundation
import Testing

@testable import MosaicKit

/// Pins the default output names and folders (rules card #4, 2.3.0 plan phase 1).
///
/// `OutputPathResolver` replaced two copies of the template code, and a changed default name
/// makes every existing library look "not generated". These expectations were written against
/// 2.2.1 before that refactor and must keep passing through it. Nothing here covers the three
/// deliberate corrections (I-63 absolute folder template, I-64 extension, I-65 preview
/// `{name}`): `OutputPathCorrectionTests` does.
struct OutputPathCharacterizationTests {
  /// 2026-12-16 01:10:36 in the local calendar, so the expected strings don't depend on the zone.
  static let runDate: Date = {
    var parts = DateComponents()
    parts.year = 2026
    parts.month = 12
    parts.day = 16
    parts.hour = 1
    parts.minute = 10
    parts.second = 36
    return Calendar.current.date(from: parts)!
  }()
  static let stamp = "2026-12-16_01-10-36"

  private let root = URL(fileURLWithPath: "/Volumes/Out/Lib")

  private func video(_ path: String, title: String? = nil) -> VideoInput {
    VideoInput(canonicalID: UUID(), url: URL(fileURLWithPath: path), title: title)
  }

  private func mosaic() -> MosaicConfiguration {
    var config = MosaicConfiguration()
    config.runDate = Self.runDate
    return config
  }

  private func preview() -> PreviewConfiguration {
    var config = PreviewConfiguration()
    config.runDate = Self.runDate
    return config
  }

  // MARK: Mosaic

  @Test("The default mosaic name is <name>_mosaic_<run timestamp>.<ext>")
  func mosaicDefaultName() {
    let clip = video("/Movies/film.mp4")
    let name = mosaic().generateFilename(originalFilename: clip.outputBaseName, videoInput: clip)
    #expect(name == "film_mosaic_\(Self.stamp).heic")
  }

  @Test("The default mosaic name sanitizes the source name and keeps its dots")
  func mosaicDefaultNameSanitizes() {
    let clip = video("/Movies/My Movie (2020) [x].v2.mp4")
    let name = mosaic().generateFilename(originalFilename: clip.outputBaseName, videoInput: clip)
    #expect(name == "My_Movie__2020___x_.v2_mosaic_\(Self.stamp).heic")
  }

  @Test("fullPathInName puts the sanitized folder path in front of the mosaic name")
  func mosaicDefaultNameFullPath() {
    var config = mosaic()
    config.fullPathInName = true
    let clip = video("/Volumes/ext-3/dir 1/dir2/film.mp4")
    let name = config.generateFilename(originalFilename: clip.outputBaseName, videoInput: clip)
    #expect(name == "_Volumes_ext-3_dir_1_dir2_film_mosaic_\(Self.stamp).heic")
  }

  @Test("The default mosaic name is cut to 200 characters before the suffix")
  func mosaicDefaultNameTruncates() {
    let long = String(repeating: "a", count: 300)
    let clip = video("/Movies/\(long).mp4")
    let name = mosaic().generateFilename(originalFilename: clip.outputBaseName, videoInput: clip)
    #expect(name == String(repeating: "a", count: 200) + "_mosaic_\(Self.stamp).heic")
  }

  @Test("The default mosaic folder is <root>/<configurationHash>")
  func mosaicDefaultDirectory() {
    let config = mosaic()
    let clip = video("/Movies/film.mp4")
    let directory = config.generateOutputDirectory(rootDirectory: root, videoInput: clip)
    #expect(directory.path == "/Volumes/Out/Lib/\(config.configurationHash)")
    var flat = config
    flat.createOutputSubdirectory = false
    #expect(
      flat.generateOutputDirectory(rootDirectory: root, videoInput: clip).path
        == "/Volumes/Out/Lib")
  }

  @Test(
    "The animation sits next to the mosaic as <name>_<gifSize>_<fps>fps_<timestamp>.<ext> (2.4.0)")
  func animationURL() {
    var config = mosaic()
    config.gifSize = .small
    config.animatedFormat = .gif
    let clip = video("/Movies/film.mp4")
    let url = config.animatedOutputURL(for: clip)
    #expect(
      url.path == "/Movies/\(config.configurationHash)/film_small_10fps_\(Self.stamp).gif")
  }

  @Test("The 2.3 animation name stays reproducible with a template (2.4.0)")
  func previousAnimationNameWithATemplate() {
    var config = mosaic()
    config.gifSize = .small
    config.animatedFormat = .gif
    config.animationFilenameTemplate = "{gifSize} -{name}_mosaic_{date:yyyy-MM-dd_HH-mm-ss}"
    let clip = video("/Movies/film.mp4")
    #expect(
      config.animatedOutputURL(for: clip).path
        == "/Movies/\(config.configurationHash)/small -film_mosaic_\(Self.stamp).gif")
  }

  @Test("A mosaic folder template resolves relative components under {root}")
  func mosaicDirectoryTemplate() {
    var config = mosaic()
    config.outputDirectoryTemplate = "{root}/by-layout/{layout}/{density}_{width}/{aspectRatio}"
    let clip = video("/Movies/film.mp4")
    let directory = config.generateOutputDirectory(rootDirectory: root, videoInput: clip)
    #expect(
      directory.path
        == "/Volumes/Out/Lib/by-layout/custom/\(config.density.name)_2000/16-9")
  }

  @Test("A mosaic folder template without {root} is relative to the root")
  func mosaicDirectoryTemplateRelative() {
    var config = mosaic()
    config.outputDirectoryTemplate = "sheets/{hash}"
    let clip = video("/Movies/film.mp4")
    let directory = config.generateOutputDirectory(rootDirectory: root, videoInput: clip)
    #expect(directory.path == "/Volumes/Out/Lib/sheets/\(config.configurationHash)")
  }

  @Test("A mosaic folder template skips components that resolve to nothing")
  func mosaicDirectoryTemplateSkipsEmpty() {
    var config = mosaic()
    config.outputDirectoryTemplate = "a//b"
    let clip = video("/Movies/film.mp4")
    #expect(
      config.generateOutputDirectory(rootDirectory: root, videoInput: clip).path
        == "/Volumes/Out/Lib/a/b")
  }

  @Test("A mosaic file name template resolves every token it knows")
  func mosaicFilenameTemplate() {
    var config = mosaic()
    config.filenameTemplate = "{name}-{width}-{density}-{aspectRatio}-{layout}-{scenes}.{ext}"
    let clip = video("/Movies/film.mp4")
    let name = config.generateFilename(originalFilename: clip.outputBaseName, videoInput: clip)
    #expect(name == "film-2000-\(config.density.name)-16-9-custom-noscenes.heic")
  }

  @Test("A mosaic file name template without an extension gets the format's")
  func mosaicFilenameTemplateAppendsExtension() {
    var config = mosaic()
    config.filenameTemplate = "{name}_sheet"
    let clip = video("/Movies/film.mp4")
    #expect(
      config.generateFilename(originalFilename: clip.outputBaseName, videoInput: clip)
        == "film_sheet.heic")
  }

  @Test("A mosaic file name template keeps a literal extension that is the format's")
  func mosaicFilenameTemplateKeepsExtension() {
    var config = mosaic()
    config.format = .jpeg
    config.filenameTemplate = "{name}.jpg"
    let clip = video("/Movies/film.mp4")
    #expect(
      config.generateFilename(originalFilename: clip.outputBaseName, videoInput: clip)
        == "film.jpg")
  }

  @Test("fullPathInName feeds {name} of a mosaic template and keeps the video's own name")
  func mosaicTemplateFullPath() {
    var config = mosaic()
    config.fullPathInName = true
    config.filenameTemplate = "{name}.{ext}"
    let deep = (0..<40).map { "folder_number_\($0)" }.joined(separator: "/")
    let clip = video("/\(deep)/film.mp4")
    let name = config.generateFilename(originalFilename: clip.outputBaseName, videoInput: clip)
    #expect(name.hasSuffix("_film.heic"))
    #expect(name.utf8.count <= 200 + ".heic".utf8.count)
  }

  // MARK: Preview

  @Test("The default preview name is <name>_preview_<run timestamp>.<ext>")
  func previewDefaultName() {
    let clip = video("/Movies/My Movie.v2 (2020).mp4")
    #expect(
      preview().generateFilename(for: clip) == "My_Movie_v2__2020__preview_\(Self.stamp).mp4")
  }

  @Test("fullPathInName puts the folder path, every non-alphanumeric as _, in front")
  func previewDefaultNameFullPath() {
    var config = preview()
    config.fullPathInName = true
    let clip = video("/Volumes/ext-3/dir1/film.mp4")
    #expect(
      config.generateFilename(for: clip)
        == "_Volumes_ext_3_dir1_film_preview_\(Self.stamp).mp4")
  }

  @Test("The default preview folder is the video's folder, or the output folder")
  func previewDefaultDirectory() {
    let clip = video("/Movies/film.mp4")
    #expect(preview().generateOutputDirectory(for: clip).path == "/Movies")
    var config = preview()
    config.outputDirectory = root
    #expect(config.generateOutputDirectory(for: clip).path == "/Volumes/Out/Lib")
  }

  @Test("A preview folder template resolves {root} and the config tokens")
  func previewDirectoryTemplate() {
    var config = preview()
    config.outputDirectory = root
    config.outputDirectoryTemplate = "{root}/{duration}/{density}_{format}"
    let clip = video("/Movies/film.mp4")
    #expect(
      config.generateOutputDirectory(for: clip).path
        == "/Volumes/Out/Lib/1m/\(config.density.name)_mp4")
  }

  @Test("A preview file name template resolves every token it knows")
  func previewFilenameTemplate() {
    var config = preview()
    config.filenameTemplate = "{name}_{duration}_{density}_{format}_{audio}_{scenes}_{time}.{ext}"
    let clip = video("/Movies/film.mp4")
    #expect(
      config.generateFilename(for: clip)
        == "film_1m_\(config.density.name)_mp4_audio_noscenes_01-10-36.mp4")
  }

  @Test("A preview file name template without an extension gets the format's")
  func previewFilenameTemplateAppendsExtension() {
    var config = preview()
    config.filenameTemplate = "{name}_reel"
    let clip = video("/Movies/film.mp4")
    #expect(config.generateFilename(for: clip) == "film_reel.mp4")
  }
}
