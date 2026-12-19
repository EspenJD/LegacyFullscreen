import AppKit
import ApplicationServices
import Synchronization

/// AppKit puts the fullscreen title bar in a child window. The buttons'
/// accessibility parent is that window's movable group, even though their
/// AXWindow and AXTopLevelUIElement both point to the document.
actor TrafficLights {
    enum Result: Equatable {
        case placed(CGFloat)
        case moved
        case animating
        case unavailable
    }

    private struct Controls {
        let app: AXUIElement
        let window: AXUIElement
        let group: AXUIElement
        let child: CGWindowID
    }

    struct Move {
        let original: CGRect
        let shown: CGRect

        init?(from frame: CGRect, on panel: CGRect, menuHeight: CGFloat, fromKeyboard: Bool = false) {
            guard menuHeight > 0, frame.width == panel.width, frame.minX == panel.minX,
                  frame.height >= 12, frame.height < panel.height / 3,
                  frame.minY == panel.minY || (fromKeyboard && frame.maxY == panel.minY) else { return nil }
            original = frame
            shown = CGRect(x: frame.minX, y: panel.minY + menuHeight, width: frame.width, height: frame.height)
        }

        func restorePoint(for current: CGRect) -> CGPoint? {
            current == shown ? original.origin : nil
        }
    }

    private struct MovedToolbar {
        let controls: Controls
        let owner: SpaceLease
        let document: CGRect
        let move: Move
    }
    // Releasing a Space moves all its children. During shutdown the final
    // AX write must complete before that happens, even if the app is quitting.
    private nonisolated let moved = Mutex<MovedToolbar?>(nil)

    func toolbarID(for home: NativeSpaces.Home) -> CGWindowID? {
        controls(for: home.window, owner: home.pid)?.child
    }

    // Never wait for a different app's AX server in the input tap or main run loop.
    private nonisolated func controls(for id: CGWindowID, owner: pid_t) -> Controls? {
        guard !Task.isCancelled, AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(app, 0.08)
        guard let window = element(app, kAXFocusedWindowAttribute),
              WindowControl.number(of: window) == id,
              read(window, "AXFullScreen") as? Bool == true,
              let button = element(window, "AXFullScreenButton") ?? element(window, kAXZoomButtonAttribute)
                  ?? element(window, kAXCloseButtonAttribute),
              let child = WindowControl.number(of: button), child != id,
              let group = element(button, kAXParentAttribute),
              read(group, kAXRoleAttribute) as? String == kAXGroupRole,
              WindowControl.number(of: group) == child else { return nil }
        return Controls(app: app, window: window, group: group, child: child)
    }

    func place(_ lease: SpaceLease, on panel: CGRect, menuHeight: CGFloat, fromKeyboard: Bool) -> Result {
        moved.withLock { record in
            position(lease, on: panel, menuHeight: menuHeight, fromKeyboard: fromKeyboard, record: &record)
        }
    }

    private nonisolated func position(_ lease: SpaceLease, on panel: CGRect, menuHeight: CGFloat,
                                      fromKeyboard: Bool, record: inout MovedToolbar?) -> Result {
        guard let bar = controls(for: lease.window, owner: lease.pid),
              let (frame, alpha) = WindowControl.geometry(of: bar.child, owner: lease.pid) else { return .unavailable }
        // A plain title bar can be fully transparent. AX cannot change its
        // opacity. Leave it to AppKit until a real pointer reaches the edge.
        if fromKeyboard && alpha == 0 { return .unavailable }
        guard alpha == 1, frame.minY >= panel.minY || (fromKeyboard && frame.maxY == panel.minY)
            else { return .animating }
        if frame.minY == panel.minY + menuHeight { return .placed(frame.height) }
        guard let move = Move(from: frame, on: panel, menuHeight: menuHeight, fromKeyboard: fromKeyboard),
              let document = WindowControl.geometry(of: lease.window, owner: lease.pid)?.frame,
              read(bar.app, kAXFrontmostAttribute) as? Bool == true, !Task.isCancelled else { return .unavailable }
        var point = move.shown.origin
        guard let value = AXValueCreate(.cgPoint, &point),
              AXUIElementSetAttributeValue(bar.group, kAXPositionAttribute as CFString, value) == .success else {
            return .unavailable
        }
        // Some apps (including Zen) hide a title bar by changing only its
        // opacity. Restore every move we made, including an unpinned bar at
        // y = 0, or the next hover can expose it below a transparent menu.
        if record?.controls.child != bar.child || record?.owner != lease || record?.move.shown != move.shown {
            record = MovedToolbar(controls: bar, owner: lease, document: document, move: move)
        }
        // AppKit can still overwrite the last animation frame. Confirm
        // the actual WindowServer geometry on the next sample.
        return .moved
    }

    func restore() { restoreBeforeLayoutChange() }

    nonisolated func restoreBeforeLayoutChange() {
        moved.withLock { record in
            if let record { restore(record) }
            record = nil
        }
    }

    private nonisolated func restore(_ moved: MovedToolbar) {
        guard AXIsProcessTrusted(),
              WindowControl.number(of: moved.controls.window) == moved.owner.window,
              WindowControl.number(of: moved.controls.group) == moved.controls.child,
              read(moved.controls.window, "AXFullScreen") as? Bool == true,
              WindowControl.geometry(of: moved.owner.window, owner: moved.owner.pid)?.frame == moved.document,
              let current = WindowControl.geometry(of: moved.controls.child, owner: moved.owner.pid)?.frame,
              var point = moved.move.restorePoint(for: current) else { return }
        if let value = AXValueCreate(.cgPoint, &point) {
            AXUIElementSetAttributeValue(moved.controls.group, kAXPositionAttribute as CFString, value)
        }
    }

    private nonisolated func read(_ object: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(object, key as CFString, &value) == .success else { return nil }
        return value
    }

    private nonisolated func element(_ object: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = read(object, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let item = value as! AXUIElement
        AXUIElementSetMessagingTimeout(item, 0.08)
        return item
    }
}
