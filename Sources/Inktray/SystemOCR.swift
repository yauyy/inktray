import AppKit
import CoreText
import UniformTypeIdentifiers
import Vision

struct RecognizedTextBlock: Equatable, Sendable {
    /// Normalized bounding box in top-left origin coordinates [0, 1] relative to the original image.
    let normalizedRect: CGRect
    let text: String
    var lineRects: [CGRect] = []

    var sourceLineRects: [CGRect] { lineRects.isEmpty ? [normalizedRect] : lineRects }
}

struct RecognizedTextLine: Equatable, Sendable {
    /// Normalized line bounding box in top-left origin coordinates [0, 1].
    let normalizedRect: CGRect
    let text: String
    /// One normalized top-left bounding box per Character in `text`.
    let characterRects: [CGRect]
}

/// Local Vision OCR. Preparation never edits the document or retrieves pixels
/// from before annotations/redactions were composited.
enum SystemOCR {
    static let preparationPadding = 16
    private static let warmUpLock = NSLock()
    private static var hasRecognized = false
    private static let listEntryMarker = try! NSRegularExpression(pattern:
        #"^\s*(?:[-+*]\s+|[•◦▪▫‣●○·①-⑳]\s*|(?:\p{Nd}{1,4}|[A-Za-z])(?:[.．](?=\s|\p{Han}|$)|[)）、])|[（(](?:\p{Nd}{1,4}|[一二三四五六七八九十]+)[)）]|[一二三四五六七八九十]+、)"#)
    private static let filePath = try! NSRegularExpression(pattern:
        #"(?:^|(?<=[\s`"'(（]))(?:[A-Za-z]:)?[\p{L}\p{M}\p{N}_~./\\-]+\.[A-Za-z]{2,12}(?=$|[\s`"'.,;:!?）)])"#)

    static func recognize(_ image: CGImage, languageHint: String = "auto") throws -> String {
        let blocks = try recognizeBlocks(image, languageHint: languageHint, mergeParagraphs: false)
        return blocks.map(\.text).joined(separator: "\n")
    }

    static func recognizeBlocks(_ image: CGImage, languageHint: String = "auto", mergeParagraphs: Bool = true) throws -> [RecognizedTextBlock] {
        let lines = try recognizeLines(image, languageHint: languageHint, usesLanguageCorrection: true)
        let corrections = try verifiedFilePaths(in: lines.map(\.text).joined(separator: "\n"), image: image)
        let checked = corrections.isEmpty ? lines : lines.map { line in
            RecognizedTextBlock(normalizedRect: line.normalizedRect, text: replacingFilePaths(in: line.text, corrections: corrections))
        }
        return mergeParagraphs ? mergeParagraphBlocks(checked) : checked
    }

    /// Primes Vision's accurate text recognizer off the main thread so the first
    /// screenshot translation does not hit a multi-second cold-start stall.
    static func warmUp() {
        let shouldRun = warmUpLock.withLock { () -> Bool in
            guard !hasRecognized else { return false }
            hasRecognized = true
            return true
        }
        guard shouldRun,
              let context = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        let attr = NSAttributedString(string: "A中", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ])
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: 8, y: 9)
        CTLineDraw(CTLineCreateWithAttributedString(attr), context)
        guard let image = context.makeImage() else { return }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        if let supported = try? request.supportedRecognitionLanguages() {
            request.recognitionLanguages = languages(for: "auto", supported: supported)
        }
        request.automaticallyDetectsLanguage = false
        request.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: image).perform([request])
    }

    private static func performRecognition(_ image: CGImage, languageHint: String, usesLanguageCorrection: Bool) throws -> (observations: [VNRecognizedTextObservation], imageSize: CGSize, scale: Int) {
        try Task.checkCancellation()
        warmUpLock.withLock { hasRecognized = true }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let supported = try request.supportedRecognitionLanguages()
        request.recognitionLanguages = languages(for: languageHint, supported: supported)
        // Automatic script detection can mistake a Chinese/English line for
        // Latin glyphs. Keep the explicit models for mixed screenshot text.
        request.automaticallyDetectsLanguage = false
        request.usesLanguageCorrection = usesLanguageCorrection
        request.minimumTextHeight = 0
        let scale = preparationScale(for: image)
        let prepared = preparedImage(image)
        try VNImageRequestHandler(cgImage: prepared).perform([request])
        try Task.checkCancellation()
        return (request.results ?? [], CGSize(width: image.width, height: image.height), scale)
    }

    private static func recognizeLines(_ image: CGImage, languageHint: String, usesLanguageCorrection: Bool) throws -> [RecognizedTextBlock] {
        let (observations, imageSize, scale) = try performRecognition(image, languageHint: languageHint, usesLanguageCorrection: usesLanguageCorrection)
        return observations.compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return nil }
            let rect = normalizedTopLeftRect(fromVisionBox: observation.boundingBox, originalSize: imageSize, scale: scale, padding: preparationPadding)
            guard !rect.isNull, rect.width > 0.001, rect.height > 0.001 else { return nil }
            return RecognizedTextBlock(normalizedRect: rect, text: text)
        }
    }

    /// Recognizes text lines with per-character bounding boxes in reading order
    /// for interactive text selection over a screenshot selection.
    static func recognizeSelectableLines(_ image: CGImage, languageHint: String = "auto") throws -> [RecognizedTextLine] {
        let (observations, imageSize, scale) = try performRecognition(image, languageHint: languageHint, usesLanguageCorrection: true)
        let lines: [RecognizedTextLine] = observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let raw = candidate.string
            guard let first = raw.firstIndex(where: { !$0.isWhitespace && !$0.isNewline }),
                  let last = raw.lastIndex(where: { !$0.isWhitespace && !$0.isNewline }) else { return nil }
            let end = raw.index(after: last)
            let text = String(raw[first..<end])
            let trimmedBox = (try? candidate.boundingBox(for: first..<end))?.boundingBox ?? observation.boundingBox
            let lineRect = normalizedTopLeftRect(fromVisionBox: trimmedBox, originalSize: imageSize, scale: scale, padding: preparationPadding)
            guard !lineRect.isNull, lineRect.width > 0.001, lineRect.height > 0.001 else { return nil }

            var rawRects: [CGRect?] = []
            var index = first
            while index < end {
                let next = raw.index(after: index)
                let char = raw[index]
                if !char.isWhitespace && !char.isNewline,
                   let box = (try? candidate.boundingBox(for: index..<next))?.boundingBox {
                    let mapped = normalizedTopLeftRect(fromVisionBox: box, originalSize: imageSize, scale: scale, padding: preparationPadding)
                    if !mapped.isNull, mapped.width > 0.0001, mapped.height > 0.0001 {
                        rawRects.append(CGRect(x: mapped.minX, y: lineRect.minY, width: mapped.width, height: lineRect.height))
                    } else {
                        rawRects.append(nil)
                    }
                } else {
                    rawRects.append(nil)
                }
                index = next
            }
            let characterRects = fillCharacterRects(rawRects, lineRect: lineRect)
            guard !characterRects.isEmpty else { return nil }
            return RecognizedTextLine(normalizedRect: lineRect, text: text, characterRects: characterRects)
        }
        return sortLinesInReadingOrder(lines)
    }

    static func fillCharacterRects(_ rawRects: [CGRect?], lineRect: CGRect) -> [CGRect] {
        guard !rawRects.isEmpty else { return [] }
        var resolved = Array(repeating: CGRect.zero, count: rawRects.count)
        var i = 0
        while i < rawRects.count {
            if let rect = rawRects[i] {
                resolved[i] = rect
                i += 1
                continue
            }
            let runStart = i
            while i < rawRects.count && rawRects[i] == nil { i += 1 }
            let runEnd = i
            let leftX = runStart > 0 ? resolved[runStart - 1].maxX : lineRect.minX
            let rightX = runEnd < rawRects.count ? rawRects[runEnd]!.minX : lineRect.maxX
            let count = CGFloat(runEnd - runStart)
            if rightX > leftX + 0.0001 {
                let width = (rightX - leftX) / count
                for k in 0..<(runEnd - runStart) {
                    resolved[runStart + k] = CGRect(x: leftX + CGFloat(k) * width, y: lineRect.minY, width: width, height: lineRect.height)
                }
            } else {
                let x = min(max(0, leftX), 1)
                let width = min(0.0005, max(0, 1 - x))
                for k in runStart..<runEnd {
                    resolved[k] = CGRect(x: x, y: lineRect.minY, width: width, height: lineRect.height)
                }
            }
        }
        return resolved
    }

    static func sortLinesInReadingOrder(_ lines: [RecognizedTextLine]) -> [RecognizedTextLine] {
        guard lines.count > 1 else { return lines }
        let byY = lines.sorted { lhs, rhs in
            if lhs.normalizedRect.midY != rhs.normalizedRect.midY {
                return lhs.normalizedRect.midY < rhs.normalizedRect.midY
            }
            return lhs.normalizedRect.minX < rhs.normalizedRect.minX
        }
        var rows: [[RecognizedTextLine]] = []
        for line in byY {
            if let anchor = rows.last?.first, isSameVisualRow(anchor.normalizedRect, line.normalizedRect) {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        return rows.flatMap { row in
            row.sorted { $0.normalizedRect.minX < $1.normalizedRect.minX }
        }
    }

    static func isSameVisualRow(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        let minHeight = min(lhs.height, rhs.height)
        guard minHeight > 0 else { return false }
        return abs(lhs.midY - rhs.midY) <= minHeight * 0.5
    }

    static func hasFilePathsToValidate(_ text: String) -> Bool {
        !filePathCandidates(in: text).isEmpty
    }

    static func validateFilePaths(_ text: String, in image: CGImage) throws -> String {
        let corrections = try verifiedFilePaths(in: text, image: image)
        return replacingFilePaths(in: text, corrections: corrections)
    }

    private static func verifiedFilePaths(in text: String, image: CGImage) throws -> [String: String] {
        let candidates = filePathCandidates(in: text)
        guard !candidates.isEmpty else { return [:] }

        // Require the whole path to agree with a second reading of the image.
        // Disable the language dictionary so source code is read literally.
        let lines = try? recognizeLines(image, languageHint: "en", usesLanguageCorrection: false)
        try Task.checkCancellation()
        guard let lines else { return [:] }
        let evidence = Set(lines.flatMap { line in filePathRanges(in: line.text).map { String(line.text[$0]) } })
        return candidates.filter { evidence.contains($0.value) && !evidence.contains($0.key) }
    }

    private static func filePathCandidates(in text: String) -> [String: String] {
        var candidates: [String: String] = [:]
        for range in filePathRanges(in: text) {
            let path = text[range]
            guard let dot = path.lastIndex(of: ".") else { continue }
            let suffix = path[path.index(after: dot)...]
            let shortened = suffix.dropLast()
            guard suffix.last == shortened.last,
                  UTType(filenameExtension: String(suffix))?.isDeclared != true,
                  UTType(filenameExtension: String(shortened))?.isDeclared == true else { continue }
            candidates[String(path)] = String(path.dropLast())
        }
        return candidates
    }

    private static func filePathRanges(in text: String) -> [Range<String.Index>] {
        filePath.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text) }
    }

    private static func replacingFilePaths(in text: String, corrections: [String: String]) -> String {
        guard !corrections.isEmpty else { return text }
        var result = text
        let ranges = filePathRanges(in: text).map { NSRange($0, in: text) }
        for nsRange in ranges.reversed() {
            guard let range = Range(nsRange, in: result), let corrected = corrections[String(result[range])] else { continue }
            result.replaceSubrange(range, with: corrected)
        }
        return result
    }

    /// Maps a Vision bottom-left normalized bounding box from `preparedImage` back to
    /// top-left normalized coordinates in the original image.
    static func normalizedTopLeftRect(fromVisionBox box: CGRect, originalSize: CGSize, scale: Int, padding: Int) -> CGRect {
        guard originalSize.width > 0, originalSize.height > 0, scale > 0 else { return .zero }
        let s = CGFloat(scale), p = CGFloat(padding)
        let preparedWidth = originalSize.width * s + p * 2
        let preparedHeight = originalSize.height * s + p * 2
        let ox = (box.minX * preparedWidth - p) / s
        let oy = (box.minY * preparedHeight - p) / s
        let ow = box.width * preparedWidth / s
        let oh = box.height * preparedHeight / s
        let rect = CGRect(
            x: ox / originalSize.width,
            y: 1 - (oy + oh) / originalSize.height,
            width: ow / originalSize.width,
            height: oh / originalSize.height
        )
        return rect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// Groups adjacent OCR lines that visually belong to the same paragraph so
    /// translation preserves sentence context while keeping each block in place.
    static func mergeParagraphBlocks(_ lines: [RecognizedTextBlock]) -> [RecognizedTextBlock] {
        guard lines.count > 1 else { return lines }
        let sorted = lines.sorted { lhs, rhs in
            if abs(lhs.normalizedRect.minY - rhs.normalizedRect.minY) > min(lhs.normalizedRect.height, rhs.normalizedRect.height) * 0.5 {
                return lhs.normalizedRect.minY < rhs.normalizedRect.minY
            }
            return lhs.normalizedRect.minX < rhs.normalizedRect.minX
        }
        struct Group {
            var rect: CGRect
            var lines: [RecognizedTextBlock]
        }
        var groups: [Group] = []
        for line in sorted {
            let r = line.normalizedRect
            let textRange = NSRange(line.text.startIndex..., in: line.text)
            // A list marker starts its own item. A later line without one still joins
            // that item when the usual row alignment and spacing indicate a wrap.
            if listEntryMarker.firstMatch(in: line.text, range: textRange) != nil {
                groups.append(Group(rect: r, lines: [line]))
                continue
            }
            var merged = false
            for idx in groups.indices.reversed() {
                guard let prev = groups[idx].lines.last?.normalizedRect else { continue }
                let verticalGap = r.minY - prev.maxY
                let refHeight = max(prev.height, r.height)
                let heightRatio = r.height / max(0.0001, prev.height)
                let horizontalOverlap = min(groups[idx].rect.maxX, r.maxX) - max(groups[idx].rect.minX, r.minX)
                if verticalGap >= -refHeight * 0.25 &&
                    verticalGap <= refHeight * 0.85 &&
                    heightRatio >= 0.55 && heightRatio <= 1.8 &&
                    horizontalOverlap >= min(groups[idx].rect.width, r.width) * 0.30 {
                    groups[idx].rect = groups[idx].rect.union(r)
                    groups[idx].lines.append(line)
                    merged = true
                    break
                }
            }
            if !merged {
                groups.append(Group(rect: r, lines: [line]))
            }
        }
        return groups.map { group in
            RecognizedTextBlock(normalizedRect: group.rect, text: joinLines(group.lines.map(\.text)),
                                lineRects: group.lines.flatMap(\.sourceLineRects))
        }
    }

    /// Match a text-only recognizer to the image in reading order. Keep the model's own
    /// spelling, punctuation and whitespace, including where Vision read a letter differently.
    static func locateModelText(_ text: String, using lines: [RecognizedTextBlock]) -> [RecognizedTextBlock]? {
        guard !lines.isEmpty else { return nil }
        let positions = text.indices.filter { !text[$0].isWhitespace }
        func match(_ blocks: [RecognizedTextBlock]) -> [RecognizedTextBlock]? {
            var offset = 0
            var positioned: [RecognizedTextBlock] = []
            for block in blocks {
                let start = offset
                let letters = block.text.filter { !$0.isWhitespace }
                let count = letters.count
                let maxCorrections = max(1, count / 16)
                var corrections = 0
                var lastCorrectionIndex: Int?
                for (index, char) in letters.enumerated() {
                    guard offset < positions.count else { return nil }
                    let modelChar = text[positions[offset]]
                    if modelChar != char && equivalentGlyph(modelChar) != equivalentGlyph(char) {
                        guard char.isLetter, modelChar.isLetter, !char.isNumber, !modelChar.isNumber,
                              corrections < maxCorrections else { return nil }
                        if isConfusableGlyphPair(char, modelChar) {
                            // Common OCR lookalikes (e.g. I vs l) can appear near block edges
                            // or multiple times in a long paragraph, as long as they are isolated.
                            guard count >= 2, lastCorrectionIndex.map({ index - $0 >= 2 }) ?? true else { return nil }
                        } else {
                            // General single-letter discrepancies remain strictly interior and isolated.
                            guard count >= 8, index >= 2, index + 2 < count,
                                  lastCorrectionIndex.map({ index - $0 >= 4 }) ?? true else { return nil }
                        }
                        corrections += 1
                        lastCorrectionIndex = index
                    }
                    offset += 1
                }
                guard offset > start else { return nil }
                let range = positions[start]...positions[offset - 1]
                positioned.append(RecognizedTextBlock(normalizedRect: block.normalizedRect, text: String(text[range]),
                                                      lineRects: block.sourceLineRects))
            }
            return offset == positions.count ? positioned : nil
        }
        // Vision's observation order can interleave columns differently from its paragraphs.
        return match(mergeParagraphBlocks(lines)) ?? match(lines)
    }

    private static func isConfusableGlyphPair(_ lhs: Character, _ rhs: Character) -> Bool {
        switch (lhs, rhs) {
        case ("I", "l"), ("l", "I"), ("O", "o"), ("o", "O"): return true
        default: return false
        }
    }

    private static func equivalentGlyph(_ character: Character) -> String {
        switch String(character).folding(options: .widthInsensitive, locale: nil) {
        case "。": return "."
        case "“", "”": return "\""
        case "‘", "’": return "'"
        case let literal: return literal
        }
    }

    private static func joinLines(_ lines: [String]) -> String {
        guard lines.count > 1 else { return lines.first ?? "" }
        var output = lines[0]
        for next in lines.dropFirst() {
            if let last = output.unicodeScalars.last, let first = next.unicodeScalars.first,
               isCJK(last) && isCJK(first) {
                output += next
            } else {
                output += " " + next
            }
        }
        return output
    }

    private static func isCJK(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) || (0x3040...0x30FF).contains(v)
    }

    static func languages(for hint: String, supported: [String]) -> [String] {
        let aliases = ["en": "en-US", "ja": "ja-JP", "ko": "ko-KR", "fr": "fr-FR", "de": "de-DE"]
        let requested = hint == "auto" ? ["zh-Hans", "zh-Hant", "en-US"] : [aliases[hint] ?? hint, "en-US"]
        let available = Set(supported)
        var result: [String] = []
        for language in requested where available.contains(language) && !result.contains(language) { result.append(language) }
        return result.isEmpty ? supported.filter { $0 == "en-US" } : result
    }

    /// Small screenshot crops benefit from larger glyphs. The bound keeps the
    /// prepared bitmap below roughly 4.3 MP; large captures retain every pixel.
    static func preparationScale(for image: CGImage) -> Int {
        image.width <= 2048 && image.height <= 2048 && image.width * image.height <= 1_048_576 ? 2 : 1
    }

    static func preparedImage(_ image: CGImage) -> CGImage {
        let scale = preparationScale(for: image), padding = preparationPadding
        let width = image.width * scale + padding * 2, height = image.height * scale + padding * 2
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        let background: CGFloat = prefersDarkMatte(image) ? 0 : 1
        context.setFillColor(CGColor(gray: background, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: padding, y: padding, width: image.width * scale, height: image.height * scale))
        return context.makeImage() ?? image
    }

    /// Vision otherwise composites transparent black text onto black. Use a
    /// contrasting matte for transparent white text as well, without altering
    /// opaque screenshot pixels. A tiny preview only selects the matte color.
    private static func prefersDarkMatte(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }
        let size = 64
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var alphaSum = 0.0, luminanceSum = 0.0, hasTransparency = false
        for pixel in 0..<(size * size) {
            let i = pixel * 4, alpha = Double(bytes[i + 3]) / 255
            if alpha < 0.95 { hasTransparency = true }
            guard alpha > 0 else { continue }
            alphaSum += alpha
            luminanceSum += (0.2126 * Double(bytes[i]) + 0.7152 * Double(bytes[i + 1]) + 0.0722 * Double(bytes[i + 2])) / 255
        }
        return hasTransparency && alphaSum > 0 && luminanceSum / alphaSum > 0.6
    }
}
