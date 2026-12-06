import AVFoundation
import CryptoKit
import Foundation
import OSLog

private let logger = Logger(subsystem: "com.mosaicKit", category: "ResumableExport")

/// Checkpoints of interrupted `.native` preview exports (OS 27, opt-in through
/// ``PreviewConfiguration/enableResumableExport``).
///
/// A cancelled or interrupted export leaves its checkpoint, and the next export of the same
/// source with the same settings continues it. MosaicKit can't tell a user's cancel from an
/// app being suspended: call ``removeAll(in:)`` to discard checkpoints that must not resume.
public enum ResumablePreviewExports {
    /// Used when ``PreviewConfiguration/resumableExportDirectory`` is `nil`.
    public static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "MosaicKit/ResumableExports", directoryHint: .isDirectory)
    }

    static let maximumAge: TimeInterval = 7 * 24 * 3600
    static let maximumBytes = 2 * 1_073_741_824

    /// Bump when a change to composition or export setup makes older checkpoints unusable.
    private static let formatVersion = "1"

    /// An exclusive file lock on one key. A file lock, not an in-memory set: unsandboxed
    /// processes (a CLI and an app) share the default directory.
    private static func lock(_ key: String, in root: URL) -> Int32? {
        let descriptor = open(root.appending(path: "\(key).lock").path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    /// Deletes every checkpoint that no export is using.
    public static func removeAll(in directory: URL? = nil) {
        sweep(in: directory ?? defaultDirectory, maximumAge: 0, maximumBytes: 0)
    }

    /// Deletes checkpoints older than `maximumAge`, then the oldest ones above `maximumBytes`.
    static func sweep(in root: URL, maximumAge: TimeInterval = maximumAge, maximumBytes: Int = maximumBytes) {
        let files = FileManager.default
        guard let folders = try? files.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey]
        ) else { return }
        var kept = 0
        let newestFirst = folders.compactMap { folder -> (URL, Date)? in
            let values = try? folder.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey])
            // Only folders this type names: the root may be one the app also uses.
            guard values?.isDirectory == true, isKey(folder.lastPathComponent) else { return nil }
            return (folder, values?.contentModificationDate ?? .distantPast)
        }.sorted { $0.1 > $1.1 }
        for (folder, modified) in newestFirst {
            // Held while deleting, so no export can start on the folder meanwhile.
            guard let descriptor = lock(folder.lastPathComponent, in: root) else { continue }
            defer { close(descriptor) }
            let size = byteSize(of: folder)
            if Date().timeIntervalSince(modified) >= maximumAge || kept + size > maximumBytes {
                try? files.removeItem(at: folder)
            } else {
                kept += size
            }
        }
    }

    private static func isKey(_ name: String) -> Bool {
        name.count == 64 && name.allSatisfy(\.isHexDigit)
    }

    private static func byteSize(of folder: URL) -> Int {
        let contents = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        var total = 0
        while let file = contents?.nextObject() as? URL {
            total += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return total
    }

    /// Whether an export may be made resumable. Speed-up is excluded because a resumable
    /// export of a time-scaled composition can "succeed" with its video cut short, and
    /// passthrough is not supported.
    static func isEligible(config: PreviewConfiguration, playbackSpeed: Double) -> Bool {
        config.enableResumableExport
            && config.exportMode == .native
            && config.effectiveExportPreset != nativeExportPreset.AVAssetExportPresetPassthrough.rawValue
            && playbackSpeed == 1
    }

    /// Identifies what an export would produce. Not the output's name or folder, which can
    /// differ between the interrupted run and the one that resumes it.
    static func key(source: URL, composition: AVComposition, renderSize: CGSize?, config: PreviewConfiguration) -> String? {
        guard source.isFileURL,
              let attributes = try? FileManager.default.attributesOfItem(atPath: source.path),
              let size = attributes[.size] as? Int,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        var parts = [
            source.standardizedFileURL.path, "\(size)", "\(modified.timeIntervalSince1970)",
            formatVersion, config.effectiveExportPreset, config.format.rawValue, "\(config.includeAudio)",
            "\(config.showTimestampOverlay)", "\(renderSize?.width ?? 0)x\(renderSize?.height ?? 0)",
            ProcessInfo.processInfo.operatingSystemVersionString,
        ]
        for track in composition.tracks {
            parts.append(track.mediaType.rawValue)
            for segment in track.segments {
                let map = segment.timeMapping
                parts.append([map.source.start, map.source.duration, map.target.start, map.target.duration]
                    .map { "\($0.value)/\($0.timescale)" }.joined(separator: ","))
            }
        }
        return SHA256.hash(data: Data(parts.joined(separator: "|").utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// One checkpoint folder, held by a single export at a time.
    struct Checkpoint: Sendable {
        let folder: URL
        fileprivate let descriptor: Int32
        /// Where AVFoundation keeps its partial segments.
        var segments: URL { folder.appending(path: "segments", directoryHint: .isDirectory) }
        /// The export's output. Its path must not change between attempts.
        func output(pathExtension: String) -> URL { folder.appending(path: "output.\(pathExtension)") }

        func prepare() throws {
            try FileManager.default.createDirectory(at: segments, withIntermediateDirectories: true)
            var url = folder
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            values.contentModificationDate = Date()
            try? url.setResourceValues(values)
        }

        func discard() { try? FileManager.default.removeItem(at: folder) }

        /// Gives the key up. Call exactly once.
        func release() { close(descriptor) }
    }

    /// `nil` when another export, in this process or another, already holds this key.
    static func claim(key: String, in root: URL) -> Checkpoint? {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard let descriptor = lock(key, in: root) else { return nil }
        return Checkpoint(folder: root.appending(path: key, directoryHint: .isDirectory), descriptor: descriptor)
    }

    /// Thrown inside the exporter: discard the checkpoint and export the ordinary way.
    struct Unusable: Error {
        let reason: String
    }

    /// What to do with the checkpoint of a resumable export that did not succeed.
    static func keepsCheckpoint(after failure: PreviewError, progress: Double) -> Bool {
        switch failure {
        case .cancelled:
            return true
        case .exportStalled:
            // The configurations that can't be resumed hang without ever reporting progress.
            return progress > 0
        case .encodingFailed(_, let error):
            let error = error as NSError?
            return error?.domain == AVFoundationErrorDomain && error?.code == -11847
        default:
            return false
        }
    }

    /// Catches an export that reports success with its video cut short.
    static func checkDuration(of output: URL, expected: Double) async throws {
        let track = try await AVURLAsset(url: output).loadTracks(withMediaType: .video).first
        let actual = try await track?.load(.timeRange).duration.seconds ?? 0
        guard actual >= expected - 0.5 else {
            logger.error("Resumable export is short: \(actual)s of \(expected)s")
            throw Unusable(reason: "output video is \(actual)s, expected \(expected)s")
        }
    }
}
