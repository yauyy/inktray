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
        let undone = try await vertical.undo()
        try require(undone.height == 590 && undone.canUndo, "Undo did not remove only the last new strip")
        let afterUndo = try await vertical.finish()
        try identical(afterUndo, crop(verticalPage, x: 0, y: 0, width: 320, height: 590), "Undo damaged earlier pixel content")
        await vertical.cancel()

        let horizontalPage = try fixture(width: 820, height: 260, seed: 7381)
        let horizontal = try ScrollCaptureEngine(axis: .horizontal)
        _ = try await horizontal.begin(crop(horizontalPage, x: 0, y: 0, width: 320, height: 260))
        for x in [140, 280, 100, 430, 500] { _ = try await horizontal.accept(crop(horizontalPage, x: x, y: 0, width: 320, height: 260)) }
        let horizontalOutput = try await horizontal.finish()
        try identical(horizontalOutput, horizontalPage, "Horizontal stitching contains lost, repeated or reordered columns")
        try write(horizontalOutput, to: directory.appendingPathComponent("scroll-horizontal.png"))
        await horizontal.cancel()

        let trimmedVertical = try ScrollCaptureEngine(axis: .vertical)
        _ = try await trimmedVertical.begin(crop(verticalPage, x: 0, y: 0, width: 320, height: 240))
        for y in [100, 220, 350, 480, 180] { _ = try await trimmedVertical.accept(crop(verticalPage, x: 0, y: y, width: 320, height: 240)) }
        let relocatedViewport = await trimmedVertical.snapshot()
        try require(relocatedViewport.viewportRect == CGRect(x: 0, y: 180, width: 320, height: 240) && relocatedViewport.movementDirection == -1,
                    "Preview viewport or reverse direction does not match the last registered frame")
        let withoutTop = try await trimmedVertical.cropBeforeCurrent()
        try require(withoutTop.height == 540 && withoutTop.viewportRect.minY == 0 && withoutTop.lowerBound == 180 && !withoutTop.canUndo,
                    "Crop-before did not trim at the current viewport or retained invalid growth undo")
        _ = try await trimmedVertical.accept(crop(verticalPage, x: 0, y: 300, width: 320, height: 240))
        let withoutBottom = try await trimmedVertical.cropAfterCurrent()
        try require(withoutBottom.height == 360 && withoutBottom.upperBound == 540 && withoutBottom.viewportRect.minY == 120 && withoutBottom.movementDirection == 1,
                    "Crop-after used a stale viewport or dropped the current frame")
        try identical(try await trimmedVertical.finish(), crop(verticalPage, x: 0, y: 180, width: 320, height: 360), "Vertical edge trimming damaged retained pixel rows")
        _ = try await trimmedVertical.cropBeforeCurrent()
        _ = try await trimmedVertical.accept(crop(verticalPage, x: 0, y: 220, width: 320, height: 240))
        try identical(try await trimmedVertical.finish(), crop(verticalPage, x: 0, y: 220, width: 320, height: 320), "Cropping prevented trusted reverse growth from the retained range")
        await trimmedVertical.cancel()
        do { _ = try await trimmedVertical.cropAfterCurrent(); throw failure("A cancelled session accepted a crop command") }
        catch { try require(error is CancellationError, "Cancelled crop did not reject late work") }

        let trimmedHorizontal = try ScrollCaptureEngine(axis: .horizontal)
        _ = try await trimmedHorizontal.begin(crop(horizontalPage, x: 0, y: 0, width: 320, height: 260))
        for x in [140, 280, 430, 500, 140] { _ = try await trimmedHorizontal.accept(crop(horizontalPage, x: x, y: 0, width: 320, height: 260)) }
        _ = try await trimmedHorizontal.cropBeforeCurrent()
        _ = try await trimmedHorizontal.accept(crop(horizontalPage, x: 280, y: 0, width: 320, height: 260))
        let croppedHorizontal = try await trimmedHorizontal.cropAfterCurrent()
        try require(croppedHorizontal.viewportRect == CGRect(x: 140, y: 0, width: 320, height: 260) && croppedHorizontal.width == 460,
                    "Horizontal viewport coordinates or edge crop orientation changed")
        try identical(try await trimmedHorizontal.finish(), crop(horizontalPage, x: 140, y: 0, width: 460, height: 260), "Horizontal edge trimming damaged retained pixel columns")
        await trimmedHorizontal.cancel()

        // Stage-space exhaustion must preserve the original result and remove
        // only a crop's new temporary strip, never the existing trusted files.
        let budgetRoot = directory.appendingPathComponent("crop-budget", isDirectory: true)
        let firstBudgetFrame = crop(verticalPage, x: 0, y: 0, width: 320, height: 240)
        let nextBudgetFrame = crop(verticalPage, x: 0, y: 100, width: 320, height: 240)
        let budgetStrip = crop(nextBudgetFrame, x: 0, y: 140, width: 320, height: 100)
        var cropBudget = ScrollCaptureLimits()
        cropBudget.maxDiskBytes = try pngByteCount(firstBudgetFrame) + pngByteCount(budgetStrip) + 16
        let cropFailure = try ScrollCaptureEngine(axis: .vertical, limits: cropBudget, directory: budgetRoot)
        _ = try await cropFailure.begin(firstBudgetFrame)
        _ = try await cropFailure.accept(nextBudgetFrame)
        _ = try await cropFailure.accept(crop(verticalPage, x: 0, y: 50, width: 320, height: 240))
        let beforeCropFailure = await cropFailure.snapshot()
        let owned = try FileManager.default.contentsOfDirectory(at: budgetRoot, includingPropertiesForKeys: nil).first!
        let previousFiles = Set(try FileManager.default.contentsOfDirectory(atPath: owned.path))
        var cropRejected = false
        do { _ = try await cropFailure.cropBeforeCurrent() } catch { cropRejected = error.localizedDescription.contains("空间上限") }
        try require(cropRejected, "Crop staging exceeded the disk budget without a useful failure")
        let failedSnapshot = await cropFailure.snapshot()
        try require(failedSnapshot.width == beforeCropFailure.width && failedSnapshot.height == beforeCropFailure.height &&
                    failedSnapshot.position == beforeCropFailure.position && failedSnapshot.canUndo == beforeCropFailure.canUndo &&
                    Set(try FileManager.default.contentsOfDirectory(atPath: owned.path)) == previousFiles,
                    "A failed crop changed trusted state or left a staged strip")
        try identical(try await cropFailure.finish(), crop(verticalPage, x: 0, y: 0, width: 320, height: 340), "A failed crop damaged the trusted result")
        await cropFailure.cancel()

        // Starting by scrolling upward is valid. Once that direction is chosen,
        // moving back through covered content is allowed without adding it again.
        let upward = try ScrollCaptureEngine(axis: .vertical)
        _ = try await upward.begin(crop(verticalPage, x: 0, y: 480, width: 320, height: 240))
        _ = try await upward.accept(crop(verticalPage, x: 0, y: 350, width: 320, height: 240))
        _ = try await upward.accept(crop(verticalPage, x: 0, y: 220, width: 320, height: 240))
        let upwardOutput = try await upward.finish()
        try identical(upwardOutput, crop(verticalPage, x: 0, y: 220, width: 320, height: 500), "Initial reverse direction did not preserve pixel order")
        _ = try await upward.accept(crop(verticalPage, x: 0, y: 350, width: 320, height: 240))
        let negativePosition = try await upward.cropBeforeCurrent()
        try require(negativePosition.lowerBound == -130 && negativePosition.viewportRect.minY == 0,
                    "Cropping a negative world position produced a negative preview coordinate")
        _ = try await upward.cropAfterCurrent()
        try identical(try await upward.finish(), crop(verticalPage, x: 0, y: 350, width: 320, height: 240), "Negative world-position trimming damaged retained rows")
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

        let fixedEdges = try ScrollCaptureEngine(axis: .vertical, insets: ScrollCaptureInsets(top: 16, bottom: 12, left: 0, right: 0))
        let body1 = crop(verticalPage, x: 0, y: 0, width: 320, height: 220)
        let body2 = crop(verticalPage, x: 0, y: 100, width: 320, height: 220)
        _ = try await fixedEdges.begin(withFixedEdges(body1, top: 16, bottom: 12))
        _ = try await fixedEdges.accept(withFixedEdges(body2, top: 16, bottom: 12))
        try identical(try await fixedEdges.finish(), crop(verticalPage, x: 0, y: 0, width: 320, height: 320), "User-excluded fixed header/footer entered the output")
        await fixedEdges.cancel()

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
        await sticky.cancel()

        // Dark-mode low-contrast text/lines must still extract features and stitch cleanly.
        let darkPage = try darkModeFixture(width: 320, height: 600)
        let dark = try ScrollCaptureEngine(axis: .vertical)
        _ = try await dark.begin(crop(darkPage, x: 0, y: 0, width: 320, height: 240))
        try require(try await dark.accept(crop(darkPage, x: 0, y: 120, width: 320, height: 240)) == .appended(pixels: 120), "Low-contrast dark mode UI failed to stitch")
        try require(try await dark.accept(crop(darkPage, x: 0, y: 240, width: 320, height: 240)) == .appended(pixels: 120), "Low-contrast dark mode second step failed")
        try identical(try await dark.finish(), crop(darkPage, x: 0, y: 0, width: 320, height: 480), "Dark mode stitching lost exact pixels")
        await dark.cancel()

        // Both a sticky header and a sticky footer/scrollbar across multiple frames
        // must replace interior chrome seams with clean scrolled pixels and remain
        // losslessly undoable.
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
        let chromeStep2 = try await chromeEngine.accept(chromeFrame2)
        try require(chromeStep2 == .appended(pixels: 90), "Sticky header + footer second step failed: \(chromeStep2)")
        let chromeMerged = try await chromeEngine.finish()
        try require(chromeMerged.height == 420, "Unexpected stitched height with header and footer: \(chromeMerged.height)")
        try identical(crop(chromeMerged, x: 0, y: 30, width: 308, height: 420 - 30 - 28),
                      crop(verticalPage, x: 0, y: 30, width: 308, height: 420 - 30 - 28),
                      "Sticky footer pixels leaked into the stitched interior seam")
        let chromeUndone = try await chromeEngine.undo()
        try require(chromeUndone.height == 330, "Undo after chrome seam trim did not restore previous height")
        try identical(try await chromeEngine.finish(), afterChrome1, "Undo after chrome seam trim altered earlier pixels")
        await chromeEngine.cancel()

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

        return ["verticalExactPixels": "passed", "horizontalExactPixels": "passed", "initialReverseDirection": "passed",
                "viewportPositionAndMovementDirection": "passed", "verticalAndHorizontalViewportCrop": "passed",
                "cropAllowsReverseRegrowth": "passed", "negativePositionCrop": "passed", "failedCropPreservesTrustedPixelsAndFiles": "passed",
                "rollbackAndRepeatedFrames": "passed", "undoPreservesEarlierPixels": "passed", "fixedEdgesExcluded": "passed",
                "stickyHeaderAndScrollbarTolerated": "passed", "stickyFooterSeamReplacedAndUndoable": "passed",
                "fastLargeStepOverlapMatched": "passed", "repeatedContentResolvedByContinuity": "passed",
                "darkModeLowContrastExactPixels": "passed",
                "noOverlapAndOffAxisRejected": "passed", "unrelatedDynamicSceneRejected": "passed", "reverseBeyondStartRejected": "passed", "pixelLimitsPreserveTrustedResult": "passed",
                "cancelRejectsLateOutput": "passed", "stableFrames": "passed", "source": "generated page fragments; no desktop capture or input automation"]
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
    private static func periodicFixture(width: Int, height: Int, period: Int, seed: UInt64) throws -> CGImage {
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
    private static func withFixedEdges(_ body: CGImage, top: Int, bottom: Int) throws -> CGImage {
        let bodyData = try pixels(body)
        var data = Data(repeating: 244, count: body.width * (body.height + top + bottom) * 4)
        for row in 0..<(body.height + top + bottom) { for x in 0..<body.width { data[(row * body.width + x) * 4 + 3] = 255 } }
        data.replaceSubrange((top * body.width * 4)..<((top + body.height) * body.width * 4), with: bodyData)
        return try image(data: data, width: body.width, height: body.height + top + bottom)
    }
    private static func crop(_ image: CGImage, x: Int, y: Int, width: Int, height: Int) -> CGImage { image.cropping(to: CGRect(x: x, y: y, width: width, height: height))! }
    private static func pixels(_ image: CGImage) throws -> Data {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure("Cannot compare fixture pixels") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: context.data!, count: image.width * image.height * 4)
    }
    private static func identical(_ actual: CGImage, _ expected: CGImage, _ message: String) throws {
        try require(actual.width == expected.width && actual.height == expected.height && (try pixels(actual)) == (try pixels(expected)), message)
    }
    private static func write(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw failure("Cannot write fixture output") }
        CGImageDestinationAddImage(destination, image, nil)
        try require(CGImageDestinationFinalize(destination), "Cannot finish fixture output")
    }
    private static func pngByteCount(_ image: CGImage) throws -> Int64 {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw failure("Cannot encode crop budget fixture") }
        CGImageDestinationAddImage(destination, image, nil)
        try require(CGImageDestinationFinalize(destination), "Cannot encode crop budget fixture")
        return Int64(data.length)
    }
    private static func require(_ value: Bool, _ message: String) throws { if !value { throw failure(message) } }
    private static func failure(_ message: String) -> NSError { NSError(domain: "self-check.scroll-capture", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
