import AppKit
import AVFoundation
import SwiftUI

/// Hosts an `AVPlayerLayer` with no playback chrome. Mouse events pass through to SwiftUI.
struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerNSView {
        let view = PlayerNSView()
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ view: PlayerNSView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}

final class PlayerNSView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = playerLayer
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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

    private static func handle(_ event: NSEvent, model: ProjectModel) -> Bool {
        guard let window = event.window, window.sheetParent == nil, window.attachedSheet == nil else { return false }
        // Let text fields / editors have their keys.
        if window.firstResponder is NSText { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty, model.hasVideo else { return false }
        let shift = event.modifierFlags.contains(.shift)

        switch event.keyCode {
        case 49: // space
            model.togglePlay()
            return true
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
