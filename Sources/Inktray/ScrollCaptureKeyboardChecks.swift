import AppKit

/// Exercises the production key router with in-memory NSEvents and generated
/// pixels. No window is shown, no event is posted, and no desktop is captured.
@MainActor enum ScrollCaptureKeyboardChecks {
    static func run() async throws -> [String: Any] {
        let page = try image(width: 160, height: 420)
        var scenarios: [[String: String]] = []
        for paused in [false, true] {
            for overlay in [ScrollCaptureSession.Overlay.autoScrollPermission] {
                let fixture = try await Fixture(page: page, paused: paused)
                defer { fixture.close() }
                let before = try retainedPixels(fixture.session)
                let phase = fixture.session.phase
                fixture.session.setOverlay(overlay, isPresented: true)
                fixture.session.registerPopoverWindow(fixture.popover, for: overlay)
                try checkOverlayShortcutIsolation(fixture, overlay: overlay)

                let first = try escape(.keyDown, window: fixture.popover)
                try require(fixture.session.handleControlKeyEvent(first, controlsWindow: fixture.controls) == nil,
                            "The popover's first Esc was not consumed")
                try require(fixture.session.presentedOverlay == nil && fixture.session.phase == phase &&
                            fixture.cancelled == 0 && fixture.finished == 0,
                            "Closing a \(overlay) popover changed the active capture lifecycle")
                try unchanged(fixture.session, before: before,
                              message: "Closing \(overlay) discarded captured pixels")

                // AppKit/SwiftUI may dispatch the same key again after removing
                // the popover. A held key can also repeat in the main panel.
                _ = fixture.session.handleControlKeyEvent(first, controlsWindow: fixture.controls)
                let redispatched = try key(.keyDown, window: fixture.controls, characters: "\u{1b}", keyCode: 53,
                                           timestamp: first.timestamp)
                _ = fixture.session.handleControlKeyEvent(redispatched, controlsWindow: fixture.controls)
                let repeatKey = try escape(.keyDown, window: fixture.controls, repeated: true)
                _ = fixture.session.handleControlKeyEvent(repeatKey, controlsWindow: fixture.controls)
                try require(fixture.session.phase == phase && fixture.cancelled == 0,
                            "The same physical Esc escaped twice after closing a popover")
                try unchanged(fixture.session, before: before,
                              message: "A repeated Esc discarded captured pixels")

                // A nonactivating panel can lose keyUp to the source app. Both
                // the normal release and that missing-release path must allow
                // a later, independent non-repeat press to cancel once.
                if !paused {
                    _ = fixture.session.handleControlKeyEvent(try escape(.keyUp, window: fixture.controls),
                                                             controlsWindow: fixture.controls)
                }
                try require(fixture.session.handleControlKeyEvent(try escape(.keyDown, window: fixture.controls),
                                                                 controlsWindow: fixture.controls) == nil,
                            "The next independent Esc was not handled")
                try require(fixture.session.phase == .cancelled && fixture.cancelled == 1 && fixture.finished == 0,
                            "The second independent Esc did not cancel exactly once")
                _ = fixture.session.handleControlKeyEvent(repeatKey, controlsWindow: fixture.controls)
                try require(fixture.cancelled == 1, "A cancelled session delivered another cancellation")
                scenarios.append(["state": paused ? "paused" : "capturing", "overlay": String(describing: overlay),
                                  "result": "passed"])
            }
        }

        // Keeping a thumbnail is insufficient: the original stitched pixels
        // must still be exportable after dismissing the permission popover.
        let export = try await Fixture(page: page, paused: true)
        defer { export.close() }
        export.session.setOverlay(.autoScrollPermission, isPresented: true)
        export.session.registerPopoverWindow(export.popover, for: .autoScrollPermission)
        _ = export.session.handleControlKeyEvent(try escape(.keyDown, window: export.popover), controlsWindow: export.controls)
        export.session.requestFinish()
        try await wait("export after dismissing the permission popover") { export.session.phase == .finished && export.result != nil }
        let expected = page.cropping(to: CGRect(x: 0, y: 0, width: 160, height: 280))!
        try require(export.cancelled == 0 && export.finished == 1 && export.result?.width == expected.width &&
                    export.result?.height == expected.height && pixels(export.result!) == pixels(expected),
                    "Dismissed permission popover damaged the completed stitched output")

        for overlay in [ScrollCaptureSession.Overlay.axis] {
            let confirmation = try await Fixture(page: page, paused: true)
            defer { confirmation.close() }
            let before = try retainedPixels(confirmation.session)
            confirmation.session.setOverlay(overlay, isPresented: true)
            try checkOverlayShortcutIsolation(confirmation, overlay: overlay)
            _ = confirmation.session.handleControlKeyEvent(try escape(.keyDown, window: confirmation.controls),
                                                          controlsWindow: confirmation.controls)
            try require(confirmation.session.presentedOverlay == nil && confirmation.session.phase == .paused &&
                        confirmation.cancelled == 0,
                        "Esc cancelled the capture instead of dismissing a \(overlay) confirmation")
            try unchanged(confirmation.session, before: before, message: "Confirmation Esc lost captured pixels")
        }

        let isolated = try await Fixture(page: page, paused: true)
        defer { isolated.close() }
        isolated.session.setOverlay(.autoScrollPermission, isPresented: true)
        isolated.session.registerPopoverWindow(isolated.popover, for: .autoScrollPermission)
        let foreign = hiddenWindow()
        defer { foreign.close() }
        let foreignEscape = try escape(.keyDown, window: foreign)
        let foreignResult = isolated.session.handleControlKeyEvent(foreignEscape, controlsWindow: isolated.controls)
        try require(foreignResult === foreignEscape && isolated.session.presentedOverlay == .autoScrollPermission &&
                    isolated.session.phase == .paused && isolated.cancelled == 0,
                    "An unrelated window's Esc was consumed by the capture session")

        // A normal key from the popover must never trigger the main toolbar's
        // single-letter actions (L would otherwise resume this paused session).
        let letter = try key(.keyDown, window: isolated.popover, characters: "l", keyCode: 37)
        let letterResult = isolated.session.handleControlKeyEvent(letter, controlsWindow: isolated.controls)
        try require(letterResult === letter && isolated.session.phase == .paused && isolated.cancelled == 0,
                    "A popover key leaked into the toolbar's capture shortcuts")

        // Pressing 'a' in controls toggles auto-scroll (and opens permission overlay when missing permission).
        isolated.session.setOverlay(.autoScrollPermission, isPresented: false)
        for (letter, code) in [("j", UInt16(38)), ("k", UInt16(40)), ("e", UInt16(14))] {
            let event = try key(.keyDown, window: isolated.controls, characters: letter, keyCode: code)
            try require(isolated.session.handleControlKeyEvent(event, controlsWindow: isolated.controls) === event &&
                        isolated.session.phase == .paused && !isolated.session.isBusy, "A removed toolbar action still consumed a key")
        }
        let autoKey = try key(.keyDown, window: isolated.controls, characters: "a", keyCode: 0)
        let autoKeyResult = isolated.session.handleControlKeyEvent(autoKey, controlsWindow: isolated.controls)
        try require(autoKeyResult == nil && isolated.session.autoScrollPermissionRequired &&
                    isolated.session.presentedOverlay == .autoScrollPermission,
                    "Pressing A in controls did not invoke auto-scroll permission handling")
        isolated.session.toggleAutoScroll()
        try require(isolated.session.presentedOverlay == nil && !isolated.session.autoScrolling &&
                    isolated.session.phase == .paused,
                    "Clicking the permission anchor again did not dismiss it without starting capture")
        isolated.session.toggleAutoScroll()
        try require(isolated.session.presentedOverlay == .autoScrollPermission,
                    "The permission anchor could not reopen the dismissed popover")
        _ = isolated.session.handleControlKeyEvent(try escape(.keyDown, window: isolated.controls), controlsWindow: isolated.controls)
        try require(isolated.session.presentedOverlay == nil && isolated.cancelled == 0,
                    "Esc after A-key permission popover cancelled instead of dismissing")
        isolated.session.setOverlay(.autoScrollPermission, isPresented: true)
        isolated.session.registerPopoverWindow(isolated.popover, for: .autoScrollPermission)

        let marked = MarkedTextView(frame: CGRect(x: 0, y: 0, width: 80, height: 24))
        isolated.popover.contentView = marked
        try require(isolated.popover.makeFirstResponder(marked), "Cannot install generated IME responder")
        let compositionEscape = try escape(.keyDown, window: isolated.popover)
        let compositionResult = isolated.session.handleControlKeyEvent(compositionEscape, controlsWindow: isolated.controls)
        try require(compositionResult === compositionEscape && isolated.session.presentedOverlay == .autoScrollPermission &&
                    isolated.session.phase == .paused && isolated.cancelled == 0,
                    "Esc cancelled a capture or popover while an IME composition owned the key")
        marked.compositionActive = false
        _ = isolated.session.handleControlKeyEvent(try escape(.keyDown, window: isolated.popover),
                                                  controlsWindow: isolated.controls)
        try require(isolated.session.presentedOverlay == nil && isolated.session.phase == .paused &&
                    isolated.cancelled == 0, "Esc did not dismiss the popover after composition ended")

        // Dismissal callbacks for an old popover must not close a newly opened
        // one. This is a lifecycle issue rather than an event-timing delay.
        isolated.session.setOverlay(.autoScrollPermission, isPresented: true)
        isolated.session.setOverlay(.axis, isPresented: false)
        try require(isolated.session.presentedOverlay == .autoScrollPermission,
                    "An old axis binding dismissed the replacement permission popover")

        return ["popoverEscapeScenarios": scenarios,
                "sameKeyAndHoldDoNotCancel": "passed", "nextIndependentEscCancelsOnce": "passed",
                "lostKeyUpDoesNotDisableNextEscape": "passed",
                "dismissedPopoverPreservesExportPixels": "passed", "confirmationEscPriority": "passed",
                "foreignWindowPassThrough": "passed", "popoverKeysDoNotTriggerToolbarShortcuts": "passed",
                "overlayBlocksToolbarShortcuts": "passed", "permissionAnchorTogglesPopover": "passed",
                "imeCompositionOwnsEscape": "passed", "staleDismissalDoesNotCloseReplacement": "passed",
                "source": "generated pixels, hidden owned windows and in-memory NSEvents only; no shown UI, sendEvent, posted input, desktop capture or permission requests"]
    }

    private static func checkOverlayShortcutIsolation(_ fixture: Fixture, overlay: ScrollCaptureSession.Overlay) throws {
        let phase = fixture.session.phase
        // The toolbar may still receive keys while a child window or a confirmation is on screen.
        for event in [
            try key(.keyDown, window: fixture.controls, characters: "l", keyCode: 37),
            try key(.keyDown, window: fixture.controls, characters: "a", keyCode: 0),
            try key(.keyDown, window: fixture.controls, characters: "c", keyCode: 8, modifiers: .command)
        ] {
            let result = fixture.session.handleControlKeyEvent(event, controlsWindow: fixture.controls)
            try require(result === event && fixture.session.presentedOverlay == overlay && fixture.session.phase == phase,
                        "A toolbar shortcut bypassed the \(overlay) overlay")
        }
    }

    @MainActor private final class Fixture {
        let session: ScrollCaptureSession
        let controls = ScrollCaptureKeyboardChecks.hiddenWindow()
        let popover = ScrollCaptureKeyboardChecks.hiddenWindow()
        var cancelled = 0, finished = 0
        var result: CGImage?
        private let feed: Feed

        init(page: CGImage, paused: Bool) async throws {
            guard let screen = NSScreen.main ?? NSScreen.screens.first else { throw ScrollCaptureKeyboardChecks.failure("Missing display geometry") }
            let scale = screen.backingScaleFactor
            let region = CaptureMediaRegion(displayID: ScreenCaptureService.screenID(screen), screenFrame: screen.frame,
                rect: CGRect(x: screen.frame.midX - 80 / scale, y: screen.frame.midY - 100 / scale,
                             width: 160 / scale, height: 200 / scale), scale: scale)
            let first = page.cropping(to: CGRect(x: 0, y: 0, width: 160, height: 200))!
            let feed = Feed(first)
            self.feed = feed
            let environment = ScrollCaptureAutoScroller.Environment(pointer: { .zero }, permission: { false },
                isOverControls: { _ in false }, targetAtPoint: { _ in nil }, post: { _ in false }, uptime: { 0 })
            session = ScrollCaptureSession(region: region, initialImage: first, autoScrollEnvironment: environment) { feed.image }
            session.setAutomatic(false)
            session.onCancel = { [weak self] in self?.cancelled += 1 }
            session.onFinish = { [weak self] image in
                self?.finished += 1; self?.result = image
            }
            session.start()
            try await ScrollCaptureKeyboardChecks.wait("keyboard fixture first viewport") { self.session.phase == .capturing && !self.session.isBusy }
            feed.image = page.cropping(to: CGRect(x: 0, y: 80, width: 160, height: 200))!
            session.captureNext()
            try await ScrollCaptureKeyboardChecks.wait("keyboard fixture appended viewport") { !self.session.isBusy && self.session.snapshot?.height == 280 }
            try ScrollCaptureKeyboardChecks.require(session.snapshot?.segmentCount == 2 && session.error == nil, "Cannot prepare stitched keyboard fixture")
            if paused { session.pauseOrResume() }
        }

        func close() {
            session.cancel()
            controls.contentView = nil; popover.contentView = nil
            controls.close(); popover.close()
        }
    }

    @MainActor private final class Feed {
        var image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    @MainActor private final class MarkedTextView: NSTextView {
        var compositionActive = true
        override func hasMarkedText() -> Bool { compositionActive }
    }

    private struct RetainedPixels {
        let width: Int, height: Int, segments: Int, position: Int
        let thumbnail: Data
    }

    private static func retainedPixels(_ session: ScrollCaptureSession) throws -> RetainedPixels {
        guard let snapshot = session.snapshot, let thumbnail = snapshot.thumbnail else { throw failure("Missing trusted capture before Escape") }
        return RetainedPixels(width: snapshot.width, height: snapshot.height, segments: snapshot.segmentCount,
                              position: snapshot.position, thumbnail: pixels(thumbnail))
    }

    private static func unchanged(_ session: ScrollCaptureSession, before: RetainedPixels, message: String) throws {
        guard let after = session.snapshot, let thumbnail = after.thumbnail else { throw failure(message) }
        try require(after.width == before.width && after.height == before.height && after.segmentCount == before.segments &&
                    after.position == before.position && pixels(thumbnail) == before.thumbnail, message)
    }

    private static func hiddenWindow() -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 160, height: 50),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    private static func escape(_ type: NSEvent.EventType, window: NSWindow, repeated: Bool = false) throws -> NSEvent {
        try key(type, window: window, characters: "\u{1b}", keyCode: 53, repeated: repeated)
    }

    private static func key(_ type: NSEvent.EventType, window: NSWindow, characters: String,
                            keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [], repeated: Bool = false,
                            timestamp: TimeInterval? = nil) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                          timestamp: timestamp ?? ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil,
                                          characters: characters, charactersIgnoringModifiers: characters,
                                          isARepeat: repeated, keyCode: keyCode), event.window === window else {
            throw failure("Cannot construct an owned-window key event")
        }
        return event
    }

    private static func pixels(_ image: CGImage) -> Data {
        let rowBytes = image.width * 4
        var data = Data(count: rowBytes * image.height)
        data.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: rowBytes, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return data
    }

    private static func image(width: Int, height: Int) throws -> CGImage {
        var bytes = Data(count: width * height * 4)
        bytes.withUnsafeMutableBytes { storage in
            let output = storage.bindMemory(to: UInt8.self)
            for y in 0..<height { for x in 0..<width {
                var value = (UInt64(x / 3) &* 0x9E3779B97F4A7C15) ^ (UInt64(y / 3) &* 0xBF58476D1CE4E5B9) ^ 4827
                value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
                let offset = (y * width + x) * 4
                output[offset] = UInt8(truncatingIfNeeded: value)
                output[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
                output[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
                output[offset + 3] = 255
            } }
        }
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw failure("Cannot create generated keyboard capture pixels")
        }
        return image
    }

    private static func wait(_ label: String, _ condition: @MainActor () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw failure("Timed out waiting for \(label)") }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    private static func require(_ value: Bool, _ message: String) throws {
        if !value { throw failure(message) }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "Inktray.ScrollCaptureKeyboardChecks", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }
}
