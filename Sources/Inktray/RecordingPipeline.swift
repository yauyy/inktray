import AppKit
import AVFoundation
import Combine
import ScreenCaptureKit

enum RecordingFormat: String, Codable, CaseIterable, Identifiable {
    case mp4, gif
    var id: String { rawValue }
    var title: String { rawValue.uppercased() }
    var fileExtension: String { rawValue }
}

enum RecordingFrameRate: Int, Codable, CaseIterable, Identifiable {
    case fps24 = 24, fps30 = 30, fps60 = 60
    var id: Int { rawValue }
    var title: String { "\(rawValue) FPS" }
    /// GIF delays are quantized to centiseconds; 60 FPS yields 0.01s frames that
    /// browsers and chat clients clamp to 0.10s. Cap GIF to 24/30 FPS.
    static func supported(for format: RecordingFormat) -> [Self] {
        format == .gif ? [.fps24, .fps30] : allCases
    }
}

struct RecordingOptions: Equatable, Codable {
    var format = RecordingFormat.mp4 {
        didSet {
            if format != oldValue {
                swap(&maxLongEdge, &otherFormatMaxLongEdge)
                swap(&fps, &otherFormatFPS)
            }
        }
    }
    var fps = RecordingFrameRate.fps60
    var showsCursor = true
    var systemAudio = false
    var microphone = false
    var maxLongEdge: Int?
    // Keep each format's resolution and frame rate when toggling between MP4 and GIF.
    private var otherFormatMaxLongEdge: Int? = 1920
    private var otherFormatFPS = RecordingFrameRate.fps24

    func encodedPixelSize(for source: CGSize) throws -> CGSize {
        let content = try contentPixelSize(for: source)
        return CGSize(width: max(2, Int(content.width + 1) / 2 * 2), height: max(2, Int(content.height + 1) / 2 * 2))
    }
    func contentPixelSize(for source: CGSize) throws -> CGSize {
        guard source.width.isFinite, source.height.isFinite, source.width >= 2, source.height >= 2,
              source.width <= 16_384, source.height <= 16_384, source.width * source.height <= 33_554_432 else {
            throw RecordingFailure("录制范围无效或过大，请缩小选区。")
        }
        if let edge = maxLongEdge, edge < 2 || edge > 16_384 { throw RecordingFailure("录制尺寸设置无效。") }
        let scale = maxLongEdge.map { min(1, CGFloat($0) / max(source.width, source.height)) } ?? 1
        let size = CGSize(width: ceil(source.width * scale), height: ceil(source.height * scale))
        if format == .gif, max(size.width, size.height) > 1920 {
            throw RecordingFailure("GIF 最长边限 1920 像素，请选择缩放尺寸。")
        }
        if format == .gif, !RecordingFrameRate.supported(for: .gif).contains(fps) {
            throw RecordingFailure("GIF 最高支持 30 FPS，请降低帧率。")
        }
        if format == .gif, systemAudio || microphone { throw RecordingFailure("GIF 不支持声音，请关闭音源后开始。") }
        return size
    }
}

enum RecordingState: String, Equatable {
    case ready, starting, recording, paused, finalizing, finished, failed, cancelled
}

struct RecordingArtifact {
    let url: URL
    let format: RecordingFormat
    let pixelSize: CGSize
    let fps: RecordingFrameRate
    let duration: TimeInterval
    let frameCount: Int
    let warning: String?
    let systemAudioSamples: Int64
    let microphoneSamples: Int64

    /// Call only after an export succeeded or the user explicitly discards it.
    func removeTemporaryFiles() throws {
        let directory = url.deletingLastPathComponent()
        guard directory.deletingLastPathComponent().standardizedFileURL == FileManager.default.temporaryDirectory.standardizedFileURL,
              directory.lastPathComponent.hasPrefix("inktray-recording-") else { return }
        try FileManager.default.removeItem(at: directory)
    }
}

struct RecordingFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// One live screen stream and one serialized encoder own the full session.
/// Neither the capture toolbar nor an export panel is part of captured pixels.
@MainActor final class RecordingSession: ObservableObject {
    // SCStreamConfiguration.backgroundColor is an assign CGColorRef. Keep a
    // strong process-lifetime owner while SCK serializes it asynchronously.
    private static let streamBackgroundColor = CGColor(gray: 0, alpha: 1)
    @Published private(set) var state = RecordingState.ready
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var error: String?
    @Published private(set) var artifact: RecordingArtifact?
    @Published private(set) var systemAudioActive = false
    @Published private(set) var microphoneActive = false
    private(set) var options = RecordingOptions()
    var onAnnotationPreview: ((RecordingAnnotationPreview) -> Void)?
    private var stream: SCStream?
    private var output: RecordingStreamOutput?
    private var encoder: RecordingEncoder?
    private var generation = UUID()
    private var finishing: Task<RecordingArtifact, Error>?
    private var captureObservers: [NSObjectProtocol] = []

    func start(region: CaptureMediaRegion, options: RecordingOptions,
               initialAnnotations: RecordingAnnotationSnapshot? = nil,
               excludingWindowIDs: Set<CGWindowID> = []) async throws {
        guard state == .ready || state == .failed && artifact == nil else { throw RecordingFailure("请先结束当前录制。") }
        let token = UUID(); generation = token; state = .starting; error = nil; elapsed = 0
        self.options = options; artifact = nil; finishing = nil
        var preparedStream: SCStream?
        var preparedEncoder: RecordingEncoder?
        do {
            guard region.geometryIsCurrent else { throw RecordingFailure("显示器或缩放已变化，请重新框选。") }
            let dimensions = try options.encodedPixelSize(for: region.pixelSize)
            let contentSize = try options.contentPixelSize(for: region.pixelSize)
            if options.microphone {
                guard AVCaptureDevice.default(for: .audio) != nil else { throw RecordingFailure("未找到可用麦克风，请关闭麦克风或连接设备后重试。") }
                let status = AVCaptureDevice.authorizationStatus(for: .audio)
                var authorized = status == .authorized
                if status == .notDetermined { authorized = await AVCaptureDevice.requestAccess(for: .audio) }
                guard authorized else { throw RecordingFailure("未获得麦克风权限。请在系统设置允许 InkTray 使用麦克风，或关闭该音源。") }
            }
            try requireCurrent(token)
            observeSources(region: region, microphoneID: options.microphone ? AVCaptureDevice.default(for: .audio)?.uniqueID : nil, token: token)
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            try requireCurrent(token)
            guard region.geometryIsCurrent, let display = content.displays.first(where: { $0.displayID == region.displayID }) else {
                throw RecordingFailure("所选显示器已断开或尺寸已变化，请重新框选。")
            }
            let configuration = SCStreamConfiguration()
            ScreenCaptureService.preserveWindowFraming(configuration)
            configuration.sourceRect = region.sourceRect
            configuration.width = Int(dimensions.width); configuration.height = Int(dimensions.height)
            configuration.destinationRect = CGRect(origin: .zero, size: contentSize)
            configuration.pixelFormat = kCVPixelFormatType_32BGRA
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: Int32(options.fps.rawValue))
            configuration.queueDepth = 5; configuration.showsCursor = options.showsCursor
            configuration.captureDynamicRange = .SDR; configuration.colorSpaceName = CGColorSpace.sRGB
            configuration.backgroundColor = Self.streamBackgroundColor
            configuration.capturesAudio = options.systemAudio
            configuration.excludesCurrentProcessAudio = false
            configuration.sampleRate = 48_000; configuration.channelCount = 2
            configuration.captureMicrophone = options.microphone
            if options.microphone { configuration.microphoneCaptureDeviceID = AVCaptureDevice.default(for: .audio)?.uniqueID }
            // Stream callbacks may arrive before startCapture() returns.
            let encoder = try RecordingEncoder(options: options, pixelSize: dimensions, initialAnnotations: initialAnnotations)
            preparedEncoder = encoder
            encoder.onAnnotationPreview = { [weak self] preview in
                Task { @MainActor in
                    guard let self, self.generation == token, [.recording, .paused].contains(self.state) else { return }
                    self.onAnnotationPreview?(preview)
                }
            }
            encoder.onProgress = { [weak self] progress in
                Task { @MainActor in
                    guard let self, self.generation == token, [.recording, .paused, .finalizing].contains(self.state) else { return }
                    self.elapsed = progress.duration
                    self.systemAudioActive = self.state == .recording && progress.systemAudioActive
                    self.microphoneActive = self.state == .recording && progress.microphoneActive
                }
            }
            encoder.onFailure = { [weak self] message in
                Task { @MainActor in
                    guard let self, self.generation == token, [.starting, .recording, .paused].contains(self.state) else { return }
                    await self.interrupted(message)
                }
            }
            let output = RecordingStreamOutput(encoder: encoder) { [weak self] message in
                Task { @MainActor in
                    guard let self, self.generation == token, [.starting, .recording, .paused].contains(self.state) else { return }
                    await self.interrupted("屏幕或音源捕获已中断：\(message)")
                }
            }
            let filter = ScreenCaptureService.mediaContentFilter(display: display, content: content, excludingWindowIDs: excludingWindowIDs)
            let stream = SCStream(filter: filter, configuration: configuration, delegate: output)
            preparedStream = stream
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: encoder.queue)
            if options.systemAudio { try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: encoder.queue) }
            if options.microphone { try stream.addStreamOutput(output, type: .microphone, sampleHandlerQueue: encoder.queue) }
            self.encoder = encoder; self.output = output; self.stream = stream
            try await stream.startCapture()
            try requireCurrent(token)
            state = .recording
            encoder.startTimer()
        } catch {
            // Cancellation can win while startCapture is awaiting its completion.
            // Always retire this attempt's resources, even if a new attempt now owns
            // the observable session properties.
            try? await preparedStream?.stopCapture()
            await preparedEncoder?.cancel()
            if generation == token {
                self.stream = nil; self.encoder = nil; output = nil
                removeCaptureObservers()
                if state != .cancelled { state = .failed; self.error = self.error ?? error.localizedDescription }
            }
            throw error
        }
    }

    func setAnnotations(_ snapshot: RecordingAnnotationSnapshot) { encoder?.setAnnotations(snapshot) }
    func stopForAnnotationFailure(_ message: String) { encoder?.stopForAnnotationFailure(message) }

    func pause() async {
        guard state == .recording, let encoder else { return }
        await encoder.setPaused(true)
        guard state == .recording else { return }
        state = .paused; systemAudioActive = false; microphoneActive = false
    }
    func resume() async {
        guard state == .paused, let encoder else { return }
        await encoder.setPaused(false)
        guard state == .paused else { return }
        state = .recording
    }
    func stop() async throws -> RecordingArtifact {
        if let artifact { return artifact }
        if let finishing { return try await finishing.value }
        guard [.recording, .paused, .failed].contains(state), let encoder else { throw RecordingFailure("当前没有可保存的录制。") }
        state = .finalizing; systemAudioActive = false; microphoneActive = false
        let stream = self.stream, warning = error
        let task = Task { @MainActor in
            await encoder.freeze()
            try? await stream?.stopCapture()
            return try await encoder.finish(warning: warning)
        }
        finishing = task
        do {
            let result = try await task.value
            artifact = result; elapsed = result.duration; state = .finished
            self.stream = nil; output = nil; self.encoder = nil; finishing = nil
            removeCaptureObservers()
            return result
        } catch {
            state = .failed; self.error = error.localizedDescription
            self.stream = nil; output = nil; self.encoder = nil; finishing = nil
            removeCaptureObservers()
            throw error
        }
    }
    func cancel() async {
        if [.recording, .paused, .finalizing].contains(state) { _ = try? await stop(); return }
        guard state != .finished else { return }
        generation = UUID(); state = .cancelled
        let stream = self.stream; self.stream = nil
        try? await stream?.stopCapture()
        await encoder?.cancel(); encoder = nil; output = nil
        removeCaptureObservers()
        systemAudioActive = false; microphoneActive = false
    }
    private func requireCurrent(_ token: UUID) throws {
        guard generation == token, state == .starting, !Task.isCancelled else { throw CancellationError() }
    }
    private func interrupted(_ message: String) async {
        guard [.starting, .recording, .paused].contains(state) else { return }
        error = message
        if state == .starting { state = .failed }
        else { _ = try? await stop() }
    }
    private func observeSources(region: CaptureMediaRegion, microphoneID: String?, token: UUID) {
        removeCaptureObservers()
        captureObservers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == token, !region.geometryIsCurrent else { return }
                await self.interrupted("显示器或缩放已变化，已停止并保留当前录制。")
            }
        })
        if let microphoneID {
            captureObservers.append(NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: .main) { [weak self] notification in
                guard (notification.object as? AVCaptureDevice)?.uniqueID == microphoneID else { return }
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    await self.interrupted("麦克风已断开，已停止并保留当前录制。")
                }
            })
        }
    }
    private func removeCaptureObservers() {
        captureObservers.forEach(NotificationCenter.default.removeObserver); captureObservers.removeAll()
    }
    deinit { captureObservers.forEach(NotificationCenter.default.removeObserver) }
}

private final class RecordingStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let encoder: RecordingEncoder
    let failed: @Sendable (String) -> Void
    init(encoder: RecordingEncoder, failed: @escaping @Sendable (String) -> Void) { self.encoder = encoder; self.failed = failed }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        switch outputType {
        case .screen:
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let status = attachments.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
                  let pixel = sampleBuffer.imageBuffer else { return }
            encoder.receiveVideo(pixel, sourceTime: sampleBuffer.presentationTimeStamp.seconds)
        case .audio: encoder.receiveAudio(sampleBuffer, source: .system)
        case .microphone: encoder.receiveAudio(sampleBuffer, source: .microphone)
        @unknown default: break
        }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) { failed(error.localizedDescription) }
}
