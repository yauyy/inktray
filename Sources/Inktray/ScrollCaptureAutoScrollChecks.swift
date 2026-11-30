import AppKit

/// Injected pointer/window/permission/wheel boundaries only. Never posts a real
/// input event, reads OS trust, moves a pointer, or opens System Settings.
@MainActor enum ScrollCaptureAutoScrollChecks {
    static func run() throws -> [String: Any] {
        let fixture = Fixture()
        let scroller = fixture.scroller()
        try require(scroller.hasTarget && scroller.hasPermission, "Injected source target or permission was lost")
        fixture.permission = false
        try require(scroller.step(axis: .vertical) == .permissionRequired && fixture.commands.isEmpty,
                    "Missing permission posted an event")
        fixture.permission = true; fixture.point = CGPoint(x: 99, y: 250)
        try require(scroller.step(axis: .vertical) == .waitingForPointer && fixture.commands.isEmpty,
                    "A pointer outside the capture region scrolled content")
        fixture.point = CGPoint(x: 300, y: 500); fixture.overControls = true
        try require(scroller.step(axis: .vertical) == .waitingForPointer && fixture.commands.isEmpty,
                    "A control panel inside the region received auto-scroll")
        fixture.overControls = false; fixture.target = .init(windowID: 99, processID: 17)
        try require(scroller.step(axis: .vertical) == .targetChanged && fixture.commands.isEmpty,
                    "A different window under the pointer received auto-scroll")
        fixture.target = .init(windowID: 42, processID: 17)
        try require(scroller.step(axis: .vertical) == .scrolled && fixture.commands.count == 1,
                    "A permitted stable viewport could not scroll")
        try require(fixture.commands[0] == .init(point: fixture.point, verticalPixels: -108, horizontalPixels: 0),
                    "Forward vertical movement changed pointer position, axis or safe distance")
        fixture.now = 0.399
        try require(scroller.step(axis: .vertical) == .waiting && fixture.commands.count == 1,
                    "Wheel movement was sent before the minimum interval")
        fixture.now = 0.4
        try require(scroller.step(axis: .horizontal, direction: -1) == .scrolled &&
                    fixture.commands.last == .init(point: fixture.point, verticalPixels: 0, horizontalPixels: 72),
                    "Reverse horizontal movement used the wrong axis or sign")
        fixture.point = CGPoint(x: 125, y: 225)
        let cropped = CGRect(x: 100, y: 200, width: 100, height: 40)
        scroller.resetInterval()
        try require(scroller.step(axis: .vertical, activeRect: cropped) == .scrolled && fixture.commands.last?.verticalPixels == -10,
                    "Small cropped viewports scrolled too far to preserve overlap")
        fixture.point = CGPoint(x: 300, y: 500)
        try require(scroller.step(axis: .vertical, activeRect: cropped) == .waitingForPointer,
                    "Excluded viewport edges were treated as a valid auto-scroll target")
        try require(scroller.step(axis: .vertical, activeRect: .null) == .targetUnavailable,
                    "An empty effective capture area accepted auto-scroll")
        try require(scroller.step(axis: .vertical, direction: 0) == .failed,
                    "An invalid direction caused movement")
        scroller.resetInterval(); fixture.postSucceeds = false
        let count = fixture.commands.count
        try require(scroller.step(axis: .vertical) == .failed && fixture.commands.count == count,
                    "A failed wheel post was reported as success")
        fixture.postSucceeds = true
        try require(scroller.step(axis: .vertical) == .scrolled,
                    "Failed posting advanced the throttle and blocked a retry")
        let empty = Fixture(); empty.target = nil
        let noTarget = empty.scroller()
        try require(!noTarget.hasTarget && noTarget.step(axis: .vertical) == .targetUnavailable && empty.commands.isEmpty,
                    "A region without a captured source window received auto-scroll")
        return ["permissionReadOnlyGate": "passed", "pointerAndControlExclusion": "passed", "sourceWindowIdentity": "passed",
                "verticalAndHorizontalSigns": "passed", "minimum400msInterval": "passed", "smallViewportOverlap": "passed",
                "croppedROIRespected": "passed", "failureDoesNotAdvanceThrottle": "passed",
                "source": "injected environment only; no actual event posting or permission changes"]
    }

    @MainActor private final class Fixture {
        var point = CGPoint(x: 300, y: 500)
        var permission = true, overControls = false, postSucceeds = true
        var target: ScrollCaptureAutoScroller.Target? = .init(windowID: 42, processID: 17)
        var now: TimeInterval = 0
        var commands: [ScrollCaptureAutoScroller.WheelCommand] = []
        func scroller() -> ScrollCaptureAutoScroller {
            let region = CaptureMediaRegion(displayID: 1, screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                            rect: CGRect(x: 100, y: 200, width: 400, height: 600), scale: 2)
            return ScrollCaptureAutoScroller(region: region, environment: .init(
                pointer: { self.point }, permission: { self.permission }, isOverControls: { _ in self.overControls },
                targetAtPoint: { _ in self.target }, post: { command in
                    guard self.postSucceeds else { return false }; self.commands.append(command); return true
                }, uptime: { self.now }))
        }
    }
    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "self-check.scroll-auto-scroll", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
}
