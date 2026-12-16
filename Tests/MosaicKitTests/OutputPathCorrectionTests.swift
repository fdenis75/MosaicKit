import Foundation
import Testing

@testable import MosaicKit

/// The three corrections of 2.3.0 to how a template becomes a path, and the warnings that go
/// with them: I-63 (absolute folder template), I-64 (file extension), I-65 (preview `{name}`),
/// plus the run date in every `{date}`/`{time}` (I-66).
struct OutputPathCorrectionTests {
  private let root = URL(fileURLWithPath: "/Volumes/Out/Lib")
  private let runDate = OutputPathCharacterizationTests.runDate

  private func video(_ path: String) -> VideoInput {
    VideoInput(canonicalID: UUID(), url: URL(fileURLWithPath: path))
  }

  private func mosaic() -> MosaicConfiguration {
    var config = MosaicConfiguration()
    config.runDate = runDate
    return config
  }

  private func preview() -> PreviewConfiguration {
    var config = PreviewConfiguration()
    config.runDate = runDate
    return config
  }

  // MARK: I-63 absolute folder template

  @Test("An absolute mosaic folder template replaces the output folder (I-63)")
  func absoluteMosaicDirectoryTemplate() {
    var config = mosaic()
    config.outputDirectoryTemplate = "/Volumes/Exports/{density}/{date}"
    let clip = video("/Movies/film.mp4")
    let result = config.resolvedOutputDirectory(
      rootDirectory: root, video: clip, referenceDate: nil)
    #expect(
      result.url.path == "/Volumes/Exports/\(config.density.name)/2026-12-16")
    #expect(config.generateOutputDirectory(rootDirectory: root, videoInput: clip) == result.url)
    #expect(result.warnings == [.absoluteDirectoryTemplate(result.url.path)])
  }

  @Test("An absolute preview folder template replaces the output folder (I-63)")
  func absolutePreviewDirectoryTemplate() {
    var config = preview()
    config.outputDirectory = root
    config.outputDirectoryTemplate = "/Volumes/Exports/{duration}/{date}_{time}"
    let result = config.resolvedOutputDirectory(for: video("/Movies/film.mp4"), referenceDate: nil)
    #expect(result.url.path == "/Volumes/Exports/1m/2026-12-16_01-10-36")
    #expect(result.warnings == [.absoluteDirectoryTemplate(result.url.path)])
  }

  @Test("{root} still wins over a leading slash, and a relative template stays under the root")
  func rootTokenKeepsItsMeaning() {
    var config = mosaic()
    let clip = video("/Movies/film.mp4")
    config.outputDirectoryTemplate = "/{root}/sheets"
    #expect(
      config.generateOutputDirectory(rootDirectory: root, videoInput: clip).path
        == "/Volumes/Out/Lib/sheets")
    config.outputDirectoryTemplate = "{root}/sheets"
    #expect(
      config.resolvedOutputDirectory(rootDirectory: root, video: clip, referenceDate: nil)
        .warnings.isEmpty)
    config.outputDirectoryTemplate = "sheets"
    #expect(
      config.generateOutputDirectory(rootDirectory: root, videoInput: clip).path
        == "/Volumes/Out/Lib/sheets")
  }

  @Test("A remote source passes validateOutputLocation with an absolute folder template")
  func remoteSourceWithAbsoluteTemplate() throws {
    let remote = VideoInput(
      canonicalID: UUID(), url: URL(string: "https://example.com/media/film.mp4")!)
    var config = mosaic()
    #expect(throws: MosaicError.self) { try config.validateOutputLocation(for: remote) }
    config.outputDirectoryTemplate = "/Volumes/Exports/{hash}"
    // The names and the folder rule only: `/Volumes/Exports` is not a real folder, and the public
    // method also checks, since 2.5.0, that the folder can be written to (`OutputPreflightTests`).
    try config.validateOutputPaths(for: remote)

    var previewConfig = preview()
    #expect(throws: PreviewError.self) { try previewConfig.validateOutputLocation(for: remote) }
    previewConfig.outputDirectoryTemplate = "/Volumes/Exports/{duration}"
    try previewConfig.validateOutputPaths(for: remote)
  }

  // MARK: I-64 extension

  @Test("A dot inside {name} doesn't pass for an extension (I-64)")
  func dotInNameGetsTheExtension() {
    var config = mosaic()
    config.filenameTemplate = "{name}"
    let clip = video("/Movies/clip.2020.mp4")
    let result = config.resolvedFilename(
      originalFilename: clip.outputBaseName, videoInput: clip, referenceDate: nil)
    #expect(result.name == "clip.2020.heic")
    #expect(result.warnings == [.extensionCorrected(literal: "2020", appended: "heic")])
  }

  @Test("A literal extension that isn't the format's gets the format's after it (I-64)")
  func wrongLiteralExtension() {
    var config = mosaic()
    config.filenameTemplate = "{name}.jpg"
    let clip = video("/Movies/film.mp4")
    #expect(
      config.generateFilename(originalFilename: clip.outputBaseName, videoInput: clip)
        == "film.jpg.heic")
    var previewConfig = preview()
    previewConfig.filenameTemplate = "{name}.mov"
    #expect(previewConfig.generateFilename(for: clip) == "film.mov.mp4")
  }

  @Test("The other spellings of the format's extension are kept, in any case (I-64)")
  func equivalentExtensionsStay() {
    let clip = video("/Movies/film.mp4")
    var config = mosaic()
    for (format, literal) in [
      (OutputFormat.jpeg, "jpeg"), (.jpeg, "JPG"), (.heif, "heif"), (.heif, "HEIC"),
      (.png, "PNG"), (.webp, "webp"),
    ] {
      config.format = format
      config.filenameTemplate = "{name}.\(literal)"
      let result = config.resolvedFilename(
        originalFilename: clip.outputBaseName, videoInput: clip, referenceDate: nil)
      #expect(result.name == "film.\(literal)")
      #expect(result.warnings.isEmpty)
    }
  }

  @Test("A template with no extension gets the format's without a warning")
  func missingExtensionIsNotAWarning() {
    var config = mosaic()
    config.filenameTemplate = "{name}_sheet"
    let clip = video("/Movies/film.mp4")
    let result = config.resolvedFilename(
      originalFilename: clip.outputBaseName, videoInput: clip, referenceDate: nil)
    #expect(result.name == "film_sheet.heic")
    #expect(result.warnings.isEmpty)
  }

  // MARK: I-65 preview {name}

  @Test("{name} of a preview template carries the folder path under fullPathInName (I-65)")
  func previewTemplateNameHonorsFullPath() {
    var config = preview()
    config.filenameTemplate = "{name}.{ext}"
    let clip = video("/Volumes/ext-3/dir1/film.mp4")
    #expect(config.generateFilename(for: clip) == "film.mp4")
    config.fullPathInName = true
    #expect(config.generateFilename(for: clip) == "_Volumes_ext_3_dir1_film.mp4")
  }

  @Test("A deep path under fullPathInName keeps the video's own name in a preview template")
  func previewTemplateFullPathIsCapped() {
    var config = preview()
    config.fullPathInName = true
    config.filenameTemplate = "{name}_{duration}"
    let deep = (0..<40).map { "folder_number_\($0)" }.joined(separator: "/")
    let name = config.generateFilename(for: video("/\(deep)/film.mp4"))
    #expect(name.hasSuffix("_film_1m.mp4"))
    #expect(name.utf8.count <= OutputPathResolver.maximumNameBytes)
  }

  // MARK: I-66 one run date

  @Test("{date} in a mosaic file name template reads the run date (I-66)")
  func mosaicNameDateIsTheRunDate() {
    var config = mosaic()
    config.filenameTemplate = "{name}_{date}.{ext}"
    let clip = video("/Movies/film.mp4")
    #expect(
      config.generateFilename(originalFilename: clip.outputBaseName, videoInput: clip)
        == "film_2026-12-16.heic")
    // A reference date the caller passes wins, as for the default name.
    let other = runDate.addingTimeInterval(86_400 * 3)
    #expect(
      config.generateFilename(
        originalFilename: clip.outputBaseName, videoInput: clip, referenceDate: other)
        == "film_2026-12-19.heic")
  }

  @Test("{date} and {time} in a preview folder template read the run date (I-66)")
  func previewDirectoryDateIsTheRunDate() {
    var config = preview()
    config.outputDirectory = root
    config.outputDirectoryTemplate = "{root}/{date}/{time}"
    let clip = video("/Movies/film.mp4")
    #expect(
      config.generateOutputDirectory(for: clip).path == "/Volumes/Out/Lib/2026-12-16/01-10-36")
    let other = runDate.addingTimeInterval(3600)
    #expect(
      config.generateOutputDirectory(for: clip, referenceDate: other).path
        == "/Volumes/Out/Lib/2026-12-16/02-10-36")
  }

  // MARK: Warnings

  @Test("A '..' segment and a name over 255 bytes are reported")
  func segmentWarnings() {
    var config = mosaic()
    config.outputDirectoryTemplate = "{root}/../shared/{hash}"
    let result = config.resolvedOutputDirectory(
      rootDirectory: root, video: video("/Movies/film.mp4"), referenceDate: nil)
    #expect(result.warnings == [.parentDirectorySegment])

    let long = String(repeating: "é", count: 150)  // 300 bytes
    config.filenameTemplate = "{name}.{ext}"
    let clip = video("/Movies/\(long).mp4")
    let name = config.resolvedFilename(
      originalFilename: clip.outputBaseName, videoInput: clip, referenceDate: nil)
    #expect(name.warnings.count == 1)
    guard case .nameTooLong(_, let bytes)? = name.warnings.first else {
      Issue.record("expected nameTooLong, got \(name.warnings)")
      return
    }
    #expect(bytes > OutputPathResolver.maximumNameBytes)
  }

  @Test("A default name that outgrows 255 bytes is reported too")
  func defaultNameTooLong() {
    // 200 characters of 3-byte glyphs: the 200-character cap leaves 600 bytes.
    let long = String(repeating: "界", count: 250)
    let clip = video("/Movies/\(long).mp4")
    let result = mosaic().resolvedFilename(
      originalFilename: clip.outputBaseName, videoInput: clip, referenceDate: nil)
    #expect(result.warnings.contains { if case .nameTooLong = $0 { true } else { false } })
    let preview = preview().resolvedFilename(for: clip, referenceDate: nil)
    #expect(preview.warnings.contains { if case .nameTooLong = $0 { true } else { false } })
  }

  @Test("validateOutputLocation fails early on a name that can't be written (I-71)")
  func validationRejectsLongNames() throws {
    let long = String(repeating: "界", count: 250)
    let clip = video("/Movies/\(long).mp4")
    var mosaicConfig = mosaic()
    mosaicConfig.outputdirectory = root
    #expect(throws: MosaicError.self) { try mosaicConfig.validateOutputLocation(for: clip) }
    var previewConfig = preview()
    previewConfig.outputDirectory = root
    #expect(throws: PreviewError.self) { try previewConfig.validateOutputLocation(for: clip) }

    // A '..' segment stays a warning: it works, and some libraries mean it.
    mosaicConfig.outputDirectoryTemplate = "{root}/../shared"
    try mosaicConfig.validateOutputPaths(for: video("/Movies/film.mp4"))
  }
}
