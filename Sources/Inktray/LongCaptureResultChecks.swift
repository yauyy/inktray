import AppKit
import ImageIO

/// Generated-image result handoff only. No desktop capture, synthetic input,
/// general pasteboard changes, save panels or model requests are performed.
@MainActor enum LongCaptureResultChecks {
    static func run(directory: URL) throws -> [String: Any] {
        let output = directory.appendingPathComponent("long-result-pins", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let model = AppModel(storeDirectory: output.appendingPathComponent("settings", isDirectory: true),
                             modelCredential: { _ in "" })
        let store = PinnedImageStore()
        defer { store.closeAll() }
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { throw failure("Missing result display geometry") }
        let region = CaptureMediaRegion(displayID: ScreenCaptureService.screenID(screen), screenFrame: screen.frame,
            rect: CGRect(x: screen.visibleFrame.midX - 60, y: screen.visibleFrame.midY - 60, width: 120, height: 120),
            scale: screen.backingScaleFactor)
        let previous = ImageDocument(image: try fixture(width: 32, height: 24, seed: 9))
        model.setDocument(previous, navigate: false)
        model.sourceText = "保留识别原文"
        model.translatedText = "Preserve the existing translation"
        model.showSourceImage = true
        var navigations = 0, windowShows = 0, pinRequests = 0
        model.onNavigate = { navigations += 1 }
        model.showWindow = { windowShows += 1 }
        model.pinImage = { image, frame in
            pinRequests += 1
            return store.pin(image, at: frame)
        }

        let portrait = try fixture(width: 240, height: 2400, seed: 17)
        let landscape = try fixture(width: 2400, height: 240, seed: 193)
        let limits = ScrollCaptureLimits()
        try require(limits.allows(width: 2_000, height: 100_000) && limits.allows(width: 100_000, height: 2_000)
                    && !limits.allows(width: 2_001, height: 100_000) && !limits.allows(width: 100_001, height: 16),
                    "Long capture edge or pixel limit is incorrect")
        let tall = try fixture(width: 16, height: limits.maxEdge, seed: 73)
        guard let jpegEdge = tall.cropping(to: CGRect(x: 0, y: 0, width: 16, height: 65_535)),
              ImageExport.supportsJPEG(jpegEdge), !ImageExport.supportsJPEG(tall),
              ImageExport.encoded(tall, jpeg: true) == nil,
              let png = ImageExport.encoded(tall, jpeg: false),
              let decoded = NSBitmapImageRep(data: png)?.cgImage else { throw failure("Unexpected long image format support") }
        try ScrollCaptureChecks.identical(decoded, tall, "Longest PNG lost pixels")
        let beforeWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
        guard let first = model.presentLongCaptureResult(portrait, region: region),
              let second = model.presentLongCaptureResult(landscape, region: region) else {
            throw failure("A long result was not handed to the pin store")
        }
        try require(pinRequests == 2 && store.items.count == 2 && store.items[first.id] === first &&
                    store.items[second.id] === second, "Independent completed results were not retained as pins")
        try require(model.document === previous && model.sourceText == "保留识别原文" &&
                    model.translatedText == "Preserve the existing translation" && model.showSourceImage &&
                    model.page == .translation && navigations == 0 && windowShows == 0,
                    "Displaying a completed result replaced or navigated the independent workspace")

        var resultDisplaySizes: [[String: Any]] = []
        for pin in [first, second] {
            let chrome: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
            try require(pin.panel.styleMask.intersection(chrome).isEmpty &&
                        pin.panel.styleMask.contains(.nonactivatingPanel), "A completed result retained ordinary window chrome")
            try require(pin.panel.contentRect(forFrameRect: pin.panel.frame) == pin.panel.frame &&
                        pin.panel.contentView is NSImageView && !containsButton(pin.panel.contentView),
                        "The completed result has title insets, buttons or an extra wrapper view")
            let expectedFrame = region.resultFrame(pixelSize: CGSize(width: pin.image.width, height: pin.image.height),
                                                   visibleFrame: screen.visibleFrame)
            let actualFrame = pin.panel.frame
            let sourceRatio = CGFloat(pin.image.width) / CGFloat(pin.image.height)
            // NSWindow's initializer rounds this content size outwards to whole
            // points (observed 93.2 × 932 -> 94 × 932). Verify that exact mapping,
            // independently of the ideal frame's undistorted source ratio.
            let alignedSize = CGSize(width: expectedFrame.width.rounded(.up),
                                     height: expectedFrame.height.rounded(.up))
            let preservesSourceRatio = abs(expectedFrame.width - expectedFrame.height * sourceRatio) < 0.000001
            try require(preservesSourceRatio &&
                        abs(actualFrame.width - alignedSize.width) < 0.000001 &&
                        abs(actualFrame.height - alignedSize.height) < 0.000001,
                        "The completed result did not use the expected outward whole-point dimensions: actual=\(actualFrame), ideal=\(expectedFrame), expectedAlignedSize=\(alignedSize), source=\(pin.image.width)×\(pin.image.height), expectedPreservesRatio=\(preservesSourceRatio)")
            resultDisplaySizes.append(["sourceWidth": pin.image.width, "sourceHeight": pin.image.height,
                                       "idealWidth": Double(expectedFrame.width), "idealHeight": Double(expectedFrame.height),
                                       "alignedWidth": Double(alignedSize.width), "alignedHeight": Double(alignedSize.height),
                                       "actualWidth": Double(actualFrame.width), "actualHeight": Double(actualFrame.height)])
            let menu = pin.makeMenu()
            for title in ["编辑与标注", "复制当前图像", "当前图像另存为", "关闭贴图"] {
                guard let item = menu.items.first(where: { $0.title == title }) else {
                    throw failure("Missing long-result context action: \(title)")
                }
                try require((item.target as? PinnedImageController) === pin && item.action != nil &&
                            pin.validateMenuItem(item), "The long-result context action is unavailable: \(title)")
            }
        }
        let created = NSApp.windows.filter { !beforeWindows.contains(ObjectIdentifier($0)) }
        try require(created.allSatisfy { !$0.styleMask.contains(.titled) },
                    "Result presentation opened an additional titled window")

        // Display scale and selection decoration must not become export pixels.
        first.zoomOut()
        second.zoomOut()
        for (name, pin, original) in [("portrait-result.png", first, portrait), ("wide-result.png", second, landscape)] {
            let expected = try pixels(original)
            let retainedPixels = try pixels(pin.image)
            try require(pin.image.width == original.width && pin.image.height == original.height &&
                        retainedPixels == expected, "The pin retained a thumbnail instead of the complete result")
            try require(pin.copy(to: clipboard), "Could not copy the result to the isolated pasteboard")
            let copied = try clipboardImage(clipboard)
            let copiedPixels = try pixels(copied)
            try require(copied.width == original.width && copied.height == original.height &&
                        copiedPixels == expected, "Result copy was resized or decorated")
            let url = output.appendingPathComponent(name)
            try pin.write(to: url)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let saved = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw failure("Cannot decode exported long result") }
            let savedPixels = try pixels(saved)
            try require(saved.width == original.width && saved.height == original.height &&
                        savedPixels == expected, "Result export did not preserve full-resolution source pixels")
        }

        let ordinary = PinnedImageController(image: portrait, frame: first.panel.frame)
        defer { ordinary.closeWithoutConfirmation() }
        try require(!ordinary.makeMenu().items.contains { $0.title == "编辑与标注" },
                    "The long-result edit hook unexpectedly changed ordinary pin menus")

        model.isBusy = true
        first.editImage()
        try require(model.document === previous && first.panel.isVisible && store.items[first.id] === first &&
                    navigations == 0 && windowShows == 0, "A rejected busy edit discarded the result or changed the workspace")
        model.isBusy = false
        model.isCapturing = true
        first.editImage()
        try require(model.document === previous && first.panel.isVisible && store.items.count == 2,
                    "Editing during capture discarded the completed result")
        model.isCapturing = false
        first.editImage()
        try require(model.page == .image && model.document !== previous && model.document?.image.width == portrait.width &&
                    model.document?.image.height == portrait.height && windowShows > 0 && navigations > 0,
                    "Explicit result editing did not open the full image in the editor")
        try require(!first.panel.isVisible && store.items[first.id] == nil && store.items[second.id] === second &&
                    second.panel.isVisible, "Editing one result closed or replaced another result")
        let remainingPixels = try pixels(second.image)
        let expectedRemainingPixels = try pixels(landscape)
        try require(remainingPixels == expectedRemainingPixels, "Editing A changed result B's source image")
        second.closeWithoutConfirmation()
        try require(store.items.isEmpty, "Closing the remaining completed result left retained pins")

        return ["completedResultsUseBorderlessImagePins": "passed", "noAdditionalTitledResultWindow": "passed",
                "longestPNG": "passed: 100000 px round trip and JPEG guard",
                "displayPreservesWorkspaceAndTranslation": "passed", "longAndWideAspectRatios": "passed",
                "multipleIndependentResults": "passed", "contextCopySaveEditAndClose": "passed",
                "copyAndSavePreserveFullResolutionPixels": "passed", "zoomDoesNotChangeExportPixels": "passed",
                "busyOrCapturingEditRetainsResult": "passed", "onlyExplicitEditReplacesDocument": "passed",
                "ordinaryPinMenuUnchanged": "passed", "singleEditAndClosePreserveOtherResult": "passed",
                "resultDisplaySizes": resultDisplaySizes,
                "source": "generated images and controlled owned pin windows; isolated pasteboard and PNG files only; no desktop capture, posted input, general pasteboard, save dialog or model requests",
                "physicalSaveCancellationAndEsc": "not executed: requires native UI verification"]
    }

    private static func containsButton(_ view: NSView?) -> Bool {
        guard let view else { return false }
        return view is NSButton || view.subviews.contains { containsButton($0) }
    }

    private static func clipboardImage(_ clipboard: NSPasteboard) throws -> CGImage {
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = clipboard.data(forType: type), let source = CGImageSourceCreateWithData(data as CFData, nil),
               let image = CGImageSourceCreateImageAtIndex(source, 0, nil) { return image }
        }
        throw failure("No decodable image on isolated pasteboard")
    }

    private static func fixture(width: Int, height: Int, seed: Int) throws -> CGImage {
        var bytes = Data(count: width * height * 4)
        bytes.withUnsafeMutableBytes { storage in
            let output = storage.bindMemory(to: UInt8.self)
            for y in 0..<height { for x in 0..<width {
                let offset = (y * width + x) * 4
                output[offset] = UInt8((x * 3 + seed) % 256)
                output[offset + 1] = UInt8((y * 5 + seed) % 256)
                output[offset + 2] = UInt8((x + y * 2 + seed) % 256)
                output[offset + 3] = 255
            } }
        }
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw failure("Cannot create completed-result fixture")
        }
        return image
    }

    private static func pixels(_ image: CGImage) throws -> Data {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = context.data else {
            throw failure("Cannot normalize completed-result pixels")
        }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: data, count: image.width * image.height * 4)
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw failure(message) }
    }
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "self-check.long-result", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
