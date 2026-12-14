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
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first, let (video, frame) = Self.target(of: url) else { return }
        MainActor.assumeIsolated {
            NSApp.activate()
            NSApp.windows.first { $0.isVisible == false && $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
            ProjectModel.shared.open(video, frame: frame)
        }
    }

    /// A video file, or `actionreplay://open?path=<video>&frame=<n>` (sent by the MCP helper's `open_in_app`).
    private static func target(of url: URL) -> (URL, Int?)? {
        if url.isFileURL { return (url, nil) }
        guard url.scheme?.lowercased() == "actionreplay",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let path = items.first(where: { $0.name == "path" })?.value, !path.isEmpty
        else { return nil }
        let frame = items.first { $0.name == "frame" }?.value.flatMap { Int($0) }
        return (URL(fileURLWithPath: path), frame)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            ProjectModel.shared.saveNow()
        }
    }
}

struct AppCommands: Commands {
    let model: ProjectModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open Video…") { model.presentOpenPanel() }
                .keyboardShortcut("o")
        }

        CommandGroup(replacing: .saveItem) {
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
