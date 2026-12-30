import AppKit
@preconcurrency import AVFoundation
@preconcurrency import CoreVideo
import CoreImage
import ImageIO

/// Real files are encoded from generated pixels/PCM only. No screen, microphone
/// or other application audio is captured by these checks.
@MainActor enum RecordingPipelineChecks {
    static func run(directory parentDirectory: URL) async throws -> [String: Any] {
        let directory = parentDirectory.appendingPathComponent("recording-fixtures-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var options = RecordingOptions()
        try require(try options.encodedPixelSize(for: CGSize(width: 33, height: 15)) == CGSize(width: 34, height: 16),
                    "Odd selection pixels were cropped instead of padded")
        let retinaSelection = CGSize(width: 5120, height: 2880)
        try require(try options.encodedPixelSize(for: retinaSelection) == retinaSelection,
                    "Default video resolution changed the selected pixel size")
        options.format = .gif
        try require(options.fps == .fps24 && (try options.encodedPixelSize(for: retinaSelection)) == CGSize(width: 1920, height: 1080),
                    "Switching to GIF did not choose its supported default resolution and frame rate")
        options.fps = .fps60
        do { _ = try options.encodedPixelSize(for: CGSize(width: 320, height: 200)); throw failure("60 FPS GIF was accepted") }
        catch { try require(error.localizedDescription.contains("30 FPS"), "60 FPS GIF did not explain the frame rate limit") }
        options.fps = .fps24
        options.maxLongEdge = nil
        do { _ = try options.encodedPixelSize(for: retinaSelection); throw failure("Oversized original GIF was accepted") }
        catch { try require(error.localizedDescription.contains("1920"), "Oversized GIF did not explain the size limit") }
        options.format = .mp4
        try require(options.fps == .fps60 && (try options.encodedPixelSize(for: retinaSelection)) == retinaSelection,
                    "Switching back to MP4 lost the original recording resolution or frame rate")
        options.maxLongEdge = 1920
        try require(try options.encodedPixelSize(for: retinaSelection) == CGSize(width: 1920, height: 1080),
                    "Configured maximum edge did not keep the selected aspect ratio")
        options.format = .gif
        options.systemAudio = true
        do { _ = try options.encodedPixelSize(for: CGSize(width: 320, height: 200)); throw failure("GIF accepted an audio source") }
        catch { try require(error.localizedDescription.contains("GIF"), "GIF audio validation did not explain the problem") }
        options = RecordingOptions()
        do { _ = try options.encodedPixelSize(for: CGSize(width: CGFloat.nan, height: 200)); throw failure("Invalid selection dimensions were accepted") }
        catch { try require(error.localizedDescription.contains("范围"), "Invalid region error is missing") }

        var timeline = RecordingTimeline()
        timeline.begin(at: 10); timeline.pause(at: 10.5)
        try require(timeline.elapsed(at: 13) == 0.5, "Pause still accumulated media time")
        timeline.resume(at: 13.5); timeline.resume(at: 14)
        try require(abs(timeline.elapsed(at: 14) - 1) < 0.001, "Resume left a gap or subtracted a pause twice")
        var earlyPause = RecordingTimeline(); earlyPause.pause(at: 1); earlyPause.resume(at: 4); earlyPause.begin(at: 5)
        try require(earlyPause.elapsed(at: 6) == 1, "Pausing before the first video frame delayed the media timeline")

        var mixer = RecordingAudioMixer()
        mixer.append(interleaved: [0.8, 0.2, 0.8, 0.2], at: 0, gain: 0.5)
        mixer.append(interleaved: [0.4, 0.6, 0.4, 0.6], at: 0, gain: 0.5)
        let mixed = mixer.take(frames: 2)
        try require(abs(mixed[0] - 0.6) < 0.001 && abs(mixed[1] - 0.4) < 0.001,
                    "Two enabled sources did not contribute to the same stereo samples")
        mixer.append(interleaved: [1, 1], at: 0, gain: 1)
        try require(mixer.take(frames: 1) == [0, 0], "A late audio buffer replayed old content")

        var encoded: [[String: Any]] = []
        for format in RecordingFormat.allCases {
            for fps in RecordingFrameRate.supported(for: format) {
                var settings = RecordingOptions(); settings.format = format; settings.fps = fps
                let artifact = try await encodeFixture(options: settings, root: directory, pause: true)
                let name = "fixture-\(format.rawValue)-\(fps.rawValue).\(format.fileExtension)"
                let output = directory.appendingPathComponent(name)
                try FileManager.default.copyItem(at: artifact.url, to: output)
                let validation = try await validate(url: output, format: format, fps: fps, frameCount: fps.rawValue)
                encoded.append(validation)
                try artifact.removeTemporaryFiles()
            }
        }
        var audioChecks: [[String: Any]] = []
        for (system, microphone, label) in [(true, false, "system"), (false, true, "microphone"), (true, true, "mixed")] {
            var settings = RecordingOptions(); settings.systemAudio = system; settings.microphone = microphone
            let artifact = try await encodeFixture(options: settings, root: directory, pause: true)
            let output = directory.appendingPathComponent("fixture-audio-\(label).mp4")
            try FileManager.default.copyItem(at: artifact.url, to: output)
            let asset = AVURLAsset(url: output)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            try require(tracks.count == 1, "Requested audio was not delivered as one mixed playable track")
            let samples = try decodedAudio(asset: asset, track: tracks[0])
            let systemLevel = toneAmplitude(samples, frequency: 440), microphoneLevel = toneAmplitude(samples, frequency: 880)
            try require(system ? systemLevel > 0.035 : systemLevel < 0.02, "System source tone was missing or appeared while disabled")
            try require(microphone ? microphoneLevel > 0.035 : microphoneLevel < 0.02, "Microphone tone was missing or appeared while disabled")
            audioChecks.append(["sources": label, "audioTracks": tracks.count, "systemTone": systemLevel,
                                "microphoneTone": microphoneLevel, "duration": artifact.duration])
            try artifact.removeTemporaryFiles()
        }

        let empty = try RecordingEncoder(options: RecordingOptions(), pixelSize: CGSize(width: 160, height: 120))
        do { _ = try await empty.finish(); throw failure("Zero-frame encoding was reported as successful") }
        catch { try require(error.localizedDescription.contains("没有收到"), "Zero-frame error is not actionable") }
        let interrupted = try RecordingEncoder(options: RecordingOptions(), pixelSize: CGSize(width: 160, height: 120))
        let pending = RecordingFixtureBuffers(pixel: try fixturePixel(index: 0), system: nil, microphone: nil)
        await interrupted.perform { interrupted.receiveVideo(pending.pixel, sourceTime: 0) }
        let maskFailure = "录制标注合成失败"
        interrupted.stopForAnnotationFailure(maskFailure)
        do { _ = try await interrupted.finish(); throw failure("Finalization encoded an unmasked pending frame") }
        catch { try require(error.localizedDescription == maskFailure, "The first-frame mask error was lost") }
        let canceled = try RecordingEncoder(options: RecordingOptions(), pixelSize: CGSize(width: 160, height: 120))
        let canceledURL = canceled.directory
        await canceled.cancel()
        try require(!FileManager.default.fileExists(atPath: canceledURL.path), "Cancel left its own temporary recording behind")
        let blockedRoot = directory.appendingPathComponent("not-a-directory")
        try Data("fixture".utf8).write(to: blockedRoot)
        var creationFailed = false
        do { _ = try RecordingEncoder(options: RecordingOptions(), pixelSize: CGSize(width: 160, height: 120), temporaryRoot: blockedRoot) }
        catch { creationFailed = true }
        try require(creationFailed && (try String(contentsOf: blockedRoot, encoding: .utf8)) == "fixture", "Write failure overwrote an unrelated file")

        // Verify GIF finalize memory budget stops recording early and preserves recorded frames.
        var gifBudgetOptions = RecordingOptions(); gifBudgetOptions.format = .gif
        let budgetClock = RecordingFixtureClock()
        let perFrame = RecordingEncoder.estimatedGIFFinalizeBytes(frameCount: 1, pixelSize: CGSize(width: 160, height: 120))
        let budgeted = try RecordingEncoder(options: gifBudgetOptions, pixelSize: CGSize(width: 160, height: 120),
                                            gifFinalizeByteBudget: perFrame * 3, clock: { budgetClock.now })
        let budgetPixel = RecordingFixtureBuffers(pixel: try fixturePixel(index: 0), system: nil, microphone: nil)
        for index in 0..<6 {
            budgetClock.now = Double(index) / Double(gifBudgetOptions.fps.rawValue)
            await budgeted.perform {
                budgeted.receiveVideo(budgetPixel.pixel, sourceTime: budgetClock.now)
                budgeted.tick()
            }
        }
        let budgetedArtifact = try await budgeted.finish()
        try require(budgetedArtifact.frameCount == 3 && budgetedArtifact.warning?.contains("内存") == true,
                    "GIF finalize memory budget did not stop early with a preserved artifact: \(budgetedArtifact.frameCount)")
        try budgetedArtifact.removeTemporaryFiles()

        // Verify a finalize failure after frames were appended still cleans up its temp directory.
        let failingGIF = try RecordingEncoder(options: gifBudgetOptions, pixelSize: CGSize(width: 160, height: 120))
        let failingDir = failingGIF.directory
        await failingGIF.perform {
            failingGIF.receiveVideo(budgetPixel.pixel, sourceTime: 0)
            failingGIF.tick()
        }
        try FileManager.default.removeItem(at: failingDir)
        var finalizeFailed = false
        do { _ = try await failingGIF.finish() }
        catch { finalizeFailed = true }
        try require(finalizeFailed && !FileManager.default.fileExists(atPath: failingDir.path),
                    "Failed finalize did not report failure or left temporary files behind")

        try await checkAnnotationTimeline(directory: directory)
        return ["fixtureDirectory": directory.path, "encodedFiles": encoded, "audioSourcesAndMix": audioChecks, "pauseTimeline": "passed: 3-second fixture pause omitted",
                "oddPixelPaddingAndConfiguredScaling": "passed", "emptyOutputAndCancel": "passed", "writeFailure": "passed",
                "annotationTimeline": "passed: clearing the canvas affects only subsequent MP4 and GIF frames",
                "recordingMaskFromFirstFrame": "passed: inherited mask survives clearing, explicit removal still works",
                "recordingMaskFailure": "passed: pending raw frame discarded on annotation failure",
                "recordingClipboard": "passed: local file URLs remain valid after the original recording is removed",
                "audioMixSampleAlignment": "passed", "source": "generated pixels and PCM; no desktop, microphone, audio playback or permissions"]
    }

    private static func checkAnnotationTimeline(directory: URL) async throws {
        let size = CGSize(width: 160, height: 120)
        let base = CIImage(cvPixelBuffer: try fixturePixel(index: 0))
        let retina = base.transformed(by: CGAffineTransform(scaleX: 2, y: 2))
        guard let largeImage = CIContext().createCGImage(retina, from: retina.extent) else { throw failure("Cannot create scaled fixture") }
        let document = ImageDocument(image: largeImage)
        document.append(ImageMark(tool: .mosaic, points: [CGPoint(x: -8, y: 12), CGPoint(x: 80, y: 52)],
                                  color: .black, width: 10, obscureStyle: .solid))
        let canvas = RecordingAnnotationCanvas(document: document)
        let initial = try canvas.configure(outputSize: size)
        try require(initial.layers.count == 1 && initial.layers.first?.rect == CGRect(x: 0, y: 6, width: 40, height: 20),
                    "An inherited mask did not scale and clip to the recording")
        var snapshot: RecordingAnnotationSnapshot?
        canvas.onAnnotations = { snapshot = $0 }
        document.append(ImageMark(tool: .rectangle, points: [CGPoint(x: 196, y: 28), CGPoint(x: 288, y: 96)], color: .systemGreen, width: 16))
        guard let drawing = snapshot, drawing.layers.count == 2 else { throw failure("Missing recorded drawing") }
        canvas.clearAnnotations()
        guard let cleared = snapshot, cleared.layers.count == 1, let mask = document.marks.first,
              mask.tool == .mosaic else { throw failure("Clear failed to retain the recording mask") }
        document.remove(id: mask.id)
        guard let empty = snapshot, empty.layers.isEmpty else { throw failure("Cannot remove retained mask") }
        for format in RecordingFormat.allCases {
            var options = RecordingOptions()
            options.format = format; options.fps = .fps24
            let artifact = try await encodeFixture(options: options, root: directory, pause: false, initialAnnotations: initial, annotationChanges: [
                6: drawing, 15: cleared, 18: empty
            ])
            let points = [0, 3, 12, 16, 21]
            var marked: [Bool] = []
            var flipped: [Bool] = []
            for frame in points {
                let image: CGImage
                if format == .gif {
                    guard let source = CGImageSourceCreateWithURL(artifact.url as CFURL, nil),
                          let decoded = CGImageSourceCreateImageAtIndex(source, frame, nil) else { throw failure("Cannot read marked GIF frame") }
                    image = decoded
                } else {
                    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: artifact.url))
                    generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .zero
                    image = try await generator.image(at: CMTime(value: Int64(frame), timescale: 24)).image
                }
                marked.append(try isGreen(image, x: 127, y: 14))
                flipped.append(try isGreen(image, x: 127, y: 105))
                let maskPixel = try samplePixel(image, x: 22, y: 15)
                let covered = maskPixel.prefix(3).allSatisfy { $0 < 24 }
                try require(covered == (frame < 18), "\(format.title) inherited mask incorrect at frame \(frame)")
            }
            try require(marked == [false, false, true, false, false] && flipped.allSatisfy { !$0 }, "\(format.title) marks did not follow the output timeline or were flipped")
            try checkClipboard(artifact)
        }
    }

    private static func checkClipboard(_ artifact: RecordingArtifact) throws {
        let manager = FileManager.default
        let pasteboard = NSPasteboard.withUniqueName()
        let stageRoot = manager.temporaryDirectory.appendingPathComponent("inktray-clipboard-check-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: stageRoot, withIntermediateDirectories: true)
        let expected = try Data(contentsOf: artifact.url)
        let first = try RecordingClipboard.stage(artifact.url, named: "录制-1.\(artifact.format.fileExtension)", in: stageRoot)
        let second = try RecordingClipboard.stage(artifact.url, named: "录制-2.\(artifact.format.fileExtension)", in: stageRoot)
        let expired = try RecordingClipboard.stage(artifact.url, named: "录制-旧.\(artifact.format.fileExtension)", in: stageRoot)
        let unrelated = stageRoot.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: unrelated)
        defer {
            pasteboard.releaseGlobally()
            try? manager.removeItem(at: stageRoot)
        }
        try RecordingClipboard.publish(first, to: pasteboard)
        try RecordingClipboard.publish(second, to: pasteboard)
        guard let file = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])?.first as? URL,
              file.resolvingSymlinksInPath().standardizedFileURL == second.resolvingSymlinksInPath().standardizedFileURL else {
            throw failure("Recording did not copy as a file URL")
        }
        try artifact.removeTemporaryFiles()
        let now = Date()
        let expiredDate = now.addingTimeInterval(-RecordingClipboard.retentionInterval - 60)
        try manager.setAttributes([.modificationDate: expiredDate], ofItemAtPath: expired.deletingLastPathComponent().path)
        try manager.setAttributes([.modificationDate: expiredDate], ofItemAtPath: second.deletingLastPathComponent().path)
        RecordingClipboard.pruneExpiredStages(in: stageRoot, keeping: second.deletingLastPathComponent(), now: now)
        try require(try Data(contentsOf: first) == expected, "Subsequent copy or prune invalidated an earlier clipboard recording within retention")
        try require(try Data(contentsOf: second) == expected, "Prune removed the protected latest clipboard recording")
        try require(!manager.fileExists(atPath: expired.deletingLastPathComponent().path), "Expired clipboard recording stage was not pruned")
        try require(manager.fileExists(atPath: unrelated.path), "Prune touched an unrelated file")
    }

    private static func samplePixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        var rgba = [UInt8](repeating: 0, count: 4)
        guard let sample = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
              let context = CGContext(data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw failure("Cannot read annotation test pixel")
        }
        context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return rgba
    }

    private static func isGreen(_ image: CGImage, x: Int, y: Int) throws -> Bool {
        let rgba = try samplePixel(image, x: x, y: y)
        return Int(rgba[1]) > Int(rgba[2]) + 45 && Int(rgba[1]) > Int(rgba[0]) + 45
    }

    private static func encodeFixture(options: RecordingOptions, root: URL, pause: Bool,
                                      initialAnnotations: RecordingAnnotationSnapshot? = nil,
                                      annotationChanges: [Int: RecordingAnnotationSnapshot] = [:]) async throws -> RecordingArtifact {
        let clock = RecordingFixtureClock()
        let encoder = try RecordingEncoder(options: options, pixelSize: CGSize(width: 160, height: 120),
                                           initialAnnotations: initialAnnotations, clock: { clock.now })
        let fps = options.fps.rawValue, half = fps / 2
        for index in 0..<fps {
            if let snapshot = annotationChanges[index] { encoder.setAnnotations(snapshot) }
            if pause && index == half {
                clock.now = (Double(index) - 0.5) / Double(fps)
                await encoder.setPaused(true)
                clock.now += 3
                await encoder.perform { encoder.tick() }
                await encoder.setPaused(false)
            }
            let pauseOffset = pause && index >= half ? 3.0 : 0
            clock.now = Double(index) / Double(fps) + pauseOffset
            let pixel = try fixturePixel(index: index)
            let sourceTime = clock.now
            let frames = 48_000 / fps, firstAudioFrame = Int64(index * frames)
            let system = options.systemAudio ? try toneBuffer(frames: frames, firstFrame: firstAudioFrame, frequency: 440, sourceTime: sourceTime) : nil
            let microphone = options.microphone ? try toneBuffer(frames: frames, firstFrame: firstAudioFrame, frequency: 880, sourceTime: sourceTime) : nil
            let buffers = RecordingFixtureBuffers(pixel: pixel, system: system, microphone: microphone)
            await encoder.perform {
                encoder.receiveVideo(buffers.pixel, sourceTime: sourceTime)
                if let system = buffers.system { encoder.receiveAudio(system, source: .system) }
                if let microphone = buffers.microphone { encoder.receiveAudio(microphone, source: .microphone) }
                encoder.tick()
            }
            // Allow the real hardware/software encoder to drain between fixtures.
            try await Task.sleep(for: .milliseconds(5))
        }
        clock.now = (Double(fps) - 0.2) / Double(fps) + (pause ? 3 : 0)
        for _ in 0..<200 {
            let count = await encoder.perform { encoder.tick(); return encoder.encodedFrameCount }
            if count == fps { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let artifact = try await encoder.finish()
        try require(artifact.frameCount == fps && abs(artifact.duration - 1) < 0.001 && artifact.warning == nil,
                    "Fixture frames, pause timing or encoder completion are wrong: \(artifact.frameCount), \(artifact.warning ?? "")")
        return artifact
    }

    private static func validate(url: URL, format: RecordingFormat, fps: RecordingFrameRate, frameCount: Int) async throws -> [String: Any] {
        if format == .gif {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw failure("Generated GIF could not be read") }
            let count = CGImageSourceGetCount(source)
            var duration = 0.0
            for index in 0..<count {
                let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
                let gif = properties?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
                let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime as String] ?? gif?[kCGImagePropertyGIFDelayTime as String]) as? Double ?? 0
                try require(delay >= 0.02 && abs(delay * 100 - (delay * 100).rounded()) < 0.001, "GIF frame delay was below 20ms or not represented in centiseconds")
                duration += delay
            }
            try require(count == frameCount && abs(duration - 1) <= 0.011, "GIF FPS quantization changed its total duration")
            return ["file": url.path, "format": format.rawValue, "fps": fps.rawValue, "frames": count, "duration": duration, "gifDelayQuantum": "10ms"]
        }
        let asset = AVURLAsset(url: url), tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else { throw failure("Generated MP4 has no video track") }
        let size = try await track.load(.naturalSize), nominal = try await track.load(.nominalFrameRate)
        let duration = try await asset.load(.duration).seconds
        try require(size == CGSize(width: 160, height: 120) && abs(Double(nominal) - Double(fps.rawValue)) < 0.1,
                    "MP4 dimensions or encoded frame rate differ from the selected options")
        try require(abs(duration - 1) < 0.08, "MP4 retained the pause or lost video duration")
        let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output); try require(reader.startReading(), "Generated MP4 could not be decoded")
        var count = 0
        while let sample = output.copyNextSampleBuffer() { count += sample.numSamples }
        try require(reader.status == .completed && count == frameCount, "MP4 frame count does not match its media timeline")
        let audio = try await asset.loadTracks(withMediaType: .audio)
        try require(audio.isEmpty, "Silent recording unexpectedly contains an audio track")
        return ["file": url.path, "format": format.rawValue, "fps": nominal, "frames": count, "duration": duration, "width": size.width, "height": size.height]
    }
    private static func fixturePixel(index: Int) throws -> CVPixelBuffer {
        var pixel: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, 160, 120, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true,
             kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixel) == kCVReturnSuccess, let pixel else { throw failure("Cannot create video fixture") }
        CVPixelBufferLockBaseAddress(pixel, [])
        defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixel), width: 160, height: 120, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixel), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { throw failure("Cannot paint video fixture") }
        context.setFillColor(CGColor(red: 0.1, green: 0.2, blue: 0.6, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
        context.setFillColor(CGColor(red: 1, green: 0.3, blue: 0.1, alpha: 1)); context.fill(CGRect(x: index % 100, y: 30, width: 35, height: 40))
        return pixel
    }
    private static func toneBuffer(frames: Int, firstFrame: Int64, frequency: Double, sourceTime: Double) throws -> CMSampleBuffer {
        var samples = [Float](repeating: 0, count: frames * 2)
        for index in 0..<frames {
            let value = Float(sin(Double(firstFrame + Int64(index)) * 2 * .pi * frequency / 48_000) * 0.3)
            samples[index * 2] = value; samples[index * 2 + 1] = value
        }
        return try RecordingAudioMixer.sampleBuffer(interleaved: samples, at: Int64((sourceTime * 48_000).rounded()))
    }
    private static func decodedAudio(asset: AVAsset, track: AVAssetTrack) throws -> [Float] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: true,
            AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2])
        reader.add(output); try require(reader.startReading(), "Cannot decode generated mixed audio")
        var result: [Float] = []
        while let sample = output.copyNextSampleBuffer(), result.count < 96_000 {
            guard let description = sample.formatDescription,
                  let buffer = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(cmAudioFormatDescription: description), frameCapacity: AVAudioFrameCount(sample.numSamples)) else { throw failure("Missing decoded PCM") }
            buffer.frameLength = AVAudioFrameCount(sample.numSamples)
            try require(CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(sample.numSamples), into: buffer.mutableAudioBufferList) == noErr,
                        "Cannot read decoded PCM")
            guard let channel = buffer.floatChannelData?[0] else { throw failure("Decoded audio is not float PCM") }
            result.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
        try require(!result.isEmpty && reader.status == .completed, "Generated audio is empty or truncated")
        return result
    }
    private static func toneAmplitude(_ samples: [Float], frequency: Double) -> Double {
        var sine = 0.0, cosine = 0.0
        for (index, value) in samples.enumerated() {
            let phase = Double(index) * 2 * .pi * frequency / 48_000
            sine += Double(value) * sin(phase); cosine += Double(value) * cos(phase)
        }
        return hypot(sine, cosine) * 2 / Double(max(1, samples.count))
    }
    private static func require(_ value: Bool, _ message: String) throws { if !value { throw failure(message) } }
    private static func failure(_ message: String) -> NSError { NSError(domain: "self-check.recording-pipeline", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}

/// Fixtures finish writing these buffers before queue handoff, then retain only
/// immutable references while the encoder reads them on its serialized queue.
private final class RecordingFixtureBuffers: @unchecked Sendable {
    let pixel: CVPixelBuffer
    let system: CMSampleBuffer?
    let microphone: CMSampleBuffer?
    init(pixel: CVPixelBuffer, system: CMSampleBuffer?, microphone: CMSampleBuffer?) {
        self.pixel = pixel; self.system = system; self.microphone = microphone
    }
}

private final class RecordingFixtureClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval = 0
    var now: TimeInterval {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
