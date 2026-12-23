import SwiftUI

struct SidebarView: View {
    @Environment(ProjectModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            frameList
            if model.hasVideo, !model.frames.isEmpty {
                Divider()
                HStack {
                    Text(verbatim: "\(model.frames.count) frame\(model.frames.count == 1 ? "" : "s") · \(model.totalAnnotationCount) annotation\(model.totalAnnotationCount == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear All…", role: .destructive) { model.confirmClearAllFrames() }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .fixedSize()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .fixedSize(horizontal: false, vertical: true)
                .background(.bar)
            }
        }
    }

    private var frameList: some View {
        let selection = Binding<Int?>(
            get: { model.frames[model.currentFrame] != nil ? model.currentFrame : nil },
            set: { if let frame = $0 { model.jump(toFrame: frame) } }
        )
        return List(selection: selection) {
            if !model.frames.isEmpty {
                Section("Annotated Frames") {
                    ForEach(model.sortedFrames) { note in
                        FrameRow(note: note)
                            .tag(note.frameIndex as Int?)
                            .contextMenu {
                                Button("Go to Frame") { model.jump(toFrame: note.frameIndex) }
                                Divider()
                                Button("Delete Frame Annotations", role: .destructive) {
                                    model.clearFrame(note.frameIndex)
                                }
                            }
                    }
                }
            }
        }
        .overlay {
            if model.frames.isEmpty {
                ContentUnavailableView {
                    Label("No Annotations", systemImage: "pencil.and.scribble")
                } description: {
                    Text(model.hasVideo
                         ? "Swipe with two fingers on the video to find a frame, then draw on it."
                         : "Open a video to get started.")
                }
            }
        }
    }
}

private struct FrameRow: View {
    @Environment(ProjectModel.self) private var model
    let note: FrameNote
    @State private var image: CGImage?

    var body: some View {
        let aspect = model.videoSize.width / max(model.videoSize.height, 1)
        HStack(spacing: 10) {
            ZStack {
                if let image {
                    Image(decorative: image, scale: 1).resizable()
                } else {
                    Rectangle().fill(.quaternary)
                }
                AnnotationsCanvas(annotations: note.annotations, videoSize: model.videoSize, showLabels: false)
            }
            .frame(width: 76, height: 76 / max(aspect, 0.3))
            .frame(maxHeight: 76)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.separator))

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "Frame \(note.frameIndex)")
                    .fontWeight(.medium)
                Text(Timecode.string(model.timestamp(forFrame: note.frameIndex)))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                if let range = note.contextRange(lastFrame: model.lastFrame) {
                    Label("\(range.lowerBound)–\(range.upperBound)", systemImage: "film")
                        .font(.caption)
                        .monospacedDigit()
                        .lineLimit(1)
                        .accessibilityLabel("Context from frame \(range.lowerBound) to \(range.upperBound)")
                }
                if !note.comment.isEmpty {
                    Text(note.comment)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if !note.annotations.isEmpty {
                Text(verbatim: "\(note.annotations.count)")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
            }
        }
        .padding(.vertical, 3)
        .task(id: note.frameIndex) {
            image = await model.thumbnail(forFrame: note.frameIndex)
        }
    }
}
