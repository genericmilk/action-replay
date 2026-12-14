import SwiftUI

struct InspectorView: View {
    @Environment(ProjectModel.self) private var model

    var body: some View {
        if model.hasVideo {
            Form {
                Section("Frame") {
                    LabeledContent("Frame", value: String(model.currentFrame))
                    LabeledContent("Timestamp", value: Timecode.string(model.currentTimestamp))
                    LabeledContent("Resolution", value: "\(Int(model.videoSize.width)) × \(Int(model.videoSize.height))")
                }

                Section {
                    TextField(
                        "Comment",
                        text: model.commentBinding(for: model.currentFrame),
                        prompt: Text("What’s wrong in this frame?"),
                        axis: .vertical
                    )
                    .labelsHidden()
                    .lineLimit(3...12)
                } header: {
                    Text("Comment")
                } footer: {
                    Text("Describe the bug or what you expected to see. This is exported with the frame.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Annotations") {
                    if model.currentAnnotations.isEmpty {
                        Text("Draw on the video with the circle, arrow, box, pen or text tools to mark up this frame.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(model.currentAnnotations.enumerated()), id: \.element.id) { index, annotation in
                            AnnotationRow(index: index + 1, annotation: annotation)
                        }
                    }
                }

                if model.currentNote != nil {
                    Section {
                        Button("Clear Frame", role: .destructive) {
                            model.clearFrame(model.currentFrame)
                        }
                    }
                }
            }
            .formStyle(.grouped)
        } else {
            ContentUnavailableView("No Video", systemImage: "film", description: Text("Open a video to start annotating."))
        }
    }
}

private struct AnnotationRow: View {
    @Environment(ProjectModel.self) private var model
    let index: Int
    let annotation: Annotation

    private var isSelected: Bool { model.selectedAnnotationID == annotation.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(verbatim: "\(index)")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .foregroundStyle(annotation.color.contrastingColor)
                    .frame(width: 20, height: 20)
                    .background(annotation.color.color, in: Circle())
                    .overlay(Circle().strokeBorder(.separator))
                Label(annotation.kind.displayName, systemImage: annotation.kind.symbol)
                    .fontWeight(.medium)
                Spacer()
                Menu {
                    ForEach(AnnotationColor.allCases) { color in
                        Button(color.displayName) {
                            model.selectedAnnotationID = annotation.id
                            model.setColor(color)
                        }
                    }
                    Divider()
                    Button("Delete", role: .destructive) { model.delete(annotation.id) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            if annotation.kind == .text {
                TextField("Text", text: model.binding(for: annotation.id, \.text), prompt: Text("Text"))
                    .labelsHidden()
            }
            TextField("Note", text: model.binding(for: annotation.id, \.note), prompt: Text("Add a note…"), axis: .vertical)
                .labelsHidden()
                .lineLimit(1...6)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(isSelected ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture { model.selectedAnnotationID = annotation.id }
    }
}
