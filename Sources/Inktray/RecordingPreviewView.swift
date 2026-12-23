import AppKit
import AVKit
import ImageIO
import SwiftUI

private typealias RecordingPreviewState<Value> = SwiftUI.State<Value>

@MainActor final class RecordingPlayback: ObservableObject {
    let player: AVPlayer?
    @Published private(set) var isPlaying = true
    @Published private(set) var position: Double = 0
    private let duration: Double
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    init(artifact: RecordingArtifact) {
        duration = artifact.duration
        player = artifact.format == .mp4 ? AVPlayer(url: artifact.url) : nil
        guard let player else { return }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, time.seconds.isFinite else { return }
                self.position = min(self.duration, max(0, time.seconds))
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                             object: player.currentItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.position = self.duration
                self.isPlaying = false
            }
        }
        player.play()
    }

    func toggle() {
        if isPlaying {
            player?.pause()
        } else {
            if position >= duration { seek(to: 0) }
            player?.play()
        }
        isPlaying.toggle()
    }

    func seek(to seconds: Double) {
        guard let player else { return }
        position = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func close() {
        player?.pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver); self.timeObserver = nil }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
    }
}

struct RecordingPreviewView: View {
    let artifact: RecordingArtifact
    @ObservedObject var playback: RecordingPlayback
    @ObservedObject var controller: RecordingController
    @RecordingPreviewState private var gifLoadFailed = false

    var body: some View {
        GeometryReader { geometry in
            playerContent
                .frame(width: geometry.size.width, height: geometry.size.height)
                .background(.black)
                .overlay {
                    if controller.isPinned && !playback.isPlaying {
                        let frame = Self.playButtonFrame(in: CGRect(origin: .zero, size: geometry.size))
                        Button { playback.toggle() } label: {
                            InterfaceIcon(symbol: "play.fill", size: frame.width * 0.44)
                                .foregroundStyle(.white)
                                .frame(width: frame.width, height: frame.height)
                                .background(.black.opacity(0.65), in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain).interactivePointer().accessibilityLabel("播放录制")
                        .position(x: frame.midX, y: frame.midY)
                    }
                }
                .clipped()
                .overlay {
                    if controller.isPinned {
                        PinnedHighlightOverlay(appearance: controller.pinAppearance, selected: controller.isSelectedPin,
                                               includeRegularBorder: true)
                    } else {
                        let border = CaptureSelectionBorder(skin: controller.toolbarSkin, hex: controller.selectionColor)
                        Canvas { context, size in
                            let inset = border.outerWidth / 2
                            let path = Path(CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset))
                            border.draw { color, width in
                                context.stroke(path, with: .color(Color(nsColor: color)), lineWidth: width)
                            }
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if controller.isPinned, !playback.isPlaying, geometry.size.width >= 80, geometry.size.height >= 48 {
                        InterfaceIcon(symbol: "pin", size: 13)
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(.black.opacity(0.6), in: Circle())
                            .padding(7)
                            .allowsHitTesting(false)
                    }
                }
        }
    }

    @ViewBuilder private var playerContent: some View {
        if let player = playback.player {
            RecordingVideoPlayer(player: player)
        } else if gifLoadFailed {
            Text("无法播放 GIF 预览").font(AppStyle.Fonts.caption).foregroundStyle(.white)
        } else {
            RecordingGIFPlayer(url: artifact.url, isPlaying: playback.isPlaying) { gifLoadFailed = true }
        }
    }

    private static func playButtonFrame(in bounds: CGRect) -> CGRect {
        let shortEdge = max(0, min(bounds.width, bounds.height))
        let preferredSize = shortEdge * 0.25
        let side = min(shortEdge, max(28, min(80, preferredSize)))
        return CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
    }
}

struct RecordingPreviewToolbar: View {
    @ObservedObject var controller: RecordingController
    @ObservedObject var playback: RecordingPlayback
    let artifact: RecordingArtifact

    var body: some View {
        let message = controller.notice ?? artifact.warning
        CaptureToolbar(skin: controller.toolbarSkin, message: message, messageWidth: 283) {
            CaptureToolbarGrip(onDrag: controller.dragToolbar, onReset: controller.resetToolbarPosition)
            CaptureChromeButton(symbol: playback.isPlaying ? "pause.fill" : "play.fill",
                       title: playback.isPlaying ? "暂停播放" : "播放录制") { playback.toggle() }
            if artifact.format == .mp4 {
                ControlSlider(value: Binding(get: { playback.position }, set: { playback.seek(to: $0) }),
                              range: 0...artifact.duration, step: nil, label: "播放进度")
                    .frame(width: 106)
            } else {
                Text("GIF").font(AppStyle.Fonts.compact).foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
            }
            CaptureToolbarDivider()
            CaptureChromeButton(symbol: "pin", title: "贴到屏幕") {
                controller.pinPreview()
            }
            .disabled(controller.isExporting)
            if controller.isSaving {
                ProgressView().controlSize(.small).frame(width: AppStyle.Size.iconButton, height: AppStyle.Size.iconButton).accessibilityLabel("正在保存录制")
            } else {
                CaptureChromeButton(symbol: "square.and.arrow.down", title: controller.savedURL == nil ? "保存录制" : "录制已保存，另存为") {
                    controller.saveArtifact()
                }
                .disabled(controller.isCopying)
            }
            if controller.isCopying {
                ProgressView().controlSize(.small).frame(width: AppStyle.Size.iconButton, height: AppStyle.Size.iconButton).accessibilityLabel("正在复制录制")
            } else {
                CaptureChromeButton(symbol: controller.didCopy ? "checkmark" : "document.on.document", title: "复制录制") { controller.copyArtifact() }
                    .disabled(controller.isSaving)
                    .accessibilityValue(controller.didCopy ? "已复制" : "")
            }
            CaptureChromeButton(symbol: "xmark", title: "关闭录制预览") { controller.closeSafely() }
                .disabled(controller.isExporting)
        }
        .onExitCommand { controller.closeSafely() }
    }
}

private struct RecordingVideoPlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.allowsVideoFrameAnalysis = false
        view.player = player
        view.setAccessibilityLabel("录制视频画面")
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}
    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) { view.player = nil }
}

private struct RecordingGIFPlayer: NSViewRepresentable {
    let url: URL
    let isPlaying: Bool
    let onFailure: () -> Void

    @MainActor final class Coordinator {
        let decoder: RecordingGIFFrames
        private var playback: Task<Void, Never>?

        init(url: URL) { decoder = RecordingGIFFrames(url: url) }

        func play(in view: NSImageView, onFailure: @escaping () -> Void) {
            guard playback == nil else { return }
            let decoder = self.decoder
            playback = Task { @MainActor [weak view] in
                let clock = ContinuousClock()
                var deadline = clock.now
                while !Task.isCancelled {
                    let frame = await decoder.next()
                    guard !Task.isCancelled, let view else { return }
                    guard let frame else { onFailure(); return }
                    do { try await clock.sleep(until: deadline) }
                    catch { return }
                    view.image = NSImage(cgImage: frame.image, size: .zero)
                    deadline = max(deadline.advanced(by: frame.interval), clock.now)
                }
            }
        }

        func pause() { playback?.cancel(); playback = nil }
        deinit { playback?.cancel() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.setAccessibilityLabel("GIF 录制画面")
        return view
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSImageView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        if isPlaying { context.coordinator.play(in: view, onFailure: onFailure) }
        else { context.coordinator.pause() }
    }

    static func dismantleNSView(_ view: NSImageView, coordinator: Coordinator) { coordinator.pause() }
}

/// Decode frames away from the UI, keeping only the displayed frame and the next frame in memory.
/// Use the recorded GIF delays, including the 10 and 20 ms delays produced at 60 FPS.
private actor RecordingGIFFrames {
    let url: URL
    private var source: CGImageSource?
    private var count = 0
    private var index = 0

    init(url: URL) { self.url = url }

    func next() -> (image: CGImage, interval: Duration)? {
        if source == nil {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
            self.source = source
            count = CGImageSourceGetCount(source)
        }
        guard let source, count > 0,
              let image = CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] ?? gif?[kCGImagePropertyGIFDelayTime]) as? Double ?? 0.1
        index = (index + 1) % count
        return (image, .seconds(delay > 0 && delay.isFinite ? delay : 0.1))
    }
}
