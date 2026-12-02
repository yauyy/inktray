import SwiftUI
import InktrayCore

@MainActor final class AppUpdateMonitor: ObservableObject {
    @Published var automaticChecks: Bool {
        didSet {
            guard automaticChecks != oldValue else { return }
            defaults.set(automaticChecks, forKey: Key.enabled)
            if !automaticChecks {
                available = nil
                defaults.removeObject(forKey: Key.reminder)
            }
            schedule()
        }
    }

    private enum Key {
        static let enabled = "appUpdate.automaticChecks"
        static let lastAttempt = "appUpdate.lastAttempt"
        static let reminder = "appUpdate.reminder"
    }

    private(set) var available: AppUpdateResult?
    private let defaults: UserDefaults
    private let repository: String
    private let installedVersion: String
    private let lookup: (String, String) async throws -> AppUpdateResult
    private var scheduled: Task<Void, Never>?
    private var started = false

    init(defaults: UserDefaults = .standard,
         repository: String = Bundle.main.object(forInfoDictionaryKey: "InktrayUpdateRepository") as? String ?? "",
         installedVersion: String = AppVersion.number,
         lookup: @escaping (String, String) async throws -> AppUpdateResult = {
             try await AppUpdateClient().check(repository: $0, installedVersion: $1)
         }) {
        self.defaults = defaults
        self.repository = repository
        self.installedVersion = installedVersion
        self.lookup = lookup
        automaticChecks = defaults.bool(forKey: Key.enabled)
    }

    var menuVersion: String? {
        guard automaticChecks, let reminder = defaults.dictionary(forKey: Key.reminder) as? [String: String],
              reminder["repository"] == repository, reminder["installedVersion"] == installedVersion else { return nil }
        return reminder["version"]
    }

    func start(afterUpdate: Bool = false) {
        guard !started else { return }
        started = true
        if afterUpdate && automaticChecks { defaults.set(Date(), forKey: Key.lastAttempt) }
        schedule()
    }

    func manualCheckStarted() {
        defaults.set(Date(), forKey: Key.lastAttempt)
        schedule()
    }

    func recordManualResult(_ result: AppUpdateResult) {
        guard automaticChecks else { return }
        record(result)
    }

    private func record(_ result: AppUpdateResult) {
        if case .available(let version, _, .some) = result {
            available = result
            defaults.set(["repository": repository, "installedVersion": installedVersion, "version": version],
                         forKey: Key.reminder)
        } else {
            available = nil
            defaults.removeObject(forKey: Key.reminder)
        }
    }

    private func schedule() {
        scheduled?.cancel()
        guard started, automaticChecks else { return }
        let interval: TimeInterval = 24 * 60 * 60
        let lastAttempt = defaults.object(forKey: Key.lastAttempt) as? Date ?? .distantPast
        let delay = min(interval, max(0, lastAttempt.addingTimeInterval(interval).timeIntervalSinceNow))
        scheduled = Task { [weak self] in
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
            guard let self, !Task.isCancelled else { return }
            defaults.set(Date(), forKey: Key.lastAttempt)
            let result = try? await lookup(repository, installedVersion)
            guard !Task.isCancelled else { return }
            if let result { record(result) }
            schedule()
        }
    }

    deinit { scheduled?.cancel() }
}

struct AppUpdateMonitoringToggle: View {
    @ObservedObject var monitor: AppUpdateMonitor

    var body: some View {
        SettingRow(title: "自动检查更新", detail: "每天检查一次 GitHub 发布。有新版时在 InkTray 菜单中提醒，点击更新后才下载。") {
            Toggle("自动检查更新", isOn: $monitor.automaticChecks).labelsHidden().toggleStyle(.switch).interactivePointer()
        }
    }
}
