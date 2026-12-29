import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Darwin
import os

enum RecordingAudioSource: Hashable { case system, microphone }

struct RecordingProgress: Sendable {
    let duration: TimeInterval
    let systemAudioActive: Bool
    let microphoneActive: Bool
}

/// Uses monotonic host time only after the first real screen sample arrives.
/// Pauses have no representation on the output media timeline.
struct RecordingTimeline {
    private(set) var origin: TimeInterval?
    private(set) var pausedAt: TimeInterval?
    private(set) var pausedDuration: TimeInterval = 0
    mutating func begin(at time: TimeInterval) { if origin == nil { origin = time; pausedDuration = 0 } }
    mutating func pause(at time: TimeInterval) { if pausedAt == nil { pausedAt = time } }
    mutating func resume(at time: TimeInterval) {
        if let pausedAt { pausedDuration += max(0, time - pausedAt); self.pausedAt = nil }
    }
    func elapsed(at time: TimeInterval) -> TimeInterval {
        guard let origin else { return 0 }
        return max(0, (pausedAt ?? time) - origin - pausedDuration)
    }
}

/// All encoder state is confined to queue. The latest pixel buffer, a bounded
/// audio window and ImageIO/AssetWriter are retained; no array of video frames.
final class RecordingEncoder: @unchecked Sendable {
    let queue = DispatchQueue(label: "app.inktray.recording.encoder", qos: .userInitiated)
    var onProgress: (@Sendable (RecordingProgress) -> Void)?
    var onFailure: (@Sendable (String) -> Void)?
    var onAnnotationPreview: (@Sendable (RecordingAnnotationPreview) -> Void)?
    let options: RecordingOptions
    let pixelSize: CGSize
    let directory: URL
    let url: URL
    private let clock: @Sendable () -> TimeInterval
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audioInput: AVAssetWriterInput?
    private var gif: CGImageDestination?
    private let imageContext = CIContext(options: [.cacheIntermediates: false])
    private let annotations: OSAllocatedUnfairLock<RecordingAnnotationSnapshot?>
    private var renderedAnnotations: (source: CVPixelBuffer, revision: Int, output: CVPixelBuffer)?
    private var lastAnnotationPreviewAt: TimeInterval = -.infinity
    private var latestVideo: CVPixelBuffer?
    private var sourceOrigin: TimeInterval?
    private var timeline = RecordingTimeline()
    private var frameCount = 0
    private var timer: DispatchSourceTimer?
    private var timerStartedAt: TimeInterval?
    private var accepting = true
    private var frozen = false
    private var warning: String?
    private var lastProgressAt: TimeInterval = -.infinity
    private var lastResourceCheckAt: TimeInterval = -.infinity
    private var systemLastAt: TimeInterval = -.infinity
    private var microphoneLastAt: TimeInterval = -.infinity
    private var systemSamples: Int64 = 0
    private var microphoneSamples: Int64 = 0
    private let residentBaseline: UInt64
    private let gifFinalizeByteBudget: UInt64
    /// ImageIO encodes all GIF frames at finalize time (~11–12 bytes/pixel/frame peak).
    static let defaultGIFFinalizeByteBudget: UInt64 = 2 * 1024 * 1024 * 1024
    private var audioMixer = RecordingAudioMixer()
    private var audioConverters: [RecordingAudioSource: AVAudioConverter] = [:]
    /// Read only from queue; used by the deterministic encoder fixture checks.
    var encodedFrameCount: Int { frameCount }

    static func estimatedGIFFinalizeBytes(frameCount: Int, pixelSize: CGSize) -> UInt64 {
        guard frameCount > 0, pixelSize.width > 0, pixelSize.height > 0 else { return 0 }
        let pixels = UInt64(pixelSize.width).multipliedReportingOverflow(by: UInt64(pixelSize.height))
        guard !pixels.overflow else { return .max }
        let perFrame = pixels.partialValue.multipliedReportingOverflow(by: 12)
        guard !perFrame.overflow else { return .max }
        let total = perFrame.partialValue.multipliedReportingOverflow(by: UInt64(frameCount))
        return total.overflow ? .max : total.partialValue
    }

    init(options: RecordingOptions, pixelSize: CGSize,
         initialAnnotations: RecordingAnnotationSnapshot? = nil,
         temporaryRoot: URL = FileManager.default.temporaryDirectory,
         gifFinalizeByteBudget: UInt64 = RecordingEncoder.defaultGIFFinalizeByteBudget,
         clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) throws {
        self.options = options; self.pixelSize = pixelSize; self.clock = clock
        self.gifFinalizeByteBudget = gifFinalizeByteBudget
        annotations = OSAllocatedUnfairLock(initialState: initialAnnotations)
        residentBaseline = Self.residentBytes()
        guard pixelSize.width >= 2, pixelSize.height >= 2, pixelSize.width.isFinite, pixelSize.height.isFinite,
              Int(pixelSize.width) % 2 == 0, Int(pixelSize.height) % 2 == 0 else { throw RecordingFailure("编码尺寸必须是有效的偶数像素。") }
        directory = temporaryRoot.appendingPathComponent("inktray-recording-" + UUID().uuidString, isDirectory: true)
        url = directory.appendingPathComponent("recording." + options.format.fileExtension)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            if options.format == .gif {
                guard !options.systemAudio, !options.microphone else { throw RecordingFailure("GIF 不支持声音。") }
                guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 0, nil) else {
                    throw RecordingFailure("无法创建 GIF 工作文件。")
                }
                CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
                gif = destination
            } else {
                let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
                let settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: Int(pixelSize.width), AVVideoHeightKey: Int(pixelSize.height),
                    AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: max(800_000, Int(pixelSize.width * pixelSize.height) * 5),
                        AVVideoExpectedSourceFrameRateKey: options.fps.rawValue, AVVideoMaxKeyFrameIntervalKey: options.fps.rawValue * 2,
                        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel]]
                guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw RecordingFailure("此 Mac 的 H.264 编码器不支持所选尺寸，请选择缩放尺寸。") }
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
                input.expectsMediaDataInRealTime = true
                guard writer.canAdd(input) else { throw RecordingFailure("无法添加视频编码轨道。") }
                writer.add(input)
                let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: Int(pixelSize.width), kCVPixelBufferHeightKey as String: Int(pixelSize.height),
                    kCVPixelBufferIOSurfacePropertiesKey as String: [:]])
                if options.systemAudio || options.microphone {
                    let audioSettings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                        AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000]
                    let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                    audio.expectsMediaDataInRealTime = true
                    guard writer.canAdd(audio) else { throw RecordingFailure("无法创建 AAC 音轨，请调整音源选项后重试。") }
                    writer.add(audio); audioInput = audio
                }
                guard writer.startWriting() else { throw RecordingFailure(writer.error?.localizedDescription ?? "无法启动录制编码器。") }
                writer.startSession(atSourceTime: .zero)
                self.writer = writer; videoInput = input; self.adaptor = adaptor
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    func startTimer() {
        queue.async { [self] in
            guard accepting, timer == nil else { return }
            timerStartedAt = clock()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: 1 / Double(options.fps.rawValue), leeway: .milliseconds(1))
            timer.setEventHandler { [weak self] in self?.tick() }
            self.timer = timer; timer.resume()
        }
    }
    /// Called by ScreenCaptureKit on queue, or by generated fixture checks.
    func receiveVideo(_ pixel: CVPixelBuffer, sourceTime: TimeInterval) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard accepting else { return }
        guard CVPixelBufferGetWidth(pixel) == Int(pixelSize.width), CVPixelBufferGetHeight(pixel) == Int(pixelSize.height) else {
            fail("捕获画面尺寸已变化，已停止并保留当前录制。"); return
        }
        latestVideo = pixel
        if sourceOrigin == nil, timeline.pausedAt == nil {
            sourceOrigin = sourceTime.isFinite ? sourceTime : 0; timeline.begin(at: clock())
        }
    }

    func setAnnotations(_ snapshot: RecordingAnnotationSnapshot) {
        annotations.withLock { $0 = snapshot }
    }
    func stopForAnnotationFailure(_ message: String) {
        // Stop accepting frames before the normal finalization path can
        // append a last frame with the previous annotation snapshot.
        queue.async { [self] in fail(message) }
    }
    func receiveAudio(_ sample: CMSampleBuffer, source: RecordingAudioSource) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard accepting, timeline.pausedAt == nil, audioInput != nil, let sourceOrigin else { return }
        if source == .system && !options.systemAudio || source == .microphone && !options.microphone { return }
        do {
            let data = try convertedAudio(sample, source: source)
            guard !data.isEmpty else { return }
            let sourceTime = sample.presentationTimeStamp.seconds
            guard sourceTime.isFinite else { throw RecordingFailure("音频时间戳无效。") }
            let relativeTime = sourceTime - sourceOrigin - timeline.pausedDuration
            guard relativeTime.isFinite, abs(relativeTime) < 100_000 else { throw RecordingFailure("音源时间轴已失效。") }
            guard relativeTime <= timeline.elapsed(at: clock()) + 2 else { throw RecordingFailure("音源与屏幕时间轴不同步。") }
            let firstFrame = Int64((relativeTime * 48_000).rounded())
            let gain: Float = options.systemAudio && options.microphone ? 0.5 : 1
            audioMixer.append(interleaved: data, at: firstFrame, gain: gain)
            if source == .system { systemLastAt = clock(); systemSamples += Int64(data.count / 2) }
            else { microphoneLastAt = clock(); microphoneSamples += Int64(data.count / 2) }
            if audioMixer.pendingChunkCount > 150 { fail("音频编码持续落后，已停止并保留当前录制。") }
        } catch { fail("音频处理失败：\(error.localizedDescription)") }
    }

    func tick() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard accepting else { return }
        let snapshot = annotations.withLock { $0 }
        if timeline.pausedAt != nil {
            if let pixel = latestVideo, let snapshot, wantsAnnotationPreview(snapshot) { _ = composite(pixel, snapshot: snapshot) }
            return
        }
        if latestVideo == nil {
            if let timerStartedAt, clock() - timerStartedAt > 8 { fail("没有收到屏幕画面，请检查屏幕录制权限后重试。") }
            return
        }
        guard let pixel = latestVideo, timeline.origin != nil else { return }
        let now = clock(), active = timeline.elapsed(at: now)
        let maximumDuration: TimeInterval = options.format == .gif ? 60 : 7200
        if active >= maximumDuration { fail("已达到\(options.format == .gif ? "GIF 60 秒" : "录制 2 小时")上限，已保留当前录制。"); return }
        let targetIndex = Int((active * Double(options.fps.rawValue)).rounded(.down))
        if targetIndex - frameCount > options.fps.rawValue * 2 { fail("编码速度持续落后，请降低帧率或录制尺寸；当前部分已保留。"); return }
        do {
            while frameCount <= targetIndex {
                guard try appendVideo(pixel, annotations: snapshot) else { break }
                if options.format == .gif,
                   Self.estimatedGIFFinalizeBytes(frameCount: frameCount, pixelSize: pixelSize) >= gifFinalizeByteBudget {
                    fail("GIF 录制内存已达到上限，已停止并保留当前部分。"); return
                }
            }
            try flushAudio(through: max(0, Int64((active - 0.5) * 48_000)))
            if now - lastResourceCheckAt >= 1 {
                lastResourceCheckAt = now
                let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0
                let limit: UInt64 = options.format == .gif ? 512 * 1024 * 1024 : 4 * 1024 * 1024 * 1024
                if bytes >= limit || options.format == .gif && Self.residentBytes() > residentBaseline + 512 * 1024 * 1024 {
                    fail("录制资源已达到上限，已停止并保留当前部分。"); return
                }
            }
            publishProgress(now: now)
        } catch { fail(error.localizedDescription) }
    }
    private func appendVideo(_ pixel: CVPixelBuffer, annotations snapshot: RecordingAnnotationSnapshot?) throws -> Bool {
        if let gif {
            guard let image = imageContext.createCGImage(composite(pixel, snapshot: snapshot), from: CGRect(origin: .zero, size: pixelSize),
                                                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else {
                throw RecordingFailure("无法编码 GIF 帧。")
            }
            let delay = Self.gifDelay(frame: frameCount, fps: options.fps.rawValue)
            CGImageDestinationAddImage(gif, image, [kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay]] as CFDictionary)
        } else {
            guard let writer, writer.status == .writing else { throw RecordingFailure(writer?.error?.localizedDescription ?? "视频编码器已停止。") }
            guard videoInput?.isReadyForMoreMediaData == true else { return false }
            let input = try annotatedVideo(pixel, snapshot: snapshot)
            guard adaptor?.append(input, withPresentationTime: CMTime(value: Int64(frameCount), timescale: Int32(options.fps.rawValue))) == true else {
                throw RecordingFailure(writer.error?.localizedDescription ?? "无法写入视频帧。")
            }
        }
        frameCount += 1
        return true
    }

    private func annotatedVideo(_ pixel: CVPixelBuffer, snapshot: RecordingAnnotationSnapshot?) throws -> CVPixelBuffer {
        guard let snapshot, !snapshot.layers.isEmpty else {
            renderedAnnotations = nil
            return pixel
        }
        if let renderedAnnotations, renderedAnnotations.source === pixel, renderedAnnotations.revision == snapshot.revision {
            if wantsAnnotationPreview(snapshot) { _ = composite(pixel, snapshot: snapshot) }
            return renderedAnnotations.output
        }
        var output: CVPixelBuffer?
        guard let pool = adaptor?.pixelBufferPool,
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output) == kCVReturnSuccess, let output else {
            throw RecordingFailure("无法写入带标注的视频画面，已保留当前录制。")
        }
        let image = composite(pixel, snapshot: snapshot)
        // Only send a completed render to the writer. A rendering failure
        // must never fall back to the unannotated stream buffer.
        let destination = CIRenderDestination(pixelBuffer: output)
        destination.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        do {
            let task = try imageContext.startTask(toRender: image, to: destination)
            _ = try task.waitUntilCompleted()
        } catch {
            throw RecordingFailure("录制标注合成失败，已停止录制。")
        }
        renderedAnnotations = (pixel, snapshot.revision, output)
        return output
    }

    private func wantsAnnotationPreview(_ snapshot: RecordingAnnotationSnapshot) -> Bool {
        onAnnotationPreview != nil && clock() - lastAnnotationPreviewAt >= 1.0 / 15 && snapshot.layers.contains { $0.effect != nil }
    }

    private func composite(_ pixel: CVPixelBuffer, snapshot: RecordingAnnotationSnapshot?) -> CIImage {
        let frame = CIImage(cvPixelBuffer: pixel)
        guard let snapshot, !snapshot.layers.isEmpty else { return frame }
        guard wantsAnnotationPreview(snapshot) else { return snapshot.composite(over: frame) }
        lastAnnotationPreviewAt = clock()
        var effects: [Int: CGImage] = [:]
        let result = snapshot.composite(over: frame) { index, image, rect in
            effects[index] = self.imageContext.createCGImage(image, from: rect, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        }
        onAnnotationPreview?(RecordingAnnotationPreview(revision: snapshot.revision, effects: effects))
        return result
    }
    static func gifDelay(frame: Int, fps: Int) -> Double {
        let before = (Double(frame) * 100 / Double(fps)).rounded()
        let after = (Double(frame + 1) * 100 / Double(fps)).rounded()
        return max(1, after - before) / 100
    }
    func setPaused(_ paused: Bool) async {
        await perform { [self] in
            guard accepting else { return }
            if paused { tick(); timeline.pause(at: clock()) }
            else { timeline.resume(at: clock()) }
            publishProgress(now: clock(), force: true)
        }
    }
    func freeze() async {
        await perform { [self] in
            guard !frozen else { return }
            if accepting { tick() }
            accepting = false; frozen = true; timer?.cancel(); timer = nil
        }
    }
    func finish(warning externalWarning: String? = nil) async throws -> RecordingArtifact {
        await freeze()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                func cleanup() {
                    writer?.cancelWriting(); gif = nil; latestVideo = nil
                    try? FileManager.default.removeItem(at: directory)
                }
                guard frameCount > 0 else {
                    cleanup()
                    let message = externalWarning ?? warning ?? "没有收到可编码的屏幕画面，请检查权限后重试。"
                    continuation.resume(throwing: RecordingFailure(message)); return
                }
                let duration = Double(frameCount) / Double(options.fps.rawValue)
                let result = RecordingArtifact(url: url, format: options.format, pixelSize: pixelSize, fps: options.fps,
                    duration: duration, frameCount: frameCount, warning: externalWarning ?? warning,
                    systemAudioSamples: systemSamples, microphoneSamples: microphoneSamples)
                do {
                    if let gif {
                        guard CGImageDestinationFinalize(gif) else { throw RecordingFailure("GIF 文件封装失败。") }
                        self.gif = nil; latestVideo = nil
                        continuation.resume(returning: result)
                    } else if let writer, writer.status == .writing {
                        try flushAudio(through: Int64((duration * 48_000).rounded()), force: true)
                        videoInput?.markAsFinished(); audioInput?.markAsFinished()
                        writer.endSession(atSourceTime: CMTime(value: Int64(frameCount), timescale: Int32(options.fps.rawValue)))
                        writer.finishWriting { [self] in
                            queue.async { [self] in
                                if writer.status == .completed {
                                    latestVideo = nil
                                    continuation.resume(returning: result)
                                } else {
                                    let message = writer.error?.localizedDescription ?? "MP4 文件封装失败。"
                                    cleanup()
                                    continuation.resume(throwing: RecordingFailure(message))
                                }
                            }
                        }
                    } else { throw RecordingFailure(writer?.error?.localizedDescription ?? "录制编码器已停止。") }
                } catch {
                    cleanup()
                    continuation.resume(throwing: error)
                }
            }
        }
    }
    func cancel() async {
        await perform { [self] in
            accepting = false; frozen = true; timer?.cancel(); timer = nil
            writer?.cancelWriting(); gif = nil; latestVideo = nil
            try? FileManager.default.removeItem(at: directory)
        }
    }
    func perform<T>(_ action: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: action()) } }
    }
    private func fail(_ message: String) {
        guard accepting else { return }
        warning = message; accepting = false; timer?.cancel(); timer = nil
        onFailure?(message)
    }
    private func publishProgress(now: TimeInterval, force: Bool = false) {
        guard force || now - lastProgressAt >= 0.2 else { return }
        lastProgressAt = now
        onProgress?(RecordingProgress(duration: Double(frameCount) / Double(options.fps.rawValue),
            systemAudioActive: timeline.pausedAt == nil && now - systemLastAt < 1,
            microphoneActive: timeline.pausedAt == nil && now - microphoneLastAt < 1))
    }
    private func convertedAudio(_ sample: CMSampleBuffer, source: RecordingAudioSource) throws -> [Float] {
        guard let description = sample.formatDescription, sample.numSamples > 0, sample.numSamples < 96_000 else {
            throw RecordingFailure("音源返回的 PCM 格式无效。")
        }
        let inputFormat = AVAudioFormat(cmAudioFormatDescription: description)
        guard
              let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(sample.numSamples)) else {
            throw RecordingFailure("音源返回的 PCM 格式无效。")
        }
        input.frameLength = AVAudioFrameCount(sample.numSamples)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(sample.numSamples), into: input.mutableAudioBufferList) == noErr else {
            throw RecordingFailure("无法读取音源样本。")
        }
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)!
        let converter: AVAudioConverter
        if let cached = audioConverters[source], cached.inputFormat == inputFormat { converter = cached }
        else {
            guard let created = AVAudioConverter(from: inputFormat, to: target) else { throw RecordingFailure("无法转换音源格式。") }
            created.primeMethod = .none; audioConverters[source] = created; converter = created
        }
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * 48_000 / inputFormat.sampleRate) + 32)
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { throw RecordingFailure("无法分配音频缓冲。") }
        var supplied = false, conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true; state.pointee = .haveData; return input
        }
        guard status != .error, let channels = output.floatChannelData else { throw conversionError ?? RecordingFailure("音源转换失败。") }
        var result = [Float](repeating: 0, count: Int(output.frameLength) * 2)
        for frame in 0..<Int(output.frameLength) { result[frame * 2] = channels[0][frame]; result[frame * 2 + 1] = channels[1][frame] }
        return result
    }
    private func flushAudio(through frame: Int64, force: Bool = false) throws {
        guard let input = audioInput else { return }
        while audioMixer.nextFrame < frame {
            if !input.isReadyForMoreMediaData {
                if !force { return }
                // Final audio is small (normally half a second). Let the writer
                // drain without blocking the main thread or retaining video.
                var attempts = 0
                while !input.isReadyForMoreMediaData && writer?.status == .writing && attempts < 200 {
                    Thread.sleep(forTimeInterval: 0.005); attempts += 1
                }
                guard input.isReadyForMoreMediaData else { throw RecordingFailure("音频编码器未能完成写入。") }
            }
            let count = Int(min(1024, frame - audioMixer.nextFrame))
            let start = audioMixer.nextFrame, samples = audioMixer.take(frames: count)
            let buffer = try RecordingAudioMixer.sampleBuffer(interleaved: samples, at: start)
            guard input.append(buffer) else { throw RecordingFailure(writer?.error?.localizedDescription ?? "无法写入混合音轨。") }
        }
    }
    private static func residentBytes() -> UInt64 {
        var info = mach_task_basic_info(), count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? UInt64(info.resident_size) : 0
    }
}

/// Sample-aligned stereo float mixing. A half-second holdback joins independently
/// delivered screen/microphone samples into one AAC track, with silence for gaps.
struct RecordingAudioMixer {
    private var chunks: [Int64: [Float]] = [:]
    private(set) var nextFrame: Int64 = 0
    var pendingChunkCount: Int { chunks.count }
    mutating func append(interleaved samples: [Float], at start: Int64, gain: Float) {
        let frameCount = samples.count / 2
        var offset = max(0, Int(nextFrame - start))
        while offset < frameCount {
            let position = start + Int64(offset), chunkIndex = position / 1024
            let inside = Int(position % 1024), count = min(frameCount - offset, 1024 - inside)
            var chunk = chunks.removeValue(forKey: chunkIndex) ?? [Float](repeating: 0, count: 2048)
            for index in 0..<(count * 2) {
                let sample = samples[offset * 2 + index]
                chunk[inside * 2 + index] += (sample.isFinite ? sample : 0) * gain
            }
            chunks[chunkIndex] = chunk; offset += count
        }
    }
    mutating func take(frames: Int) -> [Float] {
        var output = [Float](repeating: 0, count: frames * 2), offset = 0
        while offset < frames {
            let index = nextFrame / 1024, inside = Int(nextFrame % 1024), count = min(frames - offset, 1024 - inside)
            if let chunk = chunks[index] {
                for sample in 0..<(count * 2) { output[offset * 2 + sample] = max(-1, min(1, chunk[inside * 2 + sample])) }
            }
            nextFrame += Int64(count); offset += count
            if nextFrame % 1024 == 0 { chunks[index] = nil }
        }
        return output
    }
    static func sampleBuffer(interleaved samples: [Float], at frame: Int64) throws -> CMSampleBuffer {
        guard !samples.isEmpty, samples.count % 2 == 0 else { throw RecordingFailure("混音样本数无效。") }
        var asbd = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8,
            mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var description: CMAudioFormatDescription?, block: CMBlockBuffer?, sample: CMSampleBuffer?
        guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description) == noErr,
              CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: samples.count * 4,
                blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: samples.count * 4,
                flags: 0, blockBufferOut: &block) == noErr, let block, let description else { throw RecordingFailure("无法创建混音缓冲。") }
        let copied = samples.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: $0.count) }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
            presentationTimeStamp: CMTime(value: frame, timescale: 48_000), decodeTimeStamp: .invalid)
        var sampleSize = 8
        guard copied == noErr, CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: description,
            sampleCount: samples.count / 2, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize, sampleBufferOut: &sample) == noErr, let sample else {
            throw RecordingFailure("无法创建混音样本。")
        }
        return sample
    }
}
