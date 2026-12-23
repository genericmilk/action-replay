import AppKit
import AVFoundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum Prefs {
    static let pointsPerFrame = "scrub.pointsPerFrame"
    static let momentum = "scrub.momentum"
    static let acceleration = "scrub.acceleration"
    static let reverse = "scrub.reverse"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            pointsPerFrame: 8.0,
            momentum: false,
            acceleration: true,
            reverse: false,
        ])
    }

    /// Puts every scrubbing and export setting back to its default.
    static func reset() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("scrub.") || key.hasPrefix("export.") {
            defaults.removeObject(forKey: key)
        }
    }
}

@MainActor
@Observable
final class ProjectModel {
    static let shared = ProjectModel()

    // MARK: Video

    private(set) var videoURL: URL?
    private(set) var asset: AVURLAsset?
    private(set) var videoFrames: VideoFrames?
    @ObservationIgnored private let player = AVPlayer()
    private(set) var duration: Double = 0
    private(set) var fps: Double = 30
    private(set) var frameCount: Int = 0
    private(set) var videoSize = CGSize(width: 1920, height: 1080)
    private(set) var isLoading = false
    @ObservationIgnored weak var editorWindow: NSWindow?
    @ObservationIgnored private var isConfirmingLeave = false
    var errorMessage: String?

    private(set) var currentFrame: Int = 0
    private(set) var isPlaying = false
    /// Bumped every time the user scrubs; drives the on-video frame HUD.
    private(set) var scrubTick = 0

    // MARK: Project

    /// Only an explicitly opened or saved project has a destination.
    private(set) var projectURL: URL?
    /// Recently opened or saved projects and videos, most recent first.
    private(set) var recentURLs: [URL] = []
    /// Compare content so undoing back to the last save also clears the edited state.
    private var savedFrames: [Int: FrameNote] = [:]
    private var hasPendingText: Bool {
        pendingText?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }
    var hasUnsavedChanges: Bool { frames != savedFrames || hasPendingText }
    var canClearAllFrames: Bool { !frames.isEmpty || hasPendingText }

    // MARK: Annotations

    @ObservationIgnored private var lastEdited = Date()
    var frames: [Int: FrameNote] = [:] {
        didSet { lastEdited = Date() }
    }
    var selectedAnnotationID: UUID?
    var draft: Annotation?
    var pendingText: Annotation? {
        didSet { lastEdited = Date() }
    }

    /// Include inline text without committing it or changing selection, undo, or save state.
    var liveSession: SessionStore.Entry? {
        guard let videoURL else { return nil }
        var notes = frames
        if hasPendingText, let pendingText {
            notes[currentFrame, default: FrameNote(frameIndex: currentFrame, time: currentTimestamp)].annotations.append(pendingText)
        }
        let session = SessionFile(videoPath: videoURL.path, frames: Array(notes.values), projectPath: projectURL?.path)
        return SessionStore.Entry(session: session, modified: lastEdited, isOpen: true, hasUnsavedChanges: hasUnsavedChanges)
    }

    // MARK: Tools

    var tool: AnnotationTool = .ellipse {
        didSet {
            if tool != .text { commitPendingText() }
        }
    }
    var color: AnnotationColor = .red
    var strokeSize: StrokeSize = .regular
    var showLabels = true
    var showExportSheet = false

    @ObservationIgnored weak var undoManager: UndoManager?

    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var seekTarget: CMTime?
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var scrollAccumulator = 0.0
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var stillGenerator: AVAssetImageGenerator?
    @ObservationIgnored private var thumbGenerator: AVAssetImageGenerator?
    @ObservationIgnored private var thumbCache: [Int: CGImage] = [:]

    @ObservationIgnored private var interactionSnapshot: [Int: FrameNote]?
    @ObservationIgnored private var moveAnchor: CGPoint?
    @ObservationIgnored private var moveOriginal: Annotation?
    @ObservationIgnored private var suppressTextPlacement = false

    init() {
        refreshRecents()
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = false
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 60),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                self?.playerTimeDidChange(time)
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying else { return }
                self.isPlaying = false
                self.currentFrame = max(0, self.frameCount - 1)
            }
        }
    }

    // MARK: Derived

    var hasVideo: Bool { asset != nil }
    var lastFrame: Int { max(0, frameCount - 1) }
    var currentTimestamp: Double { timestamp(forFrame: currentFrame) }
    var currentNote: FrameNote? { frames[currentFrame] }
    var currentAnnotations: [Annotation] { frames[currentFrame]?.annotations ?? [] }
    var sortedFrames: [FrameNote] { frames.values.sorted { $0.frameIndex < $1.frameIndex } }
    var totalAnnotationCount: Int { frames.values.reduce(0) { $0 + $1.annotations.count } }
    var videoName: String { videoURL?.deletingPathExtension().lastPathComponent ?? "Untitled" }
    var documentName: String? { projectURL?.deletingPathExtension().lastPathComponent ?? videoURL?.lastPathComponent }
    var videoInfo: VideoInfo {
        VideoInfo(url: videoURL, duration: duration, fps: fps, frameCount: frameCount, size: videoSize,
                  preferredTransform: videoFrames?.transform ?? .identity)
    }

    var defaultLineWidth: Double { max(3, videoSize.height / 180) * strokeSize.multiplier }
    var defaultFontSize: Double { max(14, videoSize.height / 26) * (strokeSize == .thick ? 1.4 : strokeSize == .thin ? 0.75 : 1) }

    func timestamp(forFrame frame: Int) -> Double { videoInfo.timestamp(forFrame: frame) }

    /// Seek target for a frame: the middle of the frame's display interval, so rounding never lands on a neighbour.
    func seekTime(forFrame frame: Int) -> CMTime { videoInfo.seekTime(forFrame: frame) }

    func frame(at seconds: Double) -> Int {
        guard seconds.isFinite else { return 0 }
        return min(lastFrame, max(0, Int((seconds * fps + 1e-6).rounded(.down))))
    }

    func videoRect(in size: CGSize, displayScale: CGFloat) -> CGRect {
        guard videoSize.width > 0, videoSize.height > 0, size.width > 0, size.height > 0 else { return .zero }
        let fit = AVMakeRect(aspectRatio: videoSize, insideRect: CGRect(origin: .zero, size: size))
        // Round both edges to the same pixel grid as the player and annotation canvas.
        func snap(_ edge: CGFloat) -> CGFloat { (edge * displayScale).rounded() / displayScale }
        let x = snap(fit.minX), y = snap(fit.minY)
        return CGRect(x: x, y: y, width: snap(fit.maxX) - x, height: snap(fit.maxY) - y)
    }

    // MARK: Opening

    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .video, .mpeg4Movie, .quickTimeMovie, .actionReplayProject]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a screen recording to annotate, or a saved Action Replay project."
        panel.prompt = "Open"
        if let url = chooseFile(in: panel) {
            open(url)
        }
    }

    private func chooseFile(in panel: NSOpenPanel) -> URL? {
        guard !isLoading, !isConfirmingLeave else { return nil }
        isLoading = true
        defer { isLoading = false }
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// An explicit frame link navigates within the current document. Opening a video starts fresh.
    func open(_ url: URL, frame initialFrame: Int? = nil) {
        guard !isLoading, !isConfirmingLeave else { return }
        if let initialFrame, url.standardizedFileURL == videoURL?.standardizedFileURL ||
            url.standardizedFileURL == projectURL?.standardizedFileURL {
            jump(toFrame: initialFrame)
            return
        }
        guard ProjectFile.isProject(url) else {
            load(url, initialFrame: initialFrame)
            return
        }
        do {
            let project = try ProjectFile.read(from: url)
            guard let video = project.locateVideo(projectURL: url) ?? askForVideo(of: project) else { return }
            load(video, initialFrame: initialFrame, projectURL: url, notes: project.frames)
        } catch {
            errorMessage = "Couldn’t open “\(url.lastPathComponent)”: \(error.localizedDescription)"
        }
    }

    func newProject(for video: URL? = nil) {
        guard !isLoading, !isConfirmingLeave,
              let video = video ?? askForVideo(message: "Choose the video for the new project.") else { return }
        load(video, initialFrame: nil)
    }

    private func askForVideo(of project: ProjectFile) -> URL? {
        let name = URL(fileURLWithPath: project.videoPath).lastPathComponent
        return askForVideo(message: "This project’s video, “\(name)”, can’t be found. Choose it to continue.")
    }

    private func askForVideo(message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = message
        panel.prompt = "Use This Video"
        return chooseFile(in: panel)
    }

    private func askWhereToSave() -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.actionReplayProject]
        // Suggest a free name, so a fresh project doesn't offer to overwrite an earlier round of notes.
        let name = projectURL?.deletingPathExtension().lastPathComponent ?? videoName
        var suggestion = name
        var number = 2
        while let folder = panel.directoryURL,
              FileManager.default.fileExists(atPath: folder.appending(path: "\(suggestion).\(ProjectFile.fileExtension)").path) {
            suggestion = "\(name) \(number)"
            number += 1
        }
        panel.nameFieldStringValue = suggestion
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func load(_ url: URL, initialFrame: Int?, projectURL destination: URL? = nil, notes: [FrameNote] = []) {
        pause()
        isLoading = true
        errorMessage = nil
        loadTask = Task {
            defer { isLoading = false }
            let asset = VideoInfo.makeAsset(url)
            do {
                let info = try await VideoInfo.load(asset)
                // Wait for a usable replacement before asking to discard any work.
                let wasEdited = hasUnsavedChanges
                guard !Task.isCancelled, await confirmProjectSwitch(), !Task.isCancelled else { return }
                // Save As in the prompt may have just replaced the file we were opening.
                if wasEdited, !hasUnsavedChanges, let destination,
                   destination.standardizedFileURL == projectURL?.standardizedFileURL {
                    if let initialFrame { jump(toFrame: initialFrame) }
                    return
                }
                self.videoSize = info.size
                self.fps = info.fps
                self.duration = info.duration
                self.frameCount = info.frameCount
                self.asset = asset
                self.videoURL = url
                self.thumbCache = [:]
                self.stillGenerator = VideoInfo.imageGenerator(for: asset)
                self.thumbGenerator = VideoInfo.imageGenerator(for: asset, maximumSize: CGSize(width: 320, height: 320))

                resetEditing()
                frames = SessionStore.frameMap(notes).compactMapValues { note in
                    var note = note
                    note.context = note.context?.clamped(around: note.frameIndex, lastFrame: info.lastFrame)
                    if note.context?.isEmpty == true { note.context = nil }
                    return note.isEmpty ? nil : note
                }
                savedFrames = frames
                projectURL = destination

                let item = AVPlayerItem(asset: asset)
                videoFrames = VideoFrames(item: item, transform: info.preferredTransform)
                player.replaceCurrentItem(with: item)
                currentFrame = 0
                seek(toFrame: 0)
                noteRecent(projectURL ?? url)
                if let frame = initialFrame { jump(toFrame: frame) }
            } catch let error as VideoInfo.LoadError {
                errorMessage = error.localizedDescription
            } catch {
                errorMessage = "Couldn’t open “\(url.lastPathComponent)”: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Saving projects

    @discardableResult
    func saveProject(asNew: Bool = false) -> Bool {
        guard let videoURL else { return false }
        commitPendingText()
        let existing = asNew ? nil : projectURL
        guard let url = existing ?? askWhereToSave() else { return false }
        let project = ProjectFile(video: videoURL, frames: sortedFrames)
        do {
            try project.write(to: url)
        } catch {
            errorMessage = "Couldn’t save “\(url.lastPathComponent)”: \(error.localizedDescription)"
            return false
        }
        projectURL = url
        savedFrames = frames
        // Keep this snapshot available to MCP after the editor closes.
        SessionStore.save(project.frames, for: videoURL, project: url)
        noteRecent(url)
        return true
    }

    /// A switch owns the save decision until the replacement is installed or cancelled.
    /// Close and quit callbacks can arrive while AppKit is running a panel's event loop.
    func confirmLeavingProject() -> Bool {
        guard !isLoading, !isConfirmingLeave else { return false }
        guard hasUnsavedChanges else { return true }
        isConfirmingLeave = true
        defer { isConfirmingLeave = false }
        return handleSaveResponse(saveChangesAlert().runModal())
    }

    private func confirmProjectSwitch() async -> Bool {
        guard hasUnsavedChanges else { return true }
        let alert = saveChangesAlert()
        if let editorWindow {
            return handleSaveResponse(await alert.beginSheetModal(for: editorWindow))
        }
        return handleSaveResponse(alert.runModal())
    }

    private func saveChangesAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Save changes to “\(documentName ?? videoName)”?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: projectURL == nil ? "Save…" : "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don’t Save").hasDestructiveAction = true
        return alert
    }

    /// Cancelling either dialog or failing to save keeps the current work open.
    private func handleSaveResponse(_ response: NSApplication.ModalResponse) -> Bool {
        switch response {
        case .alertFirstButtonReturn: return saveProject()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    // MARK: Recent files

    private func noteRecent(_ url: URL) {
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        refreshRecents()
    }

    func refreshRecents() {
        recentURLs = NSDocumentController.shared.recentDocumentURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func clearRecents() {
        NSDocumentController.shared.clearRecentDocuments(nil)
        recentURLs = []
    }

    // MARK: Reset

    /// Clears session copies, recent files and settings and returns to the start screen.
    /// Videos and saved project files are left alone.
    func confirmAndResetAllData() {
        guard !isLoading else { return }
        let count = SessionStore.all().filter { entry in entry.session.frames.contains { !$0.isEmpty } }.count
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Clear all data and reset Action Replay?"
        alert.informativeText = (count == 0 ? "" : "This permanently deletes the local session copies for \(count) video\(count == 1 ? "" : "s"). ")
            + "Recent files are cleared and settings go back to their defaults. Your videos and saved project files aren’t deleted."
        let clear = alert.addButton(withTitle: "Clear All Data")
        clear.hasDestructiveAction = true
        clear.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, confirmLeavingProject() else { return }
        do {
            try SessionStore.deleteAll()
        } catch {
            errorMessage = "Couldn’t clear the session copies: \(error.localizedDescription)"
            return
        }

        closeProject()
        tool = .ellipse
        color = .red
        strokeSize = .regular
        showLabels = true
        showExportSheet = false
        Prefs.reset()
        clearRecents()
    }

    func closeProject() {
        loadTask?.cancel()
        pause()
        player.replaceCurrentItem(with: nil)
        videoFrames = nil
        isSeeking = false
        seekTarget = nil
        asset = nil
        videoURL = nil
        projectURL = nil
        savedFrames = [:]
        stillGenerator = nil
        thumbGenerator = nil
        thumbCache = [:]
        duration = 0
        frameCount = 0
        currentFrame = 0

        resetEditing()
        frames = [:]
    }

    private func resetEditing() {
        undoManager?.removeAllActions()
        pendingText = nil
        resetInteraction()
    }

    private func resetInteraction() {
        draft = nil
        selectedAnnotationID = nil
        interactionSnapshot = nil
        moveAnchor = nil
        moveOriginal = nil
        suppressTextPlacement = false
    }

    // MARK: Playback & seeking

    func togglePlay() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard hasVideo else { return }
        commitPendingText()
        draft = nil
        if currentFrame >= lastFrame { seek(toFrame: 0) }
        player.play()
        isPlaying = true
    }

    func pause() {
        guard isPlaying else { return }
        player.pause()
        isPlaying = false
        // Snap to an exact frame boundary so annotations attach where the user sees them.
        seek(toFrame: frame(at: player.currentTime().seconds))
    }

    func seek(toFrame frame: Int) {
        guard hasVideo else { return }
        let target = min(lastFrame, max(0, frame))
        if target != currentFrame {
            commitPendingText()
            draft = nil
            if let id = selectedAnnotationID, !(frames[target]?.annotations.contains { $0.id == id } ?? false) {
                selectedAnnotationID = nil
            }
        }
        currentFrame = target
        chaseSeek(to: seekTime(forFrame: target))
    }

    func step(_ delta: Int) {
        if isPlaying { pause() }
        seek(toFrame: currentFrame + delta)
        scrubTick += 1
    }

    func jump(toFrame frame: Int) {
        if isPlaying { pause() }
        seek(toFrame: frame)
    }

    func scrub(toFraction fraction: Double) {
        if isPlaying { pause() }
        seek(toFrame: Int((min(1, max(0, fraction)) * Double(frameCount)).rounded(.down)))
        scrubTick += 1
    }

    func goToNextAnnotatedFrame() {
        if let next = frames.keys.filter({ $0 > currentFrame }).min() { jump(toFrame: next) }
    }

    func goToPreviousAnnotatedFrame() {
        if let prev = frames.keys.filter({ $0 < currentFrame }).max() { jump(toFrame: prev) }
    }

    var hasNextAnnotatedFrame: Bool { frames.keys.contains { $0 > currentFrame } }
    var hasPreviousAnnotatedFrame: Bool { frames.keys.contains { $0 < currentFrame } }

    /// Coalesces seeks so fast scrubbing never queues up stale requests ("chase time").
    private func chaseSeek(to time: CMTime) {
        seekTarget = time
        guard !isSeeking else { return }
        isSeeking = true
        performSeek(to: time)
    }

    private func performSeek(to time: CMTime) {
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if let target = self.seekTarget, CMTimeCompare(target, time) != 0 {
                    self.performSeek(to: target)
                } else {
                    self.isSeeking = false
                }
            }
        }
    }

    private func playerTimeDidChange(_ time: CMTime) {
        guard isPlaying, !isSeeking else { return }
        let f = frame(at: time.seconds)
        if f != currentFrame { currentFrame = f }
    }

    // MARK: Trackpad scrubbing

    func handleScroll(_ event: NSEvent) {
        guard hasVideo else { return }
        let defaults = UserDefaults.standard
        if !event.momentumPhase.isEmpty && !defaults.bool(forKey: Prefs.momentum) { return }
        if event.phase == .began || event.phase == .mayBegin { scrollAccumulator = 0 }

        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        // Content-follows-fingers: swiping left / up moves forward in time.
        var delta = abs(dx) >= abs(dy) ? -dx : -dy
        if defaults.bool(forKey: Prefs.reverse) { delta = -delta }
        guard delta != 0 else { return }

        if event.hasPreciseScrollingDeltas {
            let pointsPerFrame = max(1, defaults.double(forKey: Prefs.pointsPerFrame))
            var effective = delta
            if defaults.bool(forKey: Prefs.acceleration) {
                let speed = abs(delta)
                if speed > 6 { effective *= pow(speed / 6, 0.85) }
            }
            scrollAccumulator += effective / pointsPerFrame
            let whole = scrollAccumulator.rounded(.towardZero)
            if whole != 0 {
                scrollAccumulator -= whole
                step(Int(whole))
            }
        } else {
            // Classic mouse wheel: one notch, one frame.
            step(delta > 0 ? 1 : -1)
        }
    }

    // MARK: Pointer interaction (view coordinates)

    func normalize(_ p: CGPoint, in rect: CGRect) -> NPoint {
        guard rect.width > 0, rect.height > 0 else { return NPoint(0, 0) }
        return NPoint(
            min(1, max(0, (p.x - rect.minX) / rect.width)),
            min(1, max(0, (p.y - rect.minY) / rect.height))
        )
    }

    func pointerBegan(at p: CGPoint, in rect: CGRect) {
        guard hasVideo else { return }
        if isPlaying { pause() }
        suppressTextPlacement = false
        if pendingText != nil {
            commitPendingText()
            suppressTextPlacement = true
            return
        }
        let n = normalize(p, in: rect)
        switch tool {
        case .select:
            selectedAnnotationID = hitTest(p, in: rect)
            if let id = selectedAnnotationID, let a = annotation(id) {
                interactionSnapshot = frames
                moveAnchor = p
                moveOriginal = a
            }
        case .pen: draft = makeAnnotation(.freehand, points: [n])
        case .arrow: draft = makeAnnotation(.arrow, points: [n, n])
        case .ellipse: draft = makeAnnotation(.ellipse, points: [n, n])
        case .rectangle: draft = makeAnnotation(.rectangle, points: [n, n])
        case .text: break
        }
    }

    func pointerMoved(to p: CGPoint, in rect: CGRect, constrain: Bool) {
        guard hasVideo, rect.width > 0 else { return }
        switch tool {
        case .select:
            guard let anchor = moveAnchor, let original = moveOriginal else { return }
            let moved = original.translated(dx: (p.x - anchor.x) / rect.width, dy: (p.y - anchor.y) / rect.height)
            replaceAnnotation(moved)
        case .pen:
            guard var d = draft, let last = d.points.last else { return }
            let lastView = CGPoint(x: rect.minX + last.x * rect.width, y: rect.minY + last.y * rect.height)
            if hypot(p.x - lastView.x, p.y - lastView.y) >= 1.5 {
                d.points.append(normalize(p, in: rect))
                draft = d
            }
        case .arrow:
            guard let start = draft?.points.first else { return }
            var end = p
            if constrain {
                let s = CGPoint(x: rect.minX + start.x * rect.width, y: rect.minY + start.y * rect.height)
                let angle = atan2(p.y - s.y, p.x - s.x)
                let snapped = (angle / (.pi / 4)).rounded() * (.pi / 4)
                let length = hypot(p.x - s.x, p.y - s.y)
                end = CGPoint(x: s.x + cos(snapped) * length, y: s.y + sin(snapped) * length)
            }
            draft?.points[1] = normalize(end, in: rect)
        case .ellipse, .rectangle:
            guard let start = draft?.points.first else { return }
            var end = p
            if constrain {
                let s = CGPoint(x: rect.minX + start.x * rect.width, y: rect.minY + start.y * rect.height)
                let dx = p.x - s.x, dy = p.y - s.y
                let side = max(abs(dx), abs(dy))
                end = CGPoint(x: s.x + (dx < 0 ? -side : side), y: s.y + (dy < 0 ? -side : side))
            }
            draft?.points[1] = normalize(end, in: rect)
        case .text:
            break
        }
    }

    func pointerEnded(at p: CGPoint, in rect: CGRect) {
        guard hasVideo else { return }
        switch tool {
        case .select:
            if let snapshot = interactionSnapshot, snapshot != frames {
                registerUndo(restoring: snapshot, actionName: "Move Annotation")
            }
            interactionSnapshot = nil
            moveAnchor = nil
            moveOriginal = nil
        case .text:
            if suppressTextPlacement {
                suppressTextPlacement = false
                return
            }
            pendingText = makeAnnotation(.text, points: [normalize(p, in: rect)])
        default:
            guard let d = draft else { return }
            draft = nil
            if isMeaningful(d, in: rect) { add(d) }
        }
    }

    private func isMeaningful(_ a: Annotation, in rect: CGRect) -> Bool {
        let b = a.normalizedBounds(videoSize: videoSize)
        let w = b.width * rect.width, h = b.height * rect.height
        switch a.kind {
        case .freehand: return a.points.count >= 2 && max(w, h) > 3
        case .arrow: return hypot(w, h) > 8
        case .ellipse, .rectangle: return w > 4 && h > 4
        case .text: return !a.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func makeAnnotation(_ kind: AnnotationKind, points: [NPoint]) -> Annotation {
        Annotation(kind: kind, points: points, color: color, lineWidth: defaultLineWidth, fontSize: defaultFontSize)
    }

    func cancelInteraction() {
        draft = nil
        if pendingText != nil {
            pendingText = nil
        } else {
            selectedAnnotationID = nil
        }
    }

    func commitPendingText() {
        guard let text = pendingText else { return }
        if hasPendingText { add(text) }
        pendingText = nil
    }

    // MARK: Hit testing

    func hitTest(_ p: CGPoint, in rect: CGRect) -> UUID? {
        let renderer = AnnotationRenderer(videoSize: videoSize, rect: rect)
        for a in currentAnnotations.reversed() {
            let tolerance = max(8, a.lineWidth * renderer.scale + 4)
            switch a.kind {
            case .ellipse:
                let e = renderer.viewRect(for: a)
                guard e.width > 0, e.height > 0 else { continue }
                let dx = (p.x - e.midX) / (e.width / 2), dy = (p.y - e.midY) / (e.height / 2)
                let d = sqrt(dx * dx + dy * dy)
                if d <= 1 || abs(d - 1) * min(e.width, e.height) / 2 < tolerance { return a.id }
            case .rectangle, .text:
                if renderer.viewRect(for: a).insetBy(dx: -tolerance, dy: -tolerance).contains(p) { return a.id }
            case .arrow, .freehand:
                let pts = a.points.map(renderer.point)
                if pts.count == 1, hypot(pts[0].x - p.x, pts[0].y - p.y) < tolerance { return a.id }
                for i in 1..<max(1, pts.count) where Self.distance(from: p, toSegment: pts[i - 1], pts[i]) < tolerance {
                    return a.id
                }
            }
        }
        return nil
    }

    private static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    // MARK: Editing

    func annotation(_ id: UUID) -> Annotation? {
        currentAnnotations.first { $0.id == id }
    }

    func add(_ a: Annotation) {
        let frame = currentFrame
        let time = currentTimestamp
        applyChange("Add \(a.kind.displayName)") { frames in
            frames[frame, default: FrameNote(frameIndex: frame, time: time)].annotations.append(a)
        }
        selectedAnnotationID = a.id
    }

    func delete(_ id: UUID) {
        let frame = currentFrame
        applyChange("Delete Annotation") { frames in
            frames[frame]?.annotations.removeAll { $0.id == id }
        }
        if selectedAnnotationID == id { selectedAnnotationID = nil }
    }

    @discardableResult
    func deleteSelected() -> Bool {
        guard let id = selectedAnnotationID, annotation(id) != nil else { return false }
        delete(id)
        return true
    }

    func setContext(_ context: FrameContext, for frame: Int) {
        guard hasVideo, (0...lastFrame).contains(frame) else { return }
        let bounds = context.clamped(around: frame, lastFrame: lastFrame)
        let value = bounds.isEmpty ? nil : bounds
        guard frames[frame]?.context != value else { return }
        let time = timestamp(forFrame: frame)
        applyChange("Change Frame Context") { frames in
            frames[frame, default: FrameNote(frameIndex: frame, time: time)].context = value
        }
    }

    func clearFrame(_ frame: Int) {
        applyChange("Clear Frame") { frames in
            frames[frame] = nil
        }
        selectedAnnotationID = nil
    }

    func confirmClearAllFrames() {
        guard canClearAllFrames else { return }
        let alert = NSAlert()
        alert.messageText = "Clear all annotated frames?"
        alert.informativeText = "This removes all markings, comments and frame context from this video."
        let clear = alert.addButton(withTitle: "Clear All")
        clear.hasDestructiveAction = true
        clear.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        clearAllFrames()
    }

    func clearAllFrames() {
        // Include inline text in the undo snapshot without registering a separate Add action.
        if hasPendingText, let pendingText {
            frames[currentFrame, default: FrameNote(frameIndex: currentFrame, time: currentTimestamp)].annotations.append(pendingText)
        }
        pendingText = nil
        resetInteraction()
        applyChange("Clear All Annotated Frames") { $0.removeAll() }
    }

    func setColor(_ newColor: AnnotationColor) {
        color = newColor
        if let id = selectedAnnotationID, var a = annotation(id), a.color != newColor {
            a.color = newColor
            let frame = currentFrame
            applyChange("Change Color") { frames in
                if let i = frames[frame]?.annotations.firstIndex(where: { $0.id == a.id }) {
                    frames[frame]?.annotations[i] = a
                }
            }
        }
    }

    /// Live update without registering undo (used while dragging).
    private func replaceAnnotation(_ a: Annotation) {
        guard let i = frames[currentFrame]?.annotations.firstIndex(where: { $0.id == a.id }) else { return }
        frames[currentFrame]?.annotations[i] = a
    }

    // MARK: Bindings for text fields (text system handles its own undo)

    func commentBinding(for frame: Int) -> Binding<String> {
        Binding(
            get: { self.frames[frame]?.comment ?? "" },
            set: { newValue in
                self.frames[frame, default: FrameNote(frameIndex: frame, time: self.timestamp(forFrame: frame))].comment = newValue
                if self.frames[frame]?.isEmpty == true { self.frames[frame] = nil }
            }
        )
    }

    func binding(for id: UUID, _ keyPath: WritableKeyPath<Annotation, String>) -> Binding<String> {
        let frame = currentFrame
        return Binding(
            get: { self.frames[frame]?.annotations.first { $0.id == id }?[keyPath: keyPath] ?? "" },
            set: { newValue in
                guard let i = self.frames[frame]?.annotations.firstIndex(where: { $0.id == id }) else { return }
                self.frames[frame]?.annotations[i][keyPath: keyPath] = newValue
            }
        )
    }

    // MARK: Undo

    private func applyChange(_ actionName: String, _ body: (inout [Int: FrameNote]) -> Void) {
        let old = frames
        body(&frames)
        for (key, note) in frames where note.isEmpty { frames[key] = nil }
        guard old != frames else { return }
        registerUndo(restoring: old, actionName: actionName)
    }

    private func registerUndo(restoring snapshot: [Int: FrameNote], actionName: String) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.restore(snapshot, actionName: actionName)
            }
        }
        undoManager.setActionName(actionName)
    }

    private func restore(_ snapshot: [Int: FrameNote], actionName: String) {
        let current = frames
        frames = snapshot
        registerUndo(restoring: current, actionName: actionName)
        if let id = selectedAnnotationID, annotation(id) == nil { selectedAnnotationID = nil }
        // Bring the affected frame into view.
        let changed = Set(snapshot.keys).union(current.keys).filter { snapshot[$0] != current[$0] }
        if !changed.contains(currentFrame), let f = changed.min() { jump(toFrame: f) }
    }

    // MARK: Images

    func stillImage(forFrame frame: Int) async throws -> CGImage {
        guard let stillGenerator else { throw CocoaError(.fileReadUnknown) }
        return try await stillGenerator.image(at: seekTime(forFrame: frame)).image
    }

    func thumbnail(forFrame frame: Int) async -> CGImage? {
        if let cached = thumbCache[frame] { return cached }
        guard let thumbGenerator else { return nil }
        let image = try? await thumbGenerator.image(at: seekTime(forFrame: frame)).image
        if let image { thumbCache[frame] = image }
        return image
    }

    func annotatedImage(forFrame frame: Int) async throws -> CGImage {
        let base = try await stillImage(forFrame: frame)
        return try AnnotatedStillView.render(base, annotations: frames[frame]?.annotations ?? [], videoSize: videoSize)
    }

    func copyCurrentFrameToPasteboard() {
        let frame = currentFrame
        Task {
            guard let image = try? await annotatedImage(forFrame: frame) else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))])
        }
    }

    func exportCurrentFrameStill() {
        let frame = currentFrame
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "\(videoName) – frame \(frame).png"
        panel.message = "Save the current frame with its annotations."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try ImageWriter.writePNG(try await annotatedImage(forFrame: frame), to: url)
            } catch {
                errorMessage = "Couldn’t save the still: \(error.localizedDescription)"
            }
        }
    }
}
