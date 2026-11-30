import CoreGraphics
import Foundation

/// Preflight can lag behind ScreenCaptureKit. It may request access once, but
/// never decides whether an actual capture is allowed to proceed.
@MainActor final class ScreenCapturePermission {
    static let shared = ScreenCapturePermission()
    private let preflight: () -> Bool
    private let request: () -> Bool
    private(set) var didRequest = false

    init(preflight: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() },
         request: @escaping () -> Bool = { CGRequestScreenCaptureAccess() }) {
        self.preflight = preflight; self.request = request
    }

    func requestOnceIfNeeded() {
        guard !didRequest, !preflight() else { return }
        // Mark before calling into the system, which may show UI or re-enter.
        didRequest = true
        _ = request()
    }

    static func isAccessFailure(_ error: NSError) -> Bool {
        error.domain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain" && error.code == -3801
    }

    static let accessFailureMessage = "系统尚未允许当前映译读取屏幕。若权限已开启且重启仍无效，请在系统设置中移除旧的 Inktray 条目，再重新添加下方定位的当前应用一次。"
}
