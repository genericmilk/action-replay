import AppKit
import SwiftUI

@main
struct ActionReplayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = ProjectModel.shared

    init() {
        Prefs.registerDefaults()
    }

    var body: some Scene {
        Window("Action Replay", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1360, height: 860)
        .commands { AppCommands(model: model) }

        Settings {
            SettingsView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var liveSessionPort: CFMessagePort?

    func applicationDidFinishLaunching(_ notification: Notification) {
        liveSessionPort = LiveSessionServer.start()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first, let (video, frame) = Self.target(of: url) else { return }
        MainActor.assumeIsolated {
            NSApp.activate()
            let model = ProjectModel.shared
            model.editorWindow?.makeKeyAndOrderFront(nil)
            // Showing the current video via MCP must never start a new, blank project.
            if !url.isFileURL, video.standardizedFileURL == model.videoURL?.standardizedFileURL {
                if let frame { model.jump(toFrame: frame) }
                return
            }
            model.open(video, frame: frame)
        }
    }

    /// A video or project file, or `actionreplay://open?path=<video>&frame=<n>` (sent by the MCP helper's `open_in_app`).
    private static func target(of url: URL) -> (URL, Int?)? {
        if url.isFileURL { return (url, nil) }
        guard url.scheme?.lowercased() == "actionreplay",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let path = items.first(where: { $0.name == "path" })?.value, !path.isEmpty
        else { return nil }
        let frame = items.first { $0.name == "frame" }?.value.flatMap { Int($0) }
        return (URL(fileURLWithPath: path), frame)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !ProjectModel.shared.isLoading
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        ProjectModel.shared.confirmLeavingProject() ? .terminateNow : .terminateCancel
    }
}

struct AppCommands: Commands {
    let model: ProjectModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Project…") { model.newProject() }
                .keyboardShortcut("n")
                .disabled(model.isLoading)
            Button("New Project from Current Video") { model.newProject(for: model.videoURL) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!model.hasVideo || model.isLoading)
            Divider()
            Button("Open…") { model.presentOpenPanel() }
                .keyboardShortcut("o")
                .disabled(model.isLoading)
            Menu("Open Recent") {
                ForEach(model.recentURLs, id: \.self) { url in
                    Button(url.lastPathComponent) { model.open(url) }
                }
                Divider()
                Button("Clear Menu") { model.clearRecents() }
                    .disabled(model.recentURLs.isEmpty)
            }
        }

        CommandGroup(after: .appSettings) {
            Button("Clear All Data and Reset…") { model.confirmAndResetAllData() }
                .disabled(model.isLoading)
        }

        CommandGroup(replacing: .saveItem) {
            Button(model.projectURL == nil ? "Save Project…" : "Save Project") { model.saveProject() }
                .keyboardShortcut("s")
                .disabled(!model.hasVideo)
            Button("Save Project As…") { model.saveProject(asNew: true) }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(!model.hasVideo)
            Divider()
            Button("Export Annotations…") { model.showExportSheet = true }
                .keyboardShortcut("e")
                .disabled(model.frames.isEmpty)
            Button("Export Current Frame as PNG…") { model.exportCurrentFrameStill() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!model.hasVideo)
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Copy Annotated Frame") { model.copyCurrentFrameToPasteboard() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!model.hasVideo)
        }

        CommandMenu("Frame") {
            Button(model.isPlaying ? "Pause" : "Play") { model.togglePlay() }
                .keyboardShortcut(.space, modifiers: .option)
                .disabled(!model.hasVideo)
            Divider()
            Button("Next Frame") { model.step(1) }
                .keyboardShortcut(.rightArrow, modifiers: [.option])
                .disabled(!model.hasVideo)
            Button("Previous Frame") { model.step(-1) }
                .keyboardShortcut(.leftArrow, modifiers: [.option])
                .disabled(!model.hasVideo)
            Divider()
            Button("Next Annotated Frame") { model.goToNextAnnotatedFrame() }
                .keyboardShortcut("]")
                .disabled(!model.hasNextAnnotatedFrame)
            Button("Previous Annotated Frame") { model.goToPreviousAnnotatedFrame() }
                .keyboardShortcut("[")
                .disabled(!model.hasPreviousAnnotatedFrame)
            Button("Go to Start") { model.jump(toFrame: 0) }
                .keyboardShortcut(.leftArrow, modifiers: [.command])
                .disabled(!model.hasVideo)
            Button("Go to End") { model.jump(toFrame: model.lastFrame) }
                .keyboardShortcut(.rightArrow, modifiers: [.command])
                .disabled(!model.hasVideo)
            Divider()
            Button("Clear Frame Annotations", role: .destructive) { model.clearFrame(model.currentFrame) }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(model.currentNote == nil)
            Button("Clear All Annotated Frames…", role: .destructive) { model.confirmClearAllFrames() }
                .disabled(!model.canClearAllFrames)
        }

        CommandMenu("Annotate") {
            Picker("Tool", selection: Binding(get: { model.tool }, set: { model.tool = $0 })) {
                ForEach(AnnotationTool.allCases) { tool in
                    Text("\(tool.title)  (\(String(tool.key).uppercased()))").tag(tool)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Picker("Color", selection: Binding(get: { model.color }, set: { model.setColor($0) })) {
                ForEach(AnnotationColor.allCases) { Text($0.displayName).tag($0) }
            }
            Picker("Stroke", selection: Binding(get: { model.strokeSize }, set: { model.strokeSize = $0 })) {
                ForEach(StrokeSize.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Show Number Labels", isOn: Binding(get: { model.showLabels }, set: { model.showLabels = $0 }))
                .keyboardShortcut("l", modifiers: [.command, .shift])
        }
    }
}
