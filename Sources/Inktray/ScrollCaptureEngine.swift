import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

enum ScrollCaptureAxis: String, Codable, CaseIterable, Identifiable, Sendable {
    case vertical, horizontal
    var id: String { rawValue }
    var title: String { self == .vertical ? "纵向" : "横向" }
}

struct ScrollCaptureLimits: Sendable {
    var maxEdge = 100_000
    var maxPixels: Int64 = 200_000_000
    var maxDiskBytes: Int64 = 1024 * 1024 * 1024
    var maxSegments = 1024

    func allows(width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && max(width, height) <= maxEdge &&
            Int64(width) * Int64(height) <= maxPixels
    }
}

enum ScrollCaptureError: LocalizedError {
    case message(String)
    case alignment(String)
    case ambiguous
    var errorDescription: String? {
        switch self {
        case .message(let text), .alignment(let text): return text
        case .ambiguous: return "暂时无法确定位置，已保留上一次拼接结果。"
        }
    }
    var isAlignmentFailure: Bool {
        if case .message = self { return false }
        return true
    }
}

enum ScrollCaptureStep: Equatable, Sendable {
    case appended(pixels: Int)
    case relocated
    case unchanged
}

struct ScrollCaptureSnapshot: @unchecked Sendable {
    let width: Int
    let height: Int
    let segmentCount: Int
    let position: Int
    let thumbnail: CGImage?
    /// Top-left pixel coordinates in the assembled result, not screen points.
    let viewportRect: CGRect
    let movementDirection: Int?
    let lowerBound: Int
}

/// A small immutable fingerprint for waiting until the visible page settles.
struct ScrollCaptureFingerprint: Sendable {
    let width: Int, height: Int
    let pixels: Data
    init(_ image: CGImage) throws {
        width = min(160, image.width); height = min(160, image.height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            throw ScrollCaptureError.message("无法准备画面稳定检测。")
        }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        pixels = Data(bytes: context.data!, count: width * height)
    }
    func isStable(comparedTo other: Self) -> Bool {
        guard width == other.width, height == other.height else { return false }
        var changed = 0, difference = 0
        for index in pixels.indices {
            let delta = abs(Int(pixels[index]) - Int(other.pixels[index]))
            difference += min(80, delta)
            if delta > 12 { changed += 1 }
        }
        return Double(difference) / Double(max(1, pixels.count)) < 0.9 && Double(changed) / Double(max(1, pixels.count)) < 0.012
    }
}

/// One serial image session. Full-resolution, non-overlapping PNG strips live on
/// disk; registration uses a narrow gray representation, never an endless canvas.
actor ScrollCaptureEngine {
    private struct Tile {
        let url: URL, bytes: Int64
        var start: Int, length: Int
        // Keep the original file. Only its visible interval changes when a
        // later frame replaces a fixed header or scrollbar at the seam.
        var sourceOffset = 0
    }
    private struct Candidate { let position: Int; let score: Double }
    private struct GrayPlane {
        let cross: Int, length: Int
        let bytes: [UInt8]
        let strengths: [Double]
        let verticalGrad: [Double]
        let featureThreshold: Double
        let features: [Int]
    }

    // The preview panel is at most 240 pt across. Keep a 2x bitmap and
    // halve its resolution only when it grows past two 2200-pixel spans.
    private static let previewBreadth = 480
    private static let previewMaximumEdge = 4400
    let axis: ScrollCaptureAxis
    private let limits: ScrollCaptureLimits
    private let directory: URL
    private var tiles: [Tile] = []
    private var worldGray = [UInt8]()
    private var worldStrengths: [Double] = []
    private var crossSamples = 0, crossPixels = 0, viewportLength = 0
    private var originalSize = CGSize.zero
    private var lower = 0, upper = 0, currentPosition = 0
    private var forwardDirection: Int?
    private var movementDirection: Int?
    private var lastViewportPlane: GrayPlane?
    private var worldTopChrome = 0
    private var worldBottomChrome = 0
    private var sequence = 0
    private var diskBytes: Int64 = 0
    private var cancelled = false
    private var preview: CGImage?

    init(axis: ScrollCaptureAxis, limits: ScrollCaptureLimits = ScrollCaptureLimits(), directory: URL? = nil) throws {
        self.axis = axis; self.limits = limits
        // Even an explicit parent is never itself owned or deleted by a session.
        self.directory = (directory ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("Inktray-Scroll-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func begin(_ image: CGImage) throws -> ScrollCaptureSnapshot {
        try checkActive()
        guard tiles.isEmpty else { throw ScrollCaptureError.message("长截图已经开始。") }
        guard image.width >= 16, image.height >= 16 else {
            throw ScrollCaptureError.message("长截图区域过小，请至少选择 16 × 16 像素。")
        }
        originalSize = CGSize(width: image.width, height: image.height)
        crossPixels = axis == .vertical ? image.width : image.height
        viewportLength = axis == .vertical ? image.height : image.width
        try checkSize(width: image.width, height: image.height)
        let plane = try grayPlane(image)
        let firstPreview = try extendingPreview(with: image, length: viewportLength, before: false)
        crossSamples = plane.cross
        let tile = try writeTile(image, start: 0, length: viewportLength)
        try checkActive()
        tiles = [tile]; worldGray = plane.bytes; worldStrengths = plane.strengths
        lower = 0; upper = viewportLength; currentPosition = 0; diskBytes = tile.bytes
        lastViewportPlane = plane; worldTopChrome = 0; worldBottomChrome = 0
        preview = firstPreview
        return snapshot()
    }

    func fingerprint(_ original: CGImage) throws -> ScrollCaptureFingerprint {
        try checkActive()
        return try ScrollCaptureFingerprint(original)
    }

    func accept(_ image: CGImage, estimatedMovement: Int? = nil) throws -> ScrollCaptureStep {
        try checkActive()
        guard !tiles.isEmpty else { throw ScrollCaptureError.message("请先开始长截图。") }
        guard image.width == Int(originalSize.width), image.height == Int(originalSize.height) else {
            throw ScrollCaptureError.message("画面尺寸已变化，已保留当前结果；请结束后重新框选。")
        }
        let plane = try grayPlane(image)
        // A still frame (including a blank page) never grows the output.
        if matchesCurrentViewport(plane) { return .unchanged }
        // Wheel deltas are estimates. They may break a visual tie, but can
        // never create a match or bypass the overlap checks.
        let expected = estimatedMovement.map { currentPosition + max(-viewportLength, min(viewportLength, $0)) }
        var staticBands = detectStaticBands(for: plane)
        let position: Int
        if staticBands.top > 0 || staticBands.bottom > 0 || worldTopChrome > 0 || worldBottomChrome > 0 {
            do {
                position = try locate(plane, skipTop: staticBands.top, skipBottom: staticBands.bottom,
                                      ignoreWorldChrome: false, expected: expected)
            } catch ScrollCaptureError.alignment {
                staticBands = (0, 0)
                position = try locate(plane, skipTop: 0, skipBottom: 0, ignoreWorldChrome: true, expected: expected)
            }
        } else {
            position = try locate(plane, skipTop: 0, skipBottom: 0, ignoreWorldChrome: true, expected: expected)
        }
        let candidateEnd = position + viewportLength
        let growsBefore = position < lower, growsAfter = candidateEnd > upper
        if !growsBefore && !growsAfter {
            if position == currentPosition { lastViewportPlane = plane; return .unchanged }
            rememberMovement(to: position); currentPosition = position; lastViewportPlane = plane
            return .relocated
        }
        let direction = growsBefore ? -1 : 1
        if let forwardDirection, forwardDirection != direction {
            throw ScrollCaptureError.alignment("已滚过本次起点，请滚回已覆盖区域后继续。")
        }

        let nextLower = min(lower, position)
        let nextUpper = max(upper, candidateEnd)
        let length = nextUpper - nextLower
        let growth = length - (upper - lower)
        try checkSize(width: axis == .vertical ? crossPixels : length,
                      height: axis == .vertical ? length : crossPixels)
        guard tiles.count < limits.maxSegments else {
            throw ScrollCaptureError.message("已达到本次拼接段数上限，请结束并保存当前结果。")
        }

        // After a rewind the fixed edge still belongs to the outermost tile.
        // Replace it only when the incoming frame has enough overlapping body.
        let index = growsBefore ? 0 : tiles.count - 1
        let knownEdge = growsBefore ? worldTopChrome : worldBottomChrome
        let edge = knownEdge > 0 ? knownEdge : (growsBefore ? staticBands.top : staticBands.bottom)
        let overlap = viewportLength - growth - (growsBefore ? staticBands.bottom : staticBands.top)
        // Rounded window corners and overlay scrollers may cover only a few
        // columns and escape full-row detection. Prefer a seam inside the
        // shared body, leaving at least 16 pixels of verified overlap.
        // A divider that appears mid-scroll can land on the very first
        // pixel of the previous strip. Allow replacing that strip in full.
        let maxTrim = min(tiles[index].length, max(0, overlap - 16))
        let inset = min(64, viewportLength / 12, maxTrim)
        var trim = min(maxTrim, max(inset, edge <= overlap - 16 ? edge : 0))
        // A thin floating divider need not have a solid bar behind it. Look
        // for rows that disagree across the aligned body near the old edge.
        // A line in the page itself agrees in both frames and stays intact.
        let columns = matchingColumns(crossSamples)
        for distance in stride(from: min(maxTrim, viewportLength / 4, overlap / 2), to: trim, by: -1) {
            let oldRow = growsBefore ? distance - 1 : worldStrengths.count - distance
            let newRow = growsBefore ? growth + distance - 1 : viewportLength - growth - distance
            let changed = columns.count { column in
                abs(Int(worldGray[oldRow * crossSamples + column]) - Int(plane.bytes[newRow * crossSamples + column])) > 32
            }
            if changed > columns.count / 2 { trim = distance; break }
        }
        let amount = growth + trim
        let sourceStart = growsBefore ? 0 : viewportLength - amount
        let crop = axis == .vertical ? CGRect(x: 0, y: sourceStart, width: image.width, height: amount) :
            CGRect(x: sourceStart, y: 0, width: amount, height: image.height)
        guard let piece = image.cropping(to: crop) else {
            throw ScrollCaptureError.message("无法裁出新内容，当前结果已保留。")
        }

        // Stage the strip and preview before updating any trusted pixels. On
        // failure only the new file needs to be discarded.
        let tile = try writeTile(piece, start: position + sourceStart, length: amount)
        var nextTiles = tiles
        nextTiles[index].length -= trim
        if growsBefore {
            nextTiles[index].start += trim
            nextTiles[index].sourceOffset += trim
            nextTiles.insert(tile, at: 0)
        } else {
            nextTiles.append(tile)
        }
        let nextPreview: CGImage
        do {
            nextPreview = try extendingPreview(with: piece, length: length, before: growsBefore)
            try checkActive()
        } catch {
            try? FileManager.default.removeItem(at: tile.url)
            throw error
        }

        let seam = growsBefore ? 0 : worldStrengths.count - trim
        let sourceEnd = sourceStart + amount
        worldGray.replaceSubrange((seam * crossSamples)..<((seam + trim) * crossSamples),
                                  with: plane.bytes[(sourceStart * crossSamples)..<(sourceEnd * crossSamples)])
        worldStrengths.replaceSubrange(seam..<(seam + trim), with: plane.strengths[sourceStart..<sourceEnd])
        tiles = nextTiles
        preview = nextPreview
        lower = nextLower
        upper = nextUpper
        diskBytes += tile.bytes
        rememberMovement(to: position)
        currentPosition = position
        forwardDirection = direction
        lastViewportPlane = plane
        if staticBands.top > 0 { worldTopChrome = max(worldTopChrome, staticBands.top) }
        if staticBands.bottom > 0 || growsAfter { worldBottomChrome = staticBands.bottom }
        if growsBefore && staticBands.top == 0 { worldTopChrome = 0 }
        return .appended(pixels: growth)
    }

    private func rememberMovement(to position: Int) {
        if position != currentPosition { movementDirection = position > currentPosition ? 1 : -1 }
    }

    func snapshot() -> ScrollCaptureSnapshot {
        ScrollCaptureSnapshot(width: axis == .vertical ? crossPixels : upper - lower,
                              height: axis == .vertical ? upper - lower : crossPixels,
                              segmentCount: tiles.count,
                              position: currentPosition, thumbnail: preview,
                              viewportRect: tiles.isEmpty ? .zero : axis == .vertical ?
                                CGRect(x: 0, y: currentPosition - lower, width: crossPixels, height: viewportLength) :
                                CGRect(x: currentPosition - lower, y: 0, width: viewportLength, height: crossPixels),
                              movementDirection: movementDirection, lowerBound: lower)
    }

    // Read pixels and their origin together, even if a final sample is queued.
    func annotationFrame() throws -> (image: CGImage, snapshot: ScrollCaptureSnapshot) {
        (try finish(), snapshot())
    }

    func finish() throws -> CGImage {
        try checkActive()
        guard !tiles.isEmpty else { throw ScrollCaptureError.message("当前没有可导出的长截图。") }
        return try render()
    }

    func cancel() {
        cancelled = true; tiles.removeAll()
        worldGray.removeAll(); worldStrengths.removeAll(); lastViewportPlane = nil; preview = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func checkActive() throws {
        try Task.checkCancellation()
        if cancelled { throw CancellationError() }
    }
    private func checkSize(width: Int, height: Int) throws {
        guard limits.allows(width: width, height: height) else {
            throw ScrollCaptureError.message("长图已达到像素上限（最长边 \(limits.maxEdge) px、\(limits.maxPixels / 1_000_000) MP），请结束并保存当前结果。")
        }
    }
    private func writeTile(_ image: CGImage, start: Int, length: Int) throws -> Tile {
        try checkActive(); sequence += 1
        let url = directory.appendingPathComponent(String(format: "tile-%05d.png", sequence))
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ScrollCaptureError.message("无法建立长截图临时文件，请检查磁盘空间。")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { try? FileManager.default.removeItem(at: url); throw ScrollCaptureError.message("长截图临时文件写入失败，当前结果已保留。") }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        guard diskBytes + size <= limits.maxDiskBytes else {
            try? FileManager.default.removeItem(at: url)
            throw ScrollCaptureError.message("长截图临时文件已达到本次空间上限，请结束并保存。")
        }
        return Tile(url: url, bytes: size, start: start, length: length)
    }

    private func grayPlane(_ image: CGImage) throws -> GrayPlane {
        let length = axis == .vertical ? image.height : image.width
        let cross = min(96, axis == .vertical ? image.width : image.height)
        let width = axis == .vertical ? cross : length, height = axis == .vertical ? length : cross
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            throw ScrollCaptureError.message("无法准备长截图配准。")
        }
        // Integrate small glyphs across the narrow axis. Point sampling can
        // erase the only difference between two otherwise identical rows.
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let source = context.data!.assumingMemoryBound(to: UInt8.self)
        var bytes = [UInt8](repeating: 0, count: cross * length)
        for row in 0..<length { for column in 0..<cross {
            bytes[row * cross + column] = axis == .vertical ? source[row * width + column] : source[column * width + row]
        } }
        let columns = matchingColumns(cross)
        var strengths = [Double](repeating: 0, count: length)
        var verticalGrad = [Double](repeating: 0, count: length)
        var maxStrength = 0.0
        for row in 0..<length {
            var hEnergy = 0
            for column in 1..<cross { hEnergy += abs(Int(bytes[row * cross + column]) - Int(bytes[row * cross + column - 1])) }
            var vEnergy = 0
            if row > 0 {
                for column in columns {
                    vEnergy += abs(Int(bytes[row * cross + column]) - Int(bytes[(row - 1) * cross + column]))
                }
            }
            let vGrad = Double(vEnergy) / Double(columns.count)
            verticalGrad[row] = vGrad
            let strength = Double(hEnergy) / Double(max(1, cross)) + vGrad * 0.35
            strengths[row] = strength
            if strength > maxStrength { maxStrength = strength }
        }
        let threshold = max(0.55, min(1.5, maxStrength * 0.11))
        var features = strengths.indices.filter { strengths[$0] > threshold && (verticalGrad[$0] > 0.15 || strengths[$0] > threshold * 1.4) }
        if features.count < 12 {
            features = strengths.indices.filter { strengths[$0] > max(0.30, threshold * 0.5) }
        }
        return GrayPlane(cross: cross, length: length, bytes: bytes, strengths: strengths,
                         verticalGrad: verticalGrad, featureThreshold: threshold, features: features)
    }

    private func matchesCurrentViewport(_ plane: GrayPlane) -> Bool {
        // The assembled image no longer contains the sticky header at each
        // seam. Compare with the actual last viewport, including after a rewind.
        guard let previous = lastViewportPlane else { return false }
        if previous.bytes == plane.bytes { return true }
        let columns = matchingColumns(crossSamples)
        var firstChange: Int?
        for row in 0..<plane.length {
            let start = row * crossSamples
            for column in columns {
                let i = start + column
                if abs(Int(previous.bytes[i]) - Int(plane.bytes[i])) > 2 {
                    if let firstChange {
                        if row - firstChange >= min(12, viewportLength / 12) { return false }
                    } else { firstChange = row }
                    break
                }
            }
        }
        // Ignore scrollbar fading and isolated cursor flicker, but do not
        // average away several small, widely spaced row numbers.
        return true
    }

    private func matchingColumns(_ crossSamples: Int) -> Range<Int> {
        let start = crossSamples > 8 ? 1 : 0
        let margin = crossSamples >= 24 ? max(2, crossSamples / 24) : (crossSamples > 4 ? 1 : 0)
        return start..<max(start + 1, crossSamples - margin)
    }

    private func detectStaticBands(for plane: GrayPlane) -> (top: Int, bottom: Int) {
        guard let previous = lastViewportPlane, previous.length == plane.length, previous.cross == plane.cross,
              viewportLength >= 64 else { return (0, 0) }
        let columns = matchingColumns(crossSamples)
        func rowStats(_ row: Int) -> (meanDiff: Double, changedFraction: Double) {
            let base = row * crossSamples
            var diff = 0, changed = 0, count = 0
            for column in columns {
                let d = abs(Int(previous.bytes[base + column]) - Int(plane.bytes[base + column]))
                diff += min(96, d)
                if d > 18 { changed += 1 }
                count += 1
            }
            return (Double(diff) / Double(max(1, count) * 255), Double(changed) / Double(max(1, count)))
        }
        func rowIsStatic(_ row: Int) -> Bool {
            let stats = rowStats(row)
            return stats.meanDiff <= 0.014 && stats.changedFraction <= 0.04
        }
        let maxChrome = viewportLength / 3
        var rawTop = 0
        while rawTop < maxChrome, rowIsStatic(rawTop) { rawTop += 1 }
        var rawBottom = 0
        while rawBottom < maxChrome, rawTop + rawBottom < viewportLength - 32,
              rowIsStatic(viewportLength - 1 - rawBottom) {
            rawBottom += 1
        }
        let midStart = rawTop, midEnd = viewportLength - rawBottom
        guard midEnd - midStart >= 24 else { return (0, 0) }
        var midSum = 0.0, midCount = 0
        let sampleCount = min(24, midEnd - midStart)
        for index in 0..<sampleCount {
            let row = midStart + index * (midEnd - midStart - 1) / max(1, sampleCount - 1)
            midSum += rowStats(row).meanDiff; midCount += 1
        }
        // An exact row-height scroll can change only the row numbers. Keep
        // confirmed header/footer pixels while they still match in place.
        guard midSum / Double(max(1, midCount)) >= 0.016 else {
            return (min(rawTop, worldTopChrome), min(rawBottom, worldBottomChrome))
        }

        var top = 0
        if rawTop >= 4 {
            let topFeatures = (0..<rawTop).filter { plane.strengths[$0] > 0.9 && plane.verticalGrad[$0] > 0.65 }
            if topFeatures.count >= 2, let lastFeature = topFeatures.last {
                top = min(rawTop, lastFeature + 2)
            }
        }
        var bottom = 0
        if rawBottom >= 4 {
            let bottomStart = viewportLength - rawBottom
            let bottomFeatures = (bottomStart..<viewportLength).filter { plane.strengths[$0] > 0.9 && plane.verticalGrad[$0] > 0.65 }
            if bottomFeatures.count >= 2, let firstFeature = bottomFeatures.first {
                bottom = min(rawBottom, viewportLength - firstFeature + 2)
            }
        }
        return (top, bottom)
    }

    private func locate(_ plane: GrayPlane, skipTop: Int, skipBottom: Int, ignoreWorldChrome: Bool, expected: Int?) throws -> Int {
        guard plane.cross == crossSamples, plane.features.count >= 3 else {
            throw ScrollCaptureError.alignment("画面缺少可匹配的内容，请保留更多文字或图像，并避开大块空白。")
        }
        let worldTopSkip = currentPosition == lower ? max(worldTopChrome, skipTop) : worldTopChrome
        let worldLo = ignoreWorldChrome ? lower : min(upper, lower + worldTopSkip)
        let worldBottomSkip = ignoreWorldChrome ? 0 : (worldBottomChrome > 0 ? worldBottomChrome : skipBottom)
        let worldHi = max(worldLo, upper - worldBottomSkip)
        let activeBody = max(16, viewportLength - skipTop - skipBottom)
        let overlap = max(16, min(activeBody - 1, max(24, activeBody / 9)))
        let first = worldLo - (viewportLength - skipBottom) + overlap
        let last = worldHi - skipTop - overlap
        guard first <= last else {
            throw ScrollCaptureError.alignment("没有找到可信重叠，请减小滚动距离或往回滚一点。")
        }
        let separation = max(8, viewportLength / 150)
        func better(_ a: Candidate, _ b: Candidate) -> Bool {
            if a.score != b.score { return a.score < b.score }
            let anchor = expected ?? currentPosition
            return abs(a.position - anchor) < abs(b.position - anchor)
        }

        func search(from startPos: Int, to endPos: Int, step: Int, refineRadius: Int) throws -> [Candidate] {
            guard startPos <= endPos else { return [] }
            var peaks: [Candidate] = []
            var iteration = 0
            for position in stride(from: startPos, through: endPos, by: step) {
                iteration += 1
                if (iteration & 255) == 0 { try checkActive() }
                let s = score(plane, at: position, detailed: false, minOverlap: overlap,
                              skipTop: skipTop, skipBottom: skipBottom, worldLo: worldLo, worldHi: worldHi)
                guard s.isFinite, s < 0.16 else { continue }
                if let nearby = peaks.firstIndex(where: { abs($0.position - position) <= separation }) {
                    if s < peaks[nearby].score { peaks[nearby] = Candidate(position: position, score: s) }
                } else {
                    peaks.append(Candidate(position: position, score: s))
                }
                if peaks.count > 28 { peaks.sort(by: better); peaks.removeLast() }
            }
            var verified: [Candidate] = []
            for peak in peaks {
                var best = Candidate(position: peak.position, score: .infinity)
                let lo = max(first, peak.position - refineRadius), hi = min(last, peak.position + refineRadius)
                for position in lo...hi {
                    let value = score(plane, at: position, detailed: true, minOverlap: overlap,
                                      skipTop: skipTop, skipBottom: skipBottom, worldLo: worldLo, worldHi: worldHi)
                    if value < best.score { best = Candidate(position: position, score: value) }
                }
                guard best.score.isFinite else { continue }
                if let index = verified.firstIndex(where: { abs($0.position - best.position) <= separation }) {
                    if best.score < verified[index].score { verified[index] = best }
                } else {
                    verified.append(best)
                }
            }
            verified.sort(by: better)
            return verified
        }

        // Check nearby scroll neighborhood first for sub-5ms response on long canvases.
        let localFirst = max(first, currentPosition - viewportLength)
        let localLast = min(last, currentPosition + viewportLength)
        if localLast - localFirst < (last - first) * 2 / 3 {
            let localStep = (localLast - localFirst) > 600 ? 2 : 1
            let localVerified = try search(from: localFirst, to: localLast, step: localStep, refineRadius: localStep + 1)
            if let best = localVerified.first, best.score <= 0.018,
               localVerified.count == 1 || localVerified[1].score > 0.030 ||
               localVerified[1].score - best.score > max(0.0025, best.score * 0.35) {
                try checkActive()
                return best.position
            }
        }

        let coarseStep = max(1, min(3, viewportLength / 300))
        let verified = try search(from: first, to: last, step: coarseStep, refineRadius: coarseStep + 2)
        guard let best = verified.first else {
            throw ScrollCaptureError.alignment("没有找到可信重叠，请减小滚动距离或往回滚一点。")
        }
        let standardMatch = best.score <= 0.025
        let unambiguousTolerantMatch = best.score <= 0.038 && (
            verified.count == 1 ||
            verified[1].score > 0.048 ||
            verified[1].score - best.score > max(0.006, best.score * 0.42)
        )
        guard standardMatch || unambiguousTolerantMatch else {
            throw ScrollCaptureError.alignment("没有找到可信重叠，请减小滚动距离或往回滚一点。")
        }
        if verified.count > 1, verified[1].score <= 0.030,
           verified[1].score - best.score <= max(0.0025, best.score * 0.35) {
            return try resolveAmbiguousMatch(verified, plane: plane, overlap: overlap, skipTop: skipTop,
                                             skipBottom: skipBottom, worldLo: worldLo, worldHi: worldHi, expected: expected)
        }
        try checkActive()
        return best.position
    }

    /// Repeated chat bubbles, list rows or blank bands can make several offsets
    /// look alike on sampled rows. Re-score the contenders over every overlapping
    /// row, then fall back to motion continuity before reporting ambiguity.
    private func resolveAmbiguousMatch(_ verified: [Candidate], plane: GrayPlane, overlap: Int, skipTop: Int,
                                       skipBottom: Int, worldLo: Int, worldHi: Int, expected: Int?) throws -> Int {
        guard let best = verified.first else {
            throw ScrollCaptureError.alignment("没有找到可信重叠，请减小滚动距离或往回滚一点。")
        }
        let columns = matchingColumns(crossSamples)
        // The stitched canvas may contain a seam from a transient scrollbar.
        // Prefer the last actual viewport when it overlaps. Compare the interior
        // first to avoid letting a fading scrollbar or clipped header outweigh
        // small differences repeated throughout the body.
        func fullError(_ position: Int) -> Double {
            var start = max(skipTop, worldLo - position)
            var end = min(viewportLength - skipBottom, worldHi - position)
            var reference = worldGray
            var offset = position - lower
            let shift = position - currentPosition
            let localStart = max(start, skipTop - shift)
            let localEnd = min(end, viewportLength - skipBottom - shift)
            if let previous = lastViewportPlane, localEnd - localStart >= overlap {
                start = localStart
                end = localEnd
                reference = previous.bytes
                offset = shift
            }
            guard end - start >= overlap else { return .infinity }
            let margin = min(110, viewportLength / 8, (end - start) / 5)
            var difference = 0, count = 0
            for row in (start + margin)..<(end - margin) {
                let world = (offset + row) * crossSamples, candidate = row * crossSamples
                for column in columns {
                    difference += min(96, abs(Int(reference[world + column]) - Int(plane.bytes[candidate + column])))
                    count += 1
                }
            }
            return Double(difference) / Double(max(1, count) * 255)
        }
        let tolerance = max(0.006, best.score * 0.6)
        // A table can have more than six rows with the same trimmed score.
        // Recheck every contender in the bounded shortlist, including small
        // differences such as row numbers that the trimmed pass discards.
        var exact: [(position: Int, error: Double)] = []
        for candidate in verified where candidate.score <= best.score + tolerance {
            try checkActive()
            let error = fullError(candidate.position)
            if error.isFinite { exact.append((candidate.position, error)) }
        }
        exact.sort { $0.error < $1.error }
        guard let top = exact.first, top.error <= 0.04 else {
            throw ScrollCaptureError.alignment("没有找到可信重叠，请减小滚动距离或往回滚一点。")
        }
        let tied = exact.filter { $0.error <= top.error * 1.25 }
        guard tied.count > 1 else { return top.position }
        if let expected, expected != currentPosition {
            let predicted = tied.filter { ($0.position - currentPosition).signum() == (expected - currentPosition).signum() }
                .sorted { abs($0.position - expected) < abs($1.position - expected) }
            if let first = predicted.first {
                let error = abs(first.position - expected)
                let distance = abs(expected - currentPosition)
                if (distance == 1 || error <= max(4, distance / 3)),
                   predicted.count == 1 || abs(predicted[1].position - expected) > error + 3 {
                    return first.position
                }
            }
            // Never silently substitute an opposite-direction match.
            throw ScrollCaptureError.ambiguous
        }
        let byDistance = tied
            .sorted { abs($0.position - currentPosition) < abs($1.position - currentPosition) }
        let nearest = abs(byDistance[0].position - currentPosition)
        let second = byDistance.count > 1 ? abs(byDistance[1].position - currentPosition) : Int.max
        if second >= max(nearest * 2, nearest + 12) {
            try checkActive()
            return byDistance[0].position
        }
        throw ScrollCaptureError.ambiguous
    }

    private func score(_ plane: GrayPlane, at position: Int, detailed: Bool, minOverlap: Int,
                       skipTop: Int = 0, skipBottom: Int = 0, worldLo: Int? = nil, worldHi: Int? = nil) -> Double {
        let effectiveLower = worldLo ?? lower
        let effectiveUpper = worldHi ?? upper
        let start = max(skipTop, effectiveLower - position)
        let end = min(viewportLength - skipBottom, effectiveUpper - position)
        guard end - start >= minOverlap else { return .infinity }
        let featureStart = lowerBound(plane.features, start), featureEnd = lowerBound(plane.features, end)
        let featureCount = featureEnd - featureStart
        guard featureCount >= 3 else { return .infinity }

        let worldOffset = position - lower
        let worldRows = worldStrengths.count
        let columns = matchingColumns(crossSamples)
        let colStep = detailed ? 1 : 2

        func rawRowError(_ worldRow: Int, _ candidateRow: Int) -> Double {
            let world = worldRow * crossSamples
            let candidate = candidateRow * crossSamples
            var difference = 0, count = 0
            for column in stride(from: columns.lowerBound, to: columns.upperBound, by: colStep) {
                difference += min(96, abs(Int(worldGray[world + column]) - Int(plane.bytes[candidate + column])))
                count += 1
            }
            return Double(difference) / Double(max(1, count) * 255)
        }

        func rowError(_ row: Int) -> Double {
            let w = worldOffset + row
            var err = rawRowError(w, row)
            if !detailed, err > 0.010 {
                if w > 0 { err = min(err, rawRowError(w - 1, row) + 0.0025) }
                if w + 1 < worldRows { err = min(err, rawRowError(w + 1, row) + 0.0025) }
            }
            return err
        }

        let richLimit = detailed ? 64 : 16
        let richCount = min(featureCount, richLimit)
        var richErrors = [Double]()
        richErrors.reserveCapacity(richCount + 8)
        for index in 0..<richCount {
            let row = plane.features[featureStart + index * (featureCount - 1) / max(1, richCount - 1)]
            richErrors.append(rowError(row))
        }

        let uniformLimit = detailed ? 64 : 12
        let uniformCount = min(end - start, uniformLimit)
        var uniformErrors = [Double]()
        uniformErrors.reserveCapacity(uniformCount)
        for index in 0..<uniformCount {
            let row = start + index * (end - start - 1) / max(1, uniformCount - 1)
            let err = rowError(row)
            uniformErrors.append(err)
            if worldOffset + row >= 0, worldOffset + row < worldStrengths.count,
               worldStrengths[worldOffset + row] > plane.featureThreshold,
               plane.strengths[row] <= plane.featureThreshold {
                richErrors.append(err)
            }
        }

        richErrors.sort()
        uniformErrors.sort()
        let keptRich = max(3, richErrors.count * 65 / 100)
        let richTrimmed = richErrors.prefix(keptRich).reduce(0, +) / Double(keptRich)
        let keptUniform = max(3, uniformErrors.count * 65 / 100)
        let uniformTrimmed = uniformErrors.prefix(keptUniform).reduce(0, +) / Double(keptUniform)

        if detailed {
            let consensusCount = richErrors.count(where: { $0 <= 0.042 })
            guard consensusCount >= max(3, richErrors.count * 55 / 100) else { return .infinity }
        }
        let mismatchCount = richErrors.count(where: { $0 > 0.045 })
        let mismatchFraction = Double(mismatchCount) / Double(max(1, richErrors.count))
        // Keep sparse identifiers as a tie breaker when the best 65% are identical.
        let untrimmed = richErrors.reduce(0, +) / Double(richErrors.count)
        return richTrimmed * 0.6 + uniformTrimmed * 0.4 + 0.006 * mismatchFraction + 0.001 * untrimmed
    }
    private func lowerBound(_ values: [Int], _ target: Int) -> Int {
        var first = 0, last = values.count
        while first < last { let middle = first + (last - first) / 2; if values[middle] < target { first = middle + 1 } else { last = middle } }
        return first
    }

    private func bitmap(cross: Int, length: Int) throws -> CGContext {
        let width = axis == .vertical ? cross : length
        let height = axis == .vertical ? length : cross
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ScrollCaptureError.message("无法生成长图，请结束其他大图任务后重试，已采集内容仍保留。")
        }
        context.setBlendMode(.copy)
        return context
    }

    private func stripRect(in context: CGContext, offset: Int, length: Int) -> CGRect {
        axis == .vertical ? CGRect(x: 0, y: context.height - offset - length, width: context.width, height: length)
                          : CGRect(x: offset, y: 0, width: length, height: context.height)
    }

    // Anchor both bitmaps at the end that never moves. Reuse the old preview
    // at 1:1 between scale changes. The new strip overwrites the trimmed edge.
    private func extendingPreview(with strip: CGImage, length: Int, before: Bool) throws -> CGImage {
        var scale = min(1, Double(Self.previewBreadth) / Double(crossPixels))
        while Double(length) * scale > Double(Self.previewMaximumEdge) { scale /= 2 }
        func scaled(_ pixels: Int) -> Int { Int((Double(pixels) * scale).rounded()) }
        let span = max(1, scaled(length))
        let context = try bitmap(cross: max(1, scaled(crossPixels)), length: span)
        context.interpolationQuality = .medium
        if let preview {
            let previousSpan = max(1, scaled(upper - lower))
            context.draw(preview, in: stripRect(in: context, offset: before ? span - previousSpan : 0, length: previousSpan))
        }
        // Round the shared boundary once. Rounding each strip independently
        // or drawing at fractional edges leaves translucent seams on dark UI.
        let stripLength = axis == .vertical ? strip.height : strip.width
        let kept = scaled(length - stripLength)
        if kept < span {
            context.draw(strip, in: stripRect(in: context, offset: before ? 0 : kept, length: span - kept))
        }
        guard let image = context.makeImage() else { throw ScrollCaptureError.message("无法生成长截图预览。") }
        return image
    }

    private func render() throws -> CGImage {
        let context = try bitmap(cross: crossPixels, length: upper - lower)
        context.interpolationQuality = .none
        for tile in tiles where tile.length > 0 {
            try checkActive()
            guard let source = CGImageSourceCreateWithURL(tile.url as CFURL, nil), let original = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw ScrollCaptureError.message("长截图的临时片段不可读，请保留会话后重试。")
            }
            let image: CGImage
            if tile.length == (axis == .vertical ? original.height : original.width) {
                image = original
            } else {
                let slice = axis == .vertical ?
                    CGRect(x: 0, y: tile.sourceOffset, width: crossPixels, height: tile.length) :
                    CGRect(x: tile.sourceOffset, y: 0, width: tile.length, height: crossPixels)
                guard let visible = original.cropping(to: slice) else {
                    throw ScrollCaptureError.message("无法读取长截图的边缘片段，当前结果仍保留。")
                }
                image = visible
            }
            context.draw(image, in: stripRect(in: context, offset: tile.start - lower, length: tile.length))
        }
        guard let image = context.makeImage() else { throw ScrollCaptureError.message("无法生成长截图。") }
        return image
    }
}
