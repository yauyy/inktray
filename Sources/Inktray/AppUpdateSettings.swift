import SwiftUI
import AppKit
import Combine
import InktrayCore

@MainActor final class AppUpdateModel: ObservableObject {
    enum State: Equatable {
        case idle, checking, result(AppUpdateResult), failed(String)
    }

    enum Installation: Equatable {
        case idle, preparing(AppUpdatePreparationProgress), cancelling, restarting, completed, failed(String)
    }

    @Published private(set) var state = State.idle
    @Published private(set) var installation = Installation.idle
    let monitor = AppUpdateMonitor()
    private let client = AppUpdateClient()
    private var preparation: Task<Void, Never>?
    var installationBlocker: (() -> String?)?
    var restartToInstall: ((PreparedAppUpdate) throws -> Void)?

    var isWorking: Bool {
        switch installation {
        case .preparing, .cancelling, .restarting: true
        default: state == .checking
        }
    }

    func check() {
        guard !isWorking else { return }
        monitor.manualCheckStarted()
        installation = .idle
        state = .checking
        let repository = Bundle.main.object(forInfoDictionaryKey: "InktrayUpdateRepository") as? String ?? ""
        Task {
            do {
                let result = try await client.check(repository: repository, installedVersion: AppVersion.number)
                monitor.recordManualResult(result)
                state = .result(result)
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }

    func showFromMenu() {
        guard !isWorking else { return }
        if let available = monitor.available {
            if state != .result(available) {
                state = .result(available)
                installation = .idle
            }
            return
        }
        if case .result(.available) = state, case .failed = installation { return }
        check()
    }

    func install() {
        guard !isWorking, case .result(.available(let version, _, let package?)) = state,
              let restartToInstall else { return }
        if let reason = installationBlocker?() {
            installation = .failed(reason)
            return
        }
        installation = .preparing(.downloading(0))
        preparation = Task {
            defer { preparation = nil }
            do {
                let update = try await AppUpdateInstaller.prepare(version: version, package: package, client: client) { progress in
                    await self.showProgress(progress)
                }
                do {
                    try Task.checkCancellation()
                    installation = .restarting
                    try restartToInstall(update)
                } catch {
                    update.discard()
                    throw error
                }
            } catch {
                installation = Task.isCancelled ? .idle : .failed(error.localizedDescription)
            }
        }
    }

    private func showProgress(_ progress: AppUpdatePreparationProgress) {
        if !Task.isCancelled { installation = .preparing(progress) }
    }

    func cancelDownload() {
        guard case .preparing(.downloading) = installation else { return }
        installation = .cancelling
        preparation?.cancel()
    }

    func installationFailed(_ message: String) { installation = .failed(message) }
    func installationCompleted() { installation = .completed }
}

struct AppUpdateSettings: View {
    @ObservedObject var updates: AppUpdateModel

    var body: some View {
        SettingsCard {
            HStack(spacing: AppStyle.Space.lg) {
                Image(nsImage: NSImage(named: NSImage.applicationIconName) ?? NSImage())
                    .resizable().frame(width: 48, height: 48).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: AppStyle.Space.xs) {
                    Text("InkTray").font(AppStyle.Fonts.heading)
                    Text("版本 \(AppVersion.number)")
                        .font(AppStyle.Fonts.compact.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: AppStyle.Space.md)
                if !updates.isWorking {
                    Button("检查更新", action: updates.check)
                        .appActionButton()
                }
            }
            .padding(.vertical, AppStyle.Space.lg)
            if updates.state != .idle || updates.installation != .idle {
                Divider()
                updateStatus
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, AppStyle.Space.md)
            }
            Divider()
            AppUpdateMonitoringToggle(monitor: updates.monitor)
        }
    }

    @ViewBuilder private var updateStatus: some View {
        switch updates.installation {
        case .preparing(.downloading(let percent)):
            VStack(alignment: .leading, spacing: AppStyle.Space.sm) {
                HStack {
                    Text("正在下载更新…")
                    Text("\(percent)%").monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Button("取消", action: updates.cancelDownload).appActionButton()
                }
                ProgressView(value: Double(percent), total: 100)
                    .accessibilityLabel("更新下载进度")
            }
        case .cancelling: busy("正在取消下载…")
        case .preparing(.verifying): busy("正在验证安装包和应用签名…")
        case .restarting: busy("正在安装，即将重新打开 InkTray…")
        case .completed:
            HStack(spacing: AppStyle.Space.sm) {
                InterfaceIcon(symbol: "checkmark.circle.fill", size: AppStyle.Size.iconMedium).foregroundStyle(.green)
                Text("已更新至 \(AppVersion.number)").font(AppStyle.Fonts.body)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: AppStyle.Space.sm) {
                HStack(alignment: .top, spacing: AppStyle.Space.sm) {
                    InterfaceIcon(symbol: "exclamationmark.circle", size: AppStyle.Size.iconMedium).foregroundStyle(.orange)
                    Text(message).font(AppStyle.Fonts.body).fixedSize(horizontal: false, vertical: true)
                }
                if case .result(.available(_, let page, _)) = updates.state {
                    HStack(spacing: AppStyle.Space.md) {
                        Button("重试安装", action: updates.install).appActionButton()
                        Link("查看发布页", destination: page).interactivePointer()
                    }
                }
            }
        case .idle:
            switch updates.state {
            case .idle: EmptyView()
            case .checking: busy("正在检查更新…")
            case .result(.current): Text("当前已是最新版本。").font(AppStyle.Fonts.body).foregroundStyle(.secondary)
            case .result(.noRelease): Text("暂无正式版本。").font(AppStyle.Fonts.body).foregroundStyle(.secondary)
            case .failed(let message):
                HStack(alignment: .top, spacing: AppStyle.Space.sm) {
                    InterfaceIcon(symbol: "exclamationmark.circle", size: AppStyle.Size.iconMedium).foregroundStyle(.orange)
                    Text(message).font(AppStyle.Fonts.body).fixedSize(horizontal: false, vertical: true)
                }
            case .result(.available(let version, let page, let package)):
                HStack(spacing: AppStyle.Space.md) {
                    VStack(alignment: .leading, spacing: AppStyle.Space.xs) {
                        Text("发现新版本 \(version)").fontWeight(.medium)
                        if package == nil {
                            Text(AppUpdateClient.nativeArchitecture == "x86_64"
                                 ? "新版仅提供 Apple 芯片安装包。"
                                 : "暂无可验证的安装包，请查看发布页。")
                                .font(AppStyle.Fonts.caption).foregroundStyle(.secondary)
                        }
                        Link("查看发布页", destination: page).interactivePointer()
                    }
                    Spacer(minLength: 0)
                    if package != nil {
                        Button("更新并重启", action: updates.install)
                            .appActionButton(prominent: true)
                    }
                }
            }
        }
    }

    private func busy(_ message: String) -> some View {
        HStack(spacing: AppStyle.Space.sm) {
            ProgressView().controlSize(.small)
            Text(message).foregroundStyle(.secondary)
        }
    }
}
