import AppKit
import SwiftUI

/// The video stage: frame display, annotation drawing, and two-finger scrubbing.
struct VideoCanvasView: View {
    @Environment(ProjectModel.self) private var model
    @Environment(\.displayScale) private var displayScale
    @State private var pointerDown = false
    @State private var hudVisible = false

    var body: some View {
        GeometryReader { geo in
            let rect = model.videoRect(in: geo.size, displayScale: displayScale)
            ZStack(alignment: .topLeading) {
                Color.black

                if let frames = model.videoFrames {
                    VideoFrameView(frames: frames)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }

                Canvas { ctx, _ in
                    let renderer = AnnotationRenderer(videoSize: model.videoSize, rect: rect)
                    renderer.drawAll(
                        model.currentAnnotations,
                        in: ctx,
                        labels: model.showLabels,
                        selected: model.tool == .select ? model.selectedAnnotationID : nil
                    )
                    if let draft = model.draft {
                        renderer.draw(draft, in: ctx)
                    }
                }
                .allowsHitTesting(false)

                if let pending = model.pendingText {
                    PendingTextField(annotation: pending, rect: rect)
                }
            }
            .contentShape(Rectangle())
            .gesture(drawingGesture(rect: rect))
            .background(ScrollWheelReader { model.handleScroll($0) })
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    cursor.set()
                case .ended:
                    NSCursor.arrow.set()
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if hudVisible {
                FrameHUD()
                    .padding(20)
                    .transition(.opacity)
            }
        }
        .task(id: model.scrubTick) {
            guard model.scrubTick > 0 else { return }
            withAnimation(.easeOut(duration: 0.12)) { hudVisible = true }
            try? await Task.sleep(for: .milliseconds(1100))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.3)) { hudVisible = false }
        }
        .clipped()
    }

    private var cursor: NSCursor {
        switch model.tool {
        case .select: .arrow
        case .text: .iBeam
        default: .crosshair
        }
    }

    private func drawingGesture(rect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                if !pointerDown {
                    pointerDown = true
                    // Clicking the video ends any text editing in the inspector so tool keys work again.
                    if model.pendingText == nil, let window = NSApp.keyWindow, window.firstResponder is NSText {
                        window.makeFirstResponder(nil)
                    }
                    model.pointerBegan(at: value.startLocation, in: rect)
                }
                model.pointerMoved(to: value.location, in: rect, constrain: NSEvent.modifierFlags.contains(.shift))
            }
            .onEnded { value in
                pointerDown = false
                model.pointerEnded(at: value.location, in: rect)
            }
    }
}

/// Inline editor shown where the user clicked with the Text tool.
private struct PendingTextField: View {
    @Environment(ProjectModel.self) private var model
    let annotation: Annotation
    let rect: CGRect
    @FocusState private var focused: Bool

    var body: some View {
        let renderer = AnnotationRenderer(videoSize: model.videoSize, rect: rect)
        let origin = renderer.point(annotation.points.first ?? NPoint(0, 0))
        let fontSize = max(11, annotation.fontSize * renderer.scale)
        TextField(
            "",
            text: Binding(
                get: { model.pendingText?.text ?? "" },
                set: { model.pendingText?.text = $0 }
            ),
            prompt: Text("Type, then press Return").foregroundStyle(.white.opacity(0.45))
        )
        .textFieldStyle(.plain)
        .font(.system(size: fontSize, weight: .bold))
        .foregroundStyle(annotation.color.color)
        .fixedSize()
        .frame(minWidth: 160, alignment: .leading)
        .padding(.horizontal, fontSize * 0.22)
        .padding(.vertical, fontSize * 0.11)
        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: fontSize * 0.3))
        .overlay(RoundedRectangle(cornerRadius: fontSize * 0.3).strokeBorder(Color.accentColor, lineWidth: 1.5))
        .offset(x: origin.x - fontSize * 0.22, y: origin.y - fontSize * 0.11)
        .focused($focused)
        .onSubmit { model.commitPendingText() }
        .onExitCommand { model.cancelInteraction() }
        .onAppear {
            DispatchQueue.main.async { focused = true }
        }
    }
}

/// Transient frame readout shown while scrubbing.
private struct FrameHUD: View {
    @Environment(ProjectModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            if model.currentNote != nil {
                Image(systemName: "pencil.tip.crop.circle.fill")
                    .foregroundStyle(.yellow)
            }
            Text(verbatim: "Frame \(model.currentFrame)")
                .fontWeight(.semibold)
            Text(Timecode.string(model.currentTimestamp))
                .foregroundStyle(.secondary)
        }
        .font(.system(.callout, design: .rounded))
        .monospacedDigit()
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .environment(\.colorScheme, .dark)
    }
}
