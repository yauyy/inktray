import AppKit

/// Synthetic fixtures cover crop pixels and asynchronous refresh failure/cancel paths.
@MainActor enum CaptureReviewChecks {
    static func rendering(directory: URL) throws -> [String: Any] {
        let source = try solid(.systemRed, width: 240, height: 160)
        guard let rounded = CaptureImageOutput.rounded(source, radius: 32),
              let png = ImageExport.encoded(rounded, jpeg: false),
              let jpeg = ImageExport.encoded(rounded, jpeg: true),
              let decodedPNG = NSBitmapImageRep(data: png), let decodedJPEG = NSBitmapImageRep(data: jpeg) else { throw failure("Rounded output encoding failed") }
        try require((decodedPNG.colorAt(x: 0,y: 0)?.alphaComponent ?? 1) < 0.01, "PNG corner is not transparent")
        try require((decodedPNG.colorAt(x: 120,y: 80)?.alphaComponent ?? 0) > 0.99, "PNG center lost opacity")
        let white = decodedJPEG.colorAt(x: 0,y: 0)?.usingColorSpace(.deviceRGB)
        try require((white?.redComponent ?? 0) > 0.95 && (white?.greenComponent ?? 0) > 0.95 && (white?.blueComponent ?? 0) > 0.95, "JPEG transparent corner became black")
        try png.write(to: directory.appendingPathComponent("rounded-capture.png"))
        try jpeg.write(to: directory.appendingPathComponent("rounded-capture.jpg"))
        guard let screen = NSScreen.main else { throw failure("Missing display") }
        let view = SelectionView(image:source,screen:screen,settings:UserSettings())
        view.frame = CGRect(x:0,y:0,width:120,height:80)
        view.selection = CGRect(x:10,y:10,width:80,height:50)
        view.presentation.cornerRadius = 12
        let crop = view.croppedImage()
        try require(crop?.width == 160 && crop?.height == 100,"Retina crop size changed")
        if let crop {
            let rep = NSBitmapImageRep(cgImage:crop)
            try require((rep.colorAt(x:2,y:2)?.alphaComponent ?? 1) < 0.01,"View radius did not scale to exported pixels")
        }
        return ["transparentPNG":"passed","whiteMatteJPEG":"passed","retinaRadiusAndCropSize":"passed"]
    }

    static func refresh() async throws -> [String: Any] {
        guard let screen = NSScreen.main else { throw failure("Missing display") }
        let testedDisplays = try await concurrentStartup()
        let old = try solid(.systemRed,width:240,height:160), latest = try solid(.systemBlue,width:240,height:160)
        var request: CheckedContinuation<CGImage, Error>?
        var calls = 0
        let coordinator = CaptureCoordinator(initialDisplayID:ScreenCaptureService.screenID(screen),capturer:{ _,_ in
            calls += 1
            return try await withCheckedThrowingContinuation { request = $0 }
        })
        coordinator.startFixture(old)
        defer { coordinator.cancel() }
        guard let view = coordinator.currentSelectionView else { throw failure("Missing selected fixture view") }
        let selected = CGRect(x:30,y:40,width:300,height:180)
        view.selection = selected; view.presentation.cornerRadius = 18
        view.document.append(ImageMark(tool:.rectangle,points:[CGPoint(x:10,y:20),CGPoint(x:35,y:45)],color:.white,width:2))
        view.onChange?()
        let markID = view.document.marks[0].id
        let frames = view.subviews.filter { $0.identifier?.rawValue.hasPrefix("capture-") == true }.map(\.frame)
        coordinator.refreshSelection(); coordinator.refreshSelection()
        try await wait { request != nil }
        try require(calls == 1 && view.presentation.isRefreshing,"Duplicate refresh request was accepted")
        request?.resume(returning:latest); request = nil
        try await wait { !view.presentation.isRefreshing }
        try require(view.image === latest && view.selection == selected && view.presentation.cornerRadius == 18 && view.document.marks.map(\.id) == [markID],"Refresh lost background, region, radius or marks")
        try require(view.subviews.filter { $0.identifier?.rawValue.hasPrefix("capture-") == true }.map(\.frame) == frames,"Refresh moved toolbar")
        view.document.undo(); try require(view.document.marks.isEmpty && view.image === latest,"Undo restored stale screenshot")
        view.document.redo(); try require(view.document.marks.map(\.id) == [markID] && view.image === latest,"Redo restored stale screenshot")
        coordinator.refreshSelection(); try await wait { request != nil }
        request?.resume(throwing:failure("fixture refresh failure")); request = nil
        try await wait { !view.presentation.isRefreshing }
        try require(view.image === latest && view.document.marks.map(\.id) == [markID] && view.feedback.contains("刷新失败"),"Failure discarded previous capture")
        coordinator.refreshSelection(); try await wait { request != nil }
        coordinator.cancel(); request?.resume(returning:old); request = nil
        try await wait { !view.presentation.isRefreshing }
        try require(view.image === latest && coordinator.currentSelectionView == nil,"Late refresh revived canceled capture")
        return ["startupDisplays":testedDisplays,"duplicateRefreshSuppressed":"passed","preservesRegionMarksRadiusAndToolbar":"passed","undoRedoKeepLatestBackground":"passed","failureRetainsPreviousImage":"passed","lateResultAfterCancelIgnored":"passed","source":"injected fixtures, not native screen capture"]
    }

    private static func concurrentStartup() async throws -> Int {
        var requests: [CGDirectDisplayID] = []
        var ready: [CGDirectDisplayID: CGImage] = [:]
        var settings = UserSettings()
        settings.captureWindowDetection = false
        let session = CaptureCoordinator(settings: settings, capturer: { screen, _ in
            let id = ScreenCaptureService.screenID(screen)
            requests.append(id)
            try await wait { ready[id] != nil }
            guard let image = ready[id] else { throw failure("Missing startup pixels") }
            return image
        })
        defer { session.cancel() }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        session.preloadToolbar()
        let prepared = NSApp.windows.first { !existing.contains(ObjectIdentifier($0)) && $0 is CaptureWindow }
        try require(requests.isEmpty && prepared?.isVisible == false && prepared?.contentView?.subviews.contains {
            $0.identifier?.rawValue == "capture-toolbar" && $0.isHidden
        } == true, "Preloading must only prepare hidden controls")
        try session.prepare()
        let views = NSApp.windows.filter { !existing.contains(ObjectIdentifier($0)) }.compactMap { $0.contentView as? SelectionView }
        try require(prepared?.isVisible == true, "Prepared input surface was discarded")
        let startup = Task { try await session.start() }
        defer { startup.cancel() }
        try await wait { requests.count == views.count }
        try require(views.count == NSScreen.screens.count && !views.isEmpty, "Missing display input surfaces")
        // Release displays in reverse order. No earlier request may hold up a ready view.
        for id in requests.reversed() {
            guard let view = views.first(where: { ScreenCaptureService.screenID($0.screen) == id }) else { throw failure("Unknown display") }
            let image = try solid(.systemBlue, width: view.image.width, height: view.image.height)
            ready[id] = image
            try await wait { view.isImageReady }
            try require(view.image === image && session.currentSelectionView == nil &&
                        !view.subviews.contains { !$0.isHidden && $0.identifier?.rawValue.hasPrefix("capture-") == true },
                        "Startup replaced the wrong display or exposed controls without a selection")
        }
        try await startup.value
        return views.count
    }

    private static func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<200 { if condition() { return }; try await Task.sleep(for:.milliseconds(10)) }
        throw failure("Capture refresh did not settle")
    }
    private static func solid(_ color: NSColor,width: Int,height: Int) throws -> CGImage {
        guard let c = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure("Fixture image failed") }
        c.setFillColor(color.cgColor); c.fill(CGRect(x:0,y:0,width:width,height:height)); return c.makeImage()!
    }
    private static func require(_ value: Bool,_ message: String) throws { if !value { throw failure(message) } }
    private static func failure(_ message: String) -> NSError { NSError(domain:"self-check.capture-review",code:1,userInfo:[NSLocalizedDescriptionKey:message]) }
}
