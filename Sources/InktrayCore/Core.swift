import Foundation
import CoreGraphics

public enum CaptureGeometry {
    /// Converts a WindowServer rectangle (global points, origin at the primary
    /// display's top-left, y down) into a flipped capture view on `screenFrame`
    /// (AppKit global points, origin at the primary display's bottom-left).
    public static func viewRect(ofGlobalWindow window: CGRect, screenFrame: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: window.minX - screenFrame.minX, y: window.minY - (primaryHeight - screenFrame.maxY),
               width: window.width, height: window.height)
    }
    /// Index of the first rectangle containing `point`; rectangles are ordered front to back.
    public static func frontmostIndex(at point: CGPoint, in rects: [CGRect]) -> Int? {
        rects.firstIndex { $0.contains(point) }
    }
    /// Selection uses top-left logical coordinates. The image uses top-left pixels.
    public static func pixelRect(_ selection: CGRect, viewSize: CGSize, imageSize: CGSize) -> CGRect? {
        guard viewSize.width > 0, viewSize.height > 0, imageSize.width > 0, imageSize.height > 0 else { return nil }
        let clipped = selection.standardized.intersection(CGRect(origin: .zero, size: viewSize))
        guard !clipped.isNull, !clipped.isEmpty else { return nil }
        let x = floor(clipped.minX * imageSize.width / viewSize.width)
        let y = floor(clipped.minY * imageSize.height / viewSize.height)
        let right = ceil(clipped.maxX * imageSize.width / viewSize.width)
        let bottom = ceil(clipped.maxY * imageSize.height / viewSize.height)
        return CGRect(x: x, y: y, width: min(imageSize.width, right) - x, height: min(imageSize.height, bottom) - y)
    }
}

public enum TextChunks {
    /// Character-safe partitioning. Concatenating chunks reproduces the exact input.
    public static func split(_ input: String, limit: Int) -> [String] {
        guard limit > 0, !input.isEmpty else { return [] }
        var chunks: [String] = [], remaining = input[...]
        while !remaining.isEmpty {
            let hardEnd = remaining.index(remaining.startIndex, offsetBy: limit, limitedBy: remaining.endIndex) ?? remaining.endIndex
            var end = hardEnd
            if hardEnd < remaining.endIndex,
               let separator = remaining[..<hardEnd].lastIndex(where: { $0.isWhitespace || "。！？".contains($0) }) {
                end = remaining.index(after: separator)
            }
            chunks.append(String(remaining[..<end])); remaining = remaining[end...]
        }
        return chunks
    }
}

public enum EndpointPolicy {
    public static func isLoopbackHost(_ host: String) -> Bool {
        ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host.lowercased())
    }

    public static func normalizedBase(_ input: String, localOnly: Bool) throws -> URL {
        guard let components = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host?.lowercased(), components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil, let url = components.url else {
            throw CoreError.message("服务地址需为完整的 HTTP(S) 地址，不能包含凭据、查询参数或片段。")
        }
        let loopback = isLoopbackHost(host)
        if localOnly && !loopback { throw CoreError.message("仅本机处理已开启，只允许回环地址。") }
        if !loopback && scheme != "https" { throw CoreError.message("非本机服务请使用 HTTPS，避免明文发送图片、原文和凭据。") }
        return url
    }
}

public enum CoreError: LocalizedError {
    case message(String)
    public var errorDescription: String? { if case .message(let message) = self { return message }; return nil }
}
