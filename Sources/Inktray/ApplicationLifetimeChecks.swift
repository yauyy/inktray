import AppKit
import Carbon

/// Exercises the launch and quit classifiers and owned-window background transition.
/// Constructed Apple events are never dispatched; no Dock or system input is sent.
@MainActor enum ApplicationLifetimeChecks {
    static func run(directory: URL) throws -> [String: Any] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var policy = ApplicationQuitPolicy()
        let ordinaryQuit = event()
        try require(!policy.consumeTerminationRequest(event: nil) &&
                    !policy.consumeTerminationRequest(event: ordinaryQuit),
                    "An ordinary or absent quit event was allowed to terminate the tray")

        policy.requestExplicitQuit()
        try require(policy.consumeTerminationRequest(event: nil), "The top-menu explicit quit was rejected")
        // Model the delegate returning terminateCancel for an unsaved recording:
        // a later Dock request must not inherit the consumed explicit intent.
        try require(!policy.consumeTerminationRequest(event: ordinaryQuit) &&
                    !policy.consumeTerminationRequest(event: nil),
                    "A canceled explicit quit left authority for a later Dock request")
        policy.requestExplicitQuit()
        try require(policy.consumeTerminationRequest(event: ordinaryQuit) &&
                    !policy.consumeTerminationRequest(event: ordinaryQuit),
                    "Explicit quit was not consumed exactly once for an Apple-event request")

        let reasons: [(String, OSType)] = [("quitAll", kAEQuitAll), ("shutdown", kAEShutDown),
                                      ("restart", kAERestart), ("logout", kAEReallyLogOut)]
        for (name, reason) in reasons {
            try require(policy.consumeTerminationRequest(event: event(reason: reason)),
                        "A macOS \(name) request was treated as an ordinary Dock quit")
            try require(!policy.consumeTerminationRequest(event: ordinaryQuit),
                        "A macOS \(name) request left authority for an ordinary Dock quit")
        }
        policy.requestExplicitQuit()
        try require(policy.consumeTerminationRequest(event: event(reason: kAEShutDown)) &&
                    !policy.consumeTerminationRequest(event: ordinaryQuit),
                    "An explicit request accompanying system quit left unconsumed authority")
        let invalidEvents = [event(reason: 0x3F3F3F3F),
                             event(eventClass: AEEventClass(0x54455354), reason: kAEShutDown),
                             event(eventID: AEEventID(kAEOpenApplication), reason: kAEShutDown)]
        for invalid in invalidEvents {
            try require(!policy.consumeTerminationRequest(event: invalid),
                        "An unknown reason or non-quit Apple event was allowed to terminate")
        }
        // The SDK defines why? as a parameter, not an event attribute.
        let attributeOnly = event()
        attributeOnly.setAttribute(NSAppleEventDescriptor(enumCode: OSType(kAEShutDown)),
                                   forKeyword: AEKeyword(kAEQuitReason))
        try require(!policy.consumeTerminationRequest(event: attributeOnly),
                    "A reason outside the quit-event parameter was accepted")

        let open = event(eventID: AEEventID(kAEOpenApplication))
        try require(!ApplicationBackgroundMode.shouldEnterAtLaunch(arguments: [], event: open, loginItemEnabled: true) &&
                    !ApplicationBackgroundMode.shouldEnterAtLaunch(arguments: [], event: nil),
                    "An ordinary launch did not open the workspace")
        open.setParam(NSAppleEventDescriptor(enumCode: OSType(keyAELaunchedAsLogInItem)),
                      forKeyword: AEKeyword(keyAEPropData))
        try require(ApplicationBackgroundMode.shouldEnterAtLaunch(arguments: [], event: open),
                    "A login launch did not start in the menu bar")
        try require(ApplicationBackgroundMode.shouldEnterAtLaunch(arguments: [], event: nil, loginItemEnabled: true),
                    "A launch without an event did not respect enabled login startup")
        let reopen = event(eventID: AEEventID(kAEReopenApplication))
        reopen.setParam(NSAppleEventDescriptor(enumCode: OSType(keyAELaunchedAsLogInItem)),
                        forKeyword: AEKeyword(keyAEPropData))
        try require(!ApplicationBackgroundMode.shouldEnterAtLaunch(arguments: [], event: reopen) &&
                    ApplicationBackgroundMode.shouldEnterAtLaunch(arguments: ["--background"], event: nil),
                    "Reopen or explicit background launch behavior changed")

        let pinImage = try fixture()
        let originalPolicy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        let ordinary = (0..<3).map { index -> WorkspaceWindow in
            let window = WorkspaceWindow(contentRect: CGRect(x: CGFloat(40 + index * 35), y: CGFloat(80 + index * 35),
                                                             width: 220, height: 120),
                                         styleMask: .titled, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = "退出生命周期检查 \(index + 1)"
            let text = NSTextView(frame: CGRect(x: 0, y: 0, width: 220, height: 120))
            text.string = "保留窗口内容 \(index + 1) · Keep this text"
            window.contentView = text
            return window
        }
        let hidden = NSWindow(contentRect: CGRect(x: 200, y: 200, width: 120, height: 80),
                              styleMask: .titled, backing: .buffered, defer: false)
        hidden.isReleasedWhenClosed = false
        let media = MediaCapturePanel(contentRect: CGRect(x: 250, y: 100, width: 180, height: 60),
                                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        media.isReleasedWhenClosed = false
        media.hidesOnDeactivate = false
        media.level = .floating
        let pin = PinnedImageController(image: pinImage, frame: CGRect(x: 450, y: 100, width: 160, height: 100))
        defer {
            ordinary.forEach { $0.close() }
            hidden.close(); pin.closeWithoutConfirmation(); media.close()
            NSApp.setActivationPolicy(originalPolicy)
        }
        ordinary.forEach { $0.orderFront(nil) }
        media.orderFrontRegardless()
        pin.show()
        let textBefore = ordinary.map { ($0.contentView as? NSTextView)?.string }
        let pinFrame = pin.panel.frame, mediaFrame = media.frame
        try require(ordinary.allSatisfy(\.isVisible) && pin.panel.isVisible && media.isVisible && !hidden.isVisible,
                    "The owned-window visibility fixture was not ready")

        ApplicationBackgroundMode.enter(windows: ordinary + [hidden])
        try require(ordinary.allSatisfy { !$0.isVisible } && !hidden.isVisible,
                    "Entering background did not hide exactly the supplied ordinary windows")
        try require(pin.panel.isVisible && media.isVisible && pin.panel.frame == pinFrame && media.frame == mediaFrame,
                    "Entering background hid or changed an independent pin or capture-control panel")
        try require(NSApp.activationPolicy() == .accessory,
                    "Entering background did not remove the ordinary Dock activation policy")
        try require(ordinary.map { ($0.contentView as? NSTextView)?.string } == textBefore,
                    "Entering background discarded the ordinary windows' text")
        ApplicationBackgroundMode.enter(windows: ordinary + [hidden])
        try require(pin.panel.isVisible && media.isVisible && ordinary.allSatisfy { !$0.isVisible },
                    "Repeated background requests changed independent controls or reopened ordinary windows")

        ApplicationBackgroundMode.restore()
        try require(NSApp.activationPolicy() == .regular && ordinary.allSatisfy { !$0.isVisible },
                    "Restoring Dock mode failed or reopened windows without an explicit show action")
        ordinary[0].orderFront(nil)
        try require(ordinary[0].isVisible && !ordinary[1].isVisible && !ordinary[2].isVisible &&
                    ordinary.map { ($0.contentView as? NSTextView)?.string } == textBefore &&
                    pin.panel.isVisible && media.isVisible,
                    "Showing the workspace after background lost text or changed independent windows")
        ApplicationBackgroundMode.restore()
        try require(NSApp.activationPolicy() == .regular, "Repeated restore changed the regular activation policy")

        ordinary[1].orderFront(nil)
        ordinary[0].makeKeyAndOrderFront(nil)
        ordinary[1].suppressesAutomaticFocus = true
        try require(!ordinary[1].canBecomeKey && !ordinary[1].canBecomeMain,
                    "WorkspaceWindow still accepted automatic focus while suppressed")
        ordinary[1].suppressesAutomaticFocus = false
        try require(ordinary[1].canBecomeKey && ordinary[1].canBecomeMain,
                    "WorkspaceWindow did not restore focus capability after clearing suppression")
        try require(!DialogFocus(previous: nil).hasExternalTarget && !DialogFocus(previous: .current).hasExternalTarget,
                    "DialogFocus treated an absent or self application as an external return target")
        ApplicationBackgroundMode.orderOutWithoutPromoting(ordinary[0], otherWindows: ordinary,
                                                           returningFocus: DialogFocus(previous: nil))
        try require(!ordinary[0].isVisible && ordinary[1].isVisible && !ordinary[1].isKeyWindow &&
                    !ordinary[1].isMainWindow && !ordinary[1].suppressesAutomaticFocus,
                    "Closing a transient window promoted or left a background workspace window suppressed")

        return [
            "ordinaryDockAndAbsentQuitRetainTray": "passed",
            "explicitTopQuitConsumedOnce": "passed",
            "canceledExplicitQuitDoesNotAuthorizeLaterDockQuit": "passed: modeled by consuming the real policy before a subsequent ordinary request",
            "macOSQuitAllShutdownRestartLogoutAccepted": reasons.map(\.0),
            "unknownReasonAndUnrelatedEventsRejected": "passed",
            "systemQuitReasonUsesParameter": "passed",
            "loginLaunchStartsInMenuBar": "passed: constructed open-application event",
            "enabledLoginItemWithoutLaunchEventStartsInMenuBar": "passed",
            "manualLaunchAndReopenKeepWorkspace": "passed: constructed Apple events",
            "explicitBackgroundLaunchPreserved": "passed",
            "backgroundHidesOnlySuppliedOrdinaryWindows": "passed",
            "independentPinAndMediaPanelsPreserved": "passed",
            "accessoryAndRegularActivationPolicies": "passed",
            "backgroundAndReopenPreserveWindowText": "passed",
            "repeatedBackgroundAndRestore": "passed",
            "transientCloseSuppressesBackgroundWindowPromotion": "passed",
            "topMenuAndTrayQuitWiring": "source reviewed: both target AppDelegate.quitApplication; private menu construction was not invoked",
            "physicalDockQuitAndTopMenuInput": "not executed: requires native UI verification",
            "physicalSystemLogoutRestartShutdown": "not executed: only constructed Apple-event descriptors were classified",
            "activeRecordingSafetyFlow": "not executed: the policy's one-shot intent was exercised without starting or stopping recording",
            "source": "generated owned windows and image, constructed Apple events only; no dispatched system events, physical input, capture, user settings or clipboard changes"
        ]
    }

    private static func event(eventClass: AEEventClass = AEEventClass(kCoreEventClass),
                              eventID: AEEventID = AEEventID(kAEQuitApplication),
                              reason: OSType? = nil) -> NSAppleEventDescriptor {
        let descriptor = NSAppleEventDescriptor(eventClass: eventClass, eventID: eventID,
                                                targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                                transactionID: AETransactionID(kAnyTransactionID))
        if let reason {
            descriptor.setParam(NSAppleEventDescriptor(enumCode: OSType(reason)),
                                forKeyword: AEKeyword(kAEQuitReason))
        }
        return descriptor
    }

    private static func fixture() throws -> CGImage {
        guard let context = CGContext(data: nil, width: 80, height: 50, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw failure("Cannot create the owned pin fixture")
        }
        context.setFillColor(NSColor.systemBlue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 50))
        guard let image = context.makeImage() else { throw failure("Cannot create the owned pin image") }
        return image
    }

    private static func require(_ value: Bool, _ message: String) throws {
        if !value { throw failure(message) }
    }
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "self-check.application-lifetime", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }
}
