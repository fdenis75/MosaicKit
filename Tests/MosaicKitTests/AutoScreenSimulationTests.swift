import Foundation
import Testing
@testable import MosaicKit

/// Generates `.auto` mosaics for simulated device screens at every density, for a visual check
/// of the layout (I-50). Skips itself without `MOSAICKIT_LOCALVIDEO1`. The mosaics are kept in
/// `AutoMosaic/<timestamp>` under `MOSAICKIT_OUTPUTFOLDER` (or a temporary folder).
@Suite("Auto screen simulation", .serialized)
struct AutoScreenSimulationTests {

    private static let videoURL: URL? = TestEnvironment.localVideo(1)

    /// A simulated screen in points, as `UIScreen.bounds` / `NSScreen.frame` report it.
    private struct Device {
        let name: String
        let widthPoints: Int
        let heightPoints: Int
        let scale: Int
        let rotates: Bool

        func screens() -> [(label: String, screen: AutoScreen)] {
            let portrait = AutoScreen(pixelWidth: widthPoints * scale, pixelHeight: heightPoints * scale, scale: CGFloat(scale))
            guard rotates else { return [(name, portrait)] }
            let landscape = AutoScreen(pixelWidth: heightPoints * scale, pixelHeight: widthPoints * scale, scale: CGFloat(scale))
            return [("\(name)-portrait", portrait), ("\(name)-landscape", landscape)]
        }
    }

    private static let devices: [Device] = [
        Device(name: "iPhone17", widthPoints: 393, heightPoints: 852, scale: 3, rotates: true),
        Device(name: "iPhoneProMax", widthPoints: 440, heightPoints: 956, scale: 3, rotates: true),
        Device(name: "iPadMini", widthPoints: 744, heightPoints: 1133, scale: 2, rotates: true),
        Device(name: "iPad11", widthPoints: 820, heightPoints: 1180, scale: 2, rotates: true),
        Device(name: "iPadPro13", widthPoints: 1032, heightPoints: 1376, scale: 2, rotates: true),
        Device(name: "MacBookNeo", widthPoints: 1204, heightPoints: 753, scale: 2, rotates: false),
        Device(name: "MacBookNeoScaled", widthPoints: 1408, heightPoints: 881, scale: 2, rotates: false),
        Device(name: "MacBookPro14", widthPoints: 1512, heightPoints: 982, scale: 2, rotates: false),
        Device(name: "MacBookPro16", widthPoints: 1728, heightPoints: 1117, scale: 2, rotates: false),
        Device(name: "Display5K", widthPoints: 2560, heightPoints: 1440, scale: 2, rotates: false),
    ]

    @Test("Generate .auto mosaics for every simulated screen at every density")
    func generateAll() async throws {
        guard let videoURL = Self.videoURL else {
            print("⚠️  AutoScreenSimulationTests skipped: MOSAICKIT_LOCALVIDEO1 is not set.")
            return
        }
        let stamp = Date().formatted(.verbatim("\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                                               locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        let root = try TestEnvironment.outputFolder(named: "AutoMosaic/\(stamp)")
        let video = try await VideoInput(from: videoURL)
        print("🖥️  Auto screen simulation → \(root.path)")

        var failures: [String] = []
        var count = 0
        for device in Self.devices {
            for (label, screen) in device.screens() {
          //  let folder = root.appendingPathComponent(label, isDirectory: true)
             //   try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for density in DensityConfig.allCases {
                    var config = MosaicConfiguration(width: 1000, density: density, format: .jpeg,
                                                     layout: LayoutConfiguration(layoutType: .auto),
                                                     outputdirectory: root)
                    config.filenameTemplate = "{hash}_{name}_\(label).{ext}"
                    config.pinnedScreen = screen
                    config.createOutputSubdirectory = false
                    do {
                        let url = try await MetalMosaicGenerator().generate(for: video, config: config)
                        count += 1
                        print("✅ \(label) \(density.name) → \(url.lastPathComponent)")
                    } catch {
                        failures.append("\(label) \(density.name): \(error.localizedDescription)")
                        print("❌ \(label) \(density.name): \(error.localizedDescription)")
                    }
                }
            }
        }
        print("Generated \(count) mosaics in \(root.path)")
        #expect(failures.isEmpty, "Failed: \(failures.joined(separator: "; "))")
    }
}
