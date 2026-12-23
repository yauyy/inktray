import AppKit
import SwiftUI

/// Exercises capture input with generated pixels and local view events only.
/// No ScreenCaptureKit request or system-level event injection is performed.
@MainActor enum CaptureInteractionChecks {
    static func run() throws -> [String: Any] {
        guard let screen = NSScreen.main else { throw failure("Missing display") }
        let previousKey = NSApp.keyWindow
        defer { if let previousKey, previousKey.isVisible { previousKey.makeKeyAndOrderFront(nil) } }
        var settings = UserSettings(); settings.captureMagnifier = false
        // Window detection has its own checks; keep these fixtures deterministic.
        settings.captureWindowDetection = false

        // The input surface must exist before the asynchronous pixels arrive.
        let pending = CaptureCoordinator(settings: settings)
        var finishes = 0
        pending.onFinish = { _, _, _ in finishes += 1 }
        defer { pending.cancel() }
        let existingBeforePending = Set(NSApp.windows.map(ObjectIdentifier.init))
        let pendingView = try preparedView(pending, screen: screen)
        try require(!pendingView.isImageReady, "Prepared input surface already claims captured pixels")
        let start = CGPoint(x: 90, y: 100), end = CGPoint(x: 330, y: 270)
        try drag(pendingView, from: start, to: end)
        let initialSelection = CGRect(x: 90, y: 100, width: 240, height: 170)
        try require(pendingView.selection == initialSelection, "First drag was lost while capture pixels were pending")
        try require(pendingView.acceptsFirstMouse(for: nil), "Capture surface consumes the first click only for activation")
        try require(visibleChrome(in: pendingView).isEmpty, "Pending capture exposes an interactive result toolbar")
        pendingView.onComplete?()
        try require(finishes == 0 && pendingView.croppedImage() == nil && pendingView.window?.isVisible == true,
                    "Pending capture completed using placeholder pixels")
        var otherDisplayResult = "skipped: only one display available"
        var idleView: SelectionView?
        if let otherScreen = NSScreen.screens.first(where: { ScreenCaptureService.screenID($0) != ScreenCaptureService.screenID(screen) }) {
            guard let otherView = newSelectionView(after: existingBeforePending, screen: otherScreen) else {
                throw failure("Missing second display input surface")
            }
            try require(otherView.selection.isEmpty && pending.currentSelectionView === pendingView,
                        "Multi-display fixture does not have one active pending selection")
            try require(otherView.replaceInitialBackground(try fixture(for: otherView)), "Second display initial pixels failed")
            try require(pendingView.selection == initialSelection && pending.currentSelectionView === pendingView,
                        "Loading an unselected display discarded the first drag on another display")
            idleView = otherView
            otherDisplayResult = "passed"
        }
        let image = try fixture(for: pendingView)
        try require(pendingView.replaceInitialBackground(image), "Initial captured pixels were rejected")
        pendingView.onChange?()
        try require(pendingView.isImageReady && pendingView.selection == initialSelection,
                    "Captured pixels discarded the first completed drag")
        try require(visibleChrome(in: pendingView).contains { $0.identifier?.rawValue == "capture-toolbar" },
                    "Ready capture did not expose its existing selection toolbar")
        if let other = idleView {
            // Flush the initial image. Setting needsDisplay to false doesn't
            // clear the dirty region queued by AppKit on this window.
            other.window?.displayIfNeeded()
            try require(!other.needsDisplay, "Initial display is still pending")
            try drag(pendingView, from: end, to: CGPoint(x: 350, y: 290))
            try require(!other.needsDisplay, "Dragging a selection invalidated the idle display")
            pendingView.setColorPicking(true)
            try drag(other, from: start, to: end)
            try require(pending.currentSelectionView === other && other.selection == initialSelection &&
                        pendingView.selection.isEmpty && !pendingView.presentation.isColorPicking &&
                        visibleChrome(in: pendingView).isEmpty && !visibleChrome(in: other).isEmpty,
                        "Switching displays left selection or toolbar state on the previous display")
        }
        pending.cancel()
        pendingView.onChange?()
        try require(pending.currentSelectionView == nil && visibleChrome(in: pendingView).isEmpty,
                    "A retained view mutation revived capture chrome after cancellation")

        // Pixels may arrive while the very first drag is still held down.
        let midDrag = CaptureCoordinator(settings: settings)
        defer { midDrag.cancel() }
        let midView = try preparedView(midDrag, screen: screen)
        let middle = CGPoint(x: 220, y: 200)
        midView.mouseDown(with: try event(.leftMouseDown, at: start, in: midView))
        midView.mouseDragged(with: try event(.leftMouseDragged, at: middle, in: midView))
        let partial = midView.selection
        try require(midView.replaceInitialBackground(try fixture(for: midView)), "Mid-drag initial image failed")
        try require(midView.selection == partial, "Initial image arrival reset a live drag")
        midView.mouseDragged(with: try event(.leftMouseDragged, at: end, in: midView))
        midView.mouseUp(with: try event(.leftMouseUp, at: end, in: midView))
        try require(midView.selection == initialSelection, "First drag stopped when captured pixels arrived")
        midDrag.cancel()

        // A missed button hit or a click in chrome padding must never become a
        // new selection. Deliver the bubbling event to the canvas deliberately.
        let ready = CaptureCoordinator(settings: settings)
        defer { ready.cancel() }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        let fixtureScreen = NSScreen.main ?? screen
        ready.startFixture(image)
        guard let view = newSelectionView(after: existing, screen: fixtureScreen) else {
            throw failure("Missing ready fixture surface")
        }
        try drag(view, from: start, to: end)
        for skin in CaptureSkin.toolbarChoices {
            ready.updateToolbarSkin(skin)
            try checkToolbarHover(in: view, side: false)
            try checkToolbarHover(in: view, side: true)
        }
        ready.updateToolbarSkin(settings.captureToolbarSkin)
        let selection = view.selection
        view.document.append(ImageMark(tool: .rectangle, points: [CGPoint(x: 100, y: 120), CGPoint(x: 160, y: 170)], color: .systemRed, width: 3))
        let markIDs = view.document.marks.map(\.id)
        var protectedRoles = Set<String>()
        for tool in [MarkTool.select, .text, .mosaic] {
            view.document.tool = tool
            for radiusPresented in [false, true] {
                view.presentation.isRadiusPopoverPresented = radiusPresented
                view.onChange?()
                let chrome = visibleChrome(in: view).map { ($0.identifier?.rawValue ?? "", $0.frame) }
                for (role, frame) in chrome {
                    // Both blank padding and the visible center are protected.
                    for point in [CGPoint(x: frame.minX + 2, y: frame.minY + 2), CGPoint(x: frame.midX, y: frame.midY)] {
                        try drag(view, from: point, to: CGPoint(x: selection.midX, y: selection.midY))
                        try require(view.selection == selection && view.document.marks.map(\.id) == markIDs,
                                    "Chrome event escaped into the screenshot canvas: \(role), \(tool)")
                        try require(view.presentation.isRadiusPopoverPresented == radiusPresented,
                                    "Chrome padding unexpectedly dismissed the radius control: \(role), \(tool), \(frame), point \(point)")
                    }
                    protectedRoles.insert(role)
                }
            }
        }
        try require(Set(["capture-toolbar", "capture-options", "capture-side", "capture-radius"]).isSubset(of: protectedRoles),
                    "Interaction fixture did not exercise every capture chrome surface")

        // Protecting chrome must not disable intentional re-selection elsewhere.
        view.presentation.isRadiusPopoverPresented = false
        view.document.tool = .select; view.onChange?()
        let newStart = CGPoint(x: max(30, view.bounds.width - 250), y: 80)
        let newEnd = CGPoint(x: newStart.x + 120, y: 200)
        try require(!visibleChrome(in: view).contains { $0.frame.contains(newStart) }, "Reselection fixture overlaps chrome")
        try drag(view, from: newStart, to: newEnd)
        try require(view.selection == CGRect(x: newStart.x, y: newStart.y, width: 120, height: 120),
                    "Canvas no longer supports intentional re-selection")
        try require(view.document.marks.map(\.id) == markIDs, "Reselection unexpectedly discarded annotations")

        // A full-screen selection puts the options row over the image. Its
        // reserved layout width must not create invisible, uneditable strips.
        view.selection = view.bounds.insetBy(dx:10,dy:10)
        view.document.tool = .text; view.onChange?()
        let reserved = CaptureChromeLayout.arrange(selection:view.selection,bounds:view.bounds,manualOrigin:nil).options
        guard let optionsHost = visibleChrome(in:view).first(where: { $0.identifier?.rawValue == "capture-options" }) else {
            throw failure("Missing text options surface")
        }
        try require(optionsHost.frame.width > 0 && optionsHost.frame.width < reserved.width,
                    "Text options still reserve transparent input-blocking margins")
        for x in [reserved.minX + 8, reserved.maxX - 8] {
            let point = CGPoint(x:x,y:reserved.midY)
            try require(view.selection.contains(point) && !visibleChrome(in:view).contains { $0.frame.contains(point) },
                        "Visible canvas beside text options is blocked by capture chrome")
            view.mouseDown(with:try event(.leftMouseDown,at:point,in:view))
            try require(view.window?.firstResponder is NSTextView,
                        "Clicking visible canvas beside the options row did not begin inline text editing")
            view.cancelTextEditing()
        }
        // Tool-dependent contents can grow again, so also verify that the
        // larger solid-brush controls are fully inside the layout reservation.
        view.document.tool = .mosaic; view.document.obscureStyle = .solid; view.onChange?()
        try require(reserved.contains(optionsHost.frame) && optionsHost.frame.height > 0,
                    "Growing options escaped the area reserved by the joint layout")
        ready.cancel()

        let toolbarConfigurationChecks = try checkToolbarConfiguration(settings: settings, screen: fixtureScreen, image: image)
        try checkEyedropper(settings: settings, screen: fixtureScreen)

        return [
            "pendingFirstDragPreserved": "passed",
            "pendingCompletionAndToolbarBlocked": "passed",
            "pixelArrivalPreservesCompletedSelection": "passed",
            "pixelArrivalPreservesActiveDrag": "passed",
            "otherDisplayPixelArrivalPreservesSelection": otherDisplayResult,
            "lateViewMutationAfterCancelDoesNotReviveChrome": "passed",
            "firstMouseAccepted": "passed",
            "sideToolbarHoverRequiresPointerMovementAndClearsOnExit": "passed",
            "mainToolbarHoverRequiresPointerMovementAndClearsOnExit": "passed",
            "disabledButtonsIgnoreHover": "passed",
            "toolbarHoverClearedOnSelectionDragAndHide": CaptureSkin.toolbarChoices.map(\.rawValue),
            "chromePaddingAndCenterDoNotReselect": protectedRoles.sorted(),
            "chromeDragIntoCanvasDoesNotCreateMarks": "passed",
            "intentionalCanvasReselection": "passed",
            "transparentOptionsMarginsAllowInlineText": "passed",
            "expandedOptionsRemainInsideReservedArea": "passed",
            "toolbarConfiguration": toolbarConfigurationChecks,
            "eyedropperCopiesInsideSelectionAndRefreshesSource": "passed",
            "method": "generated fixtures, direct local NSEvent view handlers; not physical mouse acceptance"
        ]
    }

    private static func checkToolbarHover(in view: SelectionView, side: Bool) throws {
        let role = side ? "capture-side" : "capture-toolbar"
        let label = "\(view.settings.captureToolbarSkin.rawValue) \(role)"
        guard let bar = visibleChrome(in: view).first(where: { $0.identifier?.rawValue == role }),
              let window = bar.window else { throw failure("Missing \(label) hover fixture") }
        func targets(in root: NSView) -> [ToolbarHoverTarget] {
            if let target = root as? ToolbarHoverTarget { return [target] }
            return root.subviews.flatMap { targets(in: $0) }
        }
        func frame(_ target: ToolbarHoverTarget) -> CGRect { view.convert(target.visibleRect, from: target) }
        func center(_ target: ToolbarHoverTarget) -> CGPoint {
            let rect = frame(target)
            return CGPoint(x: rect.midX, y: rect.midY)
        }
        func move(_ target: ToolbarHoverTarget, to point: CGPoint? = nil) throws {
            ToolbarHoverTarget.route(try event(.mouseMoved, at: point ?? center(target), in: view))
        }
        func boundary(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            guard let event = NSEvent.enterExitEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 2, trackingNumber: 0, userData: nil) else {
                throw failure("Could not create \(label) tracking event")
            }
            return event
        }

        // Use actual AppKit bounds so skin-specific menus and spacing remain part of the check.
        bar.layoutSubtreeIfNeeded()
        let buttons = targets(in: bar).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            .sorted { side ? frame($0).midY < frame($1).midY : frame($0).midX < frame($1).midX }
        if side {
            try require(buttons.count == view.settings.captureToolbar.visibleSideItems.count, "\(label) has missing or duplicate targets")
        } else {
            guard let disabled = buttons.first(where: { !$0.enabled }) else { throw failure("Missing disabled undo/redo in \(label)") }
            try move(disabled)
            try require(!disabled.isHovered, "\(label) highlighted a disabled action")
        }
        // Exclude narrow shape disclosure menus and the separate glass drawing strip.
        guard let (first, second) = zip(buttons, buttons.dropFirst()).first(where: { a, b in
            let left = frame(a), right = frame(b)
            let spacing = side ? right.minY - left.maxY : right.minX - left.maxX
            return a.enabled && b.enabled && min(left.width, right.width) >= AppStyle.Size.iconButton - 1 &&
                spacing > 0 && spacing <= CaptureChromeLayout.gap
        }) else {
            let geometry = buttons.map { "\(frame($0)) enabled=\($0.enabled)" }
            throw failure("Missing adjacent buttons with a gap in \(label): \(geometry)")
        }
        let gap = side ? CGPoint(x: center(first).x, y: (frame(first).maxY + frame(second).minY) / 2)
                       : CGPoint(x: (frame(first).maxX + frame(second).minX) / 2, y: center(first).y)
        try require(!buttons.contains(where: \.isHovered), "\(label) appeared with a hover")
        first.mouseEntered(with: try boundary(.mouseEntered, at: center(first)))
        try require(!first.isHovered, "\(label) highlighted under a stationary pointer")
        try move(first)
        try require(first.isHovered, "\(label) did not highlight the first action")
        try move(first, to: gap)
        try require(!buttons.contains(where: \.isHovered), "\(label) highlighted the gap between actions")
        try move(first)
        try move(second)
        try require(!first.isHovered && second.isHovered, "\(label) did not transfer hover exclusively")
        second.mouseExited(with: try boundary(.mouseExited, at: .zero))
        try require(!second.isHovered, "\(label) retained hover after exit")

        let selection = view.selection
        let start = CGPoint(x: selection.midX, y: selection.midY)
        try move(first)
        try drag(view, from: start, to: CGPoint(x: start.x + 12, y: start.y + 12))
        try require(view.selection != selection && !first.isHovered, "\(label) retained hover across a selection drag")
        try move(first)
        try require(first.isHovered, "\(label) did not accept new pointer movement after drag")
        view.selection = .zero; view.onChange?()
        try require(bar.isHidden && !first.isHovered, "\(label) retained hover while hidden")
        view.selection = selection; view.onChange?()
        bar.layoutSubtreeIfNeeded()
        try require(!bar.isHidden && !targets(in: bar).contains(where: \.isHovered), "\(label) reopened with stale hover")
    }

    private static func checkEyedropper(settings: UserSettings, screen: NSScreen) throws {
        var settings = settings
        settings.colorValueFormat = .rgb
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        let coordinator = CaptureCoordinator(settings: settings)
        defer { coordinator.cancel() }
        var completed = false
        coordinator.onFinish = { _, _, _ in completed = true }
        coordinator.onCopySampledColor = { text in
            clipboard.clearContents()
            return clipboard.setString(text, forType: .string)
        }
        func flatImage(red: CGFloat, green: CGFloat) throws -> CGImage {
            let area = CGRect(x: 0, y: 0, width: 32, height: 24)
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: Int(area.width), height: Int(area.height), bitsPerComponent: 8,
                                          bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw failure("Eyedropper fixture context failed")
            }
            context.setFillColor(NSColor(srgbRed: red, green: green, blue: 0, alpha: 1).cgColor)
            context.fill(area)
            guard let image = context.makeImage() else { throw failure("Eyedropper fixture image failed") }
            return image
        }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        coordinator.startFixture(try flatImage(red: 1, green: 0))
        guard let view = newSelectionView(after: existing, screen: screen) else { throw failure("Missing eyedropper fixture surface") }
        try drag(view, from: CGPoint(x: 130, y: 140), to: CGPoint(x: 430, y: 320))
        let selection = view.selection
        let middle = CGPoint(x: selection.midX, y: selection.midY)
        view.setColorPicking(true)
        try drag(view, from: CGPoint(x: 35, y: 60), to: middle)
        try require(clipboard.string(forType: .string) == nil && view.selection == selection,
                    "A click outside the selection sampled a color or replaced the selection")
        try drag(view, from: middle, to: CGPoint(x: middle.x + 10, y: middle.y))
        try require(clipboard.string(forType: .string) == "rgb(255, 0, 0)" && view.feedback == "已复制 rgb(255, 0, 0)",
                    "Taking a color did not copy using the saved color format and confirm inside the capture")
        try require(view.selection == selection && view.document.marks.isEmpty && view.presentation.isColorPicking && !completed,
                    "Taking a color changed the screenshot or ended the capture")
        try require(view.replaceBackground(try flatImage(red: 0, green: 1)), "The eyedropper fixture background did not refresh")
        try drag(view, from: middle, to: middle)
        try require(clipboard.string(forType: .string) == "rgb(0, 255, 0)", "The eyedropper sampled stale pixels after refresh")
        view.setColorPicking(false)
        view.document.tool = .pen
        try drag(view, from: middle, to: CGPoint(x: middle.x + 30, y: middle.y + 20))
        try require(view.document.marks.count == 1 && !view.presentation.isColorPicking, "Turning off the eyedropper did not restore annotation input")
    }

    private static func checkToolbarConfiguration(settings: UserSettings, screen: NSScreen, image: CGImage) throws -> [String: Any] {
        var customized = settings
        customized.captureToolbar.mainItems = [.copy, .shape, .select]
        customized.captureToolbar.hiddenMainItems = Set(CaptureMainToolbarItem.allCases).subtracting([.copy, .shape, .select])
        customized.captureToolbar.sideItems = [.translate, .refresh, .radius, .ocr]
        customized.captureToolbar.hiddenSideItems = [.ocr]
        let document = ImageDocument(image: image)
        for configuration in [customized.captureToolbar, CaptureToolbarConfiguration(hiddenMainItems: Set(CaptureMainToolbarItem.allCases))] {
            let natural = NSHostingView(rootView: CaptureToolbarView(document: document, onAction: { _ in }, onCancel: {}, configuration: configuration).fixedSize()).fittingSize
            try require(abs(natural.width - CaptureChromeLayout.toolbarSize(configuration: configuration).width) < 0.5,
                        "Customized toolbar has blank margins or clips its visible controls: \(natural.width)")
        }
        var variationsChecked = 0
        for (main, side) in [(true, true), (true, false), (false, true), (false, false)] {
            customized.captureMainToolbar = main; customized.captureSideToolbar = side
            let coordinator = CaptureCoordinator(settings: customized)
            defer { coordinator.cancel() }
            var completedAction: CaptureAction?
            coordinator.onFinish = { _, action, _ in completedAction = action }
            let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
            coordinator.startFixture(image)
            guard let view = newSelectionView(after: existing, screen: screen) else { throw failure("Missing customized toolbar fixture") }
            try drag(view, from: CGPoint(x: 120, y: 160), to: CGPoint(x: 440, y: 350))
            view.document.tool = .text; view.onChange?()
            let chrome = visibleChrome(in: view)
            try require(chrome.contains { $0.identifier?.rawValue == "capture-toolbar" } == main,
                        "Main toolbar visibility is coupled to the side toolbar")
            try require(chrome.contains { $0.identifier?.rawValue == "capture-options" } == main,
                        "A hidden main toolbar leaves a detached annotation options surface")
            try require(chrome.contains { $0.identifier?.rawValue == "capture-side" } == side,
                        "Side toolbar visibility is coupled to the main toolbar")
            if let toolbar = chrome.first(where: { $0.identifier?.rawValue == "capture-toolbar" }) {
                try require(toolbar.frame.width == CaptureChromeLayout.toolbarSize(configuration: customized.captureToolbar).width,
                            "Capture coordinator did not size the customized toolbar to its visible controls")
            }
            if let sideToolbar = chrome.first(where: { $0.identifier?.rawValue == "capture-side" }) {
                try require(sideToolbar.frame.height == 128, "Hidden side controls still reserve blank rows")
            }
            if !main && !side {
                let hostsBefore = view.subviews.count
                view.onChange?(); view.onChange?()
                try require(visibleChrome(in: view).isEmpty && view.subviews.count == hostsBefore,
                            "A capture with both bars hidden recreates invisible chrome hosts")
                view.document.tool = .select
                view.onComplete?()
                try require(completedAction == .copy && coordinator.currentSelectionView == nil,
                            "Hiding both toolbars prevents the existing completion action")
            }
            coordinator.cancel(); variationsChecked += 1
        }
        customized.captureMainToolbar = true; customized.captureSideToolbar = true
        customized.captureToolbar.hiddenSideItems = Set(CaptureSideToolbarItem.allCases)
        let emptySide = CaptureCoordinator(settings: customized)
        defer { emptySide.cancel() }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        emptySide.startFixture(image)
        guard let view = newSelectionView(after: existing, screen: screen) else { throw failure("Missing empty-side fixture") }
        try drag(view, from: CGPoint(x: 120, y: 160), to: CGPoint(x: 440, y: 350))
        try require(!view.subviews.contains { ["capture-side", "capture-radius"].contains($0.identifier?.rawValue ?? "") },
                    "Hiding all side actions leaves an invisible input-blocking host")
        return ["independentVisibilityVariations": variationsChecked, "visibleContentWidth": "passed",
                "hiddenBarsPreserveCompletion": "passed", "emptySideHasNoHost": "passed"]
    }

    private static func preparedView(_ coordinator: CaptureCoordinator, screen: NSScreen) throws -> SelectionView {
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        try coordinator.prepare()
        guard let view = newSelectionView(after: existing, screen: screen) else {
            throw failure("prepare() did not synchronously install a screen input surface")
        }
        return view
    }
    private static func newSelectionView(after existing: Set<ObjectIdentifier>, screen: NSScreen) -> SelectionView? {
        NSApp.windows.compactMap { window -> SelectionView? in
            guard !existing.contains(ObjectIdentifier(window)), let view = window.contentView as? SelectionView,
                  ScreenCaptureService.screenID(view.screen) == ScreenCaptureService.screenID(screen) else { return nil }
            return view
        }.first
    }
    private static func visibleChrome(in view: SelectionView) -> [NSView] {
        view.subviews.filter { !$0.isHidden && $0.identifier?.rawValue.hasPrefix("capture-") == true }
    }
    private static func fixture(for view: SelectionView) throws -> CGImage {
        guard let context = CGContext(data: nil, width: view.image.width, height: view.image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure("Fixture context failed") }
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: view.image.width, height: view.image.height))
        guard let image = context.makeImage() else { throw failure("Fixture image failed") }
        return image
    }
    private static func event(_ type: NSEvent.EventType, at point: CGPoint, in view: SelectionView) throws -> NSEvent {
        guard let window = view.window,
              let event = NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { throw failure("Local mouse event failed") }
        return event
    }
    private static func drag(_ view: SelectionView, from start: CGPoint, to end: CGPoint) throws {
        view.mouseDown(with: try event(.leftMouseDown, at: start, in: view))
        view.mouseDragged(with: try event(.leftMouseDragged, at: end, in: view))
        view.mouseUp(with: try event(.leftMouseUp, at: end, in: view))
    }
    private static func require(_ value: Bool, _ message: String) throws { if !value { throw failure(message) } }
    private static func failure(_ message: String) -> NSError { NSError(domain: "self-check.capture-interaction", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
