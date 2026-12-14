import Foundation

/// App-only export entry points that read from the live `ProjectModel`.
extension Exporter {
    static func document(for model: ProjectModel, stills: [Int: ExportStills] = [:]) -> ExportDocument {
        document(video: model.videoInfo, frames: model.sortedFrames, stills: stills)
    }

    /// Writes `annotations.json` (plus stills and a Markdown summary) into a new folder inside `parent`.
    static func export(
        model: ProjectModel,
        options: ExportOptions,
        into parent: URL,
        progress: @escaping (Double) -> Void
    ) async throws -> URL {
        let fm = FileManager.default
        let folder = uniqueFolder(named: "\(model.videoName) – Annotations", in: parent)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)

        var stills: [Int: ExportStills] = [:]
        let frames = model.sortedFrames
        let wantsStills = options.rawStills || options.annotatedStills
        if wantsStills && !frames.isEmpty {
            try fm.createDirectory(at: folder.appending(path: "stills", directoryHint: .isDirectory), withIntermediateDirectories: true)
        }

        for (i, note) in frames.enumerated() where wantsStills {
            try Task.checkCancellation()
            let names = stillNames(for: note.frameIndex)
            var entry = ExportStills()
            if options.rawStills {
                try ImageWriter.writePNG(try await model.stillImage(forFrame: note.frameIndex), to: folder.appending(path: names.raw))
                entry.raw = names.raw
            }
            if options.annotatedStills {
                try ImageWriter.writePNG(try await model.annotatedImage(forFrame: note.frameIndex), to: folder.appending(path: names.annotated))
                entry.annotated = names.annotated
            }
            stills[note.frameIndex] = entry
            progress(Double(i + 1) / Double(frames.count + 1))
        }

        let doc = document(for: model, stills: stills)
        let jsonURL = folder.appending(path: "annotations.json")
        try jsonData(doc).write(to: jsonURL, options: .atomic)

        if options.markdown {
            try markdown(for: doc).write(to: folder.appending(path: "README.md"), atomically: true, encoding: .utf8)
        }
        progress(1)
        return jsonURL
    }
}
