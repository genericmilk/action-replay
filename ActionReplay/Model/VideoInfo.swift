import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation

/// Frame timing and size for a video. Shared by the app and the MCP helper so both agree on frame numbers.
struct VideoInfo {
    var url: URL?
    var duration: Double
    var fps: Double
    var frameCount: Int
    /// Display size in pixels (the track's natural size with its transform applied).
    var size: CGSize
    var preferredTransform: CGAffineTransform = .identity

    enum LoadError: LocalizedError {
        case noVideoTrack(URL)

        var errorDescription: String? {
            switch self {
            case .noVideoTrack(let url): "“\(url.lastPathComponent)” doesn’t contain a video track."
            }
        }
    }

    var name: String { url?.deletingPathExtension().lastPathComponent ?? "Untitled" }
    var lastFrame: Int { max(0, frameCount - 1) }

    func timestamp(forFrame frame: Int) -> Double { Double(frame) / fps }

    /// Seek target for a frame: the middle of the frame's display interval, so rounding never lands on a neighbour.
    func seekTime(forFrame frame: Int) -> CMTime {
        CMTime(seconds: (Double(frame) + 0.5) / fps, preferredTimescale: 600_000)
    }

    static func makeAsset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    }

    static func load(_ asset: AVURLAsset) async throws -> VideoInfo {
        let duration = try await asset.load(.duration)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw LoadError.noVideoTrack(asset.url)
        }
        let (naturalSize, transform, nominalRate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let displaySize = naturalSize.applying(transform)
        let fps = nominalRate > 0 ? Double(nominalRate) : 30
        let seconds = duration.seconds
        return VideoInfo(
            url: asset.url,
            duration: seconds,
            fps: fps,
            frameCount: max(1, Int((seconds * fps).rounded(.down))),
            size: CGSize(width: abs(displaySize.width), height: abs(displaySize.height)),
            preferredTransform: transform
        )
    }

    /// An exact-frame image generator (optionally limited to `maximumSize`).
    static func imageGenerator(for asset: AVAsset, maximumSize: CGSize? = nil) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        if let maximumSize { generator.maximumSize = maximumSize }
        return generator
    }
}

/// The open editor answers MCP requests in memory. Only explicit saves go in Sessions.
enum SessionStore {
    static let livePortName = "app.actionreplay.editor.v1." + SHA256Digest.hex(Data(NSHomeDirectory().utf8), bytes: 12)

    static var directory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "Action Replay/Sessions", directoryHint: .isDirectory)
    }

    static func url(for video: URL) -> URL? {
        guard let dir = directory else { return nil }
        let digest = SHA256Digest.hex(Data(video.standardizedFileURL.path.utf8), bytes: 12)
        return dir.appending(path: "\(digest).json")
    }

    static func save(_ frames: [FrameNote], for video: URL, project: URL) {
        guard let url = url(for: video) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let session = SessionFile(videoPath: video.path, frames: frames, projectPath: project.path)
        if let data = try? JSONEncoder().encode(session) {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Permanently deletes all snapshots, including legacy autosaves.
    static func deleteAll() throws {
        guard let directory, FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }

    static func frameMap(_ frames: [FrameNote]) -> [Int: FrameNote] {
        Dictionary(frames.map { ($0.frameIndex, $0) }, uniquingKeysWith: { a, _ in a })
    }

    struct Entry: Codable {
        var session: SessionFile
        var modified: Date
        var isOpen = false
        var hasUnsavedChanges = false

        var videoURL: URL { URL(fileURLWithPath: session.videoPath) }
    }

    /// Every readable session, most recently saved first.
    static func all() -> [Entry] {
        guard let dir = directory,
              let files = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
        else { return [] }
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { file -> Entry? in
                guard let data = try? Data(contentsOf: file),
                      let session = try? JSONDecoder().decode(SessionFile.self, from: data)
                else { return nil }
                let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return Entry(session: session, modified: modified)
            }
            .sorted { $0.modified > $1.modified }
    }
}

private enum SHA256Digest {
    static func hex(_ data: Data, bytes: Int) -> String {
        SHA256.hash(data: data).prefix(bytes).map { String(format: "%02x", $0) }.joined()
    }
}
