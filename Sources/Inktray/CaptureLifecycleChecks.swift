import AppKit

/// Exercises the actual AppModel/coordinator cancellation callback without
/// permission requests or changes to the user's settings. One generated input
/// surface verifies that existing visible/hidden windows keep their state.
@MainActor enum CaptureLifecycleChecks {
    static func run(directory:URL) throws -> [String:Any] {
        let model = AppModel(storeDirectory:directory.appendingPathComponent("capture-lifecycle-database"))
        var windowShows = 0, navigations = 0
        var failures: [(String,Bool)] = []
        model.showWindow = { windowShows += 1 }
        model.onNavigate = { navigations += 1 }
        model.onCaptureFailure = { failures.append(($0,$1)) }
        let visibleWindow = NSWindow(contentRect:CGRect(x:40,y:40,width:220,height:120),styleMask:.titled,backing:.buffered,defer:false)
        let hiddenWindow = NSWindow(contentRect:CGRect(x:80,y:80,width:220,height:120),styleMask:.titled,backing:.buffered,defer:false)
        visibleWindow.isReleasedWhenClosed = false; hiddenWindow.isReleasedWhenClosed = false
        visibleWindow.orderFront(nil)
        defer { visibleWindow.close(); hiddenWindow.close() }
        var overlaySettings = model.settings; overlaySettings.captureWindowDetection = false
        model.settings = overlaySettings
        let visibilityCapture = model.prepareCaptureSession()
        try visibilityCapture.prepare()
        let captureWindows = NSApp.windows.compactMap { $0 as? CaptureWindow }.filter(\.isVisible)
        try require(!captureWindows.isEmpty && captureWindows.allSatisfy { $0.styleMask.contains(.nonactivatingPanel) && !$0.canBecomeMain },
                    "Capture overlay window must be a non-activating panel so it never raises translation/settings windows")
        try require(visibleWindow.isVisible && !hiddenWindow.isVisible,
                    "Preparing a capture changed existing application window visibility")
        visibilityCapture.cancel()
        try require(visibleWindow.isVisible && !hiddenWindow.isVisible && windowShows == 0,
                    "Canceling a capture hid an existing window or opened a hidden window")
        for page in [WorkspacePage.translation, .image, .settings] {
            model.page = page; model.sourceText = "保留原文"; model.translatedText = "Keep translation"
            let beforeNavigation = navigations
            for intent in [CaptureAction.edit, .ocr, .translate] {
                let capture = model.prepareCaptureSession(intent:intent)
                try require(model.isCapturing, "Starting a capture did not enter capture state")
                capture.cancel(); capture.cancel()
                try require(!model.isCapturing, "Canceling a capture left its session busy")
                try require(windowShows == 0 && navigations == beforeNavigation && model.page == page,
                            "Canceling a capture presented or navigated to another application window")
                try require(model.sourceText == "保留原文" && model.translatedText == "Keep translation",
                            "Canceling a capture modified the independent translation content")
                try require(failures.isEmpty,"Canceling a capture showed a failure alert")
            }
        }
        // Copy/pin use their captured snapshot without replacing a document or
        // translation that was already open. Save follows the same snapshot
        // routing, but its native modal is deliberately not opened here.
        let clipboard = NSPasteboard.general
        let savedClipboard = (clipboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType:type) { copy.setData(data,forType:type) } }
            return copy
        }
        defer { clipboard.clearContents(); if !savedClipboard.isEmpty { clipboard.writeObjects(savedClipboard) } }
        let previousDocument = ImageDocument(image:try fixture(width:8,height:6))
        let capturedDocument = ImageDocument(image:try fixture(width:24,height:16))
        model.setDocument(previousDocument,navigate:false)
        model.sourceText = "保留原文"; model.translatedText = "Keep translation"; model.showSourceImage = true
        let capturedFrame = CGRect(x:100,y:120,width:24,height:16)
        var pins = 0
        model.pinImage = { image, frame in
            if image.width == 24 && image.height == 16 && frame == capturedFrame { pins += 1 }
            return nil
        }
        for page in [WorkspacePage.translation, .image, .settings] {
            model.page = page
            let beforeNavigation = navigations
            for action in [CaptureAction.copy, .pin] {
                let capture = model.prepareCaptureSession()
                capture.onFinish?(capturedDocument,action,capturedFrame)
                try require(!model.isCapturing && windowShows == 0 && navigations == beforeNavigation && model.page == page,
                            "Completing copy/pin opened or navigated an application window")
                try require(model.document === previousDocument && model.sourceText == "保留原文" && model.translatedText == "Keep translation" && model.showSourceImage,
                            "Completing copy/pin replaced the existing document or independent translation")
                try require(visibleWindow.isVisible && !hiddenWindow.isVisible,
                            "Completing copy/pin changed existing window visibility")
                capture.cancel()
            }
        }
        try require(pins == 3,"Pin completion did not receive the captured snapshot and frame")
        let copiedImage = [NSPasteboard.PasteboardType.png, .tiff].compactMap {
            clipboard.data(forType:$0).flatMap { NSBitmapImageRep(data:$0) }
        }.first
        try require(copiedImage?.pixelsWide == 24 && copiedImage?.pixelsHigh == 16,
                    "Copy completion exported the existing document instead of the captured snapshot")
        let beforeNavigation = navigations
        let permission = model.prepareCaptureSession()
        model.captureFailed(NSError(domain:"com.apple.ScreenCaptureKit.SCStreamErrorDomain",code:-3801),session:permission)
        try require(failures.count == 1 && failures[0].1 && model.screenCapturePermissionIssue && !model.isCapturing,
                    "Permission failure did not use its independent error callback")
        let generic = model.prepareCaptureSession()
        model.captureFailed(NSError(domain:"fixture",code:7,userInfo:[NSLocalizedDescriptionKey:"fixture failure"]),session:generic)
        try require(failures.count == 2 && !failures[1].1 && failures[1].0.contains("fixture failure") && !model.isCapturing,
                    "Generic failure was lost after removing the cancel-window callback")
        let canceled = model.prepareCaptureSession(); canceled.cancel()
        let next = model.prepareCaptureSession()
        model.captureFailed(NSError(domain:"fixture",code:8),session:canceled)
        try require(model.isCapturing && failures.count == 2,"A late canceled capture changed the next session or showed an error")
        next.cancel()
        try require(windowShows == 0 && navigations == beforeNavigation,"Capture failure opened a translation/editor/settings window")

        // In-place capture translation must stay inside the capture overlay without opening the translation window.
        let inPlaceImage = try fixture(width: 240, height: 120)
        let inPlaceCapture = model.prepareCaptureSession(intent: .translate)
        inPlaceCapture.startFixture(inPlaceImage)
        inPlaceCapture.onTranslateInPlace = { image in
            CaptureTranslationOverlay.make(
                image: image,
                blocks: [RecognizedTextBlock(normalizedRect: CGRect(x: 0.1, y: 0.2, width: 0.8, height: 0.4), text: "Hello world")],
                translatedBlocks: ["你好世界"]
            )
        }
        if let view = inPlaceCapture.currentSelectionView ?? NSApp.windows.compactMap({ ($0 as? CaptureWindow)?.contentView as? SelectionView }).first {
            view.selection = CGRect(x: 20, y: 20, width: 160, height: 80)
            view.onChange?()
            inPlaceCapture.translateInPlace()
            let deadline = Date().addingTimeInterval(2)
            while view.presentation.isTranslating && Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
            try require(model.isCapturing && windowShows == 0, "In-place capture translation closed capture or opened a window")
            try require(view.presentation.hasTranslationOverlay && view.presentation.isTranslationOverlayVisible &&
                        view.translationOverlay?.translatedText == "你好世界",
                        "In-place capture translation did not apply overlay to the selection")
            let withOverlay = view.croppedImage(includeTranslationOverlay: true)
            let withoutOverlay = view.croppedImage(includeTranslationOverlay: false)
            try require(withOverlay != nil && withoutOverlay != nil, "In-place translated selection failed to crop")
            // Clicking translate again toggles visibility back to the original image without closing capture.
            inPlaceCapture.translateInPlace()
            try require(model.isCapturing && !view.presentation.isTranslationOverlayVisible && view.presentation.hasTranslationOverlay,
                        "Second translate click did not toggle overlay visibility")
        }
        inPlaceCapture.cancel()

        return ["cancelNeverPresentsOrNavigates":"passed", "captureOCRAndTranslationCancelIndependent":"passed",
                "cancelClearsBusyAndIsIdempotent":"passed", "translationContentPreserved":"passed",
                "failuresUseIndependentCallback":"passed", "lateCanceledFailureIgnored":"passed",
                "inPlaceCaptureTranslationStaysInOverlay":"passed",
                "capturePreservesVisibleAndHiddenWindows":"passed: generated overlay, no screen pixels requested",
                "copyAndPinPreserveDocumentTranslationAndWindowState":"passed: controlled completion callbacks; clipboard restored",
                "copyAndPinUseCapturedSnapshot":"passed",
                "saveCompletion":"not executed: native save modal",
                "physicalEscape":"not executed by controlled callback checks"]
    }
    private static func fixture(width:Int,height:Int) throws -> CGImage {
        guard let context = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                                      space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw NSError(domain:"self-check.capture-lifecycle",code:2,userInfo:[NSLocalizedDescriptionKey:"Cannot create lifecycle image fixture"])
        }
        context.setFillColor(NSColor.systemBlue.cgColor); context.fill(CGRect(x:0,y:0,width:width,height:height))
        guard let image = context.makeImage() else {
            throw NSError(domain:"self-check.capture-lifecycle",code:3,userInfo:[NSLocalizedDescriptionKey:"Cannot create lifecycle image"])
        }
        return image
    }
    private static func require(_ value:Bool,_ message:String) throws {
        if !value { throw NSError(domain:"self-check.capture-lifecycle",code:1,userInfo:[NSLocalizedDescriptionKey:message]) }
    }
}
