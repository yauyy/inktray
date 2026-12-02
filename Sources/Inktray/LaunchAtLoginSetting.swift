import AppKit
import Combine
import ServiceManagement
import SwiftUI

struct LaunchAtLoginSetting: View {
    @StateObject private var item = LaunchAtLoginState()

    var body: some View {
        SettingRow(title: "登录时启动", detail: item.detail) {
            HStack(spacing: 12) {
                if item.showsSystemSettings {
                    Button("打开登录项") { SMAppService.openSystemSettingsLoginItems() }
                        .buttonStyle(.link)
                        .interactivePointer()
                }
                Toggle("登录时启动", isOn: Binding(get: { item.registered }, set: item.setEnabled))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .interactivePointer()
            }
        }
        .onAppear(perform: item.refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in item.refresh() }
    }
}

@MainActor private final class LaunchAtLoginState: ObservableObject {
    @Published private var status = SMAppService.mainApp.status
    @Published private var failure: String?

    var registered: Bool { status == .enabled || status == .requiresApproval }
    var showsSystemSettings: Bool { status == .requiresApproval || failure != nil }

    var detail: String {
        if let failure { return failure }
        if status == .requiresApproval { return "请在 macOS 登录项中允许 InkTray 启动" }
        return "登录 Mac 后自动启动并驻留菜单栏"
    }

    func refresh() {
        let current = SMAppService.mainApp.status
        if current != status { failure = nil }
        status = current
    }

    func setEnabled(_ enabled: Bool) {
        let service = SMAppService.mainApp
        refresh()
        guard enabled != registered else { return }
        failure = nil
        do {
            if enabled { try service.register() }
            else { try service.unregister() }
        } catch {
            status = service.status
            if enabled != registered {
                failure = enabled ? "无法开启登录时启动，请查看 macOS 登录项" : "无法关闭登录时启动，请查看 macOS 登录项"
            }
        }
        status = service.status
    }
}
