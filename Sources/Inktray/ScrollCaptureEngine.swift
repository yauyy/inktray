import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

enum ScrollCaptureAxis: String, Codable, CaseIterable, Identifiable, Sendable {
    case vertical, horizontal
    var id: String { rawValue }
    var title: String { self == .vertical ? "纵向" : "横向" }
}

struct ScrollCaptureInsets: Equatable, Sendable {
    var top = 0, bottom = 0, left = 0, right = 0
    func crop(_ image: CGImage) throws -> CGImage {
        guard [top, bottom, left, right].allSatisfy({ $0 >= 0 }),
              image.width - left - right >= 16, image.height - top - bottom >= 16,
              let result = image.cropping(to: CGRect(x: left, y: top, width: image.width - left - right, height: image.height - top - bottom)) else {
            throw ScrollCaptureError.message("固定边缘裁切过大，请至少保留 16 × 16 像素的内容。")
        }
        return result
    }
}

struct ScrollCaptureLimits: Sendable {
    var maxEdge = 50_000
    var maxPixels: Int64 = 100_000_000
    var maxDiskBytes: Int64 = 512 * 1024 * 1024
    var maxSegments = 256
}

enum ScrollCaptureError: LocalizedError {
    case message(String)
    case alignment(String)
    var errorDescription: String? {
        switch self {
        case .message(let text), .alignment(let text): return text
        }
    }
    var isAlignmentFailure: Bool {
        if case .alignment = self { return true }
        return false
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
    let canUndo: Bool
    let position: Int
    let thumbnail: CGImage?
    /// Top-left pixel coordinates in the assembled result, not screen points.
    let viewportRect: CGRect
    let movementDirection: Int?
    let lowerBound: Int
    let upperBound: Int

    init(width: Int, height: Int, segmentCount: Int, canUndo: Bool, position: Int, thumbnail: CGImage?,
         viewportRect: CGRect = .zero, movementDirection: Int? = nil, lowerBound: Int = 0, upperBound: Int = 0) {
        self.width = width; self.height = height; self.segmentCount = segmentCount; self.canUndo = canUndo
        self.position = position; self.thumbnail = thumbnail; self.viewportRect = viewportRect
        self.movementDirection = movementDirection; self.lowerBound = lowerBound; self.upperBound = upperBound
    }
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
        let url: URL, start: Int, length: Int, bytes: Int64
    }
    private struct UndoStep {
        let atStart: Bool, length: Int, previousPosition: Int, previousDirection: Int?
        let previousMovementDirection: Int?
        let replacedEdgeTile: Tile?
        let replacementEdgeTile: Tile?
        let trimmedEdgeLength: Int
        let trimmedGray: Data
        let trimmedStrengths: [Double]
        let previousWorldTopChrome: Int
        let previousWorldBottomChrome: Int
    }
    private struct Candidate { let position: Int; let score: Double }
    private struct GrayPlane {
        let cross: Int, length: Int
        let bytes: Data
        let strengths: [Double]
        let verticalGrad: [Double]
        let featureThreshold: Double
        let features: [Int]
    }

    private static let previewMaximumEdge = 2200
    let axis: ScrollCaptureAxis
    let insets: ScrollCaptureInsets
    private let limits: ScrollCaptureLimits
    private let directory: URL
    private var tiles: [Tile] = []
    private var undoSteps: [UndoStep] = []
    private var retiredUndoTileURLs: [URL] = []
    private var worldGray = Data()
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

    init(axis: ScrollCaptureAxis, insets: ScrollCaptureInsets = ScrollCaptureInsets(),
         limits: ScrollCaptureLimits = ScrollCaptureLimits(), directory: URL? = nil) throws {
        self.axis = axis; self.insets = insets; self.limits = limits
        // Even an explicit parent is never itself owned or deleted by a session.
        self.directory = (directory ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("Inktray-Scroll-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func begin(_ original: CGImage) throws -> ScrollCaptureSnapshot {
        try checkActive()
        guard tiles.isEmpty else { throw ScrollCaptureError.message("长截图已经开始。") }
        let image = try insets.crop(original)
        originalSize = CGSize(width: original.width, height: original.height)
        crossPixels = axis == .vertical ? image.width : image.height
        viewportLength = axis == .vertical ? image.height : image.width
        try checkSize(width: image.width, height: image.height)
        let plane = try grayPlane(image)
        crossSamples = plane.cross
        let tile = try writeTile(image, start: 0, length: viewportLength)
        try checkActive()
        tiles = [tile]; worldGray = plane.bytes; worldStrengths = plane.strengths
        lower = 0; upper = viewportLength; currentPosition = 0; diskBytes = tile.bytes
        lastViewportPlane = plane; worldTopChrome = 0; worldBottomChrome = 0
        preview = try render(maximumEdge: Self.previewMaximumEdge)
        return snapshot()
    }

    func fingerprint(_ original: CGImage) throws -> ScrollCaptureFingerprint {
        try checkActive()
        return try ScrollCaptureFingerprint(insets.crop(original))
    }

    func accept(_ original: CGImage) throws -> ScrollCaptureStep {
        try checkActive()
        guard !tiles.isEmpty else { throw ScrollCaptureError.message("请先开始长截图。") }
        guard original.width == Int(originalSize.width), original.height == Int(originalSize.height) else {
            throw ScrollCaptureError.message("画面尺寸已变化，已保留当前结果；请结束后重新框选。")
        }
        let image = try insets.crop(original)
        let plane = try grayPlane(image)
        // A still frame (including a blank page) never grows the output.
        if differenceAtCurrent(plane) < 0.003 { return .unchanged }
        var staticBands = detectStaticBands(for: plane)
        let position: Int
        if staticBands.top > 0 || staticBands.bottom > 0 || worldTopChrome > 0 || worldBottomChrome > 0 {
            if let matched = try? locate(plane, skipTop: staticBands.top, skipBottom: staticBands.bottom, ignoreWorldChrome: false) {
                position = matched
            } else {
                staticBands = (0, 0)
                position = try locate(plane, skipTop: 0, skipBottom: 0, ignoreWorldChrome: true)
            }
        } else {
            position = try locate(plane, skipTop: 0, skipBottom: 0, ignoreWorldChrome: true)
        }
        let candidateEnd = position + viewportLength
        let growsBefore = position < lower, growsAfter = candidateEnd > upper
        if !growsBefore && !growsAfter {
            if position == currentPosition { return .unchanged }
            rememberMovement(to: position); currentPosition = position; lastViewportPlane = plane
            return .relocated
        }
        let direction = growsBefore ? -1 : 1
        if let forwardDirection, forwardDirection != direction {
            throw ScrollCaptureError.alignment("已滚到本次起点以外，未追加反向内容。请滚回已覆盖区域，或先裁剪当前结尾。")
        }

        // Before appending across a fixed header or bottom bar/scrollbar, trim the
        // previous edge's static chrome so the new frame supplies clean scrolled pixels.
        var replacedEdge: Tile?
        var replacementEdge: Tile?
        var trimmedEdgeLength = 0
        var trimmedBytes: Int64 = 0
        var trimmedGray = Data()
        var trimmedStrengths: [Double] = []
        let prevWorldTopChrome = worldTopChrome
        let prevWorldBottomChrome = worldBottomChrome

        if growsAfter, staticBands.bottom > 0, currentPosition + viewportLength == upper,
           let lastTile = tiles.last, lastTile.length > staticBands.bottom + 16,
           upper - staticBands.bottom >= position + staticBands.top + 16 {
            let trim = staticBands.bottom
            if let croppedEdge = try? cropTileFile(lastTile, offset: 0, length: lastTile.length - trim, start: lastTile.start) {
                replacedEdge = lastTile
                replacementEdge = croppedEdge
                trimmedEdgeLength = trim
                trimmedBytes = lastTile.bytes - croppedEdge.bytes
                tiles[tiles.count - 1] = croppedEdge
                upper -= trim
                trimmedGray = Data(worldGray.suffix(trim * crossSamples))
                worldGray.removeLast(trim * crossSamples)
                trimmedStrengths = Array(worldStrengths.suffix(trim))
                worldStrengths.removeLast(trim)
                diskBytes -= trimmedBytes
            }
        } else if growsBefore, staticBands.top > 0, currentPosition == lower,
                  let firstTile = tiles.first, firstTile.length > staticBands.top + 16,
                  lower + staticBands.top <= candidateEnd - staticBands.bottom - 16 {
            let trim = staticBands.top
            if let croppedEdge = try? cropTileFile(firstTile, offset: trim, length: firstTile.length - trim, start: firstTile.start + trim) {
                replacedEdge = firstTile
                replacementEdge = croppedEdge
                trimmedEdgeLength = trim
                trimmedBytes = firstTile.bytes - croppedEdge.bytes
                tiles[0] = croppedEdge
                lower += trim
                trimmedGray = Data(worldGray.prefix(trim * crossSamples))
                worldGray.removeSubrange(0..<(trim * crossSamples))
                trimmedStrengths = Array(worldStrengths.prefix(trim))
                worldStrengths.removeFirst(trim)
                diskBytes -= trimmedBytes
            }
        }

        func rollbackTrimmedEdge() {
            guard let old = replacedEdge, let rep = replacementEdge, trimmedEdgeLength > 0 else { return }
            try? FileManager.default.removeItem(at: rep.url)
            diskBytes += trimmedBytes
            if growsAfter {
                tiles[tiles.count - 1] = old
                upper += trimmedEdgeLength
                worldGray.append(trimmedGray)
                worldStrengths.append(contentsOf: trimmedStrengths)
            } else {
                tiles[0] = old
                lower -= trimmedEdgeLength
                var combined = trimmedGray; combined.append(worldGray); worldGray = combined
                worldStrengths.insert(contentsOf: trimmedStrengths, at: 0)
            }
        }

        let amount = growsBefore ? lower - position : candidateEnd - upper
        let width = axis == .vertical ? crossPixels : upper - lower + amount
        let height = axis == .vertical ? upper - lower + amount : crossPixels
        do {
            try checkSize(width: width, height: height)
            guard tiles.count < limits.maxSegments else { throw ScrollCaptureError.message("已达到本次拼接段数上限，请结束并保存当前结果。") }
            let sourceStart = growsBefore ? 0 : upper - position
            let crop = axis == .vertical ? CGRect(x: 0, y: sourceStart, width: image.width, height: amount) :
                CGRect(x: sourceStart, y: 0, width: amount, height: image.height)
            guard let piece = image.cropping(to: crop) else { throw ScrollCaptureError.message("无法裁出新内容，当前结果已保留。") }
            let tile = try writeTile(piece, start: growsBefore ? position : upper, length: amount)
            do { try checkActive() } catch { try? FileManager.default.removeItem(at: tile.url); throw error }
            let addedGray = plane.bytes.subdata(in: (sourceStart * crossSamples)..<((sourceStart + amount) * crossSamples))
            let strengths = Array(plane.strengths[sourceStart..<(sourceStart + amount)])
            undoSteps.append(UndoStep(atStart: growsBefore, length: amount, previousPosition: currentPosition,
                                      previousDirection: forwardDirection, previousMovementDirection: movementDirection,
                                      replacedEdgeTile: replacedEdge, replacementEdgeTile: replacementEdge,
                                      trimmedEdgeLength: trimmedEdgeLength,
                                      trimmedGray: trimmedGray, trimmedStrengths: trimmedStrengths,
                                      previousWorldTopChrome: prevWorldTopChrome,
                                      previousWorldBottomChrome: prevWorldBottomChrome))
            if let replacedEdge { retiredUndoTileURLs.append(replacedEdge.url) }
            if growsBefore {
                tiles.insert(tile, at: 0)
                var combined = addedGray; combined.append(worldGray); worldGray = combined
                worldStrengths.insert(contentsOf: strengths, at: 0)
                lower = position
            } else {
                tiles.append(tile); worldGray.append(addedGray); worldStrengths.append(contentsOf: strengths)
                upper = candidateEnd
            }
            diskBytes += tile.bytes; rememberMovement(to: position); currentPosition = position; forwardDirection = direction
            lastViewportPlane = plane
            if staticBands.top > 0 { worldTopChrome = max(worldTopChrome, staticBands.top) }
            if staticBands.bottom > 0 { worldBottomChrome = staticBands.bottom } else if growsAfter { worldBottomChrome = 0 }
            if growsBefore && staticBands.top == 0 { worldTopChrome = 0 }
            do { preview = try render(maximumEdge: Self.previewMaximumEdge) }
            catch { removeLastGrowth(); throw error }
            return .appended(pixels: max(1, amount - trimmedEdgeLength))
        } catch {
            rollbackTrimmedEdge()
            throw error
        }
    }

    /// Trim only content outside the matched current viewport. Stage new edge
    /// strips and the small preview first; any failure leaves trusted files and
    /// registration state untouched. No full-length bitmap is allocated here.
    func cropBeforeCurrent() throws -> ScrollCaptureSnapshot {
        try crop(toLower: currentPosition, upper: upper)
    }

    func cropAfterCurrent() throws -> ScrollCaptureSnapshot {
        try crop(toLower: lower, upper: currentPosition + viewportLength)
    }

    private func crop(toLower proposedLower: Int, upper proposedUpper: Int) throws -> ScrollCaptureSnapshot {
        try checkActive()
        guard !tiles.isEmpty else { throw ScrollCaptureError.message("请先开始长截图，再裁剪当前画面前后的内容。") }
        let nextLower = max(lower, proposedLower), nextUpper = min(upper, proposedUpper)
        guard nextLower <= currentPosition, nextUpper >= currentPosition + viewportLength else {
            throw ScrollCaptureError.message("当前画面不在已匹配的范围内，请先返回预览中的已采集位置。")
        }
        guard nextLower != lower || nextUpper != upper else { return snapshot() }
        var kept: [Tile] = [], staged: [Tile] = []
        do {
            for tile in tiles {
                try checkActive()
                let first = max(tile.start, nextLower), last = min(tile.start + tile.length, nextUpper)
                guard last > first else { continue }
                if first == tile.start && last == tile.start + tile.length { kept.append(tile); continue }
                let replacement = try cropTileFile(tile, offset: first - tile.start, length: last - first, start: first,
                                                   reservingBytes: staged.reduce(0) { $0 + $1.bytes })
                staged.append(replacement); kept.append(replacement)
            }
            guard !kept.isEmpty else { throw ScrollCaptureError.message("裁剪没有保留有效内容，当前结果未改变。") }
            let nextPreview = try render(tiles: kept, lower: nextLower, upper: nextUpper, maximumEdge: Self.previewMaximumEdge)
            try checkActive()
            let first = nextLower - lower, last = nextUpper - lower
            let nextGray = worldGray.subdata(in: (first * crossSamples)..<(last * crossSamples))
            let nextStrengths = Array(worldStrengths[first..<last])
            let previous = tiles
            tiles = kept; lower = nextLower; upper = nextUpper
            worldGray = nextGray; worldStrengths = nextStrengths
            diskBytes = kept.reduce(0) { $0 + $1.bytes }; preview = nextPreview
            // Old growth steps refer to deleted strips. Future growth, including
            // a newly chosen reverse direction, starts from this retained range.
            undoSteps.removeAll(); forwardDirection = nil
            lastViewportPlane = nil; worldTopChrome = 0; worldBottomChrome = 0
            let retainedURLs = Set(kept.map(\.url))
            for tile in previous where !retainedURLs.contains(tile.url) { try? FileManager.default.removeItem(at: tile.url) }
            for retired in retiredUndoTileURLs where !retainedURLs.contains(retired) { try? FileManager.default.removeItem(at: retired) }
            retiredUndoTileURLs.removeAll()
            return snapshot()
        } catch {
            for tile in staged { try? FileManager.default.removeItem(at: tile.url) }
            throw error
        }
    }

    private func cropTileFile(_ tile: Tile, offset: Int, length: Int, start: Int, reservingBytes: Int64 = 0) throws -> Tile {
        guard let source = CGImageSourceCreateWithURL(tile.url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ScrollCaptureError.message("长截图的边缘片段不可读，未改变当前结果，请重试。")
        }
        let rect = axis == .vertical ? CGRect(x: 0, y: offset, width: crossPixels, height: length) :
            CGRect(x: offset, y: 0, width: length, height: crossPixels)
        guard let edge = image.cropping(to: rect) else {
            throw ScrollCaptureError.message("无法裁剪边缘片段，当前结果仍保留。")
        }
        return try writeTile(edge, start: start, length: length, reservingBytes: reservingBytes)
    }

    private func rememberMovement(to position: Int) {
        if position != currentPosition { movementDirection = position > currentPosition ? 1 : -1 }
    }

    func undo() throws -> ScrollCaptureSnapshot {
        try checkActive()
        guard !undoSteps.isEmpty, tiles.count > 1 else { return snapshot() }
        removeLastGrowth()
        preview = try render(maximumEdge: Self.previewMaximumEdge)
        return snapshot()
    }

    private func removeLastGrowth() {
        guard let step = undoSteps.popLast(), tiles.count > 1 else { return }
        let tile = step.atStart ? tiles.removeFirst() : tiles.removeLast()
        try? FileManager.default.removeItem(at: tile.url)
        diskBytes -= tile.bytes
        if step.atStart {
            lower += step.length; worldGray.removeSubrange(0..<(step.length * crossSamples)); worldStrengths.removeFirst(step.length)
            if let old = step.replacedEdgeTile, let rep = step.replacementEdgeTile, step.trimmedEdgeLength > 0 {
                tiles[0] = old
                try? FileManager.default.removeItem(at: rep.url)
                retiredUndoTileURLs.removeAll { $0 == old.url }
                diskBytes += old.bytes - rep.bytes
                lower -= step.trimmedEdgeLength
                var combined = step.trimmedGray; combined.append(worldGray); worldGray = combined
                worldStrengths.insert(contentsOf: step.trimmedStrengths, at: 0)
            }
        } else {
            upper -= step.length; worldGray.removeLast(step.length * crossSamples); worldStrengths.removeLast(step.length)
            if let old = step.replacedEdgeTile, let rep = step.replacementEdgeTile, step.trimmedEdgeLength > 0 {
                tiles[tiles.count - 1] = old
                try? FileManager.default.removeItem(at: rep.url)
                retiredUndoTileURLs.removeAll { $0 == old.url }
                diskBytes += old.bytes - rep.bytes
                upper += step.trimmedEdgeLength
                worldGray.append(step.trimmedGray)
                worldStrengths.append(contentsOf: step.trimmedStrengths)
            }
        }
        currentPosition = min(max(lower, step.previousPosition), upper - viewportLength)
        forwardDirection = step.previousDirection
        movementDirection = step.previousMovementDirection
        worldTopChrome = step.previousWorldTopChrome
        worldBottomChrome = step.previousWorldBottomChrome
        lastViewportPlane = nil
    }

    func snapshot() -> ScrollCaptureSnapshot {
        ScrollCaptureSnapshot(width: axis == .vertical ? crossPixels : upper - lower,
                              height: axis == .vertical ? upper - lower : crossPixels,
                              segmentCount: tiles.count, canUndo: !undoSteps.isEmpty,
                              position: currentPosition, thumbnail: preview,
                              viewportRect: tiles.isEmpty ? .zero : axis == .vertical ?
                                CGRect(x: 0, y: currentPosition - lower, width: crossPixels, height: viewportLength) :
                                CGRect(x: currentPosition - lower, y: 0, width: viewportLength, height: crossPixels),
                              movementDirection: movementDirection, lowerBound: lower, upperBound: upper)
    }

    func finish() throws -> CGImage {
        try checkActive()
        guard !tiles.isEmpty else { throw ScrollCaptureError.message("当前没有可导出的长截图。") }
        return try render(maximumEdge: nil)
    }

    func cancel() {
        cancelled = true; tiles.removeAll(); undoSteps.removeAll(); retiredUndoTileURLs.removeAll()
        worldGray.removeAll(); worldStrengths.removeAll(); lastViewportPlane = nil; preview = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func checkActive() throws {
        try Task.checkCancellation()
        if cancelled { throw CancellationError() }
    }
    private func checkSize(width: Int, height: Int) throws {
        guard width > 0, height > 0, max(width, height) <= limits.maxEdge,
              Int64(width) * Int64(height) <= limits.maxPixels else {
            throw ScrollCaptureError.message("长图已达到像素上限（最长边 \(limits.maxEdge) px、\(limits.maxPixels / 1_000_000) MP），请结束并保存当前结果。")
        }
    }
    private func writeTile(_ image: CGImage, start: Int, length: Int, reservingBytes: Int64 = 0) throws -> Tile {
        try checkActive(); sequence += 1
        let url = directory.appendingPathComponent(String(format: "tile-%05d.png", sequence))
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ScrollCaptureError.message("无法建立长截图临时文件，请检查磁盘空间。")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { try? FileManager.default.removeItem(at: url); throw ScrollCaptureError.message("长截图临时文件写入失败，当前结果已保留。") }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        guard diskBytes + reservingBytes + size <= limits.maxDiskBytes else {
            try? FileManager.default.removeItem(at: url)
            throw ScrollCaptureError.message("长截图临时文件已达到本次空间上限，请结束并保存。")
        }
        return Tile(url: url, start: start, length: length, bytes: size)
    }

    private func grayPlane(_ image: CGImage) throws -> GrayPlane {
        let length = axis == .vertical ? image.height : image.width
        let cross = min(96, axis == .vertical ? image.width : image.height)
        let width = axis == .vertical ? cross : length, height = axis == .vertical ? length : cross
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            throw ScrollCaptureError.message("无法准备长截图配准。")
        }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let source = context.data!.assumingMemoryBound(to: UInt8.self)
        var bytes = Data(count: cross * length)
        bytes.withUnsafeMutableBytes { storage in
            let target = storage.bindMemory(to: UInt8.self)
            for row in 0..<length { for column in 0..<cross {
                target[row * cross + column] = axis == .vertical ? source[row * width + column] : source[column * width + row]
            } }
        }
        let colStart = cross > 8 ? 1 : 0
        let scrollbarMargin = cross >= 24 ? max(2, cross / 24) : (cross > 4 ? 1 : 0)
        let colEnd = max(colStart + 1, cross - scrollbarMargin)
        var strengths = [Double](repeating: 0, count: length)
        var verticalGrad = [Double](repeating: 0, count: length)
        var maxStrength = 0.0
        for row in 0..<length {
            var hEnergy = 0
            for column in 1..<cross { hEnergy += abs(Int(bytes[row * cross + column]) - Int(bytes[row * cross + column - 1])) }
            var vEnergy = 0
            if row > 0 {
                for column in colStart..<colEnd {
                    vEnergy += abs(Int(bytes[row * cross + column]) - Int(bytes[(row - 1) * cross + column]))
                }
            }
            let vGrad = Double(vEnergy) / Double(max(1, colEnd - colStart))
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

    private func differenceAtCurrent(_ plane: GrayPlane) -> Double {
        guard currentPosition >= lower, currentPosition + viewportLength <= upper, plane.cross == crossSamples else { return .infinity }
        var error = 0, count = 0
        for sample in 0..<min(96, viewportLength) {
            let row = sample * (viewportLength - 1) / max(1, min(96, viewportLength) - 1)
            let world = (currentPosition - lower + row) * crossSamples, candidate = row * crossSamples
            for column in 0..<crossSamples { error += min(96, abs(Int(worldGray[world + column]) - Int(plane.bytes[candidate + column]))); count += 1 }
        }
        return Double(error) / Double(max(1, count) * 255)
    }

    private func detectStaticBands(for plane: GrayPlane) -> (top: Int, bottom: Int) {
        guard let previous = lastViewportPlane, previous.length == plane.length, previous.cross == plane.cross,
              viewportLength >= 64 else { return (0, 0) }
        let colStart = crossSamples > 8 ? 1 : 0
        let scrollbarMargin = crossSamples >= 24 ? max(2, crossSamples / 24) : (crossSamples > 4 ? 1 : 0)
        let colEnd = max(colStart + 1, crossSamples - scrollbarMargin)
        func rowStats(_ row: Int) -> (meanDiff: Double, changedFraction: Double) {
            let base = row * crossSamples
            var diff = 0, changed = 0, count = 0
            for column in colStart..<colEnd {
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
        let maxChrome = min(110, viewportLength / 4)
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
        guard midSum / Double(max(1, midCount)) >= 0.016 else { return (0, 0) }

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

    private func locate(_ plane: GrayPlane, skipTop: Int = 0, skipBottom: Int = 0, ignoreWorldChrome: Bool = false) throws -> Int {
        guard plane.cross == crossSamples, plane.features.count >= 3 else {
            throw ScrollCaptureError.alignment("画面缺少可匹配的内容，请保留更多文字或图像，并避开大块空白。")
        }
        let worldLo = ignoreWorldChrome ? lower : min(upper, lower + worldTopChrome)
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
                if peaks.count > 28 { peaks.sort { $0.score < $1.score }; peaks.removeLast() }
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
            verified.sort { $0.score < $1.score }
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
                                             skipBottom: skipBottom, worldLo: worldLo, worldHi: worldHi)
        }
        try checkActive()
        return best.position
    }

    /// Repeated chat bubbles, list rows or blank bands can make several offsets
    /// look alike on sampled rows. Re-score the contenders over every overlapping
    /// row, then fall back to motion continuity before reporting ambiguity.
    private func resolveAmbiguousMatch(_ verified: [Candidate], plane: GrayPlane, overlap: Int, skipTop: Int,
                                       skipBottom: Int, worldLo: Int, worldHi: Int) throws -> Int {
        guard let best = verified.first else {
            throw ScrollCaptureError.alignment("没有找到可信重叠，请减小滚动距离或往回滚一点。")
        }
        let colStart = crossSamples > 8 ? 1 : 0
        let scrollbarMargin = crossSamples >= 24 ? max(2, crossSamples / 24) : (crossSamples > 4 ? 1 : 0)
        let colEnd = max(colStart + 1, crossSamples - scrollbarMargin)
        func fullError(_ position: Int) -> Double {
            let start = max(skipTop, worldLo - position)
            let end = min(viewportLength - skipBottom, worldHi - position)
            guard end - start >= overlap else { return .infinity }
            let worldOffset = position - lower
            var difference = 0, count = 0
            for row in start..<end {
                let world = (worldOffset + row) * crossSamples, candidate = row * crossSamples
                for column in colStart..<colEnd {
                    difference += min(96, abs(Int(worldGray[world + column]) - Int(plane.bytes[candidate + column])))
                    count += 1
                }
            }
            return Double(difference) / Double(max(1, count) * 255)
        }
        let tolerance = max(0.006, best.score * 0.6)
        let exact = verified.prefix(6).filter { $0.score <= best.score + tolerance }
            .map { (position: $0.position, error: fullError($0.position)) }
            .filter { $0.error.isFinite }
            .sorted { $0.error < $1.error }
        guard let top = exact.first, top.error <= 0.04 else {
            throw ScrollCaptureError.alignment("没有找到可信重叠，请减小滚动距离或往回滚一点。")
        }
        let margin = max(0.0015, top.error * 0.25)
        if exact.count == 1 || exact[1].error - top.error > margin {
            try checkActive()
            return top.position
        }
        // Truly identical content: samples arrive every ~0.1 s, so the offset
        // nearest the last matched viewport is the physically plausible one.
        let byDistance = exact.filter { $0.error <= top.error + margin }
            .sorted { abs($0.position - currentPosition) < abs($1.position - currentPosition) }
        let nearest = abs(byDistance[0].position - currentPosition)
        let second = byDistance.count > 1 ? abs(byDistance[1].position - currentPosition) : Int.max
        if second >= max(nearest * 2, nearest + 12) {
            try checkActive()
            return byDistance[0].position
        }
        throw ScrollCaptureError.alignment("这段内容重复较多，请再滚动一点以便对齐。")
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
        let colStart = crossSamples > 8 ? 1 : 0
        let scrollbarMargin = crossSamples >= 24 ? max(2, crossSamples / 24) : (crossSamples > 4 ? 1 : 0)
        let colEnd = max(colStart + 1, crossSamples - scrollbarMargin)
        let colStep = detailed ? 1 : 2

        func rawRowError(_ worldRow: Int, _ candidateRow: Int) -> Double {
            let world = worldRow * crossSamples
            let candidate = candidateRow * crossSamples
            var difference = 0, count = 0
            for column in stride(from: colStart, to: colEnd, by: colStep) {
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
        return richTrimmed * 0.6 + uniformTrimmed * 0.4 + 0.006 * mismatchFraction
    }
    private func lowerBound(_ values: [Int], _ target: Int) -> Int {
        var first = 0, last = values.count
        while first < last { let middle = first + (last - first) / 2; if values[middle] < target { first = middle + 1 } else { last = middle } }
        return first
    }

    private func render(maximumEdge: Int?) throws -> CGImage {
        try render(tiles: tiles, lower: lower, upper: upper, maximumEdge: maximumEdge)
    }

    private func render(tiles: [Tile], lower: Int, upper: Int, maximumEdge: Int?) throws -> CGImage {
        let width = axis == .vertical ? crossPixels : upper - lower
        let height = axis == .vertical ? upper - lower : crossPixels
        try checkSize(width: width, height: height)
        let scale = maximumEdge.map { min(1, Double($0) / Double(max(width, height))) } ?? 1
        let outputWidth = max(1, Int((Double(width) * scale).rounded())), outputHeight = max(1, Int((Double(height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: outputWidth, height: outputHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ScrollCaptureError.message("无法生成长图，请结束其他大图任务后重试，已采集内容仍保留。")
        }
        context.interpolationQuality = scale < 1 ? .medium : .none
        for tile in tiles {
            try checkActive()
            guard let source = CGImageSourceCreateWithURL(tile.url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw ScrollCaptureError.message("长截图的临时片段不可读，请保留会话后重试。")
            }
            let offset = tile.start - lower
            let rect = axis == .vertical ? CGRect(x: 0, y: height - offset - tile.length, width: crossPixels, height: tile.length) :
                CGRect(x: offset, y: 0, width: tile.length, height: crossPixels)
            context.draw(image, in: CGRect(x: Double(rect.minX) * scale, y: Double(rect.minY) * scale, width: Double(rect.width) * scale, height: Double(rect.height) * scale))
        }
        guard let image = context.makeImage() else { throw ScrollCaptureError.message("无法生成长截图。") }
        return image
    }
}
