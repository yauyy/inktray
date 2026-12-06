import AppKit
import CoreText

/// All geometry is relative to the top-left of the selection, in screen points.
struct CaptureTranslationLayout {
    let size: CGSize
    private let sources: [Source]
    private let paragraphs: [PlacedText]

    init(blocks: [CaptureTranslatedBlock], size: CGSize) {
        self.size = size
        let bounds = CGRect(origin: .zero, size: size)
        let sources = blocks.compactMap { Source(block: $0, in: bounds) }.sorted {
            if $0.box.minY == $1.box.minY { return $0.box.minX < $1.box.minX }
            return $0.box.minY < $1.box.minY
        }
        self.sources = sources

        let preferred = sources.map { $0.typeset(factor: 1) }
        let expansion = sources.indices.map { max(0, preferred[$0].height + 2 * sources[$0].verticalInset - sources[$0].box.height) }
        let followers = Self.followingParagraphs(sources)
        var freeBelow = sources.map { max(0, bounds.maxY - $0.box.maxY) }
        var desiredGrowth = expansion
        for i in sources.indices.reversed() {
            for next in followers[i] {
                freeBelow[i] = min(freeBelow[i], freeBelow[next])
                desiredGrowth[i] = max(desiredGrowth[i], expansion[i] + desiredGrowth[next])
            }
        }

        var shifts = Array<CGFloat?>(repeating: nil, count: sources.count)
        var placed = [PlacedText]()
        for i in sources.indices {
            let source = sources[i]
            let shift = shifts[i] ?? 0
            let available = max(0, freeBelow[i] - shift)
            let share = desiredGrowth[i] > available ? available / desiredGrowth[i] : 1
            let allowed = source.box.height + expansion[i] * share - 2 * source.verticalInset
            var text = preferred[i]
            if text.height > allowed + 0.01 || text.width > source.box.width + 0.01 {
                // Wrap at the original size first. Reduce type only if the crop cannot hold the result.
                var low: CGFloat = 0, high: CGFloat = 1
                for _ in 0..<12 {
                    let factor = (low + high) / 2
                    let candidate = source.typeset(factor: factor)
                    if candidate.height <= allowed && candidate.width <= source.box.width {
                        low = factor
                        text = candidate
                    } else {
                        high = factor
                    }
                }
            }
            let top = source.box.minY + shift + source.verticalInset
            let frame = CGRect(x: source.box.minX, y: top, width: source.box.width, height: min(text.height, allowed))
            placed.append(PlacedText(frame: frame, text: text, color: source.block.foregroundColor))
            // Keep the source line box for a one-line label. A shorter paragraph releases
            // the space occupied by its removed lines, including their original leading.
            let keptRows = source.rows.prefix(text.lines.count)
            let sourceFootprint = (keptRows.map(\.maxY).max() ?? source.box.minY) - source.box.minY
            let shiftAfter = shift + max(frame.height + 2 * source.verticalInset, sourceFootprint) - source.box.height
            for next in followers[i] { shifts[next] = max(shifts[next] ?? shiftAfter, shiftAfter) }
        }
        paragraphs = placed
    }

    /// Track the closest paragraph above each horizontal interval. A heading spanning
    /// both columns moves both; later edits to one column only move its own successors.
    private static func followingParagraphs(_ sources: [Source]) -> [[Int]] {
        let edges = Set(sources.flatMap { [$0.box.minX, $0.box.maxX] }).sorted()
        var last = Array<Int?>(repeating: nil, count: max(0, edges.count - 1))
        var following = Array(repeating: [Int](), count: sources.count)
        for (i, source) in sources.enumerated() {
            let box = source.box
            var parents = Set<Int>()
            for strip in last.indices where edges[strip] >= box.minX && edges[strip + 1] <= box.maxX {
                if let previous = last[strip] {
                    let above = sources[previous].box
                    if box.minY >= above.maxY - min(box.height, above.height) * 0.15 {
                        parents.insert(previous)
                    }
                }
                last[strip] = i
            }
            for parent in parents { following[parent].append(i) }
        }
        return following
    }

    func draw(in context: CGContext) {
        // Erase original ink in a separate pass so moved paragraphs cannot erase translated text.
        for source in sources {
            context.setFillColor(source.block.backgroundColor.cgColor)
            for row in source.rows {
                // Vision can leave the outer antialiased pixels just outside its line box.
                let bleed = min(1.5, row.height * 0.08)
                context.fill(row.insetBy(dx: -bleed, dy: -bleed))
            }
        }
        for paragraph in paragraphs {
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
        let block: CaptureTranslatedBlock
        let box: CGRect
        let rows: [CGRect]
        let fontSize: CGFloat
        let verticalInset: CGFloat
        let pitch: CGFloat

        init?(block: CaptureTranslatedBlock, in bounds: CGRect) {
            func denormalize(_ r: CGRect) -> CGRect {
                CGRect(x: r.minX * bounds.width, y: r.minY * bounds.height,
                       width: r.width * bounds.width, height: r.height * bounds.height).intersection(bounds)
            }
            let box = denormalize(block.normalizedRect)
            guard !box.isEmpty, !block.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let lines = block.lineRects.map(denormalize).filter { !$0.isEmpty }.sorted { $0.minY < $1.minY }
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
