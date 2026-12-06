import AppKit

struct CaptureTranslatedBlock: Equatable, Sendable {
    /// Normalized rectangle in top-left origin [0, 1] relative to the cropped selection image.
    let normalizedRect: CGRect
    var lineRects: [CGRect] = []
    let sourceText: String
    let translatedText: String
    let backgroundRed: CGFloat
    let backgroundGreen: CGFloat
    let backgroundBlue: CGFloat

    var backgroundLuminance: CGFloat {
        0.2126 * backgroundRed + 0.7152 * backgroundGreen + 0.0722 * backgroundBlue
    }

    var backgroundColor: NSColor {
        NSColor(srgbRed: backgroundRed, green: backgroundGreen, blue: backgroundBlue, alpha: 1)
    }

    var foregroundColor: NSColor {
        backgroundLuminance > 0.55
            ? NSColor(srgbRed: 0.09, green: 0.09, blue: 0.11, alpha: 1)
            : NSColor(srgbRed: 0.96, green: 0.96, blue: 0.98, alpha: 1)
    }
}

struct CaptureTranslationOverlay: Equatable, Sendable {
    let blocks: [CaptureTranslatedBlock]
    let sourceText: String
    let translatedText: String
    var sourceLanguage = "auto"
    var targetLanguage = "auto"

    var isEmpty: Bool {
        blocks.isEmpty && translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func make(image: CGImage, blocks: [RecognizedTextBlock], translatedBlocks: [String], sourceText: String? = nil) -> CaptureTranslationOverlay {
        let sampler = BackgroundSampler(image: image)
        let items: [CaptureTranslatedBlock] = zip(blocks, translatedBlocks).map { block, translated in
            let rgb = sampler.sampleBorder(ofNormalizedRect: block.normalizedRect)
            return CaptureTranslatedBlock(
                normalizedRect: block.normalizedRect,
                lineRects: block.sourceLineRects,
                sourceText: block.text,
                translatedText: translated,
                backgroundRed: rgb.r,
                backgroundGreen: rgb.g,
                backgroundBlue: rgb.b
            )
        }
        return CaptureTranslationOverlay(
            blocks: items,
            sourceText: sourceText ?? blocks.map(\.text).joined(separator: "\n"),
            translatedText: translatedBlocks.joined(separator: "\n")
        )
    }

    static func fallback(sourceText: String, translatedText: String) -> CaptureTranslationOverlay {
        CaptureTranslationOverlay(blocks: [], sourceText: sourceText, translatedText: translatedText)
    }

    func layout(for size: CGSize) -> CaptureTranslationLayout {
        CaptureTranslationLayout(blocks: blocks, size: size)
    }

    /// Preview and exported pixels use the same point-space line breaks.
    func draw(in rect: CGRect, scale: CGFloat = 1, layout prepared: CaptureTranslationLayout? = nil) {
        guard !isEmpty, scale > 0, !rect.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        let size = prepared?.size ?? CGSize(width: rect.width / scale, height: rect.height / scale)
        guard size.width > 0, size.height > 0 else { return }
        context.scaleBy(x: rect.width / size.width, y: rect.height / size.height)
        if blocks.isEmpty {
            drawFallbackCard(in: CGRect(origin: .zero, size: size), scale: 1)
        } else if let prepared {
            prepared.draw(in: context)
        } else {
            layout(for: size).draw(in: context)
        }
    }

    func composited(onto image: CGImage, pointScale: CGFloat = 1, layout: CaptureTranslationLayout? = nil) -> CGImage? {
        guard !isEmpty else { return image }
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let pixels = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(image, in: pixels)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        draw(in: pixels, scale: pointScale, layout: layout)
        return context.makeImage()
    }

    private func drawFallbackCard(in bounds: CGRect, scale: CGFloat) {
        let text = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let margin = min(10 * scale, min(bounds.width, bounds.height) * 0.08)
        let card = bounds.insetBy(dx: margin, dy: margin)
        guard card.width >= 20 * scale, card.height >= 20 * scale else { return }

        let radius = min(10 * scale, min(card.width, card.height) / 5)
        let path = NSBezierPath(roundedRect: card, xRadius: radius, yRadius: radius)
        NSColor(white: 0.08, alpha: 0.88).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.16).setStroke()
        path.lineWidth = max(0.75, 1 * scale)
        path.stroke()

        let padding = min(14 * scale, min(card.width, card.height) * 0.14)
        let textArea = card.insetBy(dx: padding, dy: padding)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = 3 * scale

        let minFont = 11 * scale
        var fontSize = min(18 * scale, max(minFont, card.height * 0.12))
        var measured = measure(text, fontSize: fontSize, width: textArea.width, paragraph: paragraph)
        while fontSize > minFont && measured.height > textArea.height {
            fontSize = max(minFont, fontSize * 0.9)
            measured = measure(text, fontSize: fontSize, width: textArea.width, paragraph: paragraph)
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
            .foregroundColor: NSColor(white: 0.97, alpha: 1),
            .paragraphStyle: paragraph
        ]
        (text as NSString).draw(with: textArea, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
    }

    private func measure(_ text: String, fontSize: CGFloat, width: CGFloat, paragraph: NSParagraphStyle) -> CGSize {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
            .paragraphStyle: paragraph
        ]
        return (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin],
            attributes: attrs
        ).size
    }
}

private struct BackgroundSampler {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    init(image: CGImage) {
        let maxSide = 256
        let scale = min(1.0, Double(maxSide) / Double(max(1, max(image.width, image.height))))
        let w = max(1, Int((Double(image.width) * scale).rounded()))
        let h = max(1, Int((Double(image.height) * scale).rounded()))
        width = w; height = h
        var buffer = [UInt8](repeating: 255, count: w * h * 4)
        if let context = CGContext(
            data: &buffer, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        bytes = buffer
    }

    /// Samples pixels just along the perimeter of the normalized top-left rectangle
    /// and returns the median RGB to avoid bias from text strokes inside the box.
    func sampleBorder(ofNormalizedRect rect: CGRect) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let minX = max(0, min(width - 1, Int((rect.minX * CGFloat(width)).rounded(.down))))
        let maxX = max(0, min(width - 1, Int((rect.maxX * CGFloat(width)).rounded(.up))))
        let minY = max(0, min(height - 1, Int((rect.minY * CGFloat(height)).rounded(.down))))
        let maxY = max(0, min(height - 1, Int((rect.maxY * CGFloat(height)).rounded(.up))))

        let topY = max(0, minY - 1)
        let bottomY = min(height - 1, maxY + 1)
        let leftX = max(0, minX - 1)
        let rightX = min(width - 1, maxX + 1)

        var rs: [UInt8] = [], gs: [UInt8] = [], bs: [UInt8] = []
        let steps = 6
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let x = minX + Int((CGFloat(maxX - minX) * t).rounded())
            let y = minY + Int((CGFloat(maxY - minY) * t).rounded())
            appendPixel(x: x, y: topY, rs: &rs, gs: &gs, bs: &bs)
            appendPixel(x: x, y: bottomY, rs: &rs, gs: &gs, bs: &bs)
            appendPixel(x: leftX, y: y, rs: &rs, gs: &gs, bs: &bs)
            appendPixel(x: rightX, y: y, rs: &rs, gs: &gs, bs: &bs)
        }
        guard !rs.isEmpty else { return (1, 1, 1) }
        rs.sort(); gs.sort(); bs.sort()
        let mid = rs.count / 2
        return (CGFloat(rs[mid]) / 255, CGFloat(gs[mid]) / 255, CGFloat(bs[mid]) / 255)
    }

    private func appendPixel(x: Int, y: Int, rs: inout [UInt8], gs: inout [UInt8], bs: inout [UInt8]) {
        guard x >= 0, x < width, y >= 0, y < height else { return }
        let idx = (y * width + x) * 4
        rs.append(bytes[idx]); gs.append(bytes[idx + 1]); bs.append(bytes[idx + 2])
    }
}
