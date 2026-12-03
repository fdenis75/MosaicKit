import Foundation
import CoreGraphics
import Testing
@testable import MosaicKit

struct MosaicConfigurationTests {
    @Test("3:4 round-trips, names paths 3-4, and is the nearest preset for portrait sizes near it")
    func standardVertical() throws {
        let ratio = AspectRatio.standardVertical
        #expect(ratio.ratio == 0.75)
        #expect(AspectRatio.allCases.contains(ratio))
        #expect(try JSONDecoder().decode(AspectRatio.self, from: Data("\"3:4\"".utf8)) == ratio)
        #expect(AspectRatio.findNearest(to: CGSize(width: 1500, height: 2000)) == ratio)
        let config = MosaicConfiguration(layout: LayoutConfiguration(aspectRatio: ratio, layoutType: .classic))
        #expect(config.configurationHash.contains("_3-4_"))
    }

    @Test("MosaicConfiguration default values are stable")
    func defaultValues() {
        let config = MosaicConfiguration.default

        #expect(config.width == 2000)
        #expect(config.density == .xl)
        #expect(config.format == .heif)
        #expect(config.layout.layoutType == .custom)
        #expect(config.includeMetadata == true)
        #expect(config.useAccurateTimestamps == false)
        #expect(config.compressionQuality == 0.4)
        #expect(config.useMovieColorsForBg == true)
    }

    @Test("MosaicConfiguration combinations round-trip through Codable")
    func codableCombinations() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let formats: [OutputFormat] = [.jpeg, .png, .heif]
        let metadataOptions = [true, false]
        let accurateOptions = [true, false]
        let fullPathOptions = [true, false]
        let movieColorOptions = [true, false]

        var checked = 0

        for density in DensityConfig.allCases {
            for format in formats {
                for aspect in AspectRatio.allCases {
                    for layoutType in [LayoutType.auto, .custom, .classic, .iphone] {
                        for includeMetadata in metadataOptions {
                            for accurate in accurateOptions {
                                for fullPath in fullPathOptions {
                                    for useMovieColors in movieColorOptions {
                                        var config = MosaicConfiguration(
                                            width: 4096,
                                            density: density,
                                            format: format,
                                            layout: LayoutConfiguration(
                                                aspectRatio: aspect,
                                                spacing: 6,
                                                layoutType: layoutType,
                                                visual: VisualSettings(
                                                    addBorder: true,
                                                    borderColor: .gray,
                                                    borderWidth: 2,
                                                    addShadow: true,
                                                    shadowSettings: ShadowSettings(opacity: 0.4, radius: 3, offset: CGSize(width: 2, height: -1))
                                                )
                                            ),
                                            includeMetadata: includeMetadata,
                                            useAccurateTimestamps: accurate,
                                            compressionQuality: 0.65,
                                            outputdirectory: URL(fileURLWithPath: "/tmp/mosaic-tests"),
                                            fullPathInName: fullPath,
                                            useMovieColorsForBg: useMovieColors,
                                            backgroundColor: MosaicColor(red: 0.1, green: 0.2, blue: 0.3, alpha: 0.9)
                                        )
                                        config.updateAspectRatio(new: aspect)

                                        let data = try encoder.encode(config)
                                        let decoded = try decoder.decode(MosaicConfiguration.self, from: data)

                                        #expect(decoded.width == config.width)
                                        #expect(decoded.density == config.density)
                                        #expect(decoded.format == config.format)
                                        #expect(decoded.layout.aspectRatio.rawValue == config.layout.aspectRatio.rawValue)
                                        #expect(decoded.layout.layoutType == config.layout.layoutType)
                                        #expect(decoded.layout.spacing == config.layout.spacing)
                                        #expect(decoded.includeMetadata == config.includeMetadata)
                                        #expect(decoded.useAccurateTimestamps == config.useAccurateTimestamps)
                                        #expect(decoded.fullPathInName == config.fullPathInName)
                                        #expect(decoded.useMovieColorsForBg == config.useMovieColorsForBg)
                                        #expect(decoded.configurationHash.contains(config.density.name))

                                        checked += 1
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        #expect(checked > 0)
    }

    @Test("MosaicConfiguration output path and filename combinations are deterministic")
    func pathAndFilenameCombinations() async {
        let video = await makeVideoInput(
            filePath: "/Volumes/volname/test/test.mp4"
        )

        let root = URL(fileURLWithPath: "/tmp/output-root")
        let config = MosaicConfiguration(
            width: 5120,
            density: .m,
            format: .png,
            layout: LayoutConfiguration(aspectRatio: .vertical, layoutType: .custom),
            includeMetadata: true,
            useAccurateTimestamps: true,
            compressionQuality: 0.5,
            outputdirectory: nil,
            fullPathInName: false,
            useMovieColorsForBg: false,
            backgroundColor: .defaultGray
        )

        let outputDirectory = config.generateOutputDirectory(rootDirectory: root, videoInput: video)
        #expect(outputDirectory.path.contains(config.configurationHash))

        let defaultFilename = config.generateFilename(originalFilename: "test", videoInput: video)
        #expect(defaultFilename.hasPrefix("test_mosaic_") && defaultFilename.hasSuffix(".png"))
        var pinned = config
        pinned.runDate = Date(timeIntervalSince1970: 0)
        #expect(pinned.generateFilename(originalFilename: "test", videoInput: video, referenceDate: pinned.runDate) == pinned.generateFilename(originalFilename: "test", videoInput: video))

        let fullPathConfig = MosaicConfiguration(
            width: config.width,
            density: config.density,
            format: config.format,
            layout: config.layout,
            includeMetadata: config.includeMetadata,
            useAccurateTimestamps: config.useAccurateTimestamps,
            compressionQuality: config.compressionQuality,
            outputdirectory: config.outputdirectory,
            fullPathInName: true,
            useMovieColorsForBg: config.useMovieColorsForBg,
            backgroundColor: config.backgroundColor
        )
        let fullPathFilename = fullPathConfig.generateFilename(originalFilename: "test", videoInput: video)
        #expect(fullPathFilename.hasPrefix("_Volumes_volname_test"))
        #expect(fullPathFilename.hasSuffix(".png"))
    }

    @Test("createOutputSubdirectory disables subdirectory creation")
    func createOutputSubdirectoryDisabled() async {
        let video = await makeVideoInput(filePath: "/Volumes/volname/test/test.mp4")
        let root = URL(fileURLWithPath: "/tmp/output-root")

        var config = MosaicConfiguration(width: 5120, density: .m, format: .png)
        config.createOutputSubdirectory = false

        let outputDirectory = config.generateOutputDirectory(rootDirectory: root, videoInput: video)
        #expect(outputDirectory == root)
    }

    @Test("createOutputSubdirectory false overrides outputDirectoryTemplate")
    func createOutputSubdirectoryOverridesTemplate() async {
        let video = await makeVideoInput(filePath: "/Volumes/volname/test/test.mp4")
        let root = URL(fileURLWithPath: "/tmp/output-root")

        var config = MosaicConfiguration(width: 5120, density: .m, format: .png)
        config.outputDirectoryTemplate = "{root}/{density}"
        config.createOutputSubdirectory = false

        let outputDirectory = config.generateOutputDirectory(rootDirectory: root, videoInput: video)
        #expect(outputDirectory == root)
    }

    @Test("outputDirectoryTemplate resolves width, density, aspectRatio, layout, date, and time tokens")
    func outputDirectoryTemplateTokens() async {
        let video = await makeVideoInput(filePath: "/Volumes/volname/test/test.mp4")
        let root = URL(fileURLWithPath: "/tmp/output-root")

        var config = MosaicConfiguration(
            width: 3840,
            density: .s,
            format: .png,
            layout: LayoutConfiguration(aspectRatio: .vertical, layoutType: .classic)
        )
        config.outputDirectoryTemplate = "{root}/{date}/{time}/{width}_{density}_{aspectRatio}_{layout}"

        let outputDirectory = config.generateOutputDirectory(rootDirectory: root, videoInput: video)
        let relativePath = outputDirectory.path.replacingOccurrences(of: root.path + "/", with: "")
        let components = relativePath.split(separator: "/")

        #expect(components.count == 3)
        #expect(components[0].wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil, "Missing date component")
        #expect(components[1].wholeMatch(of: /\d{2}-\d{2}-\d{2}/) != nil, "Missing time component")
        #expect(components[2] == "3840_S_9-16_classic")
    }

    @Test("{aspectRatio} renders with a dash in directory and filename templates (I-11)")
    func aspectRatioTokenHasNoColon() async {
        let video = await makeVideoInput(filePath: "/Volumes/volname/test/test.mp4")
        var config = MosaicConfiguration(width: 3840, density: .s)
        config.layout.aspectRatio = .vertical
        config.outputDirectoryTemplate = "{root}/{aspectRatio}"
        config.filenameTemplate = "{name}_{aspectRatio}"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mosaic-tests")

        let directory = config.generateOutputDirectory(rootDirectory: root, videoInput: video)
        #expect(directory.lastPathComponent == "9-16")
        let filename = config.generateFilename(originalFilename: "test", videoInput: video)
        #expect(!filename.contains(":"))
        #expect(filename.contains("9-16"))
    }

    @Test("createOutputSubdirectory round-trips through Codable")
    func createOutputSubdirectoryCodableRoundTrip() throws {
        var config = MosaicConfiguration.default
        config.createOutputSubdirectory = false

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(MosaicConfiguration.self, from: data)

        #expect(decoded.createOutputSubdirectory == false)
    }

    @Test("Decoding a payload missing createOutputSubdirectory (pre-1.4.3) defaults to true")
    func decodeMissingCreateOutputSubdirectoryDefaultsToTrue() throws {
        var config = MosaicConfiguration.default
        config.createOutputSubdirectory = false

        let data = try JSONEncoder().encode(config)
        var jsonObject = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        jsonObject.removeValue(forKey: "createOutputSubdirectory")
        let strippedData = try JSONSerialization.data(withJSONObject: jsonObject)

        let decoded = try JSONDecoder().decode(MosaicConfiguration.self, from: strippedData)
        #expect(decoded.createOutputSubdirectory == true)
    }

    @Test("Deprecated iPhone initializer maps to modern background settings")
    func deprecatedIphoneInitMapping() {
        let iphoneConfig = MosaicConfiguration(forIphone: true)
        let nonIphoneConfig = MosaicConfiguration(forIphone: false)

        #expect(iphoneConfig.useMovieColorsForBg == false)
        #expect(nonIphoneConfig.useMovieColorsForBg == true)
        #expect(iphoneConfig.backgroundColor == .defaultGray)
        #expect(nonIphoneConfig.backgroundColor == .defaultGray)
        // Deprecated init must also initialise the overlay field
        #expect(iphoneConfig.overlay.frameLabel.show    == true)
        #expect(iphoneConfig.overlay.watermark          == nil)
        #expect(iphoneConfig.overlay.colorDNA.show      == false)
    }

    @Test("configurationHash contains all four components")
    func configurationHashComponents() {
        let config = MosaicConfiguration(
            width: 3840,
            density: .s,
            format: .jpeg,
            layout: LayoutConfiguration(aspectRatio: .vertical, layoutType: .classic)
        )
        let hash = config.configurationHash
        #expect(hash.contains("3840"),    "Hash missing width")
        #expect(hash.contains(config.density.name), "Hash missing density name")
        // Aspect ratio stored as "9:16"; colon replaced with dash
        #expect(hash.contains("9-16"),    "Hash missing aspect ratio")
        #expect(hash.contains("classic"), "Hash missing layout type")
    }

    @Test("MosaicConfiguration.default overlay field round-trips through Codable")
    func defaultConfigOverlayCodable() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let data    = try encoder.encode(MosaicConfiguration.default)
        let decoded = try decoder.decode(MosaicConfiguration.self, from: data)
        #expect(decoded.overlay.frameLabel.show  == true)
        #expect(decoded.overlay.watermark        == nil)
        #expect(decoded.overlay.colorDNA.show    == false)
        #expect(decoded.overlay.header.fields.count == 7)
        #expect(decoded.overlay.header.fields.contains(.filePath))
    }

    @Test("A templated name with a very deep full path keeps the file name and stays writable")
    func templatedFullPathIsCapped() async {
        let folders = Array(repeating: "Collection of films préférés", count: 12).joined(separator: "/")
        let video = await makeVideoInput(filePath: "/Volumes/\(folders)/holiday.mp4")
        var config = MosaicConfiguration(width: 2000)
        config.fullPathInName = true
        config.filenameTemplate = "{name}_{hash}.{ext}"

        let name = config.generateFilename(originalFilename: "holiday", videoInput: video)

        #expect(name.utf8.count <= 255)
        #expect(name.hasSuffix("_holiday_\(config.configurationHash).\(config.format.fileExtension)"))
    }

    private func makeVideoInput(filePath: String) async -> VideoInput {
        await VideoInput(url: URL(fileURLWithPath: filePath))
    }
}

@Test("A saved \"dynamic\" layout type, removed in 2.0, decodes as custom")
func removedDynamicLayoutDecodes() throws {
    let types = try JSONDecoder().decode([LayoutType].self, from: Data(#"["dynamic","classic"]"#.utf8))
    #expect(types == [.custom, .classic])
    #expect(throws: DecodingError.self) { try JSONDecoder().decode([LayoutType].self, from: Data(#"["nope"]"#.utf8)) }
}
