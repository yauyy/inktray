import AppKit

/// Generated bitmap checks exercise the same preparation and Vision request as
/// production, without screen capture, user settings, or external services.
@MainActor enum SystemOCRChecks {
    static func run(directory: URL) throws -> [String: Any] {
        let mixed = try fixture(lines: ["截图翻译 Screenshot OCR", "订单编号 48271359", "金额 ¥128.50 / API v1.2"], fontSize: 22)
        let small = try fixture(lines: ["截图翻译 4827 Screenshot OCR", "金额 128.50 元 / API v1.2"], fontSize: 9, size: CGSize(width: 700, height: 200))
        let transparent = try fixture(lines: ["截图翻译 Screenshot OCR", "订单编号 48271359"], fontSize: 22, transparent: true)
        let whiteText = try fixture(lines: ["Screenshot OCR 48271359"], fontSize: 22, transparent: true, foreground: .white)
        let english = try fixture(lines: ["Screenshot translation settings", "HTTP 404 / v1.2.3 / order_id=4827"], fontSize: 18)
        var recognized: [String: String] = [:]
        for (name, image, language) in [("mixed", mixed, "auto"), ("small", small, "auto"), ("transparent", transparent, "auto"),
                                         ("transparent-white", whiteText, "auto"), ("english", english, "en")] {
            let text = try SystemOCR.recognize(image, languageHint: language)
            recognized[name] = text
            let expected = name == "small" ? ["截图翻译", "4827", "128.50", "Screenshot"] :
                name == "english" ? ["Screenshot translation settings", "404", "order_id=4827"] :
                name == "transparent-white" ? ["Screenshot OCR", "48271359"] : ["截图翻译", "Screenshot OCR", "48271359"]
            for token in expected { try require(text.contains(token), "\(name) lost expected text: \(token); got \(text)") }
            if let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                try data.write(to: directory.appendingPathComponent("ocr-\(name).png"))
            }
        }
        let supported = ["en-US", "zh-Hans", "zh-Hant", "ja-JP", "ko-KR", "fr-FR", "de-DE"]
        try require(SystemOCR.languages(for: "ja", supported: supported) == ["ja-JP", "en-US"], "Japanese language hint was ignored")
        try require(SystemOCR.languages(for: "zh-Hant", supported: supported) == ["zh-Hant", "en-US"], "Traditional Chinese language hint was ignored")
        let large = try fixture(lines: ["Screenshot OCR 48271359"], fontSize: 22, size: CGSize(width: 2400, height: 600))
        try require(SystemOCR.preparationScale(for: large) == 1, "Large images were unnecessarily upscaled")
        let prepared = SystemOCR.preparedImage(large)
        try require(prepared.width == large.width + 32 && prepared.height == large.height + 32, "Large image pixels were downscaled")
        // The caller supplies the composited bitmap. Preparation cannot reveal
        // a line covered by an opaque redaction in that bitmap.
        let hidden = try fixture(lines: ["PRIVATE 975319"], fontSize: 22, redact: true)
        try require(!(try SystemOCR.recognize(hidden)).contains("975319"), "OCR revealed an opaque redaction")

        // Block coordinate mapping and paragraph grouping for in-place screenshot translation.
        let blocks = try SystemOCR.recognizeBlocks(english, languageHint: "en", mergeParagraphs: true)
        try require(!blocks.isEmpty && blocks.allSatisfy { $0.normalizedRect.minX >= 0 && $0.normalizedRect.minY >= 0 && $0.normalizedRect.maxX <= 1 && $0.normalizedRect.maxY <= 1 },
                    "OCR block bounding boxes were outside normalized [0, 1] bounds")
        let mapped = SystemOCR.normalizedTopLeftRect(
            fromVisionBox: CGRect(x: 16.0 / 232.0, y: 16.0 / 132.0, width: 200.0 / 232.0, height: 100.0 / 132.0),
            originalSize: CGSize(width: 100, height: 50), scale: 2, padding: 16
        )
        try require(abs(mapped.minX) < 0.001 && abs(mapped.minY) < 0.001 && abs(mapped.width - 1) < 0.001 && abs(mapped.height - 1) < 0.001,
                    "Prepared-image padding/scale coordinate inverse was inaccurate: \(mapped)")
        let lines = [
            RecognizedTextBlock(normalizedRect: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.06), text: "First line"),
            RecognizedTextBlock(normalizedRect: CGRect(x: 0.1, y: 0.18, width: 0.45, height: 0.06), text: "second line"),
            RecognizedTextBlock(normalizedRect: CGRect(x: 0.1, y: 0.6, width: 0.4, height: 0.06), text: "Separate block")
        ]
        let merged = SystemOCR.mergeParagraphBlocks(lines)
        try require(merged.count == 2 && merged[0].text == "First line second line" && merged[1].text == "Separate block",
                    "Paragraph block merging grouped unrelated lines or missed adjacent lines")
        func listRow(_ text: String, x: CGFloat, y: CGFloat) -> RecognizedTextBlock {
            RecognizedTextBlock(normalizedRect: CGRect(x: x, y: y, width: 0.28, height: 0.04), text: text)
        }
        let wrappedItem = listRow("5. Preserve every", x: 0.08, y: 0.10)
        let itemContinuation = listRow("line in the list.", x: 0.10, y: 0.15)
        let nextItem = listRow("６．保存结果", x: 0.08, y: 0.20)
        let firstBullet = listRow("• First note", x: 0.60, y: 0.10)
        let secondBullet = listRow("- Second note", x: 0.60, y: 0.15)
        let list = SystemOCR.mergeParagraphBlocks([wrappedItem, firstBullet, itemContinuation, secondBullet, nextItem])
        try require(list.count == 4 &&
                    list.contains(where: { $0.text == "5. Preserve every line in the list." &&
                        $0.sourceLineRects == [wrappedItem.normalizedRect, itemContinuation.normalizedRect] }) &&
                    [nextItem, firstBullet, secondBullet].allSatisfy { entry in
                        list.contains(where: { $0.text == entry.text && $0.sourceLineRects == [entry.normalizedRect] })
                    }, "List merging combined separate items or detached a wrapped line from its original item")
        let local = SystemOCR.locateModelText("First  line\nsecond line\n\nSeparate block", using: lines)
        try require(local?.first?.text == "First  line\nsecond line" &&
                    local?.first?.sourceLineRects == Array(lines.prefix(2)).map(\.normalizedRect),
                    "Positioned model text lost its original whitespace or line rectangles")
        try require(SystemOCR.locateModelText("First line second line", using: lines) == nil &&
                    SystemOCR.locateModelText("First line third line Separate block", using: lines) == nil,
                    "Positioned unrelated or incomplete model text")
        let passage = [RecognizedTextBlock(normalizedRect: lines[0].normalizedRect, text: "The reading cost 12 dollars.")]
        try require(SystemOCR.locateModelText("The reeding cost 12 dollars。", using: passage)?.first?.text == "The reeding cost 12 dollars。" &&
                    SystemOCR.locateModelText("The reading cost 17 dollars.", using: passage) == nil,
                    "OCR text alignment mishandled a typographic variant, a local correction or a conflicting number")
        let lookalike = [RecognizedTextBlock(normalizedRect: lines[0].normalizedRect,
                                             text: "Enable Al credit overages to use your Al credits before using Al quota.")]
        let correctedLookalike = "Enable AI credit overages to use your AI credits before using AI quota."
        try require(SystemOCR.locateModelText(correctedLookalike, using: lookalike)?.first?.text == correctedLookalike &&
                    SystemOCR.locateModelText("Enable XY credit overages to use your Al credits before using Al quota.", using: lookalike) == nil,
                    "OCR text alignment mishandled repeated I/l lookalikes or allowed adjacent mismatches")

        // Target-language guard: Chinese text with code tokens under auto -> zh-Hans must not be reverse-translated to English.
        try require(EngineClient.isAlreadyTargetLanguage(
            "PinChecks.swift 新增 checkScrollZoom 夹具自检，覆盖未选中拦截、离散滚轮与自然滚动方向。",
            source: "auto", target: "zh-Hans"
        ), "Simplified Chinese text with code identifiers was not recognized as already zh-Hans")
        try require(!EngineClient.isAlreadyTargetLanguage(
            "Hello world, this is a test",
            source: "auto", target: "zh-Hans"
        ), "English sentence was wrongly skipped for zh-Hans translation")
        try require(!EngineClient.isAlreadyTargetLanguage(
            "Hello world，这是测试",
            source: "auto", target: "zh-Hans"
        ), "Mixed English/Chinese sentence was wrongly skipped for zh-Hans translation")
        let zhPrompt = EngineClient.translationSystemPrompt(source: "auto", target: "zh-Hans", domain: "通用领域", customInstruction: "")
        try require(zhPrompt.contains("Simplified Chinese") && zhPrompt.contains("NEVER output English"),
                    "Translation prompt lacked explicit target-language guard")
        try require(EngineClient.parseTranslatedJSONArray("```json\n[\"你好\", \"世界\"]\n```", expectedCount: 2) == ["你好", "世界"],
                    "Batch block translation JSON parser failed on fenced JSON array")
        try require(EngineClient.parseTranslatedJSONArray("[\"你好\", \"世界\"", expectedCount: 2) == ["你好", "世界"],
                    "Batch block translation JSON parser failed when trailing bracket was omitted")
        var streamParser = EngineClient.StreamingJSONStringArrayParser()
        try require(streamParser.feed("```json\n[\"第一").isEmpty &&
                    streamParser.feed("段 \\\"A\\\"").isEmpty &&
                    streamParser.feed("\", \"第二段\"").count == 2 &&
                    streamParser.hasCompleteElements && !streamParser.isInvalid,
                    "Streaming JSON array parser failed on incremental chunks or omitted closing bracket")

        return ["mixedChineseEnglishNumbers": "passed", "ninePixelText": "passed", "transparentBlackAndWhiteText": "passed",
                "explicitLanguageHints": "passed", "largeImageKeepsOriginalResolution": "passed", "opaqueRedactionPreserved": "passed",
                "inPlaceBlockBoundsAndMerging": "passed", "targetLanguageGuardAndBatchParser": "passed",
                "recognizedFixtures": recognized, "realUserScreenshotAccuracy": "not measured: no original error sample supplied"]
    }

    private static func fixture(lines: [String], fontSize: CGFloat, size: CGSize = CGSize(width: 700, height: 230),
                                transparent: Bool = false, foreground: NSColor = .black, redact: Bool = false) throws -> CGImage {
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure("Could not create OCR fixture") }
        if !transparent { context.setFillColor(NSColor.white.cgColor); context.fill(CGRect(origin: .zero, size: size)) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        var y = size.height - 70
        for line in lines {
            (line as NSString).draw(at: CGPoint(x: 24, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: foreground])
            y -= fontSize + 35
        }
        NSGraphicsContext.restoreGraphicsState()
        if redact { context.setFillColor(NSColor.black.cgColor); context.fill(CGRect(x: 0, y: size.height - 80, width: size.width, height: 60)) }
        guard let image = context.makeImage() else { throw failure("Could not finish OCR fixture") }
        return image
    }
    private static func require(_ condition: Bool, _ message: String) throws { if !condition { throw failure(message) } }
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "self-check.system-ocr", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
