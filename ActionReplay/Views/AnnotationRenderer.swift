import SwiftUI

/// Draws annotations into a `GraphicsContext`. Used for the live canvas, sidebar thumbnails and exported stills,
/// so what the user sees is exactly what an AI receives.
struct AnnotationRenderer {
    /// Video size in pixels.
    let videoSize: CGSize
    /// Where the video frame sits inside the drawing surface.
    let rect: CGRect

    /// Drawing points per video pixel.
    var scale: CGFloat { rect.height / max(videoSize.height, 1) }

    func point(_ p: NPoint) -> CGPoint {
        CGPoint(x: rect.minX + p.x * rect.width, y: rect.minY + p.y * rect.height)
    }

    func viewRect(for a: Annotation) -> CGRect {
        let b = a.normalizedBounds(videoSize: videoSize)
        return CGRect(
            x: rect.minX + b.minX * rect.width,
            y: rect.minY + b.minY * rect.height,
            width: b.width * rect.width,
            height: b.height * rect.height
        )
    }

    var badgeDiameter: CGFloat { max(16, max(24, videoSize.height / 30) * scale) }

    func drawAll(_ annotations: [Annotation], in ctx: GraphicsContext, labels: Bool, selected: UUID?) {
        for a in annotations {
            draw(a, in: ctx)
        }
        if labels {
            for (i, a) in annotations.enumerated() {
                drawBadge(i + 1, for: a, in: ctx)
            }
        }
        if let selected, let a = annotations.first(where: { $0.id == selected }) {
            drawSelection(for: a, in: ctx)
        }
    }

    func draw(_ a: Annotation, in context: GraphicsContext) {
        var ctx = context
        let color = a.color.color
        let lw = max(1, a.lineWidth * scale)
        let style = StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)
        if a.kind != .text {
            ctx.addFilter(.shadow(color: .black.opacity(0.5), radius: max(1, lw * 0.5)))
        }

        switch a.kind {
        case .ellipse:
            ctx.stroke(Path(ellipseIn: viewRect(for: a)), with: .color(color), style: style)

        case .rectangle:
            ctx.stroke(Path(roundedRect: viewRect(for: a), cornerRadius: lw), with: .color(color), style: style)

        case .arrow:
            guard a.points.count >= 2 else { return }
            let s = point(a.points[0]), e = point(a.points[1])
            let length = hypot(e.x - s.x, e.y - s.y)
            guard length > 0.5 else { return }
            let angle = atan2(e.y - s.y, e.x - s.x)
            let head = min(max(lw * 4.5, 16 * scale), length * 0.6)
            let spread = CGFloat.pi / 7
            let base = CGPoint(x: e.x - cos(angle) * head * 0.8, y: e.y - sin(angle) * head * 0.8)
            var shaft = Path()
            shaft.move(to: s)
            shaft.addLine(to: base)
            ctx.stroke(shaft, with: .color(color), style: style)
            var tip = Path()
            tip.move(to: e)
            let a1: CGFloat = angle - spread
            let a2: CGFloat = angle + spread
            let left = CGPoint(x: e.x - cos(a1) * head, y: e.y - sin(a1) * head)
            let right = CGPoint(x: e.x - cos(a2) * head, y: e.y - sin(a2) * head)
            tip.addLine(to: left)
            tip.addLine(to: right)
            tip.closeSubpath()
            ctx.fill(tip, with: .color(color))
            ctx.stroke(tip, with: .color(color), style: StrokeStyle(lineWidth: lw * 0.6, lineJoin: .round))

        case .freehand:
            let pts = a.points.map(point)
            guard let first = pts.first else { return }
            if pts.count == 1 {
                ctx.fill(Path(ellipseIn: CGRect(x: first.x - lw / 2, y: first.y - lw / 2, width: lw, height: lw)), with: .color(color))
                return
            }
            var path = Path()
            path.move(to: first)
            for i in 1..<pts.count - 1 {
                let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2)
                path.addQuadCurve(to: mid, control: pts[i])
            }
            path.addLine(to: pts[pts.count - 1])
            ctx.stroke(path, with: .color(color), style: style)

        case .text:
            guard let origin = a.points.first.map(point) else { return }
            let fontSize = a.fontSize * scale
            let resolved = ctx.resolve(
                Text(a.text.isEmpty ? " " : a.text)
                    .font(.system(size: fontSize, weight: .bold))
                    .foregroundStyle(color)
            )
            let size = resolved.measure(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
            let pad = fontSize * 0.22
            let background = CGRect(x: origin.x - pad, y: origin.y - pad * 0.5, width: size.width + pad * 2, height: size.height + pad)
            ctx.fill(Path(roundedRect: background, cornerRadius: pad * 1.4), with: .color(.black.opacity(0.7)))
            ctx.draw(resolved, in: CGRect(origin: origin, size: size))
        }
    }

    /// Numbered badge so annotations in a still can be cross-referenced with the JSON `label`.
    func drawBadge(_ number: Int, for a: Annotation, in ctx: GraphicsContext) {
        let d = badgeDiameter
        let r = viewRect(for: a)
        let offset = d * 0.55
        var center: CGPoint
        switch a.kind {
        case .ellipse:
            let k: CGFloat = 0.7071
            let cx: CGFloat = r.midX - (r.width / 2 + offset) * k
            let cy: CGFloat = r.midY - (r.height / 2 + offset) * k
            center = CGPoint(x: cx, y: cy)
        case .rectangle:
            center = CGPoint(x: r.minX - offset * 0.6, y: r.minY - offset * 0.6)
        case .arrow:
            let s = point(a.points[0]), e = point(a.points.last ?? a.points[0])
            let angle = atan2(e.y - s.y, e.x - s.x)
            center = CGPoint(x: s.x - cos(angle) * offset, y: s.y - sin(angle) * offset)
        case .freehand:
            let s = point(a.points[0])
            center = CGPoint(x: s.x - offset * 0.7, y: s.y - offset * 0.7)
        case .text:
            center = CGPoint(x: r.minX - a.fontSize * scale * 0.22 - offset, y: r.minY + d * 0.4)
        }
        let safe = rect.insetBy(dx: d / 2 + 1, dy: d / 2 + 1)
        if safe.width > 0, safe.height > 0 {
            center.x = min(max(center.x, safe.minX), safe.maxX)
            center.y = min(max(center.y, safe.minY), safe.maxY)
        }
        let circle = CGRect(x: center.x - d / 2, y: center.y - d / 2, width: d, height: d)
        var c = ctx
        c.addFilter(.shadow(color: .black.opacity(0.4), radius: d * 0.1))
        c.fill(Path(ellipseIn: circle), with: .color(a.color.color))
        ctx.stroke(Path(ellipseIn: circle), with: .color(a.color == .white ? .black.opacity(0.6) : .white), lineWidth: max(1, d * 0.08))
        let label = ctx.resolve(
            Text("\(number)")
                .font(.system(size: d * 0.62, weight: .heavy, design: .rounded))
                .foregroundStyle(a.color.contrastingColor)
        )
        ctx.draw(label, at: center, anchor: .center)
    }

    func drawSelection(for a: Annotation, in ctx: GraphicsContext) {
        let pad = max(6, a.lineWidth * scale)
        let r = viewRect(for: a).insetBy(dx: -pad, dy: -pad)
        ctx.stroke(
            Path(roundedRect: r, cornerRadius: 4),
            with: .color(.accentColor),
            style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])
        )
    }
}

/// A canvas that draws annotations over a full-bleed video frame of the given size.
struct AnnotationsCanvas: View {
    let annotations: [Annotation]
    let videoSize: CGSize
    var showLabels = true

    var body: some View {
        Canvas { ctx, size in
            AnnotationRenderer(videoSize: videoSize, rect: CGRect(origin: .zero, size: size))
                .drawAll(annotations, in: ctx, labels: showLabels, selected: nil)
        }
    }
}

/// Full-resolution frame with annotations burned in (rendered with `ImageRenderer` for export).
struct AnnotatedStillView: View {
    let image: CGImage
    let annotations: [Annotation]
    let videoSize: CGSize

    var body: some View {
        ZStack {
            Image(decorative: image, scale: 1).resizable()
            AnnotationsCanvas(annotations: annotations, videoSize: videoSize, showLabels: true)
        }
        .frame(width: CGFloat(image.width), height: CGFloat(image.height))
    }
}

extension AnnotatedStillView {
    /// Burns `annotations` (with numbered badges) into a full-resolution copy of `image`.
    @MainActor
    static func render(_ image: CGImage, annotations: [Annotation], videoSize: CGSize) throws -> CGImage {
        let renderer = ImageRenderer(content: AnnotatedStillView(image: image, annotations: annotations, videoSize: videoSize))
        renderer.scale = 1
        guard let output = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
        return output
    }
}
