import AppKit
import SwiftUI

// A real ProjectModel without a visible editor. The test driver
// provides a temporary home, a short video and one command per line.
@main
struct LiveEditor {
    @MainActor
    static func main() {
        _ = NSApplication.shared
        guard let port = LiveSessionServer.start() else { fatalError("No live session port") }
        let model = ProjectModel.shared
        let video = URL(fileURLWithPath: CommandLine.arguments[1])
        let project = video.deletingPathExtension().appendingPathExtension("actionreplay")
        let commands = AsyncStream<String> { stream in
            Thread.detachNewThread {
                while let command = readLine() { stream.yield(command) }
                stream.finish()
            }
        }
        Task { @MainActor in
            for await command in commands {
                switch command {
                case "open":
                    model.open(video)
                    while model.isLoading { try! await Task.sleep(for: .milliseconds(10)) }
                    precondition(model.hasVideo && model.projectURL == nil)
                case "annotate":
                    model.commentBinding(for: 0).wrappedValue = "First comment"
                    let mark = Annotation(kind: .arrow, points: [NPoint(0.1, 0.1), NPoint(0.8, 0.6)],
                                          color: .red, lineWidth: 3, fontSize: 18)
                    model.add(mark)
                    model.binding(for: mark.id, \.note).wrappedValue = "Look here"
                case "context":
                    let undo = UndoManager()
                    model.undoManager = undo
                    undo.beginUndoGrouping()
                    model.setContext(FrameContext(beforeFrames: 3, afterFrames: 4), for: 0)
                    undo.endUndoGrouping()
                    precondition(model.frames[0]?.context == FrameContext(afterFrames: 4))
                    undo.undo()
                    precondition(model.frames[0]?.context == nil && model.frames[0]?.comment == "First comment")
                    undo.redo()
                    precondition(model.frames[0]?.contextRange(lastFrame: model.lastFrame) == 0...4)
                    model.undoManager = nil
                    model.setContext(FrameContext(beforeFrames: 2), for: 1)
                    model.setContext(FrameContext(), for: 1)
                    precondition(model.frames[1] == nil)
                    model.commentBinding(for: 3).wrappedValue = "It starts moving"
                    model.setContext(FrameContext(beforeFrames: 3, afterFrames: 14), for: 3)
                    model.setContext(FrameContext(beforeFrames: 1, afterFrames: 50), for: model.lastFrame)
                    precondition(model.frames[model.lastFrame]?.context == FrameContext(beforeFrames: 1))
                    precondition(Exporter.markdown(for: Exporter.document(for: model)).contains("frames 0–17"))
                case "change":
                    model.commentBinding(for: 0).wrappedValue = "New comment"
                    model.pendingText = Annotation(kind: .text, points: [NPoint(0.1, 0.7)], color: .white,
                                                   lineWidth: 3, fontSize: 18, text: "Still typing")
                case "clear":
                    precondition(model.pendingText != nil && model.currentAnnotations.count == 1)
                    model.clearAllFrames()
                case "close":
                    model.closeProject()
                case "save":
                    try! ProjectFile(video: video, frames: model.sortedFrames).write(to: project)
                    SessionStore.save(model.sortedFrames, for: video, project: project)
                    model.closeProject()
                    model.open(project)
                    while model.isLoading { try! await Task.sleep(for: .milliseconds(10)) }
                    precondition(model.projectURL == project && !model.hasUnsavedChanges)
                case "keyboard":
                    testPlayback(model)
                case "layout":
                    testVideoLayout(model)
                    await testVideoEdges(model)
                case "switch":
                    await testProjectSwitch(model, video: video)
                default:
                    fatalError(command)
                }
                print("ok")
                fflush(stdout)
            }
            CFMessagePortInvalidate(port)
            exit(0)
        }
        RunLoop.main.run()
    }

    @MainActor
    static func testVideoLayout(_ model: ProjectModel) {
        for scale: CGFloat in [1, 2] {
            for size in [CGSize(width: 821, height: 708), CGSize(width: 917, height: 487)] {
                let rect = model.videoRect(in: size, displayScale: scale)
                precondition(rect.width == size.width || rect.height == size.height)
                precondition(abs(rect.midX - size.width / 2) <= 0.5 / scale)
                precondition(abs(rect.midY - size.height / 2) <= 0.5 / scale)
                for edge in [rect.minX, rect.maxX, rect.minY, rect.maxY] {
                    precondition((edge * scale).rounded() == edge * scale)
                }
            }
        }
    }

    @MainActor
    static func testVideoEdges(_ model: ProjectModel) async {
        guard let frames = model.videoFrames else { fatalError("Missing video output") }
        // The test clip has magenta and yellow stripes running the full height.
        func checkEdges() {
            let bitmap = CGContext(data: nil, width: 64, height: 40, bitsPerComponent: 8, bytesPerRow: 256,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            frames.draw(in: bitmap, bounds: CGRect(x: 0, y: 0, width: 64, height: 40))
            let pixels = bitmap.data!.assumingMemoryBound(to: UInt8.self)
            for y in 0..<40 {
                let left = pixels.advanced(by: y * 256)
                let right = left.advanced(by: 63 * 4)
                precondition(left[0] > 180 && left[2] > 180 && left[1] < 100)
                precondition(right[0] > 180 && right[1] > 180 && right[2] < 100)
            }
        }
        for frame in [model.lastFrame, 10, 0] {
            model.jump(toFrame: frame)
            var receivedImage = false
            for _ in 0..<300 {
                if frames.update(at: CACurrentMediaTime()) { receivedImage = true; break }
                try! await Task.sleep(for: .milliseconds(10))
            }
            precondition(receivedImage, "No decoded frame after seeking")
            checkEdges()
        }
        // A paused redraw must still paint the whole frame without a new buffer.
        checkEdges()
    }

    @MainActor
    static func testProjectSwitch(_ model: ProjectModel, video: URL) async {
        let window = NSWindow(contentRect: NSMakeRect(0, 0, 640, 480), styleMask: .titled, backing: .buffered, defer: false)
        model.editorWindow = window
        defer { model.editorWindow = nil }
        model.commentBinding(for: 0).wrappedValue = "Unsaved"
        for response in [NSApplication.ModalResponse.alertSecondButtonReturn, .alertThirdButtonReturn] {
            model.newProject(for: video)
            // A close or quit callback must not open a second prompt or cancel the load.
            precondition(!model.confirmLeavingProject())
            for _ in 0..<500 {
                if window.attachedSheet != nil { break }
                try! await Task.sleep(for: .milliseconds(10))
            }
            guard let sheet = window.attachedSheet else { fatalError("Missing save prompt") }
            precondition(window.sheets.count == 1 && !model.confirmLeavingProject())
            window.endSheet(sheet, returnCode: response)
            while model.isLoading { try! await Task.sleep(for: .milliseconds(10)) }
            precondition(model.videoURL == video && model.errorMessage == nil)
            if response == .alertSecondButtonReturn {
                precondition(model.frames[0]?.comment == "Unsaved" && model.hasUnsavedChanges)
            } else {
                precondition(model.frames.isEmpty && !model.hasUnsavedChanges)
            }
        }
    }

    @MainActor
    static func testPlayback(_ model: ProjectModel) {
        let window = NSWindow(contentRect: NSMakeRect(0, 0, 320, 200), styleMask: .titled, backing: .buffered, defer: false)
        let field = NSTextView(frame: window.contentView!.bounds)
        window.contentView?.addSubview(field)
        precondition(window.makeFirstResponder(field))
        func space(_ flags: NSEvent.ModifierFlags, repeated: Bool = false) -> Bool {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                         timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                         characters: " ", charactersIgnoringModifiers: " ", isARepeat: repeated, keyCode: 49)!
            return KeyboardController.handle(event, model: model)
        }
        precondition(!space([]) && !model.isPlaying)
        precondition(!space([.command, .option]))
        precondition(space(.option) && model.isPlaying)
        precondition(space(.option, repeated: true) && model.isPlaying)
        precondition(space(.option) && !model.isPlaying)
        window.makeFirstResponder(nil)
        precondition(space([]) && model.isPlaying)
        precondition(space([]) && !model.isPlaying)
    }
}
