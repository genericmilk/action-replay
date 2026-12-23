import AVFoundation
import SwiftUI

/// Filmstrip timeline plus playback controls, under the video.
struct TransportBar: View {
    @Environment(ProjectModel.self) private var model

    var body: some View {
        VStack(spacing: 10) {
            FilmstripView()
                .frame(height: 46)

            HStack(spacing: 4) {
                transportButton("Previous Annotated Frame", "chevron.backward.to.line", disabled: !model.hasPreviousAnnotatedFrame) {
                    model.goToPreviousAnnotatedFrame()
                }
                transportButton("Previous Frame", "backward.frame.fill") { model.step(-1) }
                transportButton(model.isPlaying ? "Pause" : "Play", model.isPlaying ? "pause.fill" : "play.fill", large: true) {
                    model.togglePlay()
                }
                transportButton("Next Frame", "forward.frame.fill") { model.step(1) }
                transportButton("Next Annotated Frame", "chevron.forward.to.line", disabled: !model.hasNextAnnotatedFrame) {
                    model.goToNextAnnotatedFrame()
                }
                Spacer()
                Label("Swipe with two fingers to scrub", systemImage: "hand.draw")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .labelStyle(.titleAndIcon)
            }
            .overlay {
                VStack(spacing: 1) {
                    Text(Timecode.string(model.currentTimestamp))
                        .font(.system(.title3, design: .rounded).weight(.medium))
                    Text(verbatim: "Frame \(model.currentFrame) of \(model.lastFrame) · \(formattedRate) fps")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .monospacedDigit()
                .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(.bar)
    }

    private var formattedRate: String {
        model.fps == model.fps.rounded() ? String(Int(model.fps)) : String(format: "%.2f", model.fps)
    }

    private func transportButton(_ title: String, _ symbol: String, large: Bool = false, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(large ? .title2 : .body)
                .frame(width: large ? 36 : 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(disabled)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// Thumbnail strip with annotation markers and a draggable playhead. Two-finger scrolling scrubs here too.
struct FilmstripView: View {
    @Environment(ProjectModel.self) private var model
    @State private var thumbnails: [CGImage?] = []

    private struct ThumbKey: Hashable {
        var url: URL?
        var count: Int
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let height = geo.size.height
            let aspect = model.videoSize.width / max(model.videoSize.height, 1)
            let count = max(1, Int(ceil(width / max(height * aspect, 8))))

            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    ForEach(0..<count, id: \.self) { i in
                        Group {
                            if i < thumbnails.count, let image = thumbnails[i] {
                                Image(decorative: image, scale: 1)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                            } else {
                                Rectangle().fill(.quaternary)
                            }
                        }
                        .frame(width: width / CGFloat(count), height: height)
                        .clipped()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.separator))

                let notes = model.sortedFrames
                ForEach(notes) { note in
                    if let range = note.contextRange(lastFrame: model.lastFrame) {
                        let frameWidth = width / CGFloat(model.frameCount)
                        Rectangle()
                            .fill(.yellow.opacity(note.frameIndex == model.currentFrame ? 0.32 : 0.16))
                            .overlay(alignment: .bottom) { Rectangle().fill(.yellow).frame(height: 3) }
                            .frame(width: CGFloat(range.count) * frameWidth, height: height)
                            .offset(x: CGFloat(range.lowerBound) * frameWidth)
                            .allowsHitTesting(false)
                    }
                }

                ForEach(notes) { note in
                    let x = xPosition(note.frameIndex, width: width)
                    VStack(spacing: 0) {
                        Circle().fill(.yellow).frame(width: 7, height: 7)
                        Rectangle().fill(.yellow.opacity(0.85)).frame(width: 2)
                    }
                    .frame(width: 8, height: height + 3)
                    .shadow(color: .black.opacity(0.4), radius: 1)
                    .offset(x: x - 4, y: -3)
                    .allowsHitTesting(false)
                }

                let playheadX = xPosition(model.currentFrame, width: width)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(.white)
                    .frame(width: 3, height: height + 10)
                    .overlay(RoundedRectangle(cornerRadius: 1.5).strokeBorder(.black.opacity(0.35), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.5), radius: 2)
                    .offset(x: playheadX - 1.5, y: -5)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in model.scrub(toFraction: value.location.x / width) }
            )
            .background(ScrollWheelReader { model.handleScroll($0) })
            .task(id: ThumbKey(url: model.videoURL, count: count)) {
                await loadThumbnails(count: count)
            }
        }
    }

    private func xPosition(_ frame: Int, width: CGFloat) -> CGFloat {
        guard model.frameCount > 0 else { return 0 }
        return (CGFloat(frame) + 0.5) / CGFloat(model.frameCount) * width
    }

    private func loadThumbnails(count: Int) async {
        guard let asset = model.asset, model.duration > 0 else {
            thumbnails = []
            return
        }
        // Debounce window resizes.
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }

        var images = [CGImage?](repeating: nil, count: count)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        let tolerance = CMTime(seconds: min(0.25, model.duration / Double(count) / 4), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        let duration = model.duration
        let times = (0..<count).map { CMTime(seconds: duration * (Double($0) + 0.5) / Double(count), preferredTimescale: 600) }
        for await result in generator.images(for: times) {
            if Task.isCancelled { return }
            if let image = try? result.image, let index = times.firstIndex(of: result.requestedTime) {
                images[index] = image
                thumbnails = images
            }
        }
    }
}
