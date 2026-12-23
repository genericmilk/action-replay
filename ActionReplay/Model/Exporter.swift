import AppKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - JSON schema

/// Top-level export document. Field order is preserved in the output to keep it readable for humans and LLMs.
struct ExportDocument: Encodable {
    var schema = "action-replay.annotations/v1"
    var generator = "Action Replay \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.1")"
    var exportedAt: String
    var guide = ExportGuide()
    var video: ExportVideo
    var summary: ExportSummary
    var frames: [ExportFrame]
}

struct ExportGuide: Encodable {
    var purpose = "Frames from a recorded video, annotated by a human to point out bugs or behaviour worth investigating. Use the comments, notes and marked regions to understand what is wrong in each frame."
    var coordinates = "Pixel coordinates are in the video's display resolution (video.width × video.height) with the origin at the top-left corner, x increasing to the right and y increasing downwards. 'normalized' values are fractions (0–1) of the width and height."
    var timing = "frameIndex is zero-based at video.nominalFrameRate. timestampSeconds is the start time of the frame in the video and is authoritative for variable-frame-rate recordings. Optional context spans startFrame through endFrame inclusive. Markings belong only to their own frame."
    var labels = "Each annotation has a numeric 'label' that is drawn as a numbered badge next to the shape in the annotated still, so you can match the image to the JSON."
    var stills = "Paths in 'stills' are relative to this JSON file. 'raw' is the untouched frame, 'annotated' has the markings burned in."
}

struct ExportVideo: Encodable {
    var fileName: String
    var path: String
    var durationSeconds: Double
    var nominalFrameRate: Double
    var frameCount: Int
    var width: Int
    var height: Int
}

struct ExportSummary: Encodable {
    var annotatedFrameCount: Int
    var annotationCount: Int
    var overview: String
}

struct ExportFrame: Encodable {
    var frameIndex: Int
    var timestampSeconds: Double
    var timecode: String
    var comment: String?
    var context: ExportContext?
    var stills: ExportStills?
    var annotations: [ExportAnnotation]
}

struct ExportContext: Encodable {
    var startFrame: Int
    var endFrame: Int
    var beforeFrames: Int
    var afterFrames: Int
}

struct ExportStills: Encodable {
    var raw: String?
    var annotated: String?
}

struct ExportAnnotation: Encodable {
    var label: Int
    var type: String
    var description: String
    var note: String?
    var text: String?
    var color: String
    var colorHex: String
    var boundingBox: PixelRect
    var normalizedBoundingBox: NormalizedRect
    var geometry: ExportGeometry
    var id: String
}

struct ExportGeometry: Encodable {
    var center: PixelPoint?
    var radiusX: Double?
    var radiusY: Double?
    var from: PixelPoint?
    var to: PixelPoint?
    var position: PixelPoint?
    var fontSize: Double?
    var points: [PixelPoint]?
    var strokeWidth: Double?
}

struct PixelPoint: Encodable {
    var x: Double
    var y: Double
}

struct PixelRect: Encodable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

struct NormalizedRect: Encodable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

// MARK: - Export

struct ExportOptions {
    var rawStills = true
    var annotatedStills = true
    var markdown = true
}

enum ImageWriter {
    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}

@MainActor
enum Exporter {
    static func stillNames(for frame: Int) -> (raw: String, annotated: String) {
        let base = String(format: "frame-%06d", frame)
        return ("stills/\(base).png", "stills/\(base)-annotated.png")
    }

    static func document(video: VideoInfo, frames notes: [FrameNote], stills: [Int: ExportStills] = [:]) -> ExportDocument {
        let w = video.size.width, h = video.size.height

        func px(_ p: NPoint) -> PixelPoint { PixelPoint(x: round1(p.x * w), y: round1(p.y * h)) }

        let frames: [ExportFrame] = notes.sorted { $0.frameIndex < $1.frameIndex }.map { note in
            let annotations = note.annotations.enumerated().map { index, a in
                let nb = a.normalizedBounds(videoSize: video.size)
                let box = PixelRect(x: round1(nb.minX * w), y: round1(nb.minY * h), width: round1(nb.width * w), height: round1(nb.height * h))
                var geometry = ExportGeometry()
                switch a.kind {
                case .ellipse:
                    geometry.center = PixelPoint(x: round1(box.x + box.width / 2), y: round1(box.y + box.height / 2))
                    geometry.radiusX = round1(box.width / 2)
                    geometry.radiusY = round1(box.height / 2)
                    geometry.strokeWidth = round1(a.lineWidth)
                case .rectangle:
                    geometry.strokeWidth = round1(a.lineWidth)
                case .arrow:
                    geometry.from = a.points.first.map(px)
                    geometry.to = a.points.last.map(px)
                    geometry.strokeWidth = round1(a.lineWidth)
                case .freehand:
                    geometry.points = simplify(a.points, maxCount: 64).map(px)
                    geometry.strokeWidth = round1(a.lineWidth)
                case .text:
                    geometry.position = a.points.first.map(px)
                    geometry.fontSize = round1(a.fontSize)
                }
                let note = a.note.trimmingCharacters(in: .whitespacesAndNewlines)
                return ExportAnnotation(
                    label: index + 1,
                    type: a.kind.rawValue,
                    description: describe(a, box: box, geometry: geometry),
                    note: note.isEmpty ? nil : note,
                    text: a.kind == .text ? a.text : nil,
                    color: a.color.rawValue,
                    colorHex: a.color.hex,
                    boundingBox: box,
                    normalizedBoundingBox: NormalizedRect(x: round4(nb.minX), y: round4(nb.minY), width: round4(nb.width), height: round4(nb.height)),
                    geometry: geometry,
                    id: a.id.uuidString
                )
            }
            let comment = note.comment.trimmingCharacters(in: .whitespacesAndNewlines)
            return ExportFrame(
                frameIndex: note.frameIndex,
                timestampSeconds: round4(video.timestamp(forFrame: note.frameIndex)),
                timecode: Timecode.string(video.timestamp(forFrame: note.frameIndex)),
                comment: comment.isEmpty ? nil : comment,
                context: note.contextRange(lastFrame: video.lastFrame).map { range in
                    ExportContext(startFrame: range.lowerBound, endFrame: range.upperBound,
                                  beforeFrames: note.frameIndex - range.lowerBound, afterFrames: range.upperBound - note.frameIndex)
                },
                stills: stills[note.frameIndex],
                annotations: annotations
            )
        }

        let annotationCount = frames.reduce(0) { $0 + $1.annotations.count }
        let overview = frames.isEmpty
            ? "No frames have been annotated."
            : "\(frames.count) annotated frame\(frames.count == 1 ? "" : "s") between \(frames.first!.timecode) and \(frames.last!.timecode) with \(annotationCount) marking\(annotationCount == 1 ? "" : "s")."

        return ExportDocument(
            exportedAt: ISO8601DateFormatter().string(from: Date()),
            video: ExportVideo(
                fileName: video.url?.lastPathComponent ?? "",
                path: video.url?.path ?? "",
                durationSeconds: round4(video.duration),
                nominalFrameRate: round4(video.fps),
                frameCount: video.frameCount,
                width: Int(w.rounded()),
                height: Int(h.rounded())
            ),
            summary: ExportSummary(annotatedFrameCount: frames.count, annotationCount: annotationCount, overview: overview),
            frames: frames
        )
    }

    static func jsonData(_ document: ExportDocument) throws -> Data {
        try OrderedJSONEncoder().encode(document)
    }

    static func markdown(for doc: ExportDocument) -> String {
        var md = "# Annotated frames — \(doc.video.fileName)\n\n"
        md += "Video: `\(doc.video.fileName)` · \(doc.video.width)×\(doc.video.height) · \(formatRate(doc.video.nominalFrameRate)) fps · \(Timecode.string(doc.video.durationSeconds))\n\n"
        md += "\(doc.summary.overview) Coordinates are pixels from the top-left of the frame. Machine-readable data is in `annotations.json`; numbered badges in the annotated stills match each annotation's `label`.\n"
        for frame in doc.frames {
            md += "\n## Frame \(frame.frameIndex) · \(frame.timecode)\n\n"
            if let context = frame.context {
                md += "Context includes frames \(context.startFrame)–\(context.endFrame).\n\n"
            }
            if let annotated = frame.stills?.annotated {
                md += "![Frame \(frame.frameIndex) annotated](\(annotated.replacingOccurrences(of: " ", with: "%20")))\n\n"
            } else if let raw = frame.stills?.raw {
                md += "![Frame \(frame.frameIndex)](\(raw.replacingOccurrences(of: " ", with: "%20")))\n\n"
            }
            if let comment = frame.comment {
                md += comment.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n") + "\n\n"
            }
            for a in frame.annotations {
                md += "\(a.label). \(a.description)\n"
            }
        }
        return md
    }

    // MARK: Helpers

    private static func describe(_ a: Annotation, box: PixelRect, geometry: ExportGeometry) -> String {
        let color = a.color.displayName
        let range = "x \(fmt(box.x))–\(fmt(box.x + box.width)), y \(fmt(box.y))–\(fmt(box.y + box.height))"
        var text: String
        switch a.kind {
        case .ellipse:
            let c = geometry.center ?? PixelPoint(x: 0, y: 0)
            text = "\(color) circle around the region centred at (\(fmt(c.x)), \(fmt(c.y))), spanning \(range)."
        case .rectangle:
            text = "\(color) box around the region \(range)."
        case .arrow:
            let f = geometry.from ?? PixelPoint(x: 0, y: 0), t = geometry.to ?? PixelPoint(x: 0, y: 0)
            text = "\(color) arrow from (\(fmt(f.x)), \(fmt(f.y))) pointing at (\(fmt(t.x)), \(fmt(t.y)))."
        case .freehand:
            text = "\(color) freehand marking over \(range)."
        case .text:
            let p = geometry.position ?? PixelPoint(x: 0, y: 0)
            text = "\(color) text “\(a.text)” written at (\(fmt(p.x)), \(fmt(p.y)))."
        }
        let note = a.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty { text += " Note: “\(note)”" }
        return text
    }

    /// Ramer–Douglas–Peucker with a growing epsilon until the path fits `maxCount` points.
    private static func simplify(_ points: [NPoint], maxCount: Int) -> [NPoint] {
        guard points.count > maxCount else { return points }
        var epsilon = 0.001
        var result = points
        while result.count > maxCount {
            result = rdp(points, epsilon: epsilon)
            epsilon *= 1.6
        }
        return result
    }

    private static func rdp(_ pts: [NPoint], epsilon: Double) -> [NPoint] {
        guard pts.count > 2, let first = pts.first, let last = pts.last else { return pts }
        var maxDistance = 0.0
        var index = 0
        let dx = last.x - first.x, dy = last.y - first.y
        let length = max(hypot(dx, dy), 1e-9)
        for i in 1..<(pts.count - 1) {
            let d = abs(dy * pts[i].x - dx * pts[i].y + last.x * first.y - last.y * first.x) / length
            if d > maxDistance { maxDistance = d; index = i }
        }
        guard maxDistance > epsilon else { return [first, last] }
        let left = rdp(Array(pts[...index]), epsilon: epsilon)
        let right = rdp(Array(pts[index...]), epsilon: epsilon)
        return Array(left.dropLast()) + right
    }

    static func uniqueFolder(named name: String, in parent: URL) -> URL {
        var candidate = parent.appending(path: name, directoryHint: .isDirectory)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = parent.appending(path: "\(name) \(n)", directoryHint: .isDirectory)
            n += 1
        }
        return candidate
    }

    private static func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
    private static func round4(_ v: Double) -> Double { (v * 10000).rounded() / 10000 }
    private static func fmt(_ v: Double) -> String { String(Int(v.rounded())) }
    private static func formatRate(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.2f", v)
    }
}
