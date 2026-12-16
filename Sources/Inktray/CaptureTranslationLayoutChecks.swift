import AppKit

/// Offline acceptance of the screenshot preview, its export, and the original/translation switch.
@MainActor enum CaptureTranslationLayoutChecks {
    nonisolated private static let size = CGSize(width: 640, height: 340)
    private static let bounds = CGRect(origin: .zero, size: size)

    private struct Row {
        let text: String
        let translation: String
        let rect: CGRect

        init(_ text: String, _ translation: String, x: CGFloat, y: CGFloat) {
            self.text = text
            self.translation = translation
            let extent = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 19)])
            rect = CGRect(x: x, y: y, width: ceil(extent.width), height: ceil(extent.height))
        }

        var block: RecognizedTextBlock {
            RecognizedTextBlock(normalizedRect: CGRect(x: rect.minX / size.width, y: rect.minY / size.height,
                                                       width: rect.width / size.width, height: rect.height / size.height),
                                text: text)
        }
    }

    static func run(directory: URL) throws -> [[String: Any]] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let screen = NSScreen.main else { throw failure("找不到原生截图画布使用的显示器") }
        let rows = [Row("Display settings", "选择显示内容，并检查截图中的文字是否清晰。", x: 44, y: 82),
                    Row("Save an image", "保存图像", x: 44, y: 151),
                    Row("Keyboard shortcuts", "键盘快捷键", x: 376, y: 82),
                    Row("Magnifier", "放大镜", x: 376, y: 151)]
        var result = [[String: Any]]()
        for dark in [false, true] {
            for scale: CGFloat in [1, 2] {
                let tag = "\(dark ? "dark" : "light")-\(Int(scale))x"
                let source = try fixture(rows: rows, dark: dark, scale: scale)
                let overlay = CaptureTranslationOverlay.make(image: source, blocks: rows.map(\.block),
                                                              translatedBlocks: rows.map(\.translation))
                let view = SelectionView(image: source, screen: screen, settings: UserSettings())
                view.setFrameSize(size)
                view.selection = bounds
                view.applyTranslationOverlay(overlay)
                guard let exported = view.croppedImage(), !view.toggleTranslationOverlayVisibility(),
                      let original = view.croppedImage(), view.toggleTranslationOverlayVisibility(),
                      let restored = view.croppedImage() else { throw failure("\(tag) 无法切换原文和译文") }
                let preview = try render(scale: scale) { view.draw(view.bounds) }
                try save(original, to: directory, name: tag + "-original")
                try save(preview, to: directory, name: tag + "-preview")
                try save(exported, to: directory, name: tag + "-export")
                let originalPixels = try Pixels(original, scale: scale), exportPixels = try Pixels(exported, scale: scale)
                try check(try Pixels(source, scale: scale).bytes == originalPixels.bytes, "\(tag) 切回原文后像素不同")
                try check(try Pixels(restored, scale: scale).bytes == exportPixels.bytes, "\(tag) 再次显示译文后像素不同")
                let previewPixels = try Pixels(preview, scale: scale)
                var measurements = try inspect(exportPixels, rows: rows, dark: dark)
                _ = try inspect(previewPixels, rows: rows, dark: dark)
                let left = CGRect(x: 35, y: 66, width: 230, height: 247)
                let previewBands = previewPixels.inkBands(in: left, dark: dark)
                let exportBands = exportPixels.inkBands(in: left, dark: dark)
                try check(previewBands.count == exportBands.count && zip(previewBands, exportBands).allSatisfy {
                    abs($0.minY - $1.minY) <= 2.5 && abs($0.maxX - $1.maxX) <= 3
                }, "\(tag) 预览与导出的换行或位置不同，预览 \(previewBands)，导出 \(exportBands)")
                let bottom = Row("Save the file", "请检查文件名再保存到目录", x: 44, y: size.height - 29)
                let bottomImage = try fixture(rows: [bottom], dark: dark, scale: scale)
                func edgeVariant(_ suffix: String) throws -> Pixels {
                    let candidate = CaptureTranslationOverlay.make(image: bottomImage, blocks: [bottom.block],
                                                                   translatedBlocks: [bottom.translation + suffix])
                    guard let image = candidate.composited(onto: bottomImage, pointScale: scale) else { throw failure("底边导出失败") }
                    return try Pixels(image, scale: scale)
                }
                let edgeA = try edgeVariant("未"), edgeB = try edgeVariant("末")
                try check(edgeA.bytes != edgeB.bytes, "\(tag) 两种句尾产生相同图像，底部译文可能被截断")
                measurements["shortenedParagraphAnchorOffsetPoints"] = try shortenedParagraph(dark: dark, scale: scale)
                measurements["multilinePitchPoints"] = try [26, 34].map { try multilinePitch($0, dark: dark, scale: scale) }
                measurements["case"] = tag
                measurements["originalTogglePixelExact"] = true
                measurements["bottomSuffixVisible"] = true
                let partial = overlay.updating([1], translations: [""])
                view.applyTranslationOverlay(partial)
                guard let partialImage = view.croppedImage() else { throw failure("\(tag) 无法显示分批译文") }
                let partialPixels = try Pixels(partialImage, scale: scale)
                let pending = rows[1].rect
                try check(partialPixels.bluePixels(in: pending) == originalPixels.bluePixels(in: pending) &&
                          partialPixels.bluePixels(in: rows[0].rect) == 0,
                          "\(tag) 分批显示覆盖了等待中的原文，或没有覆盖已完成的段落")
                let point = CGPoint(x: rows[2].rect.midX, y: rows[2].rect.midY)
                try check(view.translationHit(at: point)?.index == 2, "\(tag) 等待中的段落导致后续译文命中索引错位")
                measurements["pendingOriginalAndHitIndexPreserved"] = true
                view.applyTranslationOverlay(.unpositioned(sourceText: "Screenshot", translatedText: "截图"))
                guard let unpositioned = view.croppedImage() else { throw failure("无坐标译文不能导出原图") }
                try check(!view.toggleTranslationOverlayVisibility() && view.presentation.hasTranslationOverlay &&
                          view.presentation.translationActionTitle == "在翻译窗口查看译文", "无坐标的结果应可查看且不应显示在原图上")
                try check(try Pixels(unpositioned, scale: scale).bytes == originalPixels.bytes, "无坐标译文修改了导出原图")
                measurements["unpositionedExportPixelExact"] = true
                result.append(measurements)
            }
        }
        return result
    }

    private static func shortenedParagraph(dark: Bool, scale: CGFloat) throws -> CGFloat {
        let paragraph = [Row("Display options", "", x: 44, y: 82), Row("for this capture", "", x: 44, y: 110),
                         Row("on your screen", "", x: 44, y: 138)]
        let next = Row("Save to clipboard", "复制图像", x: 44, y: 210)
        let right = [Row("Keyboard shortcuts", "键盘快捷键", x: 376, y: 82), Row("Magnifier", "放大镜", x: 376, y: 210)]
        let source = try fixture(rows: paragraph + [next] + right, dark: dark, scale: scale)
        let lines = paragraph.map { $0.block.normalizedRect }
        let combined = RecognizedTextBlock(normalizedRect: lines.reduce(CGRect.null) { $0.union($1) },
                                           text: paragraph.map(\.text).joined(separator: "\n"), lineRects: lines)
        let overlay = CaptureTranslationOverlay.make(image: source, blocks: [combined, next.block] + right.map(\.block),
                                                     translatedBlocks: ["显示", next.translation] + right.map(\.translation))
        guard let output = overlay.composited(onto: source, pointScale: scale) else { throw failure("短译文导出失败") }
        let pixels = try Pixels(output, scale: scale)
        let left = pixels.inkBands(in: CGRect(x: 36, y: 72, width: 225, height: 185), dark: dark)
        let side = pixels.inkBands(in: CGRect(x: 368, y: 72, width: 225, height: 185), dark: dark)
        try check(left.count == 2 && side.count == 2, "三行原文缩为一行后应只看到两段和两项右栏文字")
        let shift = side[1].minY - left[1].minY
        try check(abs(shift) <= 2 && abs(left[1].minY - next.rect.minY) <= 3,
                  "前段缩短后移动了下一段，实际位置偏移 \(shift) pt")
        try check(zip(side, right).allSatisfy { abs($0.minY - $1.rect.minY) <= 3 },
                  "独立右栏因左栏缩短而移动：\(side)")
        return shift
    }

    private static func multilinePitch(_ pitch: CGFloat, dark: Bool, scale: CGFloat) throws -> CGFloat {
        let first = Row("Display options", "", x: 44, y: 82), second = Row("for this capture", "", x: 44, y: 82 + pitch)
        let original = try fixture(rows: [first, second], dark: dark, scale: scale)
        let lines = [first.block.normalizedRect, second.block.normalizedRect]
        let block = RecognizedTextBlock(normalizedRect: lines[0].union(lines[1]), text: first.text + "\n" + second.text,
                                        lineRects: lines)
        let overlay = CaptureTranslationOverlay.make(image: original, blocks: [block], translatedBlocks: ["画面设置\n画面设置"])
        guard let image = overlay.composited(onto: original, pointScale: scale) else { throw failure("多行段落导出失败") }
        let bands = try Pixels(image, scale: scale).inkBands(in: CGRect(x: 36, y: 70, width: 220, height: 145), dark: dark)
        let expected = second.rect.minY - first.rect.minY
        try check(bands.count == 2 && abs((bands[1].minY - bands[0].minY) - expected) <= 1,
                  "段落译文没有保留原行距 \(expected)pt：\(bands)")
        return expected
    }

    private static func inspect(_ pixels: Pixels, rows: [Row], dark: Bool) throws -> [String: Any] {
        let left = pixels.inkBands(in: CGRect(x: 35, y: 66, width: 230, height: 247), dark: dark)
        let right = pixels.inkBands(in: CGRect(x: 368, y: 66, width: 215, height: 247), dark: dark)
        try check(left.count >= 3 && right.count == 2, "左列应自然换行，右列应保留两行。左 \(left)，右 \(right)")
        let wrapped = left.dropLast(), next = left[left.count - 1]
        try check(abs(next.minY - rows[1].rect.minY) <= 3, "前段换行后移动了原文下一段：\(next)")
        let sourceGap = rows[1].rect.minY - rows[0].rect.maxY
        try check(wrapped.map(\.height).max()! >= rows[0].rect.height * 0.45, "可用留白充足时译文字号过小：\(wrapped)")
        for band in wrapped {
            try check(band.minX >= rows[0].rect.minX - 1 && band.maxX <= rows[0].rect.maxX + 1,
                      "长译文越过原文宽度：\(band)")
            try check(band.minY >= rows[0].rect.minY - 1 && band.maxY <= rows[0].rect.maxY + sourceGap / 2 + 1,
                      "长译文超出原段和可用留白：\(band)")
        }
        let visibleGap = next.minY - wrapped.last!.maxY
        try check(visibleGap >= sourceGap / 2 - 2, "长译文占用过多段间留白：\(visibleGap)pt，原框留白 \(sourceGap)pt")
        for (index, band) in right.enumerated() {
            let anchor = rows[index + 2].rect
            try check(abs(band.minX - anchor.minX) <= 3 && band.minY >= anchor.minY - 1 && band.minY <= anchor.minY + 9,
                      "另一栏受到换行影响：\(band)，原框 \(anchor)")
        }
        try check(abs(left[0].minX - rows[0].rect.minX) <= 3 && abs(left[0].minY - rows[0].rect.minY) <= 9,
                  "首行偏离原文：\(left[0])")
        let residual = rows.reduce(0) { $0 + pixels.bluePixels(in: $1.rect) }
        try check(residual == 0, "原文颜色仍出现在译文或移走的行下方：\(residual) 像素")
        return ["wrappedLines": wrapped.count, "sourceGapPoints": sourceGap, "visibleGapPoints": visibleGap,
                "rightColumnTopPoints": right.map(\.minY), "sourceColorPixelsRemaining": residual]
    }

    private static func fixture(rows: [Row], dark: Bool, scale: CGFloat) throws -> CGImage {
        try render(scale: scale) {
            NSColor(white: dark ? 0.15 : 0.98, alpha: 1).setFill()
            NSBezierPath(rect: bounds).fill()
            let heading = NSColor(white: dark ? 0.9 : 0.18, alpha: 1)
            ("InkTray" as NSString).draw(at: CGPoint(x: 44, y: 20),
                                          withAttributes: [.font: NSFont.systemFont(ofSize: 20, weight: .semibold), .foregroundColor: heading])
            NSColor(white: dark ? 0.30 : 0.84, alpha: 1).setFill()
            NSBezierPath(rect: CGRect(x: 44, y: 59, width: size.width - 88, height: 1)).fill()
            NSBezierPath(rect: CGRect(x: 336, y: 80, width: 1, height: 185)).fill()
            let sourceInk = dark ? NSColor(srgbRed: 0.44, green: 0.69, blue: 0.99, alpha: 1)
                                 : NSColor(srgbRed: 0.1, green: 0.35, blue: 0.66, alpha: 1)
            for row in rows {
                (row.text as NSString).draw(at: row.rect.origin, withAttributes: [.font: NSFont.systemFont(ofSize: 19), .foregroundColor: sourceInk])
            }
        }
    }

    private static func render(scale: CGFloat, draw: () -> Void) throws -> CGImage {
        let w = Int(size.width * scale), h = Int(size.height * scale)
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw failure("无法建立验收画布") }
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { throw failure("无法导出验收画布") }
        return image
    }

    private struct Pixels {
        let bytes: [UInt8], width: Int
        let scale: CGFloat

        init(_ image: CGImage, scale: CGFloat) throws {
            width = image.width; self.scale = scale
            let width = image.width, height = image.height
            var rgba = [UInt8](repeating: 0, count: width * height * 4)
            try rgba.withUnsafeMutableBytes { data in
                let flags = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
                guard let ctx = CGContext(data: data.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: flags)
                else { throw failure("无法读取验收像素") }
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            bytes = rgba
        }

        func bluePixels(in area: CGRect) -> Int {
            var found = 0
            for y in Int(area.minY * scale)..<Int(area.maxY * scale) {
                for x in Int(area.minX * scale)..<Int(area.maxX * scale) {
                    let i = (y * width + x) * 4
                    if Int(bytes[i + 2]) - Int(bytes[i]) > 40 { found += 1 }
                }
            }
            return found
        }

        func inkBands(in area: CGRect, dark: Bool) -> [CGRect] {
            var bands: [CGRect] = []
            for y in Int(area.minY * scale)..<Int(area.maxY * scale) {
                var line = CGRect.null
                for x in Int(area.minX * scale)..<Int(area.maxX * scale) {
                    let i = (y * width + x) * 4, r = Int(bytes[i]), b = Int(bytes[i + 2])
                    let ink = abs(r - b) < 30 && (dark ? r > 145 : r < 105)
                    if ink {
                        line = line.union(CGRect(x: x, y: y, width: 1, height: 1))
                    }
                }
                guard !line.isNull else { continue }
                if let previous = bands.last, line.minY - previous.maxY < scale {
                    bands[bands.count - 1] = previous.union(line)
                } else { bands.append(line) }
            }
            return bands.map { CGRect(x: $0.minX / scale, y: $0.minY / scale, width: $0.width / scale, height: $0.height / scale) }
        }
    }

    private static func save(_ image: CGImage, to directory: URL, name: String) throws {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw failure("PNG 编码失败") }
        try data.write(to: directory.appendingPathComponent(name + ".png"))
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw failure(message) }
    }

    nonisolated private static func failure(_ message: String) -> NSError {
        NSError(domain: "CaptureTranslationLayoutChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
