import AppKit

/// Capture-surface rendering, magnifier and keyboard checks with generated
/// pixels only. No ScreenCaptureKit request or system-level event injection.
@MainActor enum CaptureRenderChecks {
    static func run() throws -> [String: Any] {
        guard let screen = NSScreen.main else { throw failure("Missing display") }
        var settings = UserSettings(); settings.captureMagnifier = true
        // A 5K-class buffer independent of the test display, with structure so
        // mosaic and blur comparisons are meaningful (a flat image always matches).
        let pixelSize = CGSize(width: 5120, height: 2880)
        let base = try patterned(pixelSize)
        let view = SelectionView(image: base, screen: screen, settings: settings)
        let scale = pixelSize.width / view.bounds.width
        view.selection = CGRect(x: view.bounds.width * 0.2, y: view.bounds.height * 0.2,
                                width: view.bounds.width * 0.6, height: view.bounds.height * 0.6)
        let selectionPixels = CGRect(x: view.selection.minX * scale, y: view.selection.minY * pixelSize.height / view.bounds.height,
                                     width: view.selection.width * scale, height: view.selection.height * pixelSize.height / view.bounds.height)

        // Existing marks, including expensive obscure styles, are composed once.
        let existing = [
            mark(.mosaic, [CGPoint(x: 1300, y: 700), CGPoint(x: 2200, y: 1300)], style: .blur, shape: .rectangle),
            mark(.mosaic, [CGPoint(x: 2400, y: 800), CGPoint(x: 3300, y: 1500)], style: .mosaic, shape: .rectangle),
            mark(.rectangle, [CGPoint(x: 1500, y: 1600), CGPoint(x: 2600, y: 2100)])
        ]
        existing.forEach { view.document.append($0) }
        guard let composed = ImageRenderer.render(image: base, marks: view.document.marks) else { throw failure("Compose failed") }

        // Compare the new crop-first export with the previous whole-screen path.
        let slices = [CGRect(x: 1511, y: 1202, width: 210, height: 140),
                      CGRect(x: 3122, y: 850, width: 430, height: 130),
                      CGRect(x: 1419, y: 1599, width: 320, height: 120)]
        for slice in slices {
            guard let output = view.document.flattened(in: slice), let reference = composed.cropping(to: slice) else {
                throw failure("Selection export failed")
            }
            let difference = try maxDifference(output, reference, in: CGRect(origin: .zero, size: slice.size))
            try require(difference.count == 0, "Crop-first export changed rendered pixels: \(difference)")
        }
        let small = slices[2]
        func medianRenderMilliseconds(_ render: () -> CGImage?) throws -> Double {
            var times: [Double] = []
            for _ in 0..<5 {
                let start = CFAbsoluteTimeGetCurrent()
                guard let result = render(), result.width == Int(small.width) else { throw failure("Small crop failed") }
                times.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
            }
            return times.sorted()[2]
        }
        let oldExport = try medianRenderMilliseconds { view.document.flattened()?.cropping(to: small) }
        let newExport = try medianRenderMilliseconds { view.document.flattened(in: small) }

        // In-progress marks: every tool family, including marks at the
        // selection edge and an image-edge brush.
        var inProgress: [(String, ImageMark)] = [
            ("pen", mark(.pen, (0..<40).map { CGPoint(x: 1100 + CGFloat($0) * 40, y: 900 + CGFloat($0 % 7) * 30) })),
            ("arrow", mark(.arrow, [CGPoint(x: 1200, y: 1200), CGPoint(x: 3800, y: 2000)])),
            ("ellipse", mark(.ellipse, [CGPoint(x: 1100, y: 600), CGPoint(x: 1900, y: 1100)])),
            ("redact", mark(.redact, [CGPoint(x: 3000, y: 1800), CGPoint(x: 4000, y: 2300)])),
            ("mosaicBrushEdge", mark(.mosaic, (0..<30).map { CGPoint(x: selectionPixels.minX + CGFloat($0) * 30, y: selectionPixels.minY + CGFloat($0) * 12) }, style: .mosaic, shape: .brush, width: 84)),
            ("blurOverExisting", mark(.mosaic, [CGPoint(x: 1800, y: 900), CGPoint(x: 2900, y: 1700)], style: .blur, shape: .rectangle)),
            ("solidBrush", mark(.mosaic, [CGPoint(x: 2000, y: 2000), CGPoint(x: 2600, y: 2200)], style: .solid, shape: .brush, width: 60))
        ]
        var number = mark(.number, [CGPoint(x: 3500, y: 1000), CGPoint(x: 3500, y: 1000)]); number.text = "12"; number.numberDiameter = 64
        inProgress.append(("number", number))
        var parity: [String: [String: Int]] = [:]
        for (name, current) in inProgress {
            guard let preview = view.inProgressPreview(current, over: composed) else { throw failure("Missing preview: \(name)") }
            let region = CGRect(x: (preview.rect.minX * scale).rounded(), y: (preview.rect.minY * pixelSize.height / view.bounds.height).rounded(),
                                width: CGFloat(preview.image.width), height: CGFloat(preview.image.height))
            guard let full = ImageRenderer.render(image: base, marks: view.document.marks + [current]),
                  let expected = full.cropping(to: region) else { throw failure("Reference render failed: \(name)") }
            // Only the part inside the selection is ever displayed or exported.
            let visible = selectionPixels.intersection(region).offsetBy(dx: -region.minX, dy: -region.minY).integral
            let difference = try maxDifference(preview.image, expected, in: visible)
            // Long anti-aliased strokes may differ by a few levels on edge
            // pixels; geometry or obscure sampling errors fail both limits.
            let share = Double(difference.count) / Double(max(1, visible.width * visible.height))
            try require(difference.worst <= 16 && share <= 0.005,
                        "In-progress preview differs from the committed render: \(name), max \(difference.worst), pixels \(difference.count)")
            parity[name] = ["maxChannelDifference": difference.worst, "pixelsOver2": difference.count]
        }

        // Work per drag event: previous full-display render vs. mark region.
        let drag = inProgress[4].1
        let iterations = 12
        let fullStart = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<iterations { _ = ImageRenderer.render(image: base, marks: view.document.marks + [drag]) }
        let fullMs = Double(DispatchTime.now().uptimeNanoseconds - fullStart) / 1e6 / Double(iterations)
        let regionStart = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<iterations { _ = view.inProgressPreview(drag, over: composed) }
        let regionMs = Double(DispatchTime.now().uptimeNanoseconds - regionStart) / 1e6 / Double(iterations)

        // Magnifier: centred samples fill the loupe; edge samples keep their
        // position so the crosshair stays on the pointer pixel.
        let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        guard let middle = view.magnifierSample(at: center) else { throw failure("Missing centred magnifier sample") }
        try require(middle.destination == view.magnifierFrame(at: center) && middle.pixels.size == CGSize(width: 16, height: 16),
                    "Centred magnifier sample does not fill the loupe")
        let corner = CGPoint(x: 0.2, y: 0.2)
        guard let edge = view.magnifierSample(at: corner) else { throw failure("Missing edge magnifier sample") }
        let loupe = view.magnifierFrame(at: corner)
        let pixelSide = loupe.width / 16
        try require(edge.pixels.minX == 0 && edge.pixels.minY == 0 && edge.destination.maxX == loupe.maxX && edge.destination.maxY == loupe.maxY
                    && abs(edge.destination.width - edge.pixels.width * pixelSide) < 0.001,
                    "Edge magnifier stretches clipped pixels away from the pointer")
        let pointerPixelCenter = CGPoint(x: edge.destination.minX + pixelSide / 2, y: edge.destination.minY + pixelSide / 2)
        try require(abs(pointerPixelCenter.x - loupe.midX) <= pixelSide && abs(pointerPixelCenter.y - loupe.midY) <= pixelSide,
                    "Edge magnifier crosshair is not on the pointer pixel")

        // Keyboard nudge: arrow 1 pt, Shift 10 pt, clamped at display edges;
        // command, option and control combinations are left alone.
        try require(CaptureCoordinator.nudgeOffset(keyCode: 123, modifiers: []) == CGPoint(x: -1, y: 0)
                    && CaptureCoordinator.nudgeOffset(keyCode: 125, modifiers: [.shift]) == CGPoint(x: 0, y: 10)
                    && CaptureCoordinator.nudgeOffset(keyCode: 126, modifiers: [.numericPad, .function]) == CGPoint(x: 0, y: -1)
                    && CaptureCoordinator.nudgeOffset(keyCode: 124, modifiers: [.command]) == nil
                    && CaptureCoordinator.nudgeOffset(keyCode: 124, modifiers: [.option]) == nil
                    && CaptureCoordinator.nudgeOffset(keyCode: 124, modifiers: [.control]) == nil
                    && CaptureCoordinator.nudgeOffset(keyCode: 0, modifiers: []) == nil,
                    "Arrow-key mapping changed")
        var changes = 0
        view.onChange = { changes += 1 }
        let before = view.selection
        try require(view.nudgeSelection(by: CGPoint(x: 10, y: -1)) && view.selection == before.offsetBy(dx: 10, dy: -1) && changes == 1,
                    "Arrow nudge did not move the selection and relayout the chrome")
        try require(view.nudgeSelection(by: CGPoint(x: -100_000, y: 100_000))
                    && view.selection.minX == 0 && view.selection.maxY == view.bounds.maxY && view.selection.size == before.size,
                    "Arrow nudge escaped the display or resized the selection")
        view.selection = .zero
        try require(!view.nudgeSelection(by: CGPoint(x: 1, y: 0)), "Arrow nudge consumed keys without a selection")

        return [
            "cropFirstParity": slices.count,
            "smallCropReferenceMs": oldExport, "smallCropSliceMs": newExport,
            "inProgressPreviewMatchesCommittedRender": parity,
            "fixturePixels": "\(Int(pixelSize.width)) × \(Int(pixelSize.height))",
            "dragRenderFullDisplayMs": (fullMs * 10).rounded() / 10,
            "dragRenderMarkRegionMs": (regionMs * 10).rounded() / 10,
            "magnifierEdgeSampleAligned": "passed",
            "arrowNudge": "passed",
            "method": "generated fixtures and direct view calls; timings are CPU render work only, not end-to-end frame rate"
        ]
    }

    private static func mark(_ tool: MarkTool, _ points: [CGPoint], style: ObscureStyle = .mosaic, shape: ObscureShape = .rectangle, width: CGFloat = 10) -> ImageMark {
        var mark = ImageMark(tool: tool, points: points, color: .systemRed, width: width)
        mark.obscureStyle = style; mark.obscureShape = shape; mark.strength = 60
        return mark
    }
    private static func patterned(_ size: CGSize) throws -> CGImage {
        guard let c = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure("Fixture context failed") }
        let cell: CGFloat = 37
        for row in 0..<Int(size.height / cell) + 1 { for column in 0..<Int(size.width / cell) + 1 {
            c.setFillColor(CGColor(srgbRed: CGFloat(column % 9) / 8, green: CGFloat(row % 7) / 6, blue: CGFloat((row + column) % 5) / 4, alpha: 1))
            c.fill(CGRect(x: CGFloat(column) * cell, y: CGFloat(row) * cell, width: cell, height: cell))
        } }
        guard let image = c.makeImage() else { throw failure("Fixture image failed") }
        return image
    }
    private static func rgba(_ image: CGImage) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            guard let c = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure("Readback failed") }
            c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }
    /// `rect` uses top-left image coordinates, like `CGImage.cropping(to:)`.
    private static func maxDifference(_ first: CGImage, _ second: CGImage, in rect: CGRect) throws -> (worst: Int, count: Int) {
        guard first.width == second.width, first.height == second.height else { throw failure("Preview size mismatch") }
        let a = try rgba(first), b = try rgba(second)
        let area = rect.intersection(CGRect(x: 0, y: 0, width: first.width, height: first.height))
        guard !area.isNull, !area.isEmpty else { return (0, 0) }
        var worst = 0, count = 0
        // Bitmap rows are stored top-down, matching the cropping coordinates.
        for y in Int(area.minY)..<Int(area.maxY) { for x in Int(area.minX)..<Int(area.maxX) {
            let i = (y * first.width + x) * 4
            var local = 0
            for channel in 0..<4 { local = max(local, abs(Int(a[i + channel]) - Int(b[i + channel]))) }
            if local > 2 { count += 1 }
            worst = max(worst, local)
        } }
        return (worst, count)
    }
    private static func require(_ value: Bool, _ message: String) throws { if !value { throw failure(message) } }
    private static func failure(_ message: String) -> NSError { NSError(domain: "self-check.capture-render", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
