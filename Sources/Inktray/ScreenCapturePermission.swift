import AppKit
import Foundation
import Security

/// The release app can request access once. Development uses the result of
/// the actual ScreenCaptureKit capture without proactively requesting access.
@MainActor final class ScreenCapturePermission {
    static let shared = ScreenCapturePermission(allowsSystemRequest: !AppVersion.isDevelopment)
    private let allowsSystemRequest: Bool
    private let preflight: () -> Bool
    private let request: () -> Bool
    private(set) var didRequest = false

    init(allowsSystemRequest: Bool = true,
         preflight: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() },
         request: @escaping () -> Bool = { CGRequestScreenCaptureAccess() }) {
        self.allowsSystemRequest = allowsSystemRequest
        self.preflight = preflight; self.request = request
    }

    func requestOnceIfNeeded() {
        guard allowsSystemRequest, !didRequest, !preflight() else { return }
        // Mark before calling into the system, which may show UI or re-enter.
        didRequest = true
        _ = request()
    }

    static func isAccessFailure(_ error: NSError) -> Bool {
        error.domain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain" && error.code == -3801
    }

    static var accessFailureTitle: String {
        AppVersion.isDevelopment ? "需要开启开发版录屏权限" : "屏幕权限尚未生效"
    }

    static var accessFailureMessage: String {
        if AppVersion.isDevelopment {
            return "请在「录屏与系统录音」中允许「InkTray Development」，然后重启开发版。"
        }
        return "当前版本无法读取屏幕。请在「录屏与系统录音」里核对录屏权限，并按助手提示重启当前版本。"
    }

    static func conflictingCopy(of app: Bundle = .main) -> URL? {
        guard let identifier = app.bundleIdentifier else { return nil }
        let current = app.bundleURL.resolvingSymlinksInPath().standardizedFileURL
        guard let requirement = designatedRequirement(at: current) else { return nil }
        let installed = URL(fileURLWithPath: "/Applications", isDirectory: true).appendingPathComponent(current.lastPathComponent)
        let candidates = [installed] + NSWorkspace.shared.urlsForApplications(withBundleIdentifier: identifier)
        return candidates.lazy.map { $0.resolvingSymlinksInPath().standardizedFileURL }.first { candidate in
            guard candidate != current, Bundle(url: candidate)?.bundleIdentifier == identifier,
                  let otherRequirement = designatedRequirement(at: candidate) else { return false }
            return otherRequirement != requirement
        }
    }

    private static func designatedRequirement(at url: URL) -> Data? {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        var data: CFData?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyData(requirement, [], &data) == errSecSuccess, let data else { return nil }
        return data as Data
    }
}
