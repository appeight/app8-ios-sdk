//
//  VideoStore.swift
//  App8Engine
//
//  Videos (docs/photos.md, "Videos"): files the `captureVideo` action stored,
//  named by the id in their `video://<id>` reference. The poster (first frame)
//  is a stored photo with the same id, `photo://<id>`, so whatever keeps the
//  video keeps its poster (the launch cleanup looks for the id).
//  Storage: Application Support/app8/<appId>/videos/<id>.<mov|mp4|m4v>.
//

import AVFoundation
import UIKit

enum VideoStore {

    /// `video://` and a lowercase UUID.
    static let scheme = "video://"
    static let extensions = ["mov", "mp4", "m4v"]

    /// The id of a `video://` reference, or nil.
    static func videoId(_ value: Any?) -> String? {
        guard let s = value as? String, s.hasPrefix(scheme) else { return nil }
        let id = String(s.dropFirst(scheme.count))
        guard id.count == 36, id == id.lowercased(), UUID(uuidString: id) != nil else { return nil }
        return id
    }

    static func reference(id: String) -> String { scheme + id }

    static func directory(appId: String) -> URL? {
        PhotoStore.directory(appId: appId)?.deletingLastPathComponent().appendingPathComponent("videos", isDirectory: true)
    }

    /// The stored file of a video, nil when it does not exist.
    static func fileURL(appId: String, id: String) -> URL? {
        guard let dir = directory(appId: appId) else { return nil }
        for ext in extensions {
            let url = dir.appendingPathComponent("\(id).\(ext)")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// Copies a picked or recorded movie into the store and returns its new id.
    static func save(copying source: URL, appId: String) throws -> String {
        guard let dir = directory(appId: appId) else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = extensions.contains(source.pathExtension.lowercased()) ? source.pathExtension.lowercased() : "mov"
        let id = UUID().uuidString.lowercased()
        let target = dir.appendingPathComponent("\(id).\(ext)")
        try FileManager.default.copyItem(at: source, to: target)
        try? (target as NSURL).setResourceValue(URLFileProtection.completeUntilFirstUserAuthentication, forKey: .fileProtectionKey)
        return id
    }

    /// Removes a video and its poster.
    static func delete(appId: String, id: String) {
        if let url = fileURL(appId: appId, id: id) { try? FileManager.default.removeItem(at: url) }
        PhotoStore.delete(appId: appId, id: id)
    }

    /// The launch cleanup, as for photos: videos older than an hour whose id is in none of `persistedJSON`.
    @discardableResult
    static func sweep(appId: String, persistedJSON: [String], now: Date = Date()) -> [String] {
        guard let dir = directory(appId: appId),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey])
        else { return [] }
        let text = persistedJSON.joined(separator: "\n")
        var removed: [String] = []
        for file in files where extensions.contains(file.pathExtension.lowercased()) {
            let id = file.deletingPathExtension().lastPathComponent
            let created = (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            guard now.timeIntervalSince(created) >= PhotoStore.sweepMinimumAge, !text.contains(id) else { continue }
            try? FileManager.default.removeItem(at: file)
            removed.append(id)
        }
        return removed
    }

    /// `App8.endSession()`: every app's videos.
    static func clearAll() {
        guard let root = PhotoStore.rootDirectory,
              let apps = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return }
        for app in apps { try? FileManager.default.removeItem(at: app.appendingPathComponent("videos", isDirectory: true)) }
    }

    // MARK: - Reading

    struct Facts: Sendable {
        let duration: Double
        let width: Int
        let height: Int
        let bytes: Int
    }

    /// Duration in seconds, upright size in pixels and file size of a movie.
    static func facts(_ url: URL) async throws -> Facts {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        var width = 0, height = 0
        if let track = try await asset.loadTracks(withMediaType: .video).first {
            let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
            let upright = size.applying(transform)
            width = Int(abs(upright.width).rounded()); height = Int(abs(upright.height).rounded())
        }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let seconds = duration.seconds.isFinite ? duration.seconds : 0
        return Facts(duration: (seconds * 1000).rounded() / 1000, width: width, height: height, bytes: bytes)
    }

    /// The first frame, upright.
    static func firstFrame(_ url: URL) async throws -> UIImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
        let (image, _) = try await generator.image(at: .zero)
        return UIImage(cgImage: image)
    }

    // MARK: - Export before sending

    enum ExportFailure: Error, Equatable {
        case tooLong(Double, max: Double)
        case failed(String)
    }

    /// Export presets by their longer side, largest first.
    private static let presets: [(side: Double, name: String)] = [
        (3840, AVAssetExportPreset3840x2160), (1920, AVAssetExportPreset1920x1080),
        (1280, AVAssetExportPreset1280x720), (960, AVAssetExportPreset960x540), (640, AVAssetExportPreset640x480),
    ]

    /// The preset whose longer side is the largest at most `maxHeight` (the smallest one below 640).
    static func preset(maxHeight: Double?) -> String {
        guard let maxHeight else { return AVAssetExportPresetHighestQuality }
        return presets.first { $0.side <= maxHeight }?.name ?? AVAssetExportPreset640x480
    }

    /// `video: { maxHeight, maxDuration }` (operations.md, "Sending files"): an MP4 (H.264, AAC) in a
    /// temporary file, at most `maxHeight` on its longer side. A video longer than `maxDuration` seconds
    /// is not exported. The caller removes the file.
    static func exportMP4(_ url: URL, maxHeight: Double?, maxDuration: Double?) async throws -> URL {
        let asset = AVURLAsset(url: url)
        let seconds = try await asset.load(.duration).seconds
        if let maxDuration, seconds > maxDuration + 0.05 { throw ExportFailure.tooLong(seconds, max: maxDuration) }
        guard let session = AVAssetExportSession(asset: asset, presetName: preset(maxHeight: maxHeight)) else {
            throw ExportFailure.failed("no export session")
        }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("app8-export-\(UUID().uuidString).mp4")
        session.shouldOptimizeForNetworkUse = true
        do { try await session.export(to: out, as: .mp4) } catch { throw ExportFailure.failed("\(error)") }
        return out
    }
}
