import AppKit
import SwiftUI

/// A point in normalized video space: (0,0) is the top-left of the frame, (1,1) the bottom-right.
struct NPoint: Codable, Hashable {
    var x: Double
    var y: Double

    init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }
}

enum AnnotationTool: String, CaseIterable, Identifiable {
    case select, pen, arrow, ellipse, rectangle, text

    var id: String { rawValue }

    var title: String {
        switch self {
        case .select: "Select"
        case .pen: "Pen"
        case .arrow: "Arrow"
        case .ellipse: "Circle"
        case .rectangle: "Box"
        case .text: "Text"
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .pen: "pencil.tip"
        case .arrow: "arrow.up.right"
        case .ellipse: "circle"
        case .rectangle: "rectangle"
        case .text: "textformat"
        }
    }

    /// Single-key shortcut (handled by the canvas key monitor).
    var key: Character {
        switch self {
        case .select: "v"
        case .pen: "p"
        case .arrow: "a"
        case .ellipse: "c"
        case .rectangle: "r"
        case .text: "t"
        }
    }
}

enum AnnotationKind: String, Codable, CaseIterable {
    case freehand, arrow, ellipse, rectangle, text

    var displayName: String {
        switch self {
        case .freehand: "Drawing"
        case .arrow: "Arrow"
        case .ellipse: "Circle"
        case .rectangle: "Box"
        case .text: "Text"
        }
    }

    var symbol: String {
        switch self {
        case .freehand: "scribble"
        case .arrow: "arrow.up.right"
        case .ellipse: "circle"
        case .rectangle: "rectangle"
        case .text: "textformat"
        }
    }
}

enum AnnotationColor: String, Codable, CaseIterable, Identifiable {
    case red, orange, yellow, green, blue, purple, white

    var id: String { rawValue }

    var displayName: String { rawValue.capitalized }

    var hex: String {
        switch self {
        case .red: "#FF3B30"
        case .orange: "#FF9500"
        case .yellow: "#FFCC00"
        case .green: "#34C759"
        case .blue: "#0A84FF"
        case .purple: "#BF5AF2"
        case .white: "#FFFFFF"
        }
    }

    var color: Color { Color(hex: hex) }

    /// Color for text drawn on top of a fill of this color (badges).
    var contrastingColor: Color {
        switch self {
        case .yellow, .white: .black
        default: .white
        }
    }
}

enum StrokeSize: String, CaseIterable, Identifiable {
    case thin, regular, thick

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var multiplier: Double {
        switch self {
        case .thin: 0.6
        case .regular: 1
        case .thick: 1.8
        }
    }
}

struct Annotation: Identifiable, Codable, Hashable {
    var id = UUID()
    var kind: AnnotationKind
    /// freehand: the path · arrow: [tail, head] · ellipse/rectangle: two opposite corners · text: [top-left]
    var points: [NPoint]
    var color: AnnotationColor
    /// Stroke width in video pixels.
    var lineWidth: Double
    /// Font size in video pixels (text only).
    var fontSize: Double
    var text: String = ""
    var note: String = ""
    var createdAt = Date()

    /// Bounding box in normalized video coordinates.
    func normalizedBounds(videoSize: CGSize) -> CGRect {
        if kind == .text {
            let origin = points.first ?? NPoint(0, 0)
            let size = Annotation.textSize(text, fontSize: fontSize)
            return CGRect(
                x: origin.x,
                y: origin.y,
                width: size.width / max(videoSize.width, 1),
                height: size.height / max(videoSize.height, 1)
            )
        }
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    func translated(dx: Double, dy: Double) -> Annotation {
        var copy = self
        copy.points = points.map { NPoint($0.x + dx, $0.y + dy) }
        return copy
    }

    /// Text size in pixels for a given font size (matches the renderer's bold system font).
    static func textSize(_ text: String, fontSize: Double) -> CGSize {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        let string = (text.isEmpty ? " " : text) as NSString
        let rect = string.boundingRect(
            with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        return CGSize(width: ceil(rect.width), height: ceil(rect.height))
    }
}

/// Offsets exclude the note itself. Changing display units never changes the selected frames.
struct FrameContext: Codable, Hashable {
    var beforeFrames = 0
    var afterFrames = 0

    var isEmpty: Bool { beforeFrames <= 0 && afterFrames <= 0 }

    func clamped(around frame: Int, lastFrame: Int) -> FrameContext {
        guard (0...lastFrame).contains(frame) else { return FrameContext() }
        return FrameContext(
            beforeFrames: min(frame, max(0, beforeFrames)),
            afterFrames: min(lastFrame - frame, max(0, afterFrames))
        )
    }
}

struct FrameNote: Codable, Hashable, Identifiable {
    var frameIndex: Int
    /// Timestamp of the start of the frame, in seconds.
    var time: Double
    var comment: String = ""
    var annotations: [Annotation] = []
    var context: FrameContext?

    var id: Int { frameIndex }

    var isEmpty: Bool {
        context?.isEmpty != false && annotations.isEmpty && comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Inclusive, even when one side runs up against the edge of the recording.
    func contextRange(lastFrame: Int) -> ClosedRange<Int>? {
        guard let bounds = context?.clamped(around: frameIndex, lastFrame: lastFrame), !bounds.isEmpty else { return nil }
        return (frameIndex - bounds.beforeFrames)...(frameIndex + bounds.afterFrames)
    }
}

/// A live or saved snapshot for the MCP helper, also readable from older autosaves.
struct SessionFile: Codable {
    var version = 1
    var videoPath: String
    var frames: [FrameNote]
    /// The saved project these markings belong to, if any.
    var projectPath: String?
}

enum Timecode {
    static func string(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00:00.000" }
        let ms = Int((seconds * 1000).rounded())
        let h = ms / 3_600_000
        let m = (ms / 60_000) % 60
        let s = (ms / 1000) % 60
        let r = ms % 1000
        return String(format: "%02d:%02d:%02d.%03d", h, m, s, r)
    }
}

extension Color {
    init(hex: String) {
        var value: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&value)
        self.init(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255,
            opacity: 1
        )
    }
}
