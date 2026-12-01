import SwiftUI
import AppKit
import Combine
import InktrayCore

@MainActor final class AppUpdateModel: ObservableObject {
    enum State: Equatable {
        case idle, checking, result(AppUpdateResult), failed(String)
    }

    enum Installation: Equatable {
        case idle, preparing, restarting, completed, failed(String)

        var message: String? {
            switch self {
            case .idle: nil
            case .preparing: "正在下载并校验安装包…"
            case .restarting: "即将安装并重启映译…"
            case .completed: "更新已安装。"
            case .failed(let message): message
            }
        }
    }

    @Published private(set) var state = State.idle
    @Published private(set) var installation = Installation.idle
    private let client = AppUpdateClient()
    var installationBlocker: (() -> String?)?
    var restartToInstall: ((PreparedAppUpdate) throws -> Void)?

    var isWorking: Bool {
        state == .checking || installation == .preparing || installation == .restarting
    }

    func check() {
        guard !isWorking else { return }
        installation = .idle
        state = .checking
        let repository = Bundle.main.object(forInfoDictionaryKey: "InktrayUpdateRepository") as? String ?? ""
        Task {
            do {
                state = .result(try await client.check(repository: repository, installedVersion: AppVersion.number))
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }

    func install() {
        guard !isWorking, case .result(.available(let version, _, let package?)) = state,
              let restartToInstall else { return }
        if let reason = installationBlocker?() {
            installation = .failed(reason)
            return
        }
        installation = .preparing
        Task {
            do {
                let update = try await AppUpdateInstaller.prepare(version: version, package: package, client: client)
                do {
                    installation = .restarting
                    try restartToInstall(update)
                } catch {
                    update.discard()
                    throw error
                }
            } catch {
                installationFailed(error.localizedDescription)
            }
        }
    }

    func installationFailed(_ message: String) { installation = .failed(message) }
    func installationCompleted() { installation = .completed }
}

struct AppUpdateSettings: View {
    @ObservedObject var updates: AppUpdateModel

    var body: some View {
        SettingsCard {
            HStack(spacing: 16) {
                Image(nsImage: NSImage(named: NSImage.applicationIconName) ?? NSImage())
                    .resizable().frame(width: 56, height: 56).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("映译 Inktray").font(.system(size: 20, weight: .semibold))
                    Text("版本 \(AppVersion.number)").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Button {
                    updates.check()
                } label: {
                    HStack(spacing: 6) {
                        if updates.state == .checking { ProgressView().controlSize(.small) }
                        Text(updates.state == .checking ? "正在检查…" : "检查更新")
                    }
                }
                .interactivePointer()
                .disabled(updates.isWorking)
            }
            .padding(.vertical, 16)

            switch updates.state {
            case .idle, .checking:
                if let message = updates.installation.message { status(message) }
            case .result(.current):
                status("当前已是最新版本。")
            case .result(.noRelease):
                status("更新源暂无正式发布。")
            case .result(.available(let version, let page, let package)):
                status("发现新版本 \(version)。", page: page, canInstall: package != nil)
            case .failed(let message):
                status(message)
            }
        }
    }

    private func status(_ message: String, page: URL? = nil, canInstall: Bool = false) -> some View {
        VStack(spacing: 0) {
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Text(message)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let page { Link("查看发布页", destination: page).interactivePointer() }
                    if canInstall {
                        Button("安装更新") { updates.install() }
                            .buttonStyle(.borderedProminent)
                            .interactivePointer()
                            .disabled(updates.isWorking)
                    }
                }
                if page != nil, let progress = updates.installation.message {
                    HStack(spacing: 6) {
                        if updates.isWorking { ProgressView().controlSize(.small) }
                        Text(progress).foregroundStyle(.secondary)
                    }
                }
            }
            .font(.system(size: 12))
            .padding(.vertical, 14)
        }
    }
}
