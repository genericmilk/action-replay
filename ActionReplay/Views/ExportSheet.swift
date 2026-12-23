import AppKit
import SwiftUI

struct ExportSheet: View {
    @Environment(ProjectModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @AppStorage("export.rawStills") private var rawStills = true
    @AppStorage("export.annotatedStills") private var annotatedStills = true
    @AppStorage("export.markdown") private var markdown = true

    @State private var isExporting = false
    @State private var progress = 0.0
    @State private var errorMessage: String?
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "doc.text.image")
                    .font(.system(size: 30))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Export Annotations")
                        .font(.headline)
                    Text(verbatim: "\(model.frames.count) frame\(model.frames.count == 1 ? "" : "s") · \(model.totalAnnotationCount) annotation\(model.totalAnnotationCount == 1 ? "" : "s") from “\(model.videoURL?.lastPathComponent ?? "")”")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 4)

            Form {
                Section {
                    LabeledContent {
                        Image(systemName: "checkmark").foregroundStyle(.secondary)
                    } label: {
                        Text("annotations.json")
                        Text("Frames, timestamps, comments and every mark with pixel coordinates.")
                    }
                    Toggle(isOn: $annotatedStills) {
                        Text("Annotated stills")
                        Text("Full-resolution PNGs with markings and numbered badges.")
                    }
                    Toggle(isOn: $rawStills) {
                        Text("Original stills")
                        Text("Untouched PNG of each annotated frame.")
                    }
                    Toggle(isOn: $markdown) {
                        Text("README.md")
                        Text("A readable summary with images, handy for pasting into an AI chat.")
                    }
                } footer: {
                    Text("Everything is saved into a new folder. Attach the folder, or the JSON and stills, to your AI assistant.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .frame(height: 282)

            if isExporting {
                ProgressView(value: progress)
                    .padding(.horizontal, 20)
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 20)
            }

            HStack {
                Button {
                    copyJSON()
                } label: {
                    Label(copied ? "Copied" : "Copy JSON", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .disabled(model.frames.isEmpty)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Export…") { chooseFolderAndExport() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.frames.isEmpty || isExporting)
            }
            .padding(20)
        }
        .frame(width: 500)
    }

    private func copyJSON() {
        guard let data = try? Exporter.jsonData(Exporter.document(for: model)),
              let string = String(data: data, encoding: .utf8)
        else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    private func chooseFolderAndExport() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Choose where to save the annotations folder."
        panel.directoryURL = model.videoURL?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let parent = panel.url else { return }

        isExporting = true
        errorMessage = nil
        progress = 0
        let options = ExportOptions(rawStills: rawStills, annotatedStills: annotatedStills, markdown: markdown)
        Task {
            do {
                let jsonURL = try await Exporter.export(model: model, options: options, into: parent) { value in
                    Task { @MainActor in progress = value }
                }
                isExporting = false
                NSWorkspace.shared.activateFileViewerSelecting([jsonURL])
                dismiss()
            } catch {
                isExporting = false
                errorMessage = "Export failed: \(error.localizedDescription)"
            }
        }
    }
}

struct SettingsView: View {
    @AppStorage(Prefs.pointsPerFrame) private var pointsPerFrame = 8.0
    @AppStorage(Prefs.momentum) private var momentum = false
    @AppStorage(Prefs.acceleration) private var acceleration = true
    @AppStorage(Prefs.reverse) private var reverse = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Sensitivity") {
                    Slider(value: $pointsPerFrame, in: 2...30) {
                        Text("Sensitivity")
                    } minimumValueLabel: {
                        Text("Fast")
                    } maximumValueLabel: {
                        Text("Precise")
                    }
                    .labelsHidden()
                }
                Toggle(isOn: $acceleration) {
                    Text("Accelerate fast swipes")
                    Text("Quick swipes move through many frames; slow swipes step one at a time.")
                }
                Toggle(isOn: $momentum) {
                    Text("Momentum scrolling")
                    Text("Keep scrubbing after your fingers leave the trackpad.")
                }
                Toggle("Reverse scrub direction", isOn: $reverse)
            } header: {
                Text("Trackpad Scrubbing")
            }

            MCPSettingsSection()

            Section {
                LabeledContent {
                    Button("Clear All Data…", role: .destructive) { ProjectModel.shared.confirmAndResetAllData() }
                } label: {
                    Text("Clear all data and reset")
                    Text("Deletes local session copies, recent files and settings. Videos and saved projects are kept.")
                }
            } header: {
                Text("Data")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// How to connect an AI agent to the bundled MCP server (`Contents/MacOS/action-replay-mcp`).
struct MCPSettingsSection: View {
    @State private var copied: String?

    private var serverPath: String {
        Bundle.main.bundleURL.appending(path: "Contents/MacOS/action-replay-mcp").path
    }

    private var claudeCommand: String {
        "claude mcp add action-replay -- \"\(serverPath)\""
    }

    private var jsonConfig: String {
        let escaped = serverPath.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return """
        {
          "mcpServers": {
            "action-replay": {
              "command": "\(escaped)"
            }
          }
        }
        """
    }

    var body: some View {
        Section {
            Text("Connected agents can see unsaved annotations while the project is open. After you close it, they can still read the last saved copy.")
                .foregroundStyle(.secondary)
            LabeledContent("Server") {
                Text(serverPath)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            HStack {
                Button(copied == "cli" ? "Copied" : "Copy Claude Code Command") { copy(claudeCommand, tag: "cli") }
                Button(copied == "json" ? "Copied" : "Copy JSON Config") { copy(jsonConfig, tag: "json") }
            }
            if serverPath.contains("/AppTranslocation/") || serverPath.hasPrefix("/Volumes/") {
                Label("Move Action Replay to Applications first, so this path stays valid.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("AI Agents (MCP)")
        }
    }

    private func copy(_ string: String, tag: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        copied = tag
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copied == tag { copied = nil }
        }
    }
}
