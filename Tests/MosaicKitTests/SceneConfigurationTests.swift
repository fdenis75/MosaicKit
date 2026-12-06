import Foundation
import Testing
@testable import MosaicKit

struct SceneConfigurationTests {
    // Payloads captured from 2.0.11 (no `scenes`, no `sceneMarking`).
    private static let oldMosaicJSON = #"{"animatedFormat":"webp","backgroundColor":{"alpha":1,"blue":0.5,"green":0.5,"red":0.5},"compressionQuality":0.4,"createOutputSubdirectory":true,"density":{"extractsMultiplier":0.25,"factor":0.5,"name":"XL","thumbnailCountDescription":"low"},"format":"heif","fullPathInName":false,"gifFps":10,"gifMode":"disabled","gifSize":"small","includeMetadata":true,"layout":{"aspectRatio":"16:9","layoutType":"custom","spacing":-1,"visual":{"addBorder":false,"addShadow":true,"borderColor":"white","borderWidth":1,"shadowSettings":{"offset":[0,-2],"opacity":0.5,"radius":4}}},"overwrite":false,"reduceSourceReads":false,"useAccurateTimestamps":false,"useMovieColorsForBg":true,"width":2000}"#
    private static let oldPreviewJSON = #"{"compressionQuality":0.8,"density":{"extractsMultiplier":0.25,"factor":0.5,"name":"XL","thumbnailCountDescription":"low"},"enableAppLifecycleMonitor":true,"enableExportRetry":true,"enableResumableExport":false,"exportMaxResolution":"1080p","exportMode":"native","exportPresetName":"AVAssetExportPresetHEVC1920x1080","format":"mp4","fullPathInName":false,"includeAudio":true,"maximumPlaybackSpeed":null,"minimumExtractDuration":null,"overwrite":false,"sJSExportPresetName":"HEVC","showTimestampOverlay":false,"targetDuration":30}"#

    private let video = VideoInput(canonicalID: UUID(),
                                   url: URL(fileURLWithPath: "/tmp/clip.mp4"),
                                   duration: 60, width: 1920, height: 1080)
    private let on = SceneOptions(mode: .on)

    private func mosaic(_ layout: LayoutConfiguration) -> MosaicConfiguration {
        var config = MosaicConfiguration(layout: layout)
        config.pinnedScreen = AutoScreen(pixelWidth: 1920, pixelHeight: 1080, scale: 1)
        return config
    }

    @Test("A 2.0.11 mosaic payload decodes with scenes off and the default marking")
    func oldMosaicPayloadDecodesWithScenesOff() throws {
        let config = try JSONDecoder().decode(MosaicConfiguration.self, from: Data(Self.oldMosaicJSON.utf8))
        #expect(config.scenes == .off)
        #expect(config.sceneMarking == [.divider, .badge])
    }

    @Test("A 2.0.11 preview payload decodes with scenes off")
    func oldPreviewPayloadDecodesWithScenesOff() throws {
        let config = try JSONDecoder().decode(PreviewConfiguration.self, from: Data(Self.oldPreviewJSON.utf8))
        #expect(config.scenes == .off)
    }

    @Test("Scenes settings round-trip")
    func roundTrip() throws {
        var mosaic = MosaicConfiguration.default
        mosaic.scenes = SceneOptions(mode: .on, minimumShotDuration: 2, writeSidecar: false)
        mosaic.sceneMarking = [.border]
        let decodedMosaic = try JSONDecoder().decode(MosaicConfiguration.self, from: JSONEncoder().encode(mosaic))
        #expect(decodedMosaic.scenes == mosaic.scenes)
        #expect(decodedMosaic.sceneMarking == [.border])

        var preview = PreviewConfiguration()
        preview.scenes = SceneOptions(mode: .on, minimumShotDuration: 1)
        let decodedPreview = try JSONDecoder().decode(PreviewConfiguration.self, from: JSONEncoder().encode(preview))
        #expect(decodedPreview.scenes == preview.scenes)
    }

    @Test("Scenes off keeps every layout token, hash and mosaic name at its 2.0.11 value")
    func scenesOffNamesAreByteIdenticalToGolden() {
        let cases: [(LayoutConfiguration, String, String)] = [
            (LayoutConfiguration(layoutType: .auto), "auto-1920x1080", "M_auto-1920x1080"),
            (LayoutConfiguration(layoutType: .custom), "custom", "2000_M_16-9_custom"),
            (.fixedGrid(rows: 4, columns: 6), "fixedGrid-4x6-sp4", "2000_M_16-9_fixedGrid-4x6-sp4"),
        ]
        for (layout, token, hash) in cases {
            var config = mosaic(layout)
            #expect(config.layoutToken == token)
            #expect(config.configurationHash == hash)
            config.filenameTemplate = "{name}_{layout}_{hash}.{ext}"
            #expect(config.generateFilename(originalFilename: "clip", videoInput: video) == "clip_\(token)_\(hash).heic")
        }
        var preview = PreviewConfiguration()
        preview.filenameTemplate = "{name}_{duration}_{density}.{ext}"
        #expect(preview.generateFilename(for: video) == "clip_1m_M.mp4")
    }

    @Test("Scenes on adds +sc to the layout token, the hash and the template names")
    func scenesOnAddsScToken() {
        var config = mosaic(LayoutConfiguration(layoutType: .custom))
        config.scenes = on
        #expect(config.layoutToken == "custom+sc")
        #expect(config.configurationHash == "2000_M_16-9_custom+sc")
        config.filenameTemplate = "{name}_{layout}.{ext}"
        #expect(config.generateFilename(originalFilename: "clip", videoInput: video) == "clip_custom+sc.heic")
        var grid = mosaic(.fixedGrid(rows: 4, columns: 6))
        grid.scenes = on
        #expect(grid.layoutToken == "fixedGrid-4x6-sp4+sc")
    }

    @Test("Mode off never adds a token, whatever the other options say")
    func offWithOtherOptionsAddsNoToken() {
        var config = mosaic(LayoutConfiguration(layoutType: .custom))
        config.scenes = SceneOptions(mode: .off, minimumShotDuration: 3)
        #expect(config.layoutToken == "custom")
    }

    @Test("Default options give the bare +sc token")
    func defaultOptionsOnGiveBareScToken() {
        #expect(on.nameToken == "+sc")
        #expect(SceneOptions.off.nameToken == "")
        #expect(SceneOptions(mode: .on, writeSidecar: false).nameToken == "+sc")
    }

    @Test("A custom minimum gives a stable hashed token that differs per value")
    func customMinimumGivesHashedToken() {
        let two = SceneOptions(mode: .on, minimumShotDuration: 2)
        let three = SceneOptions(mode: .on, minimumShotDuration: 3)
        #expect(two.nameToken == SceneOptions(mode: .on, minimumShotDuration: 2, writeSidecar: false).nameToken)
        #expect(two.nameToken != three.nameToken)
        #expect(two.nameToken.range(of: #"^\+sc-[0-9a-f]{4}$"#, options: .regularExpression) != nil)
    }

    @Test("The preview default name is unchanged when scenes are on")
    func previewDefaultNameUnchangedWhenScenesOn() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        var preview = PreviewConfiguration()
        let off = preview.generateFilename(for: video, referenceDate: date)
        preview.scenes = on
        #expect(preview.generateFilename(for: video, referenceDate: date) == off)
    }

    @Test("{scenes} resolves to scenes or noscenes, and to nothing for a nil token")
    func scenesTemplateTokenResolves() {
        var preview = PreviewConfiguration()
        preview.filenameTemplate = "{name}_{scenes}.{ext}"
        #expect(preview.generateFilename(for: video) == "clip_noscenes.mp4")
        preview.scenes = on
        #expect(preview.generateFilename(for: video) == "clip_scenes.mp4")

        var config = mosaic(LayoutConfiguration(layoutType: .custom))
        config.filenameTemplate = "{name}_{scenes}.{ext}"
        #expect(config.generateFilename(originalFilename: "clip", videoInput: video) == "clip_noscenes.heic")
        config.scenes = on
        #expect(config.generateFilename(originalFilename: "clip", videoInput: video) == "clip_scenes.heic")
    }

    @Test("Validation rejects a minimum shot outside 0.1 to 10 s")
    func validationRejectsMinimumShotOutsideTenthToTenSeconds() throws {
        for bad in [0.05, 10.5, 0, -1, Double.nan, .infinity] {
            var config = MosaicConfiguration.default
            config.scenes = SceneOptions(mode: .on, minimumShotDuration: bad)
            #expect(throws: MosaicError.self) { try config.validate() }
            var preview = PreviewConfiguration()
            preview.scenes = SceneOptions(mode: .on, minimumShotDuration: bad)
            #expect(throws: PreviewError.self) { try preview.validate() }
        }
        for good in [0.1, 0.5, 10] {
            var config = MosaicConfiguration.default
            config.scenes = SceneOptions(mode: .on, minimumShotDuration: good)
            try config.validate()
            var preview = PreviewConfiguration()
            preview.scenes = SceneOptions(mode: .on, minimumShotDuration: good)
            try preview.validate()
        }
    }

    @Test("Validation rejects scenes with an animated export, and names the field")
    func validationRejectsScenesWithAnimatedExport() {
        var config = MosaicConfiguration.default
        config.scenes = on
        config.gifMode = .gifOnly
        config.animatedFormat = .gif
        do {
            try config.validate()
            Issue.record("expected invalidConfiguration")
        } catch MosaicError.invalidConfiguration(let message) {
            #expect(message.contains("scenes"))
        } catch {
            Issue.record("unexpected error \(error)")
        }
        config.scenes = .off
        #expect(throws: Never.self) { try config.validate() }
    }

    @Test("The uneven layout drops the divider from the effective marking")
    func unevenLayoutDropsDividerInEffectiveMarking() {
        var config = MosaicConfiguration(layout: LayoutConfiguration(layoutType: .uneven))
        config.sceneMarking = [.divider, .badge, .border]
        #expect(config.effectiveSceneMarking == [.badge, .border])
        config.layout.layoutType = .custom
        #expect(config.effectiveSceneMarking == [.divider, .badge, .border])
    }
}
