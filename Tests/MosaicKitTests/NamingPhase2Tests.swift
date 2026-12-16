import Foundation
import ImageIO
import Testing

@testable import MosaicKit

/// Output naming, 2.4.0 (plan phase 2): tokens, source root and mirror, sanitization levels,
/// animation names and loop count, `{configId}`, published constraints and the manifest.
private enum Fixture {
  static let runDate = OutputPathCharacterizationTests.runDate
  static let stamp = OutputPathCharacterizationTests.stamp

  static func video(
    _ path: String, root: String? = nil, duration: Double? = nil, width: Double? = nil,
    height: Double? = nil
  ) -> VideoInput {
    VideoInput(
      canonicalID: UUID(), url: URL(fileURLWithPath: path), duration: duration, width: width,
      height: height, sourceRoot: root.map { URL(fileURLWithPath: $0, isDirectory: true) })
  }

  static func mosaic() -> MosaicConfiguration {
    var config = MosaicConfiguration()
    config.runDate = runDate
    return config
  }

  static func preview() -> PreviewConfiguration {
    var config = PreviewConfiguration()
    config.runDate = runDate
    return config
  }

  static func scratch() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("NamingPhase2-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  static let root = URL(fileURLWithPath: "/Volumes/Out/Lib")
}

// MARK: - Tokens

struct NamingPhase2TokenTests {
  private let clip = Fixture.video(
    "/Movies/Shows/Season 1/Ep 2.MKV", root: "/Movies", duration: 3600, width: 1920, height: 1080)

  private func name(_ template: String, _ video: VideoInput? = nil) -> String {
    var config = Fixture.mosaic()
    config.filenameTemplate = template
    let clip = video ?? self.clip
    return config.generateFilename(originalFilename: clip.outputBaseName, videoInput: clip)
  }

  @Test("{parent}, {sourceExt}, {relativeDir} in a mosaic file name")
  func sourceTokens() {
    #expect(name("{parent}-{sourceExt}-{name}") == "Season_1-mkv-Ep_2.heic")
    #expect(name("{relativeDir}-{name}") == "Shows_Season_1-Ep_2.heic")
  }

  @Test("{relativeDir} is empty without a source root")
  func relativeDirWithoutRoot() {
    let lone = Fixture.video("/Movies/Shows/Season 1/Ep 2.MKV")
    #expect(name("{relativeDir}{name}", lone) == "Ep_2.heic")
  }

  @Test("{sourceId} is 8 hex digits, stable per source and different between sources")
  func sourceID() {
    let first = name("{sourceId}")
    #expect(first == name("{sourceId}"))
    let id = first.replacingOccurrences(of: ".heic", with: "")
    #expect(id.count == 8)
    #expect(id.allSatisfy { $0.isHexDigit })
    let other = Fixture.video("/Movies/Other.mp4")
    #expect(name("{sourceId}", other) != first)
  }

  @Test("{year} {month} {day} {time} and {date:pattern} follow the run date")
  func dateTokens() {
    #expect(name("{year}{month}{day}") == "20261216.heic")
    #expect(name("{time}") == "01-10-36.heic")
    #expect(name("{date:yyyyMMdd}") == "20261216.heic")
    #expect(name("{date:yyyy-MM-dd_HH-mm}") == "2026-12-16_01-10.heic")
  }

  @Test("{frames}, {quality} and {sourceResolution}")
  func frameTokens() throws {
    var config = Fixture.mosaic()
    config.compressionQuality = 0.4
    config.filenameTemplate = "{frames}-{quality}-{sourceResolution}"
    let rendered = config.generateFilename(originalFilename: "x", videoInput: clip)
    let parts = rendered.replacingOccurrences(of: ".heic", with: "").split(
      separator: "-", maxSplits: 2)
    let frames = try #require(Int(parts[0]))
    #expect(frames > 0)
    #expect(parts[1] == "40")
    #expect(parts[2] == "1920x1080")

    // Unknown duration or size: the tokens are empty.
    config.filenameTemplate = "{frames}{sourceResolution}{name}"
    let unknown = Fixture.video("/Movies/a.mp4")
    #expect(config.generateFilename(originalFilename: "a", videoInput: unknown) == "a.heic")
  }

  @Test("{name} and {scenes} work in a mosaic folder template")
  func folderTemplateTokens() {
    var config = Fixture.mosaic()
    config.outputDirectoryTemplate = "{root}/{name}/{scenes}/{year}-{month}/{parent}"
    let folder = config.generateOutputDirectory(rootDirectory: Fixture.root, videoInput: clip)
    #expect(folder.path == "/Volumes/Out/Lib/Ep_2/noscenes/2026-12/Season_1")
  }

  @Test("{date:...} makes folders in a folder template and dashes in a file name")
  func datePatternSlash() {
    var config = Fixture.mosaic()
    config.outputDirectoryTemplate = "{root}/{date:yyyy/MM}"
    #expect(
      config.generateOutputDirectory(rootDirectory: Fixture.root, videoInput: clip).path
        == "/Volumes/Out/Lib/2026/12")
    config.filenameTemplate = "{date:yyyy/MM}-{name}"
    #expect(
      config.generateFilename(originalFilename: "Ep_2", videoInput: clip) == "2026-12-Ep_2.heic")
  }

  @Test("The same tokens exist for a preview")
  func previewTokens() {
    var config = Fixture.preview()
    config.filenameTemplate =
      "{parent}-{sourceExt}-{relativeDir}-{year}{month}{day}-{time}-{quality}-{sourceResolution}-{name}"
    #expect(
      config.generateFilename(for: clip)
        == "Season_1-mkv-Shows_Season_1-20261216-01-10-36-80-1920x1080-Ep_2.mp4")
    config.outputDirectoryTemplate = "{root}/{name}/{parent}/{date:yyyyMMdd}"
    #expect(
      config.generateOutputDirectory(for: clip).path.hasSuffix("/Ep_2/Season_1/20261216"))
  }

  @Test("A preview's {frames} is the extract count of its duration")
  func previewFrames() {
    var config = Fixture.preview()
    config.filenameTemplate = "{frames}"
    let expected = config.extractCount(forVideoDuration: 3600)
    #expect(config.generateFilename(for: clip) == "\(expected).mp4")
  }

  @Test("{index} is the batch rank, zero-padded, and planOutputs agrees with the batch")
  func indexToken() throws {
    var config = Fixture.mosaic()
    config.filenameTemplate = "{index}-{name}"
    config.outputdirectory = try Fixture.scratch()
    defer { try? FileManager.default.removeItem(at: config.outputdirectory!) }
    let batch = (1...12).map { Fixture.video("/Movies/clip\($0).mp4") }
    let plan = config.planOutputs(for: batch, runDate: Fixture.runDate)
    #expect(plan.entries[0].primary.url.lastPathComponent == "001-clip1.heic")
    #expect(plan.entries[11].primary.url.lastPathComponent == "012-clip12.heic")

    let lone = config.planOutputs(for: [batch[4]], runDate: Fixture.runDate)
    #expect(lone.entries[0].primary.url.lastPathComponent == "001-clip5.heic")

    var preview = Fixture.preview()
    preview.filenameTemplate = "{index}-{name}"
    preview.outputDirectory = config.outputdirectory
    let previewPlan = preview.planOutputs(for: batch, runDate: Fixture.runDate)
    #expect(previewPlan.entries[2].primary.url.lastPathComponent == "003-clip3.mp4")
  }

  @Test("The published token lists name the new tokens, and every listed token resolves")
  func publishedLists() {
    let shared = [
      "parent", "relativeDir", "sourceExt", "sourceId", "sourceResolution", "index", "year",
      "month", "day", "frames", "quality", "configId",
    ]
    let lists: [[NamingToken]] = [
      MosaicConfiguration.filenameTemplateTokens, MosaicConfiguration.directoryTemplateTokens,
      PreviewConfiguration.filenameTemplateTokens, PreviewConfiguration.directoryTemplateTokens,
      MosaicConfiguration.animationFilenameTemplateTokens,
      MosaicConfiguration.animationDirectoryTemplateTokens,
    ]
    for list in lists {
      let names = list.map(\.name)
      for token in shared { #expect(names.contains(token), "\(token) in \(names)") }
    }
    #expect(MosaicConfiguration.directoryTemplateTokens.map(\.name).contains("name"))
    #expect(MosaicConfiguration.directoryTemplateTokens.map(\.name).contains("scenes"))
    #expect(MosaicConfiguration.directoryTemplateTokens.map(\.name).contains("time"))
    #expect(MosaicConfiguration.filenameTemplateTokens.map(\.name).contains("time"))
    for token in ["fps", "gifSize", "animatedFormat", "ext"] {
      #expect(MosaicConfiguration.animationFilenameTemplateTokens.map(\.name).contains(token))
      #expect(MosaicConfiguration.animationDirectoryTemplateTokens.map(\.name).contains(token))
    }
  }
}

// MARK: - Source root and mirror

struct NamingPhase2MirrorTests {
  private let clip = Fixture.video("/Movies/Shows/Season 1/Ep 2.mp4", root: "/Movies")

  @Test("mirrorSourceTree puts the source's folders below the output folder")
  func mirrorFromVideoRoot() {
    var config = Fixture.mosaic()
    config.createOutputSubdirectory = false
    config.mirrorSourceTree = true
    let folder = config.generateOutputDirectory(rootDirectory: Fixture.root, videoInput: clip)
    #expect(folder.path == "/Volumes/Out/Lib/Shows/Season_1")
  }

  @Test("The configuration's sourceRoot wins over the video's")
  func configRootWins() {
    var config = Fixture.mosaic()
    config.createOutputSubdirectory = false
    config.mirrorSourceTree = true
    config.sourceRoot = URL(fileURLWithPath: "/Movies/Shows", isDirectory: true)
    let folder = config.generateOutputDirectory(rootDirectory: Fixture.root, videoInput: clip)
    #expect(folder.path == "/Volumes/Out/Lib/Season_1")
  }

  @Test("A mirror with no root, or a source outside it, warns and keeps the folder")
  func mirrorWithoutRoot() {
    var config = Fixture.mosaic()
    config.createOutputSubdirectory = false
    config.mirrorSourceTree = true
    let lone = Fixture.video("/Movies/Shows/Season 1/Ep 2.mp4")
    var plan = config.planOutputs(for: [lone], runDate: Fixture.runDate)
    #expect(plan.warnings.contains(.sourceRootUnavailable))
    #expect(plan.entries[0].directory.path == "/Movies/Shows/Season 1")

    config.sourceRoot = URL(fileURLWithPath: "/Elsewhere", isDirectory: true)
    config.outputdirectory = Fixture.root
    plan = config.planOutputs(for: [lone], runDate: Fixture.runDate)
    #expect(plan.warnings.contains(.sourceRootUnavailable))
    #expect(plan.entries[0].directory.path == "/Volumes/Out/Lib")
  }

  @Test("A mirror with a template that already has {relativeDir} adds nothing")
  func mirrorWithRelativeDirTemplate() {
    var config = Fixture.mosaic()
    config.mirrorSourceTree = true
    config.outputDirectoryTemplate = "{root}/by-folder/{relativeDir}"
    let folder = config.generateOutputDirectory(rootDirectory: Fixture.root, videoInput: clip)
    #expect(folder.path == "/Volumes/Out/Lib/by-folder/Shows/Season_1")
  }

  @Test("A preview mirrors the source tree the same way")
  func previewMirror() {
    var config = Fixture.preview()
    config.outputDirectory = Fixture.root
    config.mirrorSourceTree = true
    #expect(config.generateOutputDirectory(for: clip).path == "/Volumes/Out/Lib/Shows/Season_1")
  }

  @Test("fullPathInName and mirrorSourceTree are mutually exclusive")
  func exclusive() {
    var mosaic = Fixture.mosaic()
    mosaic.fullPathInName = true
    mosaic.mirrorSourceTree = true
    #expect(throws: MosaicError.self) { try mosaic.validate() }
    var preview = Fixture.preview()
    preview.fullPathInName = true
    preview.mirrorSourceTree = true
    #expect(throws: PreviewError.self) { try preview.validate() }
  }

  @Test("createOutputSubdirectory=false with a template warns that the template is ignored")
  func ignoredTemplateWarns() {
    var config = Fixture.mosaic()
    config.outputdirectory = Fixture.root
    config.createOutputSubdirectory = false
    config.outputDirectoryTemplate = "{root}/{name}"
    let plan = config.planOutputs(for: [clip], runDate: Fixture.runDate)
    #expect(plan.entries[0].directory.path == "/Volumes/Out/Lib")
    #expect(
      plan.warnings.contains { if case .directoryTemplateIgnored = $0 { true } else { false } })
  }

  @Test("Explicit folder layouts: baseFolder, configurationSubfolder, template")
  func explicitLayouts() {
    var config = Fixture.mosaic()
    config.outputdirectory = Fixture.root
    config.outputDirectoryTemplate = "{root}/{name}"

    config.outputFolderLayout = .template
    var plan = config.planOutputs(for: [clip], runDate: Fixture.runDate)
    #expect(plan.entries[0].directory.path == "/Volumes/Out/Lib/Ep_2")
    // `/Volumes/Out` is not a real volume: the plan (2.5.0) says its folder can't be written to.
    #expect(
      plan.warnings.filter { if case .folderNotWritable = $0 { false } else { true } }.isEmpty)

    // `createOutputSubdirectory = false` no longer overrides an explicit layout.
    config.createOutputSubdirectory = false
    plan = config.planOutputs(for: [clip], runDate: Fixture.runDate)
    #expect(plan.entries[0].directory.path == "/Volumes/Out/Lib/Ep_2")

    config.outputFolderLayout = .baseFolder
    plan = config.planOutputs(for: [clip], runDate: Fixture.runDate)
    #expect(plan.entries[0].directory.path == "/Volumes/Out/Lib")
    #expect(
      plan.warnings.contains { if case .directoryTemplateIgnored = $0 { true } else { false } })

    config.outputFolderLayout = .configurationSubfolder
    config.outputDirectoryTemplate = nil
    plan = config.planOutputs(for: [clip], runDate: Fixture.runDate)
    #expect(
      plan.entries[0].directory.path == "/Volumes/Out/Lib/\(config.configurationHash)")
  }

  @Test("outputFolderLayout .template needs a template; a preview refuses .configurationSubfolder")
  func layoutValidation() {
    var mosaic = Fixture.mosaic()
    mosaic.outputFolderLayout = .template
    #expect(throws: MosaicError.self) { try mosaic.validate() }
    mosaic.outputDirectoryTemplate = "{root}/{name}"
    #expect(throws: Never.self) { try mosaic.validate() }

    var preview = Fixture.preview()
    preview.outputFolderLayout = .template
    #expect(throws: PreviewError.self) { try preview.validate() }
    preview.outputFolderLayout = .configurationSubfolder
    #expect(throws: PreviewError.self) { try preview.validate() }
  }

  @Test("scanVideos records the scanned folder as each video's source root")
  func scannerSetsRoot() async throws {
    let folder = try Fixture.scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let nested = folder.appendingPathComponent("a/b", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    let source = try #require(Bundle.module.url(forResource: "test_video", withExtension: "mp4"))
    try FileManager.default.copyItem(at: source, to: nested.appendingPathComponent("clip.mp4"))
    let found = try await scanVideos(in: folder, recursive: true)
    let video = try #require(found.first)
    #expect(video.sourceRoot?.standardizedFileURL == folder.standardizedFileURL)

    var config = Fixture.mosaic()
    config.createOutputSubdirectory = false
    config.mirrorSourceTree = true
    config.outputdirectory = Fixture.root
    let plan = config.planOutputs(for: [video], runDate: Fixture.runDate)
    #expect(plan.entries[0].directory.path == "/Volumes/Out/Lib/a/b")
  }
}

// MARK: - Sanitization

struct NamingPhase2SanitizationTests {
  private let sample = "My Movie: (2020) [é] a-b.c"

  @Test("Each level replaces what it should")
  func levels() {
    #expect(NameSanitization.strict.apply(to: sample) == "My_Movie___2020___é__a_b_c")
    #expect(NameSanitization.standard.apply(to: sample) == "My_Movie___2020___é__a-b.c")
    #expect(
      NameSanitization.minimal.apply(to: "a/b:c*d?e\"f<g>h|i\\j k (1)")
        == "a_b_c_d_e_f_g_h_i_j k (1)")
    #expect(NameSanitization.none.apply(to: "a/b c:d\u{0}e") == "a_b c:d_e")
  }

  @Test("Defaults are unchanged: mosaic standard, preview strict")
  func defaults() {
    #expect(MosaicConfiguration().nameSanitization == .standard)
    #expect(PreviewConfiguration().nameSanitization == .strict)
    let clip = Fixture.video("/Movies/My Movie (2020) [x].v2.mp4")
    #expect(
      Fixture.mosaic().generateFilename(originalFilename: clip.outputBaseName, videoInput: clip)
        == "My_Movie__2020___x_.v2_mosaic_\(Fixture.stamp).heic")
    #expect(
      Fixture.preview().generateFilename(for: clip)
        == "My_Movie__2020___x__v2_preview_\(Fixture.stamp).mp4")
  }

  @Test("The level applies to {name}, {parent}, {relativeDir} and the default name, both kinds")
  func appliesEverywhere() {
    let clip = Fixture.video("/Movies/Some Show/Ep (1).mp4", root: "/Movies")
    var mosaic = Fixture.mosaic()
    mosaic.nameSanitization = .minimal
    #expect(
      mosaic.generateFilename(originalFilename: clip.outputBaseName, videoInput: clip)
        == "Ep (1)_mosaic_\(Fixture.stamp).heic")
    mosaic.filenameTemplate = "{parent}-{relativeDir}-{name}"
    #expect(
      mosaic.generateFilename(originalFilename: clip.outputBaseName, videoInput: clip)
        == "Some Show-Some Show-Ep (1).heic")

    var preview = Fixture.preview()
    preview.nameSanitization = .minimal
    #expect(preview.generateFilename(for: clip) == "Ep (1)_preview_\(Fixture.stamp).mp4")
    preview.nameSanitization = .none
    #expect(preview.generateFilename(for: clip) == "Ep (1)_preview_\(Fixture.stamp).mp4")
  }

  @Test("A source name over 255 bytes is reported at every level")
  func tooLong() {
    let long = String(repeating: "é", count: 200)  // 400 bytes, 200 characters
    let clip = Fixture.video("/Movies/\(long).mp4")
    for level in NameSanitization.allCases {
      var config = Fixture.mosaic()
      config.outputdirectory = Fixture.root
      config.nameSanitization = level
      config.filenameTemplate = "{name}"
      let plan = config.planOutputs(for: [clip], runDate: Fixture.runDate)
      let tooLong = plan.warnings.contains { if case .nameTooLong = $0 { true } else { false } }
      // strict keeps letters of any script: é stays; the others as well.
      #expect(tooLong, "level \(level)")
    }
  }

  @Test("The level is Codable and an old payload decodes to the historical default")
  func codable() throws {
    var mosaic = Fixture.mosaic()
    mosaic.nameSanitization = .minimal
    let data = try JSONEncoder().encode(mosaic)
    #expect(
      try JSONDecoder().decode(MosaicConfiguration.self, from: data).nameSanitization == .minimal)

    var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    object.removeValue(forKey: "nameSanitization")
    let stripped = try JSONSerialization.data(withJSONObject: object)
    #expect(
      try JSONDecoder().decode(MosaicConfiguration.self, from: stripped).nameSanitization
        == .standard)

    let previewData = try JSONEncoder().encode(PreviewConfiguration())
    var previewObject = try #require(
      try JSONSerialization.jsonObject(with: previewData) as? [String: Any])
    previewObject.removeValue(forKey: "nameSanitization")
    let previewStripped = try JSONSerialization.data(withJSONObject: previewObject)
    #expect(
      try JSONDecoder().decode(PreviewConfiguration.self, from: previewStripped).nameSanitization
        == .strict)
  }
}

// MARK: - Animation names

struct NamingPhase2AnimationTests {
  private let clip = Fixture.video("/Movies/film.mp4")

  private func config() -> MosaicConfiguration {
    var config = Fixture.mosaic()
    config.gifMode = .withMosaic
    config.outputdirectory = Fixture.root
    config.createOutputSubdirectory = false
    return config
  }

  @Test("The default animation name is <name>_<gifSize>_<fps>fps_<timestamp>.<ext>")
  func defaultName() {
    var config = config()
    config.gifSize = .small
    config.gifFps = 10
    config.animatedFormat = .gif
    #expect(
      config.animatedOutputURL(for: clip, referenceDate: Fixture.runDate).lastPathComponent
        == "film_small_10fps_\(Fixture.stamp).gif")
    config.animatedFormat = .heic
    #expect(
      config.animatedOutputURL(for: clip, referenceDate: Fixture.runDate).lastPathComponent
        == "film_small_10fps_\(Fixture.stamp).heics")
    config.animatedFormat = .webp
    config.gifFps = 7.5
    #expect(
      config.animatedOutputURL(for: clip, referenceDate: Fixture.runDate).lastPathComponent
        == "film_small_7.5fps_\(Fixture.stamp).webp")
  }

  @Test("The previous name (small -<mosaic name>) is reproduced by a template")
  func oldNameByTemplate() {
    var config = config()
    config.gifSize = .small
    config.animatedFormat = .gif
    config.animationFilenameTemplate = "{gifSize} -{name}_mosaic_{date:yyyy-MM-dd_HH-mm-ss}"
    #expect(
      config.animatedOutputURL(for: clip, referenceDate: Fixture.runDate).lastPathComponent
        == "small -film_mosaic_\(Fixture.stamp).gif")
  }

  @Test("A file name template reads the animation tokens and the real extension")
  func fileTemplate() {
    var config = config()
    config.gifSize = .large
    config.gifFps = 12
    for (format, ext) in [(AnimatedFormat.gif, "gif"), (.heic, "heics"), (.webp, "webp")] {
      config.animatedFormat = format
      config.animationFilenameTemplate = "{name}-{fps}-{gifSize}-{animatedFormat}.{ext}"
      let url = config.animatedOutputURL(for: clip, referenceDate: Fixture.runDate)
      #expect(url.lastPathComponent == "film-12-large-\(format.rawValue).\(ext)")
      config.animationFilenameTemplate = "{name}-{fps}"
      #expect(
        config.animatedOutputURL(for: clip, referenceDate: Fixture.runDate).lastPathComponent
          == "film-12.\(ext)")
    }
  }

  @Test("A folder template places the animation apart from the mosaic")
  func folderTemplate() {
    var config = config()
    config.animationOutputDirectoryTemplate = "{root}/animations/{gifSize}"
    config.gifSize = .nochange
    let url = config.animatedOutputURL(for: clip, referenceDate: Fixture.runDate)
    #expect(url.deletingLastPathComponent().path == "/Volumes/Out/Lib/animations/nochange")
    #expect(url.lastPathComponent.hasPrefix("film_nochange_10fps_"))
  }

  @Test("The mosaic's name template carries into the animation's default name")
  func followsMosaicName() {
    var config = config()
    config.filenameTemplate = "{name}-mine"
    config.gifSize = .small
    config.animatedFormat = .gif
    #expect(
      config.animatedOutputURL(for: clip, referenceDate: Fixture.runDate).lastPathComponent
        == "film-mine_small_10fps.gif")
  }

  @Test("Generated-output detection and the default-name grammar know both animation forms")
  func recognition() {
    let stamp = Fixture.stamp
    #expect(OutputNaming.isGeneratedOutput(named: "film_small_10fps_\(stamp).gif"))
    #expect(OutputNaming.isGeneratedOutput(named: "film_nochange_7.5fps_\(stamp)_2.webp"))
    #expect(OutputNaming.isGeneratedOutput(named: "small -film_mosaic_\(stamp).gif"))
    #expect(OutputNaming.isGeneratedOutput(named: "film_mosaic_\(stamp).heic"))
    #expect(OutputNaming.isGeneratedOutput(named: "film_mosaic_\(stamp).heic.mosaickit.json"))
    #expect(!OutputNaming.isGeneratedOutput(named: "film_small_10fps.gif"))
    #expect(!OutputNaming.isGeneratedOutput(named: "film.mp4"))
  }

  @Test("animationLoopCount is validated 0...65535 and Codable with a default of 0")
  func loopValidation() throws {
    var config = config()
    config.animatedFormat = .gif
    #expect(config.animationLoopCount == 0)
    config.animationLoopCount = 3
    #expect(throws: Never.self) { try config.validate() }
    config.animationLoopCount = -1
    #expect(throws: MosaicError.self) { try config.validate() }
    config.animationLoopCount = 70_000
    #expect(throws: MosaicError.self) { try config.validate() }

    config.animationLoopCount = 4
    let data = try JSONEncoder().encode(config)
    #expect(try JSONDecoder().decode(MosaicConfiguration.self, from: data).animationLoopCount == 4)
    var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    object.removeValue(forKey: "animationLoopCount")
    let stripped = try JSONSerialization.data(withJSONObject: object)
    #expect(
      try JSONDecoder().decode(MosaicConfiguration.self, from: stripped).animationLoopCount == 0)
  }

  /// The `LoopCount` that ImageIO wrote into the file's container properties.
  private func loopCount(of url: URL, container: CFString) throws -> Int? {
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
    let group = properties?[container] as? [CFString: Any]
    return group?[kCGImagePropertyGIFLoopCount] as? Int
  }

  @Test("The loop count reaches the GIF file")
  func gifLoopCount() throws {
    let folder = try Fixture.scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let frames = (0..<3).map { index -> CGImage in
      let context = CGContext(
        data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      context.setFillColor(red: CGFloat(index) / 2, green: 0.2, blue: 0.7, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
      return context.makeImage()!
    }
    for loops in [0, 3] {
      let url = folder.appendingPathComponent("loop\(loops).gif")
      try AnimatedGifGenerator.save(
        frames: frames, to: url, format: .gif, frameDelay: 0.1, loopCount: loops)
      #expect(try loopCount(of: url, container: kCGImagePropertyGIFDictionary) == loops)
    }
  }

  @Test("An out-of-range loop count is refused by the encoder")
  func encoderRefuses() throws {
    let folder = try Fixture.scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let context = CGContext(
      data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let frame = context.makeImage()!
    #expect(throws: (any Error).self) {
      try AnimatedGifGenerator.save(
        frames: [frame, frame], to: folder.appendingPathComponent("x.gif"), format: .gif,
        frameDelay: 0.1, loopCount: 70_000)
    }
  }
}

// MARK: - configId and constraints

struct NamingPhase2IdentityTests {
  @Test("configId is 8 hex digits and stable")
  func shape() {
    let config = Fixture.mosaic()
    #expect(config.configId.count == 8)
    #expect(config.configId.allSatisfy { $0.isHexDigit })
    #expect(config.configId == MosaicConfiguration().configId)
    #expect(PreviewConfiguration().configId.count == 8)
  }

  @Test("configId follows the pixels, not the names")
  func followsPixels() {
    let base = MosaicConfiguration()
    var quality = base
    quality.compressionQuality = 0.5
    #expect(quality.configId != base.configId)
    var format = base
    format.format = .png
    #expect(format.configId != base.configId)
    var density = base
    density.density = .xl
    #expect(density.configId != base.configId)
    var overlay = base
    overlay.overlay.frameLabel.textColor = MosaicColor(red: 1, green: 0, blue: 0)
    #expect(overlay.configId != base.configId)
    var animated = base
    animated.gifMode = .withMosaic
    #expect(animated.configId != base.configId)

    var naming = base
    naming.outputdirectory = Fixture.root
    naming.filenameTemplate = "{name}"
    naming.outputDirectoryTemplate = "{root}/x"
    naming.existingOutputPolicy = .overwrite
    naming.nameSanitization = .none
    naming.mirrorSourceTree = true
    naming.writeManifest = true
    naming.animationFilenameTemplate = "{name}"
    #expect(naming.configId == base.configId)
    // A setting that doesn't change pixels leaves configurationHash alone too.
    #expect(naming.configurationHash == base.configurationHash)
  }

  @Test("A preview's configId follows its settings and not its names")
  func previewIdentity() {
    let base = PreviewConfiguration()
    var duration = base
    duration.targetDuration = 30
    #expect(duration.configId != base.configId)
    var naming = base
    naming.filenameTemplate = "{name}"
    naming.outputDirectory = Fixture.root
    naming.nameSanitization = .none
    #expect(naming.configId == base.configId)
  }

  @Test("{configId} resolves in templates")
  func token() {
    var config = Fixture.mosaic()
    config.filenameTemplate = "{configId}-{name}"
    let clip = Fixture.video("/Movies/a.mp4")
    #expect(
      config.generateFilename(originalFilename: "a", videoInput: clip)
        == "\(config.configId)-a.heic")
  }

  /// A configuration that breaks the rule `id`, for each listed rule.
  private func mosaicViolation(_ id: String) -> MosaicConfiguration? {
    var config = MosaicConfiguration()
    switch id {
    case "mosaic.compressionQuality": config.compressionQuality = 1.5
    case "mosaic.gifFps": config.gifFps = 0
    case "mosaic.reduceSourceReads-useAccurateTimestamps":
      config.reduceSourceReads = true
      config.useAccurateTimestamps = true
    case "mosaic.scenes-gifMode":
      config.scenes = SceneOptions(mode: .on)
      config.gifMode = .withMosaic
    case "mosaic.scenes.minimumShotDuration":
      config.scenes = SceneOptions(mode: .on, minimumShotDuration: 50)
    case "mosaic.fullPathInName-mirrorSourceTree":
      config.fullPathInName = true
      config.mirrorSourceTree = true
    case "mosaic.animationLoopCount": config.animationLoopCount = 70_000
    case "mosaic.minimumFreeSpace": config.minimumFreeSpace = -1
    case "mosaic.staleStagingMaxAge": config.staleStagingMaxAge = -1
    case "mosaic.outputFolderLayout-template": config.outputFolderLayout = .template
    case "mosaic.skipIfUnchanged-writeManifest": config.existingOutputPolicy = .skipIfUnchanged
    case "mosaic.grid.cells":
      config.layout.layoutType = .fixedGrid
      config.layout.grid = GridSpecification(rows: 40, columns: 40)
    case "mosaic.grid.aspectTolerance":
      config.layout.layoutType = .fixedGrid
      config.layout.grid = GridSpecification(rows: 2, columns: 2, aspectTolerance: 0.9)
    default: return nil
    }
    return config
  }

  @Test("Every published mosaic constraint is enforced by validate()")
  func mosaicConstraintsAreEnforced() {
    let ids = MosaicConfiguration.constraints.map(\.id)
    #expect(Set(ids).count == ids.count)
    for id in ids {
      guard let config = mosaicViolation(id) else {
        Issue.record("no violating configuration for \(id)")
        continue
      }
      #expect(throws: (any Error).self, "\(id)") { try config.validate() }
    }
    #expect(throws: Never.self) { try MosaicConfiguration().validate() }
  }

  private func previewViolation(_ id: String) -> PreviewConfiguration? {
    var config = PreviewConfiguration()
    switch id {
    case "preview.targetDuration": config.targetDuration = 0
    case "preview.minimumFreeSpace": config.minimumFreeSpace = -1
    case "preview.staleStagingMaxAge": config.staleStagingMaxAge = -1
    case "preview.minimumExtractDuration": config.minimumExtractDuration = -1
    case "preview.maximumPlaybackSpeed": config.maximumPlaybackSpeed = 0.5
    case "preview.compressionQuality": config.compressionQuality = 2
    case "preview.scenes.minimumShotDuration":
      config.scenes = SceneOptions(mode: .on, minimumShotDuration: 50)
    case "preview.fullPathInName-mirrorSourceTree":
      config.fullPathInName = true
      config.mirrorSourceTree = true
    case "preview.outputFolderLayout-template": config.outputFolderLayout = .template
    case "preview.skipIfUnchanged-writeManifest": config.existingOutputPolicy = .skipIfUnchanged
    case "preview.passthrough-showTimestampOverlay":
      config.exportPresetName = .AVAssetExportPresetPassthrough
      config.showTimestampOverlay = true
    case "preview.configurationSubfolder": config.outputFolderLayout = .configurationSubfolder
    case "preview.ffmpeg.crf":
      #if os(macOS)
        config.exportMode = .ffmpeg
        config.ffmpegEncodingOptions = FFmpegEncodingOptions(crf: 99)
      #else
        return nil
      #endif
    case "preview.ffmpeg-showTimestampOverlay":
      #if os(macOS)
        config.exportMode = .ffmpeg
        config.showTimestampOverlay = true
      #else
        return nil
      #endif
    default: return nil
    }
    return config
  }

  @Test("Every published preview constraint is enforced by validate()")
  func previewConstraintsAreEnforced() {
    for constraint in PreviewConfiguration.constraints {
      #if !os(macOS)
        if constraint.id.hasPrefix("preview.ffmpeg") { continue }
      #endif
      guard let config = previewViolation(constraint.id) else {
        Issue.record("no violating configuration for \(constraint.id)")
        continue
      }
      #expect(throws: (any Error).self, "\(constraint.id)") { try config.validate() }
    }
  }

  @Test("The constraints are Codable data a tool can read")
  func constraintsAreData() throws {
    let data = try JSONEncoder().encode(MosaicConfiguration.constraints)
    let back = try JSONDecoder().decode([ConfigurationConstraint].self, from: data)
    #expect(back == MosaicConfiguration.constraints)
    let range = try #require(back.first { $0.id == "mosaic.gifFps" })
    #expect(range.kind == .range)
    #expect(range.maximum == 240)
    #expect(range.minimumIsExclusive)
  }

  @Test("outputDirectory is a Swift alias of outputdirectory; the JSON key is unchanged")
  func outputDirectoryAlias() throws {
    var config = MosaicConfiguration()
    config.outputDirectory = Fixture.root
    #expect(config.outputdirectory == Fixture.root)
    config.outputdirectory = nil
    #expect(config.outputDirectory == nil)
    config.outputdirectory = Fixture.root
    let object = try #require(
      try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any])
    #expect(object["outputdirectory"] != nil)
    #expect(object["outputDirectory"] == nil)
  }

  @Test("Configurations saved before 2.4.0 decode with the new fields at their defaults")
  func oldPayloads() throws {
    let encoded = try JSONEncoder().encode(MosaicConfiguration())
    var object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    for key in [
      "sourceRoot", "mirrorSourceTree", "outputFolderLayout", "nameSanitization",
      "animationFilenameTemplate", "animationOutputDirectoryTemplate", "animationLoopCount",
      "writeManifest",
    ] { object.removeValue(forKey: key) }
    let config = try JSONDecoder().decode(
      MosaicConfiguration.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(config.sourceRoot == nil)
    #expect(!config.mirrorSourceTree)
    #expect(config.outputFolderLayout == .automatic)
    #expect(config.nameSanitization == .standard)
    #expect(config.animationFilenameTemplate == nil)
    #expect(config.animationOutputDirectoryTemplate == nil)
    #expect(config.animationLoopCount == 0)
    #expect(!config.writeManifest)
  }
}

// MARK: - Manifest

struct NamingPhase2ManifestTests {
  private func sample(formatVersion: Int = 1) throws -> Data {
    let manifest = OutputManifest(
      kind: .mosaic, configId: "abcd1234", runDate: Fixture.runDate,
      source: .init(
        name: "film", path: "/Movies/film.mp4", byteCount: 1_234_567, duration: 87.5,
        width: 1920, height: 1080, frameRate: 29.97, codec: "avc1", bitrate: 8_000_000),
      outputs: [.init(role: "mosaic", name: "film.heic", path: "/Out/film.heic")],
      mosaicConfiguration: MosaicConfiguration())
    var object = try #require(
      try JSONSerialization.jsonObject(with: OutputManifestStore.encode(manifest)) as? [String: Any]
    )
    object["formatVersion"] = formatVersion
    return try JSONSerialization.data(withJSONObject: object)
  }

  @Test("A manifest round-trips, with raw numbers for the source")
  func roundTrip() throws {
    let manifest = try OutputManifestStore.decode(sample())
    #expect(manifest.formatVersion == 1)
    #expect(manifest.kind == .mosaic)
    #expect(manifest.configId == "abcd1234")
    #expect(manifest.kitVersion == MosaicKitInfo.version)
    #expect(manifest.source.duration == 87.5)
    #expect(manifest.source.byteCount == 1_234_567)
    #expect(manifest.source.width == 1920)
    #expect(manifest.outputs.first?.name == "film.heic")
    #expect(manifest.mosaicConfiguration?.width == MosaicConfiguration().width)

    let json = try #require(String(data: OutputManifestStore.encode(manifest), encoding: .utf8))
    // Raw numbers, never formatted strings such as "01:27".
    #expect(json.contains("87.5"))
    #expect(!json.contains("01:27"))
  }

  @Test("Only the identity keys are required; unknown keys are ignored")
  func backwardCompatible() throws {
    let minimal = Data(
      #"{"formatVersion":1,"kind":"mosaic","configId":"00ff00ff","future":{"x":1}}"#.utf8)
    let manifest = try OutputManifestStore.decode(minimal)
    #expect(manifest.configId == "00ff00ff")
    #expect(manifest.kitVersion == "")
    #expect(manifest.outputs.isEmpty)
    #expect(manifest.source.path == "")
    #expect(manifest.mosaicConfiguration == nil)
  }

  @Test("A higher format version is refused with a typed error")
  func higherVersion() throws {
    #expect(throws: OutputManifestError.unsupportedFormatVersion(found: 2, supported: 1)) {
      try OutputManifestStore.decode(sample(formatVersion: 2))
    }
    #expect(throws: OutputManifestError.notAManifest) {
      try OutputManifestStore.decode(Data("not json".utf8))
    }
    #expect(throws: OutputManifestError.notAManifest) {
      try OutputManifestStore.decode(Data("{}".utf8))
    }
  }

  @Test("The manifest sits next to the output and is a generated output")
  func location() {
    let output = URL(fileURLWithPath: "/Out/film_mosaic_\(Fixture.stamp).heic")
    let url = OutputManifestStore.url(forOutput: output)
    #expect(url.lastPathComponent == "film_mosaic_\(Fixture.stamp).heic.mosaickit.json")
    #expect(url.deletingLastPathComponent().path == "/Out")
    #expect(OutputNaming.isGeneratedOutput(url))
  }

  @Test("writeManifest adds a manifest role to the plan; off by default")
  func planRole() throws {
    let directory = try Fixture.scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let clip = Fixture.video("/Movies/film.mp4")
    var config = Fixture.mosaic()
    config.outputdirectory = directory
    #expect(config.planOutputs(for: [clip]).entries[0].output(.manifest) == nil)
    config.writeManifest = true
    let entry = try #require(config.planOutputs(for: [clip]).entries.first)
    let manifest = try #require(entry.output(.manifest))
    #expect(manifest.url == OutputManifestStore.url(forOutput: entry.primary.url))

    var preview = Fixture.preview()
    preview.outputDirectory = directory
    preview.writeManifest = true
    let previewEntry = try #require(preview.planOutputs(for: [clip]).entries.first)
    #expect(previewEntry.output(.manifest) != nil)
  }

  @Test("skipIfUnchanged needs writeManifest")
  func policyNeedsManifest() {
    var config = Fixture.mosaic()
    config.existingOutputPolicy = .skipIfUnchanged
    #expect(throws: MosaicError.self) { try config.validate() }
    config.writeManifest = true
    #expect(throws: Never.self) { try config.validate() }
  }

  @Test("Generate, skip when unchanged, regenerate when the configuration changed")
  func skipIfUnchangedEndToEnd() async throws {
    let directory = try Fixture.scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try #require(Bundle.module.url(forResource: "test_video", withExtension: "mp4"))
    let clip = try await VideoInput(from: source)
    var config = MosaicConfiguration(
      width: 600, density: .xxl, format: .jpeg, layout: LayoutConfiguration(layoutType: .classic))
    config.outputdirectory = directory
    config.writeManifest = true
    config.existingOutputPolicy = .skipIfUnchanged
    config.filenameTemplate = "{name}"
    config.createOutputSubdirectory = false
    config.runDate = Date()
    let generator = try MetalMosaicGenerator()

    let first = try await generator.generateReportingOutcome(for: clip, config: config)
    #expect(first.disposition == .generated)
    let manifestURL = OutputManifestStore.url(forOutput: first.url)
    let written = try #require(try OutputManifestStore.read(forOutput: first.url))
    #expect(written.configId == config.configId)
    #expect(written.kind == .mosaic)
    #expect(written.source.path == source.path)
    #expect(written.outputs.contains { $0.role == "mosaic" })
    #expect(FileManager.default.fileExists(atPath: manifestURL.path))

    // Planned and run agree: unchanged → skipped.
    let plan = try #require(config.planOutputs(for: [clip]).entries.first)
    #expect(plan.primary.state == .willSkip)
    let second = try await generator.generateReportingOutcome(for: clip, config: config)
    #expect(second.disposition == .skipped)

    // A changed pixel setting → regenerated in place, manifest updated.
    var changed = config
    changed.compressionQuality = 0.3
    let replan = try #require(changed.planOutputs(for: [clip]).entries.first)
    #expect(replan.primary.state == .willOverwrite)
    let third = try await generator.generateReportingOutcome(for: clip, config: changed)
    #expect(third.disposition == .overwritten)
    #expect(third.url == first.url)
    let updated = try #require(try OutputManifestStore.read(forOutput: third.url))
    #expect(updated.configId == changed.configId)
    #expect(updated.configId != written.configId)

    // No manifest at all → regenerate.
    try FileManager.default.removeItem(at: manifestURL)
    let fourth = try await generator.generateReportingOutcome(for: clip, config: changed)
    #expect(fourth.disposition == .overwritten)
    #expect(FileManager.default.fileExists(atPath: manifestURL.path))
  }

  @Test("A preview records its manifest identity")
  func previewManifestIdentity() throws {
    let preview = Fixture.preview()
    let manifest = OutputManifest(
      kind: .preview, configId: preview.configId, runDate: nil,
      source: .init(name: "a", path: "/a.mp4"), outputs: [], previewConfiguration: preview)
    let back = try OutputManifestStore.decode(OutputManifestStore.encode(manifest))
    #expect(back.kind == .preview)
    #expect(back.configId == preview.configId)
    #expect(back.previewConfiguration?.targetDuration == preview.targetDuration)
  }
}
