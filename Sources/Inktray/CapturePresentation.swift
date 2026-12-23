import AppKit
import Combine
import InktrayCore

/// Per-capture appearance and activity; never shared with translation windows.
@MainActor final class CapturePresentation: ObservableObject {
    @Published var cornerRadius: CGFloat = 0
    @Published var isRefreshing = false
    @Published var isColorPicking = false
    @Published var isRadiusPopoverPresented = false
    @Published var isTranslating = false
    @Published var hasPendingTranslation = false
    @Published var hasTranslationOverlay = false
    @Published var canShowTranslationInPlace = false
    @Published var isTranslationOverlayVisible = false

    var translationActionTitle: String {
        if isTranslating { return "正在原位翻译…" }
        if hasPendingTranslation { return "继续翻译未完成段落" }
        if !hasTranslationOverlay { return "截图翻译" }
        if !canShowTranslationInPlace { return "在翻译窗口查看译文" }
        return isTranslationOverlayVisible ? "隐藏译文（显示原文）" : "显示原位译文"
    }
}

enum CaptureImageOutput {
    /// The crop and all annotations are clipped together, in final asset pixels.
    static func rounded(_ image: CGImage, radius: CGFloat) -> CGImage? {
        let r = min(max(0, radius), CGFloat(min(image.width, image.height)) / 2)
        guard r > 0 else { return image }
        guard let c = CGContext(data: nil, width: image.width, height: image.height,
                                bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        c.addPath(CGPath(roundedRect: bounds, cornerWidth: r, cornerHeight: r, transform: nil))
        c.clip(); c.draw(image, in: bounds)
        return c.makeImage()
    }
}

enum ImageExport {
    @MainActor private(set) static var pendingSave: Task<Bool, Never>?
    @MainActor private static var saveCount = 0

    // Queue confirmed saves in order, including when a pin and a screenshot
    // target the same file. Quitting waits for both the write and its UI result.
    @MainActor static func save(_ image: CGImage, to url: URL, completion: @escaping @MainActor (Error?) -> Void) {
        let previous = pendingSave
        saveCount += 1
        pendingSave = Task {
            defer {
                saveCount -= 1
                if saveCount == 0 { pendingSave = nil }
            }
            let succeeded = await previous?.value ?? true
            do {
                try await Task.detached(priority: .userInitiated) { try write(image, to: url) }.value
                completion(nil)
                return succeeded
            } catch {
                completion(error)
                return false
            }
        }
    }

    static func write(_ image: CGImage, to url: URL) throws {
        let jpeg = ["jpg", "jpeg"].contains(url.pathExtension.lowercased())
        guard let data = encoded(image, jpeg: jpeg) else { throw CoreError.message("图片编码失败。") }
        try data.write(to: url, options: .atomic)
    }

    static func supportsJPEG(_ image: CGImage) -> Bool {
        max(image.width, image.height) <= Int(UInt16.max)
    }

    static func encoded(_ image: CGImage, jpeg: Bool) -> Data? {
        var source = image
        if jpeg {
            guard supportsJPEG(image) else { return nil }
            // JPEG has no alpha: round corners use a white matte rather than black.
            guard let c = CGContext(data: nil, width: image.width, height: image.height,
                                    bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(bounds); c.draw(image, in: bounds)
            guard let opaque = c.makeImage() else { return nil }; source = opaque
        }
        return NSBitmapImageRep(cgImage: source).representation(using: jpeg ? .jpeg : .png, properties: [.compressionFactor: 0.94])
    }
}
