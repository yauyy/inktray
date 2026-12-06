import AppKit
import SwiftUI

struct RecordingToolbarView: View {
    @ObservedObject var controller: RecordingController
    @ObservedObject private var session: RecordingSession

    init(controller: RecordingController) {
        self.controller = controller
        session = controller.session
    }

    var body: some View {
        let message = controller.notice ?? session.error ?? validationMessage
        CaptureFloatingToolbar(skin: controller.toolbarSkin, message: message, messageWidth: 378) {
            CaptureDragHandle(onDrag: { controller.dragToolbar($0, beginning: $1) }, onReset: controller.resetToolbarPosition)
                .frame(width: 16, height: 32)
            switch session.state {
            case .ready, .failed: preparation
            case .recording, .paused: recording
            case .starting: progress("正在准备录制…", cancellable: true)
            case .finalizing: progress("正在生成预览…")
            case .finished, .cancelled: EmptyView()
            }
        }
        .font(AppStyle.Fonts.button)
        .onExitCommand { controller.handleEscape() }
    }

    private var validationMessage: String? {
        controller.canConfigure ? controller.outputValidationMessage : nil
    }

    private var preparation: some View {
        Group {
            pickerMenu("录制格式", value: controller.options.format.title, selection: $controller.options.format) {
                ForEach(RecordingFormat.allCases) { Text($0.title).tag($0) }
            }
            pickerMenu("帧率", value: controller.options.fps.title, selection: $controller.options.fps) {
                ForEach(RecordingFrameRate.allCases) { Text($0.title).tag($0) }
            }
            pickerMenu("分辨率", value: controller.options.maxLongEdge.map { "最长边 \($0)" } ?? "原尺寸",
                       selection: resolutionLimited) {
                Text(resolutionTitle("最长边 1920", limit: 1920)).tag(true)
                Text(resolutionTitle("原尺寸", limit: nil)).tag(false)
            }
            pickerMenu("开始延迟", value: controller.countdownSeconds == 0 ? "无延迟" : "\(controller.countdownSeconds) 秒",
                       selection: $controller.countdownSeconds) {
                Text("无延迟").tag(0)
                Text("3 秒").tag(3)
                Text("5 秒").tag(5)
            }
            Divider().frame(height: 18).padding(.horizontal, 2)
            recordingOptions
            action("录制", label: "开始录制", symbol: "record.circle", emphasized: true) { controller.start() }
                .disabled(!controller.canStart)
            closeButton("关闭录制工具")
        }
    }

    private var recording: some View {
        Group {
            if let document = controller.annotationDocument {
                if controller.toolbarSkin == .system {
                    ForEach(CaptureMainToolbarItem.annotationItems) { item in
                        CaptureAnnotationButton(document: document, item: item)
                    }
                } else {
                    MarkTools(document: document, includeCrop: false)
                }
                Divider().frame(height: 18).padding(.horizontal, 4)
            }
            HStack(spacing: 6) {
                recordingIndicator
                Text(timeString(session.elapsed)).font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .monospacedDigit().frame(minWidth: 56, alignment: .leading)
            }
            .padding(.horizontal, 5).frame(height: AppStyle.Size.iconButton)
            .contentShape([.interaction, .accessibility], Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("recording-elapsed")
            .accessibilityLabel("\(session.state == .paused ? "已暂停" : "录制时长") \(timeString(session.elapsed))")

            if session.options.systemAudio {
                audioIndicator("speaker.wave.2", title: "系统声音", active: session.systemAudioActive)
            }
            if session.options.microphone {
                audioIndicator("mic", title: "麦克风", active: session.microphoneActive)
            }
            Divider().frame(height: 18).padding(.horizontal, 2)
            if session.state == .paused {
                action("继续", label: "继续录制", symbol: "play.fill") { controller.pauseOrResume() }
                    .disabled(controller.isWorking)
            } else {
                action("暂停", label: "暂停录制", symbol: "pause.fill") { controller.pauseOrResume() }
                    .disabled(controller.isWorking)
            }
            action("结束", label: "结束录制并预览", symbol: "stop.fill", emphasized: true) { controller.requestStop() }
                .disabled(controller.isWorking)
        }
    }

    private var recordingIndicator: some View {
        let pausedLabel = Text("已暂停").font(AppStyle.Fonts.caption).foregroundStyle(.secondary)
        // Keep a single status slot across pause/resume, including its accessibility bounds.
        return pausedLabel.hidden().overlay(alignment: .trailing) {
            if session.state == .paused { pausedLabel }
            else { Circle().fill(Color(nsColor: .systemRed)).frame(width: 7, height: 7) }
        }
    }

    private var recordingOptions: some View {
        CaptureToolbarOverflowMenu(title: "录制选项") {
            if controller.options.format == .mp4 {
                Toggle("系统声音", isOn: $controller.options.systemAudio)
                Toggle("麦克风", isOn: $controller.options.microphone)
            } else {
                Text("GIF 无声")
            }
            Toggle("包含鼠标光标", isOn: $controller.options.showsCursor)
            Divider()
            Button("重选范围") { controller.reselect() }
        }
        .disabled(!controller.canConfigure)
    }

    private func pickerMenu<Value: Hashable, Choices: View>(_ title: String, value: String, selection: Binding<Value>,
                                                            @ViewBuilder choices: () -> Choices) -> some View {
        CaptureToolbarMenu(title: title, indicator: .visible) {
            Picker(title, selection: selection, content: choices).pickerStyle(.inline)
        } label: {
            Text(value).monospacedDigit()
                .frame(height: AppStyle.Size.iconButton).contentShape(Rectangle())
        }
        .accessibilityValue(value)
        .disabled(!controller.canConfigure)
    }

    private var resolutionLimited: Binding<Bool> {
        Binding(get: { controller.options.maxLongEdge != nil }, set: { controller.options.maxLongEdge = $0 ? 1920 : nil })
    }

    private func resolutionTitle(_ title: String, limit: Int?) -> String {
        var settings = controller.effectiveOptions
        settings.maxLongEdge = limit
        guard let size = try? settings.encodedPixelSize(for: controller.region.pixelSize) else { return title }
        return "\(title) · \(Int(size.width)) × \(Int(size.height))"
    }

    private func progress(_ title: String, cancellable: Bool = false) -> some View {
        Group {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(title).padding(.horizontal, 4)
            if cancellable { closeButton("取消准备录制") }
        }
    }

    private func audioIndicator(_ symbol: String, title: String, active: Bool) -> some View {
        let status = session.state == .paused ? "已暂停" : active ? "采集中" : "等待输入"
        return HStack {
            CaptureSkinGlyph(symbol: symbol, size: 14)
        }
        .foregroundStyle(active ? AppStyle.accent : Color.secondary)
        .help("\(title)\(status)")
        .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityValue(status)
    }

    private func closeButton(_ label: String) -> some View {
        CaptureChromeButton(symbol: "xmark", title: label) { controller.closeSafely() }
    }

    private func action(_ title: String, label: String, symbol: String, emphasized: Bool = false,
                        perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: AppStyle.Space.xs) {
                CaptureSkinGlyph(symbol: symbol, selected: emphasized)
                Text(title)
            }
            .padding(.horizontal, AppStyle.Space.sm).frame(height: AppStyle.Size.iconButton).contentShape(Rectangle())
        }
        .captureToolbarButton(selected: emphasized).help(label).accessibilityLabel(label)
    }

    private func timeString(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration.isFinite ? duration : 0))
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}
