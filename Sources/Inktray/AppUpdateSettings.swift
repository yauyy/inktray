import SwiftUI
import AppKit
import Combine
import InktrayCore

@MainActor final class AppUpdateModel: ObservableObject {
    enum State: Equatable {
        case idle, checking, result(AppUpdateResult), failed(String)
    }

    @Published private(set) var state = State.idle
    private let client = AppUpdateClient()

    func check() {
        guard state != .checking else { return }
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
                .disabled(updates.state == .checking)
            }
            .padding(.vertical, 16)

            switch updates.state {
            case .idle, .checking:
                EmptyView()
            case .result(.current):
                status("当前已是最新版本。")
            case .result(.noRelease):
                status("更新源暂无正式发布。")
            case .result(.available(let version, let page)):
                status("发现新版本 \(version)。", page: page)
            case .failed(let message):
                status(message)
            }
        }
    }

    private func status(_ message: String, page: URL? = nil) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Text(message)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let page { Link("查看发布页", destination: page).interactivePointer() }
            }
            .font(.system(size: 12))
            .padding(.vertical, 14)
        }
    }
}
