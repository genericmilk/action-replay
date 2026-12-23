// action-replay-mcp — a Model Context Protocol server (stdio) that lets AI agents read Action Replay sessions:
// the frames a human marked up, their comments and notes, and the frame images with the markings burned in.
//
// It reads the open editor on demand and can still read saved snapshots when the app is closed.
// Shipped inside the app at `Action Replay.app/Contents/MacOS/action-replay-mcp`.

import AppKit
import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Transport

enum Output {
    private static let lock = NSLock()

    static func send(_ message: Any) {
        guard var data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) else {
            log("could not encode a response")
            return
        }
        data.append(0x0A)
        lock.lock()
        FileHandle.standardOutput.write(data)
        lock.unlock()
    }
}

func log(_ message: String) {
    FileHandle.standardError.write(Data("action-replay-mcp: \(message)\n".utf8))
}

struct ToolError: Error {
    var message: String
    init(_ message: String) { self.message = message }
}

struct RPCError: Error {
    var code: Int
    var message: String
}

// MARK: - Content helpers

enum Content {
    static func text(_ string: String) -> [String: Any] { ["type": "text", "text": string] }

    static func image(_ data: Data, mimeType: String) -> [String: Any] {
        ["type": "image", "data": data.base64EncodedString(), "mimeType": mimeType]
    }
}

enum ImageEncoding: String {
    case jpeg, png

    var mimeType: String { self == .png ? "image/png" : "image/jpeg" }

    func encode(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        let type = (self == .png ? UTType.png : UTType.jpeg).identifier as CFString
        guard let destination = CGImageDestinationCreateWithData(data, type, 1, nil) else { throw ToolError("Couldn’t encode the image.") }
        let options: [CFString: Any] = self == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.85] : [:]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ToolError("Couldn’t encode the image.") }
        return data as Data
    }
}

func downscale(_ image: CGImage, maxSide: Int) -> CGImage {
    let longest = max(image.width, image.height)
    guard maxSide > 0, longest > maxSide else { return image }
    let scale = Double(maxSide) / Double(longest)
    let w = max(1, Int((Double(image.width) * scale).rounded()))
    let h = max(1, Int((Double(image.height) * scale).rounded()))
    guard let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return image }
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return ctx.makeImage() ?? image
}

// MARK: - Arguments

struct Arguments {
    let raw: [String: Any]

    func string(_ key: String) -> String? {
        guard let value = raw[key] as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func int(_ key: String) throws -> Int? {
        guard let value = raw[key], !(value is NSNull) else { return nil }
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            let d = n.doubleValue
            guard let integer = Int(exactly: d) else { throw ToolError("“\(key)” must be a whole number.") }
            return integer
        }
        if let s = value as? String, let n = Int(s) { return n }
        throw ToolError("“\(key)” must be a whole number.")
    }

    func double(_ key: String) throws -> Double? {
        guard let value = raw[key], !(value is NSNull) else { return nil }
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.doubleValue }
        if let s = value as? String, let n = Double(s) { return n }
        throw ToolError("“\(key)” must be a number.")
    }

    func bool(_ key: String) -> Bool? {
        if let n = raw[key] as? NSNumber { return n.boolValue }
        if let s = raw[key] as? String { return ["true", "yes", "1"].contains(s.lowercased()) }
        return nil
    }
}

// MARK: - Sessions

struct ResolvedSession {
    var videoURL: URL
    var frames: [FrameNote]
    var projectPath: String?

    var annotatedFrames: [FrameNote] {
        frames.filter { !$0.isEmpty }.sorted { $0.frameIndex < $1.frameIndex }
    }
}

@MainActor
final class Library {
    private var videos: [URL: (asset: AVURLAsset, info: VideoInfo)] = [:]

    /// Query on every call, including calls made by a helper started before the app.
    private func liveSession() throws -> SessionStore.Entry? {
        guard let port = CFMessagePortCreateRemote(nil, SessionStore.livePortName as CFString) else { return nil }
        var reply: Unmanaged<CFData>?
        let status = CFMessagePortSendRequest(port, 1, nil, 1, 2, "ActionReplayReply" as CFString, &reply)
        guard status == kCFMessagePortSuccess, let data = reply?.takeRetainedValue() else {
            throw ToolError("Action Replay didn’t respond. Retry to get the latest annotations.")
        }
        do {
            return try JSONDecoder().decode(SessionStore.Entry?.self, from: data as Data)
        } catch {
            throw ToolError("Couldn’t read the open project from Action Replay.")
        }
    }

    /// Even an empty editor supersedes a saved copy of the same video.
    func sessions() throws -> [SessionStore.Entry] {
        let live = try liveSession()
        let saved = SessionStore.all()
        guard let live else { return saved }
        let current = live.videoURL.resolvingSymlinksInPath()
        return [live] + saved.filter { $0.videoURL.resolvingSymlinksInPath() != current }
    }

    func session(_ video: String?) throws -> ResolvedSession {
        let live = try liveSession()
        func resolve(_ entry: SessionStore.Entry) -> ResolvedSession {
            ResolvedSession(videoURL: entry.videoURL, frames: entry.session.frames,
                            projectPath: entry.isOpen ? nil : entry.session.projectPath)
        }

        guard let video else {
            if let live { return resolve(live) }
            guard let saved = SessionStore.all().first(where: { $0.session.frames.contains { !$0.isEmpty } }) else {
                throw ToolError("Open a recording in Action Replay or specify a video path.")
            }
            return resolve(saved)
        }

        let expanded = (video as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            let url = URL(fileURLWithPath: expanded).standardizedFileURL
            let target = url.resolvingSymlinksInPath()
            if let live, live.videoURL.resolvingSymlinksInPath() == target { return resolve(live) }
            if let saved = SessionStore.all().first(where: { $0.videoURL.resolvingSymlinksInPath() == target }) {
                return resolve(saved)
            }
            guard FileManager.default.fileExists(atPath: url.path) else { throw ToolError("No video at \(url.path).") }
            return ResolvedSession(videoURL: url, frames: [])
        }

        func matches(_ entry: SessionStore.Entry) -> Bool {
            entry.videoURL.lastPathComponent.caseInsensitiveCompare(video) == .orderedSame
                || entry.videoURL.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(video) == .orderedSame
        }
        if let live, matches(live) { return resolve(live) }
        guard let saved = SessionStore.all().first(where: matches) else {
            throw ToolError("No Action Replay session for a video named “\(video)”. Call list_sessions to see the available videos.")
        }
        // A saved alias may refer to the same recording under a different name.
        if let live, live.videoURL.resolvingSymlinksInPath() == saved.videoURL.resolvingSymlinksInPath() {
            return resolve(live)
        }
        return resolve(saved)
    }

    func video(_ url: URL) async throws -> (asset: AVURLAsset, info: VideoInfo) {
        if let cached = videos[url] { return cached }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ToolError("The video is no longer at \(url.path), so its frames can’t be read. Ask the user where it went.")
        }
        let asset = VideoInfo.makeAsset(url)
        do {
            let loaded = (asset: asset, info: try await VideoInfo.load(asset))
            videos[url] = loaded
            return loaded
        } catch {
            throw ToolError("Couldn’t read \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    func image(_ url: URL, frame: Int, annotations: [Annotation]?) async throws -> CGImage {
        let (asset, info) = try await video(url)
        let generator = VideoInfo.imageGenerator(for: asset)
        let base: CGImage
        do {
            base = try await generator.image(at: info.seekTime(forFrame: frame)).image
        } catch {
            throw ToolError("Couldn’t decode frame \(frame): \(error.localizedDescription)")
        }
        guard let annotations, !annotations.isEmpty else { return base }
        return try AnnotatedStillView.render(base, annotations: annotations, videoSize: info.size)
    }
}

// MARK: - Tools

@MainActor
final class Server {
    let library = Library()
    var protocolVersion = "2025-06-18"

    static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    nonisolated static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.1"

    static let instructions = """
    Action Replay is a macOS app where a person scrubs through a screen recording frame by frame and marks up \
    the frames that show a bug (circles, boxes, arrows, freehand and text), with a comment per frame and a note \
    per marking. Start with get_annotations to read the open project, including unsaved edits. \
    If no video is open, tools default to the most recently saved annotated video. \
    Use get_frameset with a note's frameIndex to see the sequence covered by its context, or get_frame_image for one frame. Coordinates \
    are pixels in the video's display resolution with the origin at the top-left; each marking's `label` matches \
    the numbered badge drawn on the annotated image.
    """

    let videoProperty: [String: Any] = [
        "type": "string",
        "description": "The video's full path, or just its file name. Defaults to the open video, including unsaved edits, then the most recently saved annotated video.",
    ]

    var tools: [[String: Any]] {
        [
            [
                "name": "list_sessions",
                "title": "List annotated videos",
                "description": "Lists annotated videos with the open project first, including unsaved changes, followed by saved sessions in most recently saved order.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "include_empty": ["type": "boolean", "description": "Also list open or saved videos with no annotations. Default false."],
                    ],
                ],
                "annotations": ["readOnlyHint": true, "openWorldHint": false],
            ],
            [
                "name": "get_annotations",
                "title": "Get annotations",
                "description": "Returns everything the user marked on a video as JSON (schema action-replay.annotations/v1, the same as the app's ⌘E export): per frame its index, timestamp, comment, optional context range and markings with type, colour, note, a plain-English description and pixel geometry. Set include_images to also get the annotated frame images.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "video": videoProperty,
                        "include_images": ["type": "boolean", "description": "Attach the annotated image of each marked frame (up to 8). Default false."],
                        "max_image_size": ["type": "integer", "description": "Longest side of attached images in pixels. Default 1280."],
                    ],
                ],
                "annotations": ["readOnlyHint": true, "openWorldHint": false],
            ],
            [
                "name": "get_frameset",
                "title": "Get a frame note and its context",
                "description": "Returns all notes and markings in a note's inclusive context range, followed by up to 8 images in time order. Longer ranges are sampled to include both ends and the note. For every frame, pass start_frame beginning at startFrame, then follow nextStartFrame. A note without context returns one frame.",
                "inputSchema": [
                    "type": "object",
                    "required": ["frame"],
                    "properties": [
                        "video": videoProperty,
                        "frame": ["type": "integer", "minimum": 0, "description": "The note's frameIndex from get_annotations."],
                        "start_frame": ["type": "integer", "minimum": 0, "description": "First image of a consecutive page, within the context range. Keep frame set to the original note."],
                        "annotated": ["type": "boolean", "description": "Draw each frame's own markings. Default true."],
                        "max_size": ["type": "integer", "minimum": 1, "maximum": 1568, "description": "Longest side of each JPEG in pixels. Default 1024."],
                    ],
                ],
                "annotations": ["readOnlyHint": true, "openWorldHint": false],
            ],
            [
                "name": "get_frame_image",
                "title": "Get a frame image",
                "description": "Returns one frame of the video as an image, by default with the user's markings and numbered badges burned in, plus that frame's comment and marking descriptions. Works for any frame, annotated or not, so you can also look at the frames before and after a marked one.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "video": videoProperty,
                        "frame": ["type": "integer", "minimum": 0, "description": "Zero-based frame index (frameIndex in get_annotations)."],
                        "seconds": ["type": "number", "minimum": 0, "description": "Alternative to frame: a time in the video, in seconds."],
                        "annotated": ["type": "boolean", "description": "Draw the user's markings on the frame. Default true."],
                        "max_size": ["type": "integer", "description": "Longest side of the returned image in pixels; 0 for full resolution. Default 1568."],
                        "format": ["type": "string", "enum": ["jpeg", "png"], "description": "Image format. Default jpeg."],
                    ],
                ],
                "annotations": ["readOnlyHint": true, "openWorldHint": false],
            ],
            [
                "name": "open_in_app",
                "title": "Show a frame in Action Replay",
                "description": "Opens the video in the Action Replay app on the user's Mac, optionally at a specific frame, so they can see what you are referring to.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "video": videoProperty,
                        "frame": ["type": "integer", "minimum": 0, "description": "Zero-based frame index to show."],
                    ],
                ],
                "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false],
            ],
        ]
    }

    // MARK: Dispatch

    func handle(_ line: String) async {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let json = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) else {
            Output.send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
            return
        }
        if let batch = json as? [Any] {
            var responses: [Any] = []
            for item in batch {
                if let response = await respond(to: item) { responses.append(response) }
            }
            if !responses.isEmpty { Output.send(responses) }
        } else if let response = await respond(to: json) {
            Output.send(response)
        }
    }

    private func respond(to message: Any) async -> [String: Any]? {
        guard let request = message as? [String: Any], let method = request["method"] as? String else {
            if let object = message as? [String: Any], object["result"] != nil || object["error"] != nil { return nil }
            return ["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Invalid request"]]
        }
        let id = request["id"]
        let params = request["params"] as? [String: Any] ?? [:]
        do {
            let result = try await dispatch(method, params: params)
            guard let id, let result else { return nil } // notifications get no reply
            return ["jsonrpc": "2.0", "id": id, "result": result]
        } catch let error as RPCError {
            guard let id else { return nil }
            return ["jsonrpc": "2.0", "id": id, "error": ["code": error.code, "message": error.message]]
        } catch {
            guard let id else { return nil }
            return ["jsonrpc": "2.0", "id": id, "error": ["code": -32603, "message": error.localizedDescription]]
        }
    }

    private func dispatch(_ method: String, params: [String: Any]) async throws -> [String: Any]? {
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? ""
            protocolVersion = Self.supportedVersions.contains(requested) ? requested : Self.supportedVersions[0]
            return [
                "protocolVersion": protocolVersion,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "action-replay", "title": "Action Replay", "version": Self.version],
                "instructions": Self.instructions,
            ]
        case "ping":
            return [:]
        case "tools/list":
            return ["tools": tools]
        case "tools/call":
            guard let name = params["name"] as? String else { throw RPCError(code: -32602, message: "Missing tool name") }
            let arguments = Arguments(raw: params["arguments"] as? [String: Any] ?? [:])
            do {
                return ["content": try await call(name, arguments)]
            } catch let error as ToolError {
                return ["content": [Content.text(error.message)], "isError": true]
            }
        case "resources/list":
            return ["resources": []]
        case "resources/templates/list":
            return ["resourceTemplates": []]
        case "prompts/list":
            return ["prompts": []]
        default:
            if method.hasPrefix("notifications/") { return nil }
            throw RPCError(code: -32601, message: "Method not found: \(method)")
        }
    }

    private func call(_ name: String, _ args: Arguments) async throws -> [[String: Any]] {
        switch name {
        case "list_sessions": return try listSessions(args)
        case "get_annotations": return try await getAnnotations(args)
        case "get_frameset": return try await getFrameset(args)
        case "get_frame_image": return try await getFrameImage(args)
        case "open_in_app": return try await openInApp(args)
        default: throw RPCError(code: -32602, message: "Unknown tool: \(name)")
        }
    }

    // MARK: list_sessions

    private func listSessions(_ args: Arguments) throws -> [[String: Any]] {
        let includeEmpty = args.bool("include_empty") ?? false
        let formatter = ISO8601DateFormatter()
        let rows: [[String: Any]] = try library.sessions().compactMap { entry in
            let frames = entry.session.frames.filter { !$0.isEmpty }.sorted { $0.frameIndex < $1.frameIndex }
            if frames.isEmpty && !includeEmpty { return nil }
            let url = entry.videoURL
            return [
                "video": url.path,
                "fileName": url.lastPathComponent,
                "videoExists": FileManager.default.fileExists(atPath: url.path),
                "isOpen": entry.isOpen,
                "hasUnsavedChanges": entry.hasUnsavedChanges,
                "lastEdited": formatter.string(from: entry.modified),
                "annotatedFrameCount": frames.count,
                "annotationCount": frames.reduce(0) { $0 + $1.annotations.count },
                "annotatedFrames": frames.map(\.frameIndex),
            ]
        }
        guard !rows.isEmpty else {
            return [Content.text("No matching videos. Open a recording in Action Replay and mark a frame, or use include_empty to list unmarked videos.")]
        }
        let data = (try? JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys])) ?? Data()
        return [Content.text(String(decoding: data, as: UTF8.self))]
    }

    // MARK: get_annotations

    private func getAnnotations(_ args: Arguments) async throws -> [[String: Any]] {
        let session = try library.session(args.string("video"))
        let info = try await library.video(session.videoURL).info
        let frames = session.annotatedFrames
        var doc = Exporter.document(video: info, frames: frames)
        doc.guide.stills = "Call get_frame_image for a single image or get_frameset with frame set to the note's frameIndex for the sequence in its context range."
        let json = String(decoding: try Exporter.jsonData(doc), as: UTF8.self)

        var content = [Content.text(json)]
        guard args.bool("include_images") ?? false, !frames.isEmpty else { return content }

        let maxSize = try args.int("max_image_size") ?? 1280
        let limit = 8
        for note in frames.prefix(limit) {
            let image = downscale(try await library.image(session.videoURL, frame: note.frameIndex, annotations: note.annotations), maxSide: maxSize)
            content.append(Content.text("Frame \(note.frameIndex) · \(Timecode.string(info.timestamp(forFrame: note.frameIndex))) · annotated (\(image.width)×\(image.height); video is \(Int(info.size.width))×\(Int(info.size.height)))"))
            content.append(Content.image(try ImageEncoding.jpeg.encode(image), mimeType: ImageEncoding.jpeg.mimeType))
        }
        if frames.count > limit {
            content.append(Content.text("\(frames.count - limit) more annotated frame(s) not attached; call get_frame_image for them."))
        }
        return content
    }

    // MARK: get_frameset

    private struct Frameset: Encodable {
        var video: ExportVideo
        var anchorFrame: Int
        var startFrame: Int
        var endFrame: Int
        var sampled: Bool
        var nextStartFrame: Int?
        var imageFrames: [Int]
        var notes: [ExportFrame]
    }

    private func getFrameset(_ args: Arguments) async throws -> [[String: Any]] {
        guard let frame = try args.int("frame") else { throw ToolError("Pass a note's frameIndex as frame.") }
        let maxSize = try args.int("max_size") ?? 1024
        guard (1...1568).contains(maxSize) else { throw ToolError("max_size must be 1–1568.") }
        let annotated = args.bool("annotated") ?? true
        let session = try library.session(args.string("video"))
        let info = try await library.video(session.videoURL).info
        let notes = SessionStore.frameMap(session.annotatedFrames)
        guard (0...info.lastFrame).contains(frame), let anchor = notes[frame] else {
            throw ToolError("No note at frame \(frame). Call get_annotations to find a frameIndex.")
        }
        let range = anchor.contextRange(lastFrame: info.lastFrame) ?? frame...frame
        let limit = 8
        let indices: [Int]
        var next: Int?
        let start = try args.int("start_frame")
        if let start {
            guard range.contains(start) else {
                throw ToolError("start_frame must be within frames \(range.lowerBound)–\(range.upperBound).")
            }
            indices = Array((start...range.upperBound).prefix(limit))
            if let last = indices.last, last < range.upperBound { next = last + 1 }
        } else if range.count <= limit {
            indices = Array(range)
        } else {
            // Keep the endpoints and swap the closest interior sample for the exact note.
            let stride = Double(range.count - 1) / Double(limit - 1)
            var samples = (0..<limit).map { range.lowerBound + Int((Double($0) * stride).rounded()) }
            if !samples.contains(frame) {
                let closest = Int((Double(frame - range.lowerBound) / stride).rounded())
                samples[min(limit - 2, max(1, closest))] = frame
            }
            indices = samples
        }

        let doc = Exporter.document(video: info, frames: notes.values.filter { range.contains($0.frameIndex) })
        let result = Frameset(video: doc.video, anchorFrame: frame, startFrame: range.lowerBound,
                              endFrame: range.upperBound, sampled: start == nil && range.count > limit,
                              nextStartFrame: next, imageFrames: indices, notes: doc.frames)
        var content = [Content.text(String(decoding: try OrderedJSONEncoder().encode(result), as: UTF8.self))]
        for index in indices {
            let marks = annotated ? notes[index]?.annotations : nil
            let full = try await library.image(session.videoURL, frame: index, annotations: marks)
            let image = downscale(full, maxSide: maxSize)
            let time = Timecode.string(info.timestamp(forFrame: index))
            content.append(Content.text("Frame \(index) · \(time)" + (index == frame ? " · anchor" : "")))
            content.append(Content.image(try ImageEncoding.jpeg.encode(image), mimeType: ImageEncoding.jpeg.mimeType))
        }
        return content
    }

    // MARK: get_frame_image

    private func getFrameImage(_ args: Arguments) async throws -> [[String: Any]] {
        let session = try library.session(args.string("video"))
        let info = try await library.video(session.videoURL).info

        let frame: Int
        if let f = try args.int("frame") {
            frame = f
        } else if let seconds = try args.double("seconds") {
            frame = Int((seconds * info.fps + 1e-6).rounded(.down))
        } else if let first = session.annotatedFrames.first {
            frame = first.frameIndex
        } else {
            throw ToolError("Pass a frame (0–\(info.lastFrame)) or a time in seconds.")
        }
        guard (0...info.lastFrame).contains(frame) else {
            throw ToolError("Frame \(frame) is out of range; \(info.name) has frames 0–\(info.lastFrame).")
        }

        let note = session.frames.first { $0.frameIndex == frame && !$0.isEmpty }
        let annotated = args.bool("annotated") ?? true
        let maxSize = try args.int("max_size") ?? 1568
        let format = ImageEncoding(rawValue: args.string("format")?.lowercased() ?? "jpeg") ?? .jpeg

        let full = try await library.image(session.videoURL, frame: frame, annotations: annotated ? note?.annotations : nil)
        let image = downscale(full, maxSide: maxSize)

        let timecode = Timecode.string(info.timestamp(forFrame: frame))
        var caption = "\(info.name) · frame \(frame) of \(info.lastFrame) · \(timecode)"
        caption += annotated && note?.annotations.isEmpty == false ? " · annotated" : " · raw frame"
        if image.width != full.width {
            let factor = Double(full.width) / Double(image.width)
            caption += "\nImage is \(image.width)×\(image.height); the video is \(full.width)×\(full.height). Multiply image coordinates by \(String(format: "%.4g", factor)) to get video pixels."
        }
        if let note, let exported = Exporter.document(video: info, frames: [note]).frames.first {
            if let context = exported.context {
                caption += "\nContext: frames \(context.startFrame)–\(context.endFrame) (get_frameset with frame \(frame))."
            }
            if let comment = exported.comment { caption += "\n\nComment: \(comment)" }
            if !exported.annotations.isEmpty {
                caption += "\n\nMarkings:\n" + exported.annotations.map { "\($0.label). \($0.description)" }.joined(separator: "\n")
            }
        } else {
            caption += "\n\nThe user didn’t annotate this frame."
            let marked = session.annotatedFrames.map(\.frameIndex)
            if !marked.isEmpty { caption += " Annotated frames: \(marked.map(String.init).joined(separator: ", "))." }
        }
        return [Content.text(caption), Content.image(try format.encode(image), mimeType: format.mimeType)]
    }

    // MARK: open_in_app

    private func openInApp(_ args: Arguments) async throws -> [[String: Any]] {
        let session = try library.session(args.string("video"))
        guard FileManager.default.fileExists(atPath: session.videoURL.path) else {
            throw ToolError("The video is no longer at \(session.videoURL.path).")
        }
        var components = URLComponents()
        components.scheme = "actionreplay"
        components.host = "open"
        // Reopen the saved project when available. Opening its raw video would create
        // a blank editor and hide the very notes the agent is showing.
        let project = session.projectPath.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
        components.queryItems = [URLQueryItem(name: "path", value: project ?? session.videoURL.path)]
        let frame = try args.int("frame")
        if let frame { components.queryItems?.append(URLQueryItem(name: "frame", value: String(max(0, frame)))) }
        guard let url = components.url else { throw ToolError("Couldn’t build the link to open the video.") }

        guard let app = Self.appBundleURL() else {
            throw ToolError("Couldn’t find Action Replay.app. Install it in /Applications and try again.")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: configuration)
        } catch {
            throw ToolError("Couldn’t open Action Replay: \(error.localizedDescription)")
        }
        let location = frame.map { " at frame \($0)" } ?? ""
        return [Content.text("Opened \(session.videoURL.lastPathComponent) in Action Replay\(location).")]
    }

    /// The app this helper ships inside, or else the installed copy.
    static func appBundleURL() -> URL? {
        let containing = Bundle.main.bundleURL
        if containing.pathExtension == "app" { return containing }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "app.actionreplay.ActionReplay")
    }
}

// MARK: - Main

if CommandLine.arguments.contains("--version") {
    print("action-replay-mcp \(Server.version)")
    exit(0)
}
if CommandLine.arguments.contains("--help") || CommandLine.arguments.contains("-h") {
    print("""
    action-replay-mcp — Model Context Protocol server for Action Replay (stdio transport).

    Add it to Claude Code:
      claude mcp add action-replay -- "\(CommandLine.arguments[0])"

    Tools: list_sessions, get_annotations, get_frameset, get_frame_image, open_in_app.
    """)
    exit(0)
}

let lines = AsyncStream<String> { continuation in
    let reader = Thread {
        while let line = readLine(strippingNewline: true) {
            continuation.yield(line)
        }
        continuation.finish()
    }
    reader.name = "stdin"
    reader.start()
}

Task { @MainActor in
    let server = Server()
    for await line in lines {
        await server.handle(line)
    }
    exit(0)
}

// A real run loop on the main thread: SwiftUI's ImageRenderer deadlocks under dispatchMain(), which runs
// main-queue work on a secondary thread.
RunLoop.main.run()
