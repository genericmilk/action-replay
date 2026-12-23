import AppKit
import AVFoundation
import SwiftUI
import VideoToolbox

/// Keep AVPlayer's clock and audio, but draw decoded video into the window backing
/// store. A separate AVPlayerLayer can lose a strip of the picture after a seek.
@MainActor
final class VideoFrames {
    let output = AVPlayerItemVideoOutput(outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ])
    let transform: CGAffineTransform
    private var image: CGImage?

    init(item: AVPlayerItem, transform: CGAffineTransform) {
        self.transform = transform
        output.suppressesPlayerRendering = true
        item.add(output)
    }

    func update(at hostTime: CFTimeInterval) -> Bool {
        let time = output.itemTime(forHostTime: hostTime)
        guard time.isNumeric, output.hasNewPixelBuffer(forItemTime: time) else { return false }
        func makeImage(_ buffer: CVPixelBuffer) -> CGImage? {
            var result: CGImage?
            VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &result)
            return result
        }
        let next: CGImage?
        if #available(macOS 26, *) {
            next = output.pixelBufferAndDisplayTime(forItemTime: time).pixelBuffer?.withUnsafeBuffer { makeImage($0) }
        } else {
            next = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil).flatMap(makeImage)
        }
        guard let next else { return false }
        image = next
        return true
    }

    func draw(in context: CGContext, bounds: CGRect) {
        guard let image else { return }
        let source = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let oriented = source.applying(transform)
        guard !oriented.isEmpty else { return }
        context.saveGState()
        // Track transforms use top-left coordinates. Quartz draws images bottom-up.
        context.translateBy(x: bounds.minX, y: bounds.maxY)
        context.scaleBy(x: bounds.width / oriented.width, y: -bounds.height / oriented.height)
        context.translateBy(x: -oriented.minX, y: -oriented.minY)
        context.concatenate(transform)
        context.translateBy(x: 0, y: source.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: source)
        context.restoreGState()
    }
}

struct VideoFrameView: NSViewRepresentable {
    let frames: VideoFrames

    func makeNSView(context: Context) -> PlayerNSView { PlayerNSView() }

    func updateNSView(_ view: PlayerNSView, context: Context) {
        view.frames = frames
    }
}

final class PlayerNSView: NSView, AVPlayerItemOutputPullDelegate {
    private var link: CADisplayLink?
    private var lastUpdate: CFTimeInterval = 0
    var frames: VideoFrames? {
        didSet {
            guard frames !== oldValue else { return }
            oldValue?.output.setDelegate(nil, queue: nil)
            frames?.output.setDelegate(self, queue: .main)
            needsDisplay = true
            resumeUpdates()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        link = displayLink(target: self, selector: #selector(refresh(_:)))
        link?.add(to: .main, forMode: .common)
        resumeUpdates()
    }

    private func resumeUpdates() {
        lastUpdate = CACurrentMediaTime()
        link?.isPaused = false
    }

    nonisolated func outputMediaDataWillChange(_ sender: AVPlayerItemOutput) {
        MainActor.assumeIsolated { resumeUpdates() }
    }

    @objc private func refresh(_ link: CADisplayLink) {
        guard let frames else { return }
        if frames.update(at: link.targetTimestamp) {
            lastUpdate = link.timestamp
            needsDisplay = true
        } else if link.timestamp - lastUpdate > 0.25 {
            // Keep the last complete frame while paused. Wake on playback or a seek.
            frames.output.requestNotificationOfMediaDataChange(withAdvanceInterval: 0.03)
            link.isPaused = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(NSColor.black.cgColor)
        context.fill(bounds)
        frames?.draw(in: context, bounds: bounds)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Captures scroll-wheel / two-finger trackpad events over its frame and forwards them.
/// Uses a local event monitor so it works underneath SwiftUI gesture views.
struct ScrollWheelReader: NSViewRepresentable {
    var onScroll: (NSEvent) -> Void

    func makeNSView(context: Context) -> ScrollCatcherView {
        let view = ScrollCatcherView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ view: ScrollCatcherView, context: Context) {
        view.onScroll = onScroll
    }
}

final class ScrollCatcherView: NSView {
    var onScroll: ((NSEvent) -> Void)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let window = self.window, event.window === window, !self.isHiddenOrHasHiddenAncestor else {
                return event
            }
            let point = self.convert(event.locationInWindow, from: nil)
            guard self.bounds.contains(point) else { return event }
            self.onScroll?(event)
            return nil
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}

/// Single-key shortcuts (Space, arrows, tool letters, Delete, Esc) that stay out of the way while typing.
@MainActor
final class KeyboardController {
    private var monitor: Any?

    func install(model: ProjectModel) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak model] event in
            guard let model else { return event }
            nonisolated(unsafe) let unsafeEvent = event
            let handled = MainActor.assumeIsolated { KeyboardController.handle(unsafeEvent, model: model) }
            return handled ? nil : event
        }
    }

    func uninstall() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    static func handle(_ event: NSEvent, model: ProjectModel) -> Bool {
        guard NSApp.modalWindow == nil, let window = event.window,
              window.sheetParent == nil, window.attachedSheet == nil else { return false }
        guard model.hasVideo else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let typing = window.firstResponder is NSText
        // Option-Space also works while typing. Leave ordinary spaces to the text editor.
        if event.keyCode == 49, modifiers == .option || (!typing && modifiers.subtracting(.shift).isEmpty) {
            if !event.isARepeat { model.togglePlay() }
            return true
        }
        guard !typing, modifiers.subtracting(.shift).isEmpty else { return false }
        let shift = modifiers.contains(.shift)

        switch event.keyCode {
        case 123: // ←
            model.step(shift ? -10 : -1)
            return true
        case 124: // →
            model.step(shift ? 10 : 1)
            return true
        case 51, 117: // delete, forward delete
            return model.deleteSelected()
        case 53: // esc
            model.cancelInteraction()
            return true
        default:
            break
        }

        guard let ch = event.charactersIgnoringModifiers?.lowercased().first else { return false }
        if let tool = AnnotationTool.allCases.first(where: { $0.key == ch }) {
            model.tool = tool
            return true
        }
        switch ch {
        case "[":
            model.goToPreviousAnnotatedFrame()
            return true
        case "]":
            model.goToNextAnnotatedFrame()
            return true
        default:
            return false
        }
    }
}

/// Ask before closing the editor even when another window (such as Settings) keeps the app alive.
struct ProjectWindow: NSViewRepresentable {
    let model: ProjectModel
    let isEdited: Bool

    func makeNSView(context: Context) -> WindowObserver {
        let view = WindowObserver()
        view.model = model
        return view
    }

    func updateNSView(_ view: WindowObserver, context: Context) {
        view.window?.isDocumentEdited = isEdited
    }

    final class WindowObserver: NSView, NSWindowDelegate {
        weak var model: ProjectModel?
        private weak var original: NSWindowDelegate?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if model?.editorWindow === window { model?.editorWindow = nil }
            if let window, window.delegate === self { window.delegate = original }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, window.delegate !== self else { return }
            model?.editorWindow = window
            original = window.delegate
            window.delegate = self
            window.isDocumentEdited = model?.hasUnsavedChanges ?? false
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard let model, !model.isLoading, original?.windowShouldClose?(sender) != false else { return false }
            guard model.confirmLeavingProject() else { return false }
            model.closeProject()
            return true
        }

        // Keep SwiftUI's window management, including its other delegate callbacks.
        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || original?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
        }
    }
}
