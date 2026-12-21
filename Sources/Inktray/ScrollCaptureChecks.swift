import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Generated page fragments only. These checks never capture or scroll a desktop.
enum ScrollCaptureChecks {
    static func run(directory: URL) async throws -> [String: Any] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let verticalPage = try fixture(width: 320, height: 720, seed: 4827)
        let vertical = try ScrollCaptureEngine(axis: .vertical)
        _ = try await vertical.begin(crop(verticalPage, x: 0, y: 0, width: 320, height: 240))
        try require(try await vertical.accept(crop(verticalPage, x: 0, y: 100, width: 320, height: 240)) == .appended(pixels: 100), "Vertical first overlap did not append exactly 100 pixels")
        _ = try await vertical.accept(crop(verticalPage, x: 0, y: 220, width: 320, height: 240))
        let covered = await vertical.snapshot()
        try require(try await vertical.accept(crop(verticalPage, x: 0, y: 110, width: 320, height: 240)) == .relocated, "Scrolling back into covered pixels added a duplicate segment")
        try require(try await vertical.accept(crop(verticalPage, x: 0, y: 110, width: 320, height: 240)) == .unchanged, "An identical viewport increased the output")
        try require(await vertical.snapshot().height == covered.height, "Rollback changed already covered dimensions")
        _ = try await vertical.accept(crop(verticalPage, x: 0, y: 350, width: 320, height: 240))
        _ = try await vertical.accept(crop(verticalPage, x: 0, y: 480, width: 320, height: 240))
        let verticalOutput = try await vertical.finish()
        try identical(verticalOutput, verticalPage, "Vertical stitching contains lost, repeated or reordered rows")
        try write(verticalOutput, to: directory.appendingPathComponent("scroll-vertical.png"))
        let relocated = try await vertical.accept(crop(verticalPage, x: 0, y: 180, width: 320, height: 240))
        let viewport = await vertical.snapshot()
        try require(relocated == .relocated && viewport.viewportRect == CGRect(x: 0, y: 180, width: 320, height: 240) &&
                    viewport.movementDirection == -1, "Preview failed to follow reverse movement")
        try identical(try await vertical.finish(), verticalOutput, "Rewinding damaged earlier pixels")
        await vertical.cancel()

        let horizontalPage = try fixture(width: 820, height: 260, seed: 7381)
        let horizontal = try ScrollCaptureEngine(axis: .horizontal)
        _ = try await horizontal.begin(crop(horizontalPage, x: 0, y: 0, width: 320, height: 260))
        for x in [140, 280, 100, 430, 500] { _ = try await horizontal.accept(crop(horizontalPage, x: x, y: 0, width: 320, height: 260)) }
        let horizontalOutput = try await horizontal.finish()
        try identical(horizontalOutput, horizontalPage, "Horizontal stitching contains lost, repeated or reordered columns")
        try write(horizontalOutput, to: directory.appendingPathComponent("scroll-horizontal.png"))
        await horizontal.cancel()

        // Starting by scrolling upward is valid. Once that direction is chosen,
        // moving back through covered content is allowed without adding it again.
        let upward = try ScrollCaptureEngine(axis: .vertical)
        _ = try await upward.begin(crop(verticalPage, x: 0, y: 480, width: 320, height: 240))
        _ = try await upward.accept(crop(verticalPage, x: 0, y: 350, width: 320, height: 240))
        _ = try await upward.accept(crop(verticalPage, x: 0, y: 220, width: 320, height: 240))
        let upwardOutput = try await upward.finish()
        try identical(upwardOutput, crop(verticalPage, x: 0, y: 220, width: 320, height: 500), "Initial reverse direction did not preserve pixel order")
        _ = try await upward.accept(crop(verticalPage, x: 0, y: 350, width: 320, height: 240))
        let negativePosition = await upward.snapshot()
        try require(negativePosition.lowerBound == -260 && negativePosition.viewportRect.minY == 130,
                    "The viewport did not follow negative world coordinates")
        try identical(try await upward.finish(), upwardOutput, "Reverse navigation changed retained rows")
        await upward.cancel()

        let guarded = try ScrollCaptureEngine(axis: .vertical)
        _ = try await guarded.begin(crop(verticalPage, x: 0, y: 100, width: 320, height: 240))
        _ = try await guarded.accept(crop(verticalPage, x: 0, y: 220, width: 320, height: 240))
        let beforeRejected = await guarded.snapshot()
        do { _ = try await guarded.accept(crop(verticalPage, x: 0, y: 0, width: 320, height: 240)); throw failure("Reverse growth past the original start was silently accepted") }
        catch { try require(error.localizedDescription.contains("起点"), "Unexpected reverse-growth error: \(error.localizedDescription)") }
        try require(await guarded.snapshot().height == beforeRejected.height, "A rejected reverse frame changed the trusted result")
        await guarded.cancel()

        let noOverlap = try ScrollCaptureEngine(axis: .vertical)
        _ = try await noOverlap.begin(crop(verticalPage, x: 0, y: 0, width: 320, height: 240))
        do { _ = try await noOverlap.accept(crop(verticalPage, x: 0, y: 400, width: 320, height: 240)); throw failure("A frame without overlap was silently appended") }
        catch { try require(error.localizedDescription.contains("重叠") || error.localizedDescription.contains("纹理"), "Unexpected no-overlap error: \(error.localizedDescription)") }
        try require(await noOverlap.snapshot().height == 240, "A failed match changed the initial result")
        await noOverlap.cancel()

        let changedScene = try ScrollCaptureEngine(axis: .vertical)
        _ = try await changedScene.begin(crop(verticalPage, x: 0, y: 0, width: 320, height: 240))
        let unrelated = try fixture(width: 320, height: 240, seed: 993_833)
        do { _ = try await changedScene.accept(unrelated); throw failure("An unrelated dynamic scene was silently appended") }
        catch { try require(error.localizedDescription.contains("重叠") || error.localizedDescription.contains("纹理"), "Unexpected unrelated-scene error: \(error.localizedDescription)") }
        try require(await changedScene.snapshot().height == 240, "A changed scene damaged the trusted initial frame")
        try identical(try await changedScene.finish(), crop(verticalPage, x: 0, y: 0, width: 320, height: 240), "Rejected dynamic scene replaced trusted pixels")
        await changedScene.cancel()

        let wrongAxis = try ScrollCaptureEngine(axis: .vertical)
        _ = try await wrongAxis.begin(crop(horizontalPage, x: 0, y: 0, width: 320, height: 240))
        do { _ = try await wrongAxis.accept(crop(horizontalPage, x: 120, y: 0, width: 320, height: 240)); throw failure("Off-axis movement was silently stitched") }
        catch { try require(error.localizedDescription.contains("重叠") || error.localizedDescription.contains("纹理"), "Unexpected off-axis error: \(error.localizedDescription)") }
        await wrongAxis.cancel()

        let body1 = crop(verticalPage, x: 0, y: 0, width: 320, height: 220)
        let body2 = crop(verticalPage, x: 0, y: 100, width: 320, height: 220)
        var limits = ScrollCaptureLimits(); limits.maxEdge = 300
        let limited = try ScrollCaptureEngine(axis: .vertical, limits: limits)
        _ = try await limited.begin(crop(verticalPage, x: 0, y: 0, width: 200, height: 240))
        do { _ = try await limited.accept(crop(verticalPage, x: 0, y: 100, width: 200, height: 240)); throw failure("Pixel limits were exceeded") }
        catch { try require(error.localizedDescription.contains("像素上限"), "Unexpected size-limit error") }
        try require(await limited.snapshot().height == 240, "A size-limit failure discarded the valid part")
        await limited.cancel()
        do { _ = try await limited.finish(); throw failure("Cancelled engine generated a successful output") }
        catch { try require(error is CancellationError, "Cancelled engine did not reject later output") }

        let still1 = try ScrollCaptureFingerprint(body1), still2 = try ScrollCaptureFingerprint(body1)
        let moving = try ScrollCaptureFingerprint(body2)
        try require(still1.isStable(comparedTo: still2) && !still1.isStable(comparedTo: moving), "Stable-frame detector accepted a moving page")

        // Real desktop views often include a fixed sticky header and a fading/moving
        // scrollbar inside the selection. Registration must still align the scrolling body.
        let sticky = try ScrollCaptureEngine(axis: .vertical)
        let frame0 = try overlayFixedHeaderAndScrollbar(crop(verticalPage, x: 0, y: 0, width: 320, height: 240), headerHeight: 34, thumbY: 40)
        let frame1 = try overlayFixedHeaderAndScrollbar(crop(verticalPage, x: 0, y: 80, width: 320, height: 240), headerHeight: 34, thumbY: 120)
        _ = try await sticky.begin(frame0)
        let stickyStep = try await sticky.accept(frame1)
        try require(stickyStep == .appended(pixels: 80), "Sticky header + moving scrollbar broke scroll alignment: \(stickyStep)")
        try require(try await sticky.accept(frame1, estimatedMovement: 80) == .unchanged,
                    "An idle viewport with a sticky header unexpectedly moved")
        await sticky.cancel()

        // Dark-mode low-contrast text/lines must still extract features and stitch cleanly.
        let darkPage = try darkModeFixture(width: 320, height: 600)
        let dark = try ScrollCaptureEngine(axis: .vertical)
        _ = try await dark.begin(crop(darkPage, x: 0, y: 0, width: 320, height: 240))
        try require(try await dark.accept(crop(darkPage, x: 0, y: 120, width: 320, height: 240)) == .appended(pixels: 120), "Low-contrast dark mode UI failed to stitch")
        try require(try await dark.accept(crop(darkPage, x: 0, y: 240, width: 320, height: 240)) == .appended(pixels: 120), "Low-contrast dark mode second step failed")
        try identical(try await dark.finish(), crop(darkPage, x: 0, y: 0, width: 320, height: 480), "Dark mode stitching lost exact pixels")
        await dark.cancel()

        // Fixed headers and footers must appear only at the outer edges.
        let chromeEngine = try ScrollCaptureEngine(axis: .vertical)
        let chromeFrame0 = try overlayFixedHeaderAndScrollbar(crop(verticalPage, x: 0, y: 0, width: 320, height: 240),
                                                              headerHeight: 30, thumbY: 40, footerHeight: 28)
        let chromeFrame1 = try overlayFixedHeaderAndScrollbar(crop(verticalPage, x: 0, y: 90, width: 320, height: 240),
                                                              headerHeight: 30, thumbY: 96, footerHeight: 28)
        let chromeFrame2 = try overlayFixedHeaderAndScrollbar(crop(verticalPage, x: 0, y: 180, width: 320, height: 240),
                                                              headerHeight: 30, thumbY: 152, footerHeight: 28)
        _ = try await chromeEngine.begin(chromeFrame0)
        let chromeStep1 = try await chromeEngine.accept(chromeFrame1)
        try require(chromeStep1 == .appended(pixels: 90), "Sticky header + footer first step failed: \(chromeStep1)")
        let afterChrome1 = try await chromeEngine.finish()
        try require(afterChrome1.height == 330, "Unexpected height after chrome seam replacement: \(afterChrome1.height)")
        try require(try await chromeEngine.accept(chromeFrame0) == .relocated,
                    "Rewinding a fixed-header list duplicated a segment")
        let chromeStep2 = try await chromeEngine.accept(chromeFrame2)
        try require(chromeStep2 == .appended(pixels: 90), "Sticky header + footer second step failed: \(chromeStep2)")
        let chromeMerged = try await chromeEngine.finish()
        try require(chromeMerged.height == 420, "Unexpected stitched height with header and footer: \(chromeMerged.height)")
        try identical(crop(chromeMerged, x: 0, y: 30, width: 308, height: 420 - 30 - 28),
                      crop(verticalPage, x: 0, y: 30, width: 308, height: 420 - 30 - 28),
                      "Sticky footer pixels leaked into the stitched interior seam")
        await chromeEngine.cancel()

        let prepend = try ScrollCaptureEngine(axis: .vertical)
        _ = try await prepend.begin(chromeFrame2)
        for frame in [chromeFrame1, chromeFrame2, chromeFrame0] { _ = try await prepend.accept(frame) }
        try identical(crop(try await prepend.finish(), x: 0, y: 30, width: 308, height: 420 - 30 - 28),
                      crop(verticalPage, x: 0, y: 30, width: 308, height: 420 - 30 - 28),
                      "Sticky header pixels leaked into a prepended seam")
        await prepend.cancel()

        // Small corner artifacts do not span the row like a fixed footer.
        // They must stay at the very end, even with very small scroll steps.
        let corners = try ScrollCaptureEngine(axis: .vertical)
        func roundedFrame(_ y: Int) throws -> CGImage {
            var data = try pixels(crop(verticalPage, x: 0, y: y, width: 320, height: 240))
            for row in 224..<240 {
                let start = row * 320 * 4
                data.resetBytes(in: start..<(start + (row - 223) * 4))
            }
            return try image(data: data, width: 320, height: 240)
        }
        _ = try await corners.begin(roundedFrame(0))
        for offset in [5, 13, 50, 140, 90, 220] { _ = try await corners.accept(roundedFrame(offset)) }
        try identical(crop(try await corners.finish(), x: 0, y: 0, width: 320, height: 444),
                      crop(verticalPage, x: 0, y: 0, width: 320, height: 444),
                      "Rounded window corners repeated inside the assembled content")
        await corners.cancel()

        // A failed write at a fixed edge must preserve both the original
        // pixels and the temporary files of the last complete frame.
        let budgetRoot = directory.appendingPathComponent("seam-budget", isDirectory: true)
        var budget = ScrollCaptureLimits()
        budget.maxDiskBytes = try pngByteCount(chromeFrame0) + 1024
        let constrained = try ScrollCaptureEngine(axis: .vertical, limits: budget, directory: budgetRoot)
        _ = try await constrained.begin(chromeFrame0)
        let owned = try FileManager.default.contentsOfDirectory(at: budgetRoot, includingPropertiesForKeys: nil).first!
        let previousFiles = Set(try FileManager.default.contentsOfDirectory(atPath: owned.path))
        do { _ = try await constrained.accept(chromeFrame1); throw failure("A strip exceeded the disk budget") }
        catch { try require(error.localizedDescription.contains("空间上限"), "Unexpected disk budget error") }
        let retained = await constrained.snapshot()
        try require(retained.position == 0 && retained.segmentCount == 1 &&
                    Set(try FileManager.default.contentsOfDirectory(atPath: owned.path)) == previousFiles,
                    "A failed write changed trusted state or left a staged strip")
        try identical(try await constrained.finish(), chromeFrame0, "A failed write damaged the fixed edge")
        await constrained.cancel()

        // Fast large-step scrolls (up to ~85% of the viewport height, leaving only 36px overlap)
        // must still find the overlap reliably without false "no overlap" errors.
        let fastScroll = try ScrollCaptureEngine(axis: .vertical)
        _ = try await fastScroll.begin(crop(verticalPage, x: 0, y: 0, width: 320, height: 240))
        try require(try await fastScroll.accept(crop(verticalPage, x: 0, y: 204, width: 320, height: 240)) == .appended(pixels: 204),
                    "Fast 85%-viewport scroll step failed to find overlap")
        await fastScroll.cancel()

        // Strictly repeating content (identical bubbles/rows every 60 px) must not
        // stop with an ambiguity error; motion continuity picks the right offset.
        let periodic = try periodicFixture(width: 320, height: 600, period: 60, seed: 6113)
        let repeating = try ScrollCaptureEngine(axis: .vertical)
        _ = try await repeating.begin(crop(periodic, x: 0, y: 0, width: 320, height: 240))
        for y in [20, 40, 60, 80] {
            let step = try await repeating.accept(crop(periodic, x: 0, y: y, width: 320, height: 240))
            try require(step == .appended(pixels: 20), "Repeated content step \(y) was not stitched by continuity: \(step)")
        }
        try identical(try await repeating.finish(), crop(periodic, x: 0, y: 0, width: 320, height: 320),
                      "Repeated content stitched with lost or duplicated rows")
        await repeating.cancel()
        try await checkSimilarRows()
        try await checkLongSeams()

        return ["verticalExactPixels": "passed", "horizontalExactPixels": "passed", "initialReverseDirection": "passed",
                "viewportPositionAndMovementDirection": "passed", "negativeViewportPosition": "passed",
                "rollbackAndRepeatedFrames": "passed", "failedAppendPreservesTrustedPixelsAndFiles": "passed",
                "stickyHeaderAndScrollbarTolerated": "passed", "stickyEdgesAfterRewind": "passed in both directions",
                "windowCornersExcludedAtSeams": "passed",
                "longSeams": "passed: opaque scaled previews, exact output, tall footer and floating divider",
                "fastLargeStepOverlapMatched": "passed", "repeatedContentResolvedByContinuity": "passed",
                "similarNumberedRows": "passed: both axes, fine steps, whole rows, large steps and exact output",
                "ambiguousMovement": "passed: no blind append, wheel tie break, rewind and idle",
                "darkModeLowContrastExactPixels": "passed",
                "noOverlapAndOffAxisRejected": "passed", "unrelatedDynamicSceneRejected": "passed", "reverseBeyondStartRejected": "passed", "pixelLimitsPreserveTrustedResult": "passed",
                "cancelRejectsLateOutput": "passed", "stableFrames": "passed", "source": "generated page fragments; no desktop capture or input automation"]
    }

    private static func checkLongSeams() async throws {
        let cross = 160, viewport = 720, step = 211, count = 20
        let length = viewport + count * step
        for axis in ScrollCaptureAxis.allCases {
            let vertical = axis == .vertical
            let page = try fixture(width: vertical ? cross : length, height: vertical ? length : cross, seed: 443)
            func frame(_ index: Int) -> CGImage {
                crop(page, x: vertical ? 0 : (count - index) * step, y: vertical ? index * step : 0,
                     width: vertical ? cross : viewport, height: vertical ? viewport : cross)
            }
            let engine = try ScrollCaptureEngine(axis: axis)
            _ = try await engine.begin(frame(0))
            for index in 1...count { _ = try await engine.accept(frame(index)) }
            guard let preview = await engine.snapshot().thumbnail else { throw failure("Missing long preview") }
            let bytes = try pixels(preview)
            try require(stride(from: 3, to: bytes.count, by: 4).allSatisfy { bytes[$0] == 255 },
                        "A scaled \(axis) seam left a translucent line")
            try identical(try await engine.finish(), page, "Scaling the \(axis) preview changed the full-size output")
            await engine.cancel()
        }

        func divider(_ base: CGImage, row: Int) throws -> CGImage {
            var data = try pixels(base)
            for x in 0..<base.width {
                let i = (row * base.width + x) * 4
                data.resetBytes(in: i..<(i + 3))
            }
            return try image(data: data, width: base.width, height: base.height)
        }
        let page = try divider(fixture(width: cross, height: viewport + 3 * step, seed: 729), row: 650)
        for footer in [0, 126] {
            let delta = footer == 0 ? 8 : step
            func overlay(_ base: CGImage) throws -> CGImage {
                if footer == 0 { return try divider(base, row: base.height - 75) }
                return try overlayFixedHeaderAndScrollbar(base, headerHeight: 0, thumbY: base.height - footer, footerHeight: footer)
            }
            let engine = try ScrollCaptureEngine(axis: .vertical)
            // The floating line appears only after scrolling starts.
            let first = crop(page, x: 0, y: 0, width: cross, height: viewport)
            _ = try await engine.begin(footer == 0 ? first : overlay(first))
            for index in 1...3 {
                _ = try await engine.accept(overlay(crop(page, x: 0, y: index * delta, width: cross, height: viewport)))
            }
            let expected = try overlay(crop(page, x: 0, y: 0, width: cross, height: viewport + 3 * delta))
            try identical(try await engine.finish(), expected, "A fixed edge repeated or a real black line was lost")
            await engine.cancel()
        }
    }

    private static func overlayFixedHeaderAndScrollbar(_ base: CGImage, headerHeight: Int, thumbY: Int, footerHeight: Int = 0) throws -> CGImage {
        var bytes = try pixels(base)
        let width = base.width, height = base.height
        bytes.withUnsafeMutableBytes { storage in
            let out = storage.bindMemory(to: UInt8.self)
            for y in 0..<headerHeight {
                for x in 0..<width {
                    let i = (y * width + x) * 4
                    out[i] = 240; out[i + 1] = 242; out[i + 2] = 246; out[i + 3] = 255
                    if y == headerHeight - 1 || (y >= 10 && y <= 18 && x >= 24 && x <= 140) {
                        out[i] = 40; out[i + 1] = 52; out[i + 2] = 72
                    }
                }
            }
            if footerHeight > 0 {
                let footerStart = max(headerHeight, height - footerHeight)
                for y in footerStart..<height {
                    for x in 0..<width {
                        let i = (y * width + x) * 4
                        out[i] = 245; out[i + 1] = 246; out[i + 2] = 249; out[i + 3] = 255
                        if y == footerStart || (y >= footerStart + 8 && y <= min(height - 4, footerStart + 18) && x >= 16 && x <= width - 20) {
                            out[i] = 165; out[i + 1] = 170; out[i + 2] = 180
                        }
                    }
                }
            }
            for y in thumbY..<min(height - footerHeight, thumbY + 46) {
                for x in (width - 8)..<(width - 2) {
                    let i = (y * width + x) * 4
                    out[i] = 120; out[i + 1] = 124; out[i + 2] = 132; out[i + 3] = 255
                }
            }
        }
        return try image(data: bytes, width: width, height: height)
    }

    private static func darkModeFixture(width: Int, height: Int) throws -> CGImage {
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { storage in
            let out = storage.bindMemory(to: UInt8.self)
            for y in 0..<height {
                let band = y / 36
                let inLine = (y % 36) >= 12 && (y % 36) <= 18
                let lineLen = 80 + ((band * 53) % (width - 120))
                for x in 0..<width {
                    let i = (y * width + x) * 4
                    let lit = inLine && x >= 24 && x < 24 + lineLen && ((x + band * 7) % 11 != 0)
                    out[i] = lit ? 105 : 28
                    out[i + 1] = lit ? 114 : 30
                    out[i + 2] = lit ? 128 : 35
                    out[i + 3] = 255
                }
            }
        }
        return try image(data: data, width: width, height: height)
    }

    private static func fixture(width: Int, height: Int, seed: UInt64) throws -> CGImage {
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { storage in
            let target = storage.bindMemory(to: UInt8.self)
            for y in 0..<height { for x in 0..<width {
                let cellX = UInt64(x / 3), cellY = UInt64(y / 3)
                var value = (cellX &* 0x9E3779B97F4A7C15) ^ (cellY &* 0xBF58476D1CE4E5B9) ^ seed
                value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
                let index = (y * width + x) * 4
                target[index] = UInt8(truncatingIfNeeded: value)
                target[index + 1] = UInt8(truncatingIfNeeded: value >> 8)
                target[index + 2] = UInt8(truncatingIfNeeded: value >> 16)
                target[index + 3] = 255
            } }
        }
        return try image(data: data, width: width, height: height)
    }
    private static func checkSimilarRows() async throws {
        for axis in ScrollCaptureAxis.allCases {
            let vertical = axis == .vertical
            let page = try listFixture(axis: axis, length: 2_000, numbered: true)
            func part(_ offset: Int, length: Int = 600) -> CGImage {
                crop(page, x: vertical ? 0 : offset, y: vertical ? offset : 0,
                     width: vertical ? page.width : length, height: vertical ? length : page.height)
            }
            let engine = try ScrollCaptureEngine(axis: axis)
            _ = try await engine.begin(part(0))
            var offset = 0
            for delta in [1, 5, 12, 20, 24, 28, 30, 35, 45, 72, 91, 108, 119, 120, 145, 205, 300] {
                offset += delta
                let step = try await engine.accept(part(offset))
                try require(step == .appended(pixels: delta), "Numbered \(axis) rows misaligned at \(offset), step \(step)")
            }
            try identical(try await engine.finish(), part(0, length: 600 + offset),
                          "Repeated \(axis) rows lost or duplicated content")
            await engine.cancel()
        }

        let list = try listFixture(axis: .vertical, length: 840, numbered: false)
        let engine = try ScrollCaptureEngine(axis: .vertical)
        let base = crop(list, x: 0, y: 0, width: 960, height: 600)
        let halfRow = crop(list, x: 0, y: 30, width: 960, height: 600)
        _ = try await engine.begin(base)
        do {
            _ = try await engine.accept(halfRow)
            throw failure("Equally likely offsets were silently stitched without motion evidence")
        } catch ScrollCaptureError.ambiguous {}
        try identical(try await engine.finish(), base, "Ambiguous content changed the stitched image")
        try require(try await engine.accept(halfRow, estimatedMovement: 30) == .appended(pixels: 30),
                    "A half-row wheel movement did not resolve equal matches")
        try require(try await engine.accept(halfRow, estimatedMovement: 30) == .unchanged,
                    "A wheel estimate grew an unchanged viewport")
        try require(try await engine.accept(base, estimatedMovement: -30) == .relocated,
                    "Returning through identical rows added more content")
        await engine.cancel()
    }

    // Each 60-pixel row has the same layout. Only a small 16 x 11 marker
    // differs, so a trimmed comparison or sparse point sampling loses it.
    private static func listFixture(axis: ScrollCaptureAxis, length: Int, numbered: Bool) throws -> CGImage {
        let vertical = axis == .vertical
        let width = vertical ? 960 : length, height = vertical ? length : 960
        var data = Data(repeating: 255, count: width * height * 4)
        data.withUnsafeMutableBytes { storage in
            let bytes = storage.bindMemory(to: UInt8.self)
            for row in 0..<length {
                let y = row % 60, identifier = row / 60 + 1
                for x in 0..<960 {
                    let label = (13...29).contains(y) && (50..<840).contains(x) && x % 70 < 48 && x % 9 < 5
                    let marker = numbered && (13...23).contains(y) && (860..<876).contains(x)
                        && identifier & (1 << ((x - 860) / 2)) != 0
                    guard y == 0 || label || marker else { continue }
                    let index = (vertical ? row * width + x : x * width + row) * 4
                    let gray: UInt8 = marker ? 25 : label ? 67 : 224
                    for channel in 0..<3 { bytes[index + channel] = gray }
                }
            }
        }
        return try image(data: data, width: width, height: height)
    }

    static func periodicFixture(width: Int, height: Int, period: Int, seed: UInt64) throws -> CGImage {
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { storage in
            let target = storage.bindMemory(to: UInt8.self)
            for y in 0..<height { for x in 0..<width {
                let cellX = UInt64(x / 3), cellY = UInt64((y % period) / 3)
                var value = (cellX &* 0x9E3779B97F4A7C15) ^ (cellY &* 0xBF58476D1CE4E5B9) ^ seed
                value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
                let index = (y * width + x) * 4
                target[index] = UInt8(truncatingIfNeeded: value)
                target[index + 1] = UInt8(truncatingIfNeeded: value >> 8)
                target[index + 2] = UInt8(truncatingIfNeeded: value >> 16)
                target[index + 3] = 255
            } }
        }
        return try image(data: data, width: width, height: height)
    }
    private static func image(data: Data, width: Int, height: Int) throws -> CGImage {
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { throw failure("Cannot create a fixture image") }
        return image
    }
    private static func crop(_ image: CGImage, x: Int, y: Int, width: Int, height: Int) -> CGImage { image.cropping(to: CGRect(x: x, y: y, width: width, height: height))! }
    private static func pixels(_ image: CGImage) throws -> Data {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure("Cannot compare fixture pixels") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: context.data!, count: image.width * image.height * 4)
    }
    static func identical(_ actual: CGImage, _ expected: CGImage, _ message: String) throws {
        try require(actual.width == expected.width && actual.height == expected.height && (try pixels(actual)) == (try pixels(expected)), message)
    }
    private static func write(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw failure("Cannot write fixture output") }
        CGImageDestinationAddImage(destination, image, nil)
        try require(CGImageDestinationFinalize(destination), "Cannot finish fixture output")
    }
    private static func pngByteCount(_ image: CGImage) throws -> Int64 {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw failure("Cannot encode disk budget fixture") }
        CGImageDestinationAddImage(destination, image, nil)
        try require(CGImageDestinationFinalize(destination), "Cannot encode disk budget fixture")
        return Int64(data.length)
    }
    private static func require(_ value: Bool, _ message: String) throws { if !value { throw failure(message) } }
    private static func failure(_ message: String) -> NSError { NSError(domain: "self-check.scroll-capture", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
