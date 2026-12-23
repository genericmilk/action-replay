import Foundation
import UniformTypeIdentifiers

extension UTType {
    static let actionReplayProject = UTType(exportedAs: "app.actionreplay.project", conformingTo: .json)
}

/// A saved project (`.actionreplay`): the markings for a video plus a reference to the video itself.
struct ProjectFile: Codable {
    static let fileExtension = "actionreplay"
    static let currentVersion = 1

    var version = currentVersion
    var videoPath: String
    /// Finds the video again after it has been moved or renamed.
    var videoBookmark: Data?
    var frames: [FrameNote]

    enum ReadError: LocalizedError {
        case newerVersion, notAProject

        var errorDescription: String? {
            switch self {
            case .newerVersion: "It was saved by a newer version of Action Replay."
            case .notAProject: "It isn’t a valid Action Replay project."
            }
        }
    }

    init(video: URL, frames: [FrameNote]) {
        videoPath = video.path
        videoBookmark = try? video.bookmarkData()
        self.frames = frames
    }

    static func isProject(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == fileExtension
    }

    static func read(from url: URL) throws -> ProjectFile {
        struct Header: Decodable { var version: Int }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data) else { throw ReadError.notAProject }
        guard header.version <= currentVersion else { throw ReadError.newerVersion }
        guard let project = try? decoder.decode(ProjectFile.self, from: data) else { throw ReadError.notAProject }
        return project
    }

    func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// The video on disk: wherever it has moved to, its original path, or a file of the same name beside the project.
    func locateVideo(projectURL: URL) -> URL? {
        var candidates: [URL] = []
        var isStale = false
        if let videoBookmark,
           let url = try? URL(resolvingBookmarkData: videoBookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &isStale) {
            candidates.append(url)
        }
        let original = URL(fileURLWithPath: videoPath)
        candidates.append(original)
        candidates.append(projectURL.deletingLastPathComponent().appending(path: original.lastPathComponent))
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
