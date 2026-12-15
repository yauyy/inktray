import AppKit
import SwiftUI

/// Live stitched preview card matching Prototype 1: pure rounded screenshot surface
/// (no gray backing), top-right dark dimension badge, constant cross-axis breadth
/// that never shrinks as the capture grows, and a green active-viewport frame.
struct ScrollCapturePreview: View {
    @ObservedObject var session: ScrollCaptureSession
    var availableSize = CGSize(width: 220, height: 560)

    private static let viewportGreen = Color(red: 0.06, green: 0.76, blue: 0.50)
    private static let outerInsets = EdgeInsets(top: 18, leading: 10, bottom: 12, trailing: 12)

    private var maxContentSize: CGSize {
        CGSize(width: max(48, availableSize.width - Self.outerInsets.leading - Self.outerInsets.trailing),
               height: max(48, availableSize.height - Self.outerInsets.top - Self.outerInsets.bottom))
    }

    /// Full scaled size of the stitched image keeping cross-axis breadth constant
    /// so the preview never shrinks narrower/smaller as the user scrolls further.
    var fullImageSize: CGSize {
        guard let image = session.preview else { return .zero }
        let width = CGFloat(session.snapshot?.width ?? image.width)
        let height = CGFloat(session.snapshot?.height ?? image.height)
        let maxContent = maxContentSize
        guard width > 0, height > 0 else { return .zero }
        let scale: CGFloat
        if session.axis == .vertical {
            scale = min(1, maxContent.width / width)
        } else {
            scale = min(1, maxContent.height / height)
        }
        return CGSize(width: max(1, (width * scale).rounded()),
                      height: max(1, (height * scale).rounded()))
    }

    var imageSize: CGSize {
        let full = fullImageSize
        let maxContent = maxContentSize
        guard full.width > 0, full.height > 0 else { return .zero }
        return CGSize(width: min(full.width, maxContent.width),
                      height: min(full.height, maxContent.height))
    }

    private var contentScrollOffset: CGPoint {
        let full = fullImageSize
        let visible = imageSize
        guard let snapshot = session.snapshot, snapshot.width > 0, snapshot.height > 0 else { return .zero }
        if session.axis == .vertical, full.height > visible.height {
            let sy = full.height / CGFloat(snapshot.height)
            let vpMinY = session.displayedViewport.minY * sy
            let vpMaxY = session.displayedViewport.maxY * sy
            let maxScrollY = full.height - visible.height
            let targetY = session.scrollDirection < 0
                ? (vpMinY - 14)
                : (vpMaxY - visible.height + 14)
            return CGPoint(x: 0, y: min(max(0, targetY), maxScrollY))
        } else if session.axis == .horizontal, full.width > visible.width {
            let sx = full.width / CGFloat(snapshot.width)
            let vpMinX = session.displayedViewport.minX * sx
            let vpMaxX = session.displayedViewport.maxX * sx
            let maxScrollX = full.width - visible.width
            let targetX = session.scrollDirection < 0
                ? (vpMinX - 14)
                : (vpMaxX - visible.width + 14)
            return CGPoint(x: min(max(0, targetX), maxScrollX), y: 0)
        }
        return .zero
    }

    var totalSize: CGSize {
        let visible = imageSize
        guard visible.width > 0, visible.height > 0 else { return .zero }
        let contentWidth = max(visible.width, 108)
        return CGSize(width: contentWidth + Self.outerInsets.leading + Self.outerInsets.trailing,
                      height: visible.height + Self.outerInsets.top + Self.outerInsets.bottom)
    }

    var body: some View {
        Group {
            if let image = session.preview, imageSize.width > 0, imageSize.height > 0 {
                let full = fullImageSize
                let visible = imageSize
                let scroll = contentScrollOffset
                let containerWidth = max(visible.width, 108)
                ZStack(alignment: .topTrailing) {
                    ZStack(alignment: .topLeading) {
                        Image(nsImage: NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height)))
                            .resizable()
                            .interpolation(.high)
                            .frame(width: full.width, height: full.height)
                            .offset(x: -scroll.x, y: -scroll.y)
                            .frame(width: visible.width, height: visible.height, alignment: .topLeading)
                            .clipped()
                        if let viewport = highlightedViewportRect(fullSize: full, visibleSize: visible, scrollOffset: scroll) {
                            RoundedRectangle(cornerRadius: 5)
                                .fill(Self.viewportGreen.opacity(0.10))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5)
                                        .strokeBorder(Self.viewportGreen, lineWidth: 2)
                                )
                                .frame(width: viewport.width, height: viewport.height)
                                .offset(x: viewport.minX, y: viewport.minY)
                        }
                    }
                    .frame(width: visible.width, height: visible.height)
                    .clipShape(RoundedRectangle(cornerRadius: AppStyle.Radius.control))
                    .overlay(RoundedRectangle(cornerRadius: AppStyle.Radius.control).strokeBorder(Color.black.opacity(0.14), lineWidth: 0.75))
                    .shadow(color: .black.opacity(0.18), radius: 7, y: 3)
                    .frame(width: containerWidth, alignment: .trailing)

                    Text(session.compactDimensions)
                        .font(AppStyle.Fonts.caption.monospaced().weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(Color(white: 0.11, opacity: 0.90), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.22), radius: 4, y: 2)
                        .offset(x: -2, y: -11)
                }
                .padding(Self.outerInsets)
                .frame(width: totalSize.width, height: totalSize.height)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("长截图拼接预览")
        .accessibilityValue(session.dimensions)
    }

    private func highlightedViewportRect(fullSize: CGSize, visibleSize: CGSize, scrollOffset: CGPoint) -> CGRect? {
        guard session.isAnnotating || session.currentFrameMatched, let snapshot = session.snapshot,
              snapshot.width > 0, snapshot.height > 0, !session.displayedViewport.isEmpty else { return nil }
        let sx = fullSize.width / CGFloat(snapshot.width)
        let sy = fullSize.height / CGFloat(snapshot.height)
        let rawRect = CGRect(x: session.displayedViewport.minX * sx - scrollOffset.x,
                             y: session.displayedViewport.minY * sy - scrollOffset.y,
                             width: max(6, session.displayedViewport.width * sx),
                             height: max(6, session.displayedViewport.height * sy))
        let bounds = CGRect(origin: .zero, size: visibleSize)
        let clipped = rawRect.intersection(bounds)
        guard !clipped.isNull, clipped.width >= 4, clipped.height >= 4 else { return nil }
        return clipped
    }
}

/// Floating live status capsule below/above the selection frame.
struct ScrollCaptureStatusPill: View {
    @ObservedObject var session: ScrollCaptureSession

    private static let green = Color(red: 0.06, green: 0.78, blue: 0.50)
    private static let coral = Color(red: 0.96, green: 0.36, blue: 0.34)

    private struct Descriptor {
        enum Leading { case dot(Color), icon(String, Color), spinner }
        let leading: Leading
        let text: String
        let hint: String?
        let background: Color
    }

    private var descriptor: Descriptor {
        let dark = Color(white: 0.11, opacity: 0.88)
        if session.dragExtendCompleted {
            return Descriptor(leading: .icon("checkmark", .white), text: "长图补全了", hint: nil, background: Self.green.opacity(0.94))
        }
        if session.isDraggingSelectionFrame {
            return Descriptor(leading: .icon("axis-move", .white), text: "拖动选区扫描中…", hint: nil, background: dark)
        }
        if let error = session.error {
            return Descriptor(leading: .icon("exclamationmark.circle", .orange), text: error, hint: nil, background: dark)
        }
        if let warning = session.mismatchWarning {
            return Descriptor(leading: .icon("exclamationmark.circle", .orange), text: warning, hint: nil, background: dark)
        }
        switch session.phase {
        case .ready:
            return Descriptor(leading: .dot(AppStyle.accent), text: "选好方向后开始", hint: nil, background: dark)
        case .starting:
            return Descriptor(leading: .spinner, text: "正在准备实时画面…", hint: nil, background: dark)
        case .paused:
            if session.isAnnotating {
                if session.isBusy {
                    return Descriptor(leading: .spinner, text: "正在准备长图…", hint: nil, background: dark)
                }
                let prompt = session.annotationDocument.tool == .select ? "拖动或滚动查看长图" : "标注中 · 滚动查看长图"
                return Descriptor(leading: .dot(AppStyle.accent),
                    text: session.isPickingColor ? "点击长图复制颜色" : prompt, hint: "按 L 继续拼接", background: dark)
            }
            return Descriptor(leading: .dot(.orange), text: "已暂停", hint: "按 L 继续", background: dark)
        case .finishing:
            return Descriptor(leading: .spinner, text: "正在生成长图…", hint: nil, background: dark)
        case .finished, .cancelled:
            return Descriptor(leading: .dot(.secondary), text: "已结束", hint: nil, background: dark)
        case .capturing:
            if session.waitingForAlignment {
                return Descriptor(leading: .dot(.orange), text: "等待画面对齐", hint: "已保留上一次拼接结果", background: dark)
            }
            if session.autoScrolling {
                if session.autoScrollWaitingForPointer {
                    return Descriptor(leading: .dot(.orange), text: "将鼠标移入选区自动滚动", hint: nil, background: dark)
                }
                return Descriptor(leading: .dot(Self.green), text: "自动滚动中", hint: "按 A 停止", background: dark)
            }
            if session.hitScrollBoundary {
                return Descriptor(leading: .dot(Self.coral), text: "滚不动了", hint: "拖动尺寸按钮可补全框外", background: dark)
            }
            return Descriptor(leading: .icon("scroll", .white), text: "滚动中", hint: "按 A 自动滚动", background: dark)
        }
    }

    var body: some View {
        let state = descriptor
        HStack(spacing: 6) {
            switch state.leading {
            case .dot(let color):
                Circle().fill(color).frame(width: 7, height: 7)
            case .icon(let symbol, let color):
                InterfaceIcon(symbol: symbol, size: 13).foregroundStyle(color)
            case .spinner:
                ProgressView().controlSize(.mini).environment(\.colorScheme, .dark)
            }
            Text(state.text)
                .font(AppStyle.Fonts.compact.weight(.medium))
                .foregroundStyle(.white)
                .lineLimit(2)
            if let hint = state.hint {
                Text(hint)
                    .font(AppStyle.Fonts.caption)
                    .foregroundStyle(Color.white.opacity(0.68))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5.5)
        .background(state.background, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
        .frame(maxWidth: 320)
        .fixedSize(horizontal: true, vertical: true)
        .padding(8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.hint.map { "\(state.text)，\($0)" } ?? state.text)
    }
}
