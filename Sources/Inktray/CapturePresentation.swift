import AppKit
import Combine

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
