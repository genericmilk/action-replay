import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(ProjectModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @State private var showInspector = true
    @State private var keyboard = KeyboardController()
    @State private var isDropTargeted = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 380)
        } detail: {
            detail
        }
        .inspector(isPresented: $showInspector) {
            InspectorView()
                .inspectorColumnWidth(min: 250, ideal: 290, max: 420)
        }
        .toolbar { toolbarContent }
        .navigationTitle(model.videoURL?.lastPathComponent ?? "Action Replay")
        .navigationSubtitle(model.hasVideo ? "Frame \(model.currentFrame) · \(Timecode.string(model.currentTimestamp))" : "")
        .sheet(isPresented: $model.showExportSheet) {
            ExportSheet()
        }
        .alert(
            "Something Went Wrong",
            isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .onAppear {
            model.undoManager = undoManager
            keyboard.install(model: model)
        }
        .onChange(of: undoManager) { _, newValue in
            model.undoManager = newValue
        }
        .onDisappear {
            keyboard.uninstall()
            model.saveNow()
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .movie) ?? false }) ?? urls.first else {
                return false
            }
            model.open(url)
            return true
        } isTargeted: { isDropTargeted = $0 }
    }

    @ViewBuilder
    private var detail: some View {
        if model.hasVideo {
            VStack(spacing: 0) {
                VideoCanvasView()
                Divider()
                TransportBar()
            }
            .overlay { if isDropTargeted { DropHighlight() } }
        } else {
            EmptyStateView(isDropTargeted: isDropTargeted, isLoading: model.isLoading)
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        @Bindable var model = model
        ToolbarItem(placement: .navigation) {
            Button {
                model.presentOpenPanel()
            } label: {
                Label("Open Video", systemImage: "film.stack")
            }
            .help("Open a video (⌘O)")
        }

        ToolbarItem(placement: .principal) {
            Picker("Tool", selection: $model.tool) {
                ForEach(AnnotationTool.allCases) { tool in
                    Image(systemName: tool.symbol)
                        .help("\(tool.title) (\(String(tool.key).uppercased()))")
                        .tag(tool)
                }
            }
            .pickerStyle(.segmented)
            .disabled(!model.hasVideo)
            .help("Annotation tool")
        }

        ToolbarItem {
            ColorSwatches()
                .disabled(!model.hasVideo)
        }

        ToolbarItem {
            Menu {
                Picker("Stroke", selection: $model.strokeSize) {
                    ForEach(StrokeSize.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                Divider()
                Toggle("Show Number Labels", isOn: $model.showLabels)
            } label: {
                Label("Style", systemImage: "lineweight")
            }
            .help("Stroke weight and labels")
            .disabled(!model.hasVideo)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                model.showExportSheet = true
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .help("Export JSON and stills for AI (⌘E)")
            .disabled(model.frames.isEmpty)

            Button {
                showInspector.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.trailing")
            }
            .help("Show or hide the inspector")
        }
    }
}

private struct ColorSwatches: View {
    @Environment(ProjectModel.self) private var model
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 6) {
            ForEach(AnnotationColor.allCases) { color in
                Button {
                    model.setColor(color)
                } label: {
                    Circle()
                        .fill(color.color)
                        .overlay(Circle().strokeBorder(.black.opacity(0.15), lineWidth: 0.5))
                        .frame(width: 16, height: 16)
                        .padding(3)
                        .overlay {
                            if model.color == color {
                                Circle().strokeBorder(Color.primary.opacity(0.7), lineWidth: 1.5)
                            }
                        }
                }
                .buttonStyle(.plain)
                .help(color.displayName)
                .accessibilityLabel(color.displayName)
            }
        }
        .padding(.horizontal, 6)
        .opacity(isEnabled ? 1 : 0.4)
    }
}

private struct EmptyStateView: View {
    @Environment(ProjectModel.self) private var model
    let isDropTargeted: Bool
    let isLoading: Bool

    var body: some View {
        ZStack {
            if isLoading {
                ProgressView("Opening…")
            } else {
                ContentUnavailableView {
                    Label("Open a Recording", systemImage: "film")
                } description: {
                    Text("Drop a screen recording here, swipe through it with two fingers, and mark up the frames that show the bug.")
                } actions: {
                    Button("Open Video…") { model.presentOpenPanel() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
            }
            if isDropTargeted { DropHighlight() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct DropHighlight: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(12)
            .allowsHitTesting(false)
    }
}
