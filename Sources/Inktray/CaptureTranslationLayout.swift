import AppKit
import CoreText

/// All geometry is relative to the top-left of the selection, in screen points.
struct CaptureTranslationLayout {
    let size: CGSize
    private let sources: [Source]
    private let paragraphs: [PlacedText?]

    init(blocks: [CaptureTranslatedBlock], size: CGSize) {
        self.size = size
        let bounds = CGRect(origin: .zero, size: size)
        let sources = blocks.enumerated().compactMap { Source(index: $0.offset, block: $0.element, in: bounds) }
        self.sources = sources

        paragraphs = sources.map { source in
            // Pending paragraphs still reserve space so an earlier batch
            // cannot cover their original text or jump when they finish.
            guard !source.block.translatedText.isEmpty else { return nil }
            var frame = source.box.insetBy(dx: 0, dy: source.verticalInset)
            var text = source.typeset(factor: 1)
            if text.height > frame.height {
                // Use at most one extra line of space, keeping half the original gap.
                // The next block always starts at its own anchor.
                let nextTop = sources.lazy.map(\.box).filter { box in
                    box.minY > source.box.minY && box.maxX > source.box.minX && box.minX < source.box.maxX
                }.map(\.minY).min() ?? bounds.maxY
                let gap = max(0, nextTop - source.box.maxY)
                frame.size.height += min(gap / 2, source.pitch)
            }
            if text.height > frame.height || text.width > frame.width {
                // Fit the wrapped translation without shifting neighbouring content.
                var low: CGFloat = 0, high: CGFloat = 1
                for _ in 0..<12 {
                    let factor = (low + high) / 2
                    let candidate = source.typeset(factor: factor)
                    if candidate.height <= frame.height && candidate.width <= frame.width {
                        low = factor
                        text = candidate
                    } else {
                        high = factor
                    }
                }
            }
            return PlacedText(frame: frame, text: text, color: source.block.foregroundColor)
        }
    }

    func paragraph(at point: CGPoint) -> (index: Int, frame: CGRect)? {
        for index in sources.indices.reversed() {
            let source = sources[index]
            var frame = source.box
            if let placed = paragraphs[index] {
                var ink = placed.frame
                ink.size.height = min(ink.height, placed.text.height)
                frame = frame.union(ink)
            }
            if frame.contains(point) { return (source.index, frame) }
        }
        return nil
    }

    func draw(in context: CGContext) {
        // Erase the source ink before drawing any translated text.
        for source in sources where !source.block.translatedText.isEmpty {
            context.setFillColor(source.block.backgroundColor.cgColor)
            for row in source.rows {
                // Vision can leave the outer antialiased pixels just outside its line box.
                let bleed = min(1.5, row.height * 0.08)
                context.fill(row.insetBy(dx: -bleed, dy: -bleed))
            }
        }
        for case let paragraph? in paragraphs {
            context.saveGState()
            context.clip(to: paragraph.frame)
            context.translateBy(x: paragraph.frame.minX, y: paragraph.frame.minY)
            context.scaleBy(x: 1, y: -1)
            context.textMatrix = .identity
            context.setFillColor(paragraph.color.cgColor)
            for (line, baseline) in paragraph.text.lines {
                context.textPosition = CGPoint(x: 0, y: -baseline)
                CTLineDraw(line, context)
            }
            context.restoreGState()
        }
    }

    private struct PlacedText {
        let frame: CGRect
        let text: TypesetText
        let color: NSColor
    }

    private struct Source {
        let index: Int
        let block: CaptureTranslatedBlock
        let box: CGRect
        let rows: [CGRect]
        let fontSize: CGFloat
        let verticalInset: CGFloat
        let pitch: CGFloat

        init?(index: Int, block: CaptureTranslatedBlock, in bounds: CGRect) {
            func denormalize(_ r: CGRect) -> CGRect {
                CGRect(x: r.minX * bounds.width, y: r.minY * bounds.height,
                       width: r.width * bounds.width, height: r.height * bounds.height).intersection(bounds)
            }
            let box = denormalize(block.normalizedRect)
            guard !box.isEmpty else { return nil }
            let lines = block.lineRects.map(denormalize).filter { !$0.isEmpty }.sorted { $0.minY < $1.minY }
            self.index = index
            self.block = block
            self.box = box
            rows = lines.isEmpty ? [box] : lines
            let heights = rows.map(\.height).sorted()
            let rowHeight = heights[heights.count / 2]
            // Vision includes leading in its line boxes. The width of the recognized
            // source text also gives us a point-size estimate, even across scripts.
            let referenceSize: CGFloat = 16
            let reference = NSFont.systemFont(ofSize: referenceSize)
            let original = block.sourceText.split(whereSeparator: \.isNewline).joined(separator: " ")
            let advance = (original as NSString).size(withAttributes: [.font: reference]).width
            let originalWidth = rows.reduce(CGFloat.zero) { $0 + $1.width }
            let estimate = advance > 0 ? referenceSize * originalWidth / advance : rowHeight
            fontSize = min(rowHeight, max(rowHeight * 0.55, estimate))
            verticalInset = min(rowHeight * 0.12, (rowHeight - fontSize) / 2)
            let deltas = zip(rows, rows.dropFirst()).map { $1.minY - $0.minY }.filter { $0 > 0 }.sorted()
            pitch = deltas.isEmpty ? fontSize * 1.22 : deltas[deltas.count / 2]
        }

        func typeset(factor: CGFloat) -> TypesetText {
            TypesetText(block.translatedText, fontSize: fontSize * factor, width: box.width, pitch: pitch * factor)
        }
    }

    private struct TypesetText {
        var lines: [(CTLine, CGFloat)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0

        init(_ text: String, fontSize: CGFloat, width limit: CGFloat, pitch: CGFloat) {
            let string = text.trimmingCharacters(in: .whitespacesAndNewlines) as NSString
            let font = NSFont.systemFont(ofSize: fontSize)
            let attr = NSAttributedString(string: string as String, attributes: [
                .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
            ])
            let typesetter = CTTypesetterCreateWithAttributedString(attr)
            var offset = 0, baseline: CGFloat = 0
            while offset < string.length {
                var count = CTTypesetterSuggestLineBreak(typesetter, offset, Double(limit))
                if count == 0 { count = string.rangeOfComposedCharacterSequence(at: offset).length }
                let line = CTTypesetterCreateLine(typesetter, CFRange(location: offset, length: count))
                let ink = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
                let ascent = ink.isEmpty ? font.capHeight : max(0, ink.maxY)
                let descent = ink.isEmpty ? 0 : max(0, -ink.minY)
                baseline = lines.isEmpty ? ascent : max(baseline + pitch, height + ascent)
                height = baseline + descent
                width = max(width, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)))
                lines.append((line, baseline))
                offset += count
            }
        }
    }
}
