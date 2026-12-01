import AppKit

/// Owns one user-initiated AppKit screen sampling session at a time.
@MainActor final class ScreenColorPicker {
    typealias SelectionHandler = @MainActor (NSColor?) -> Void
    private let show: (NSColorSampler, @escaping SelectionHandler) -> Void
    private var sampler: NSColorSampler?
    var isSampling: Bool { sampler != nil }

    init(show: @escaping (NSColorSampler, @escaping SelectionHandler) -> Void = { sampler, handler in
        sampler.show { color in
            // AppKit guarantees that the selection handler runs on the main thread.
            MainActor.assumeIsolated { handler(color) }
        }
    }) {
        self.show = show
    }

    @discardableResult func pick(_ completion: @escaping SelectionHandler) -> Bool {
        guard sampler == nil else { return false }
        let session = NSColorSampler()
        sampler = session
        show(session) { [weak self, weak session] color in
            guard let self, let session, self.sampler === session else { return }
            self.sampler = nil
            completion(color)
        }
        return true
    }

    nonisolated static func hex(_ color: NSColor) -> String? {
        ColorValueFormat.hex.string(for: color)
    }
}
