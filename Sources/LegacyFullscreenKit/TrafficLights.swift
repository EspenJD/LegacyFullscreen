import AppKit
import ApplicationServices
import Synchronization

/// AppKit puts the fullscreen title bar in a child window. The buttons'
/// accessibility parent is that window's movable group, even though their
/// AXWindow and AXTopLevelUIElement both point to the document.
actor TrafficLights {
    enum Result: Equatable {
        case placed(CGFloat)
        case embedded(EmbeddedControls, CGFloat)
        case covered(CGFloat)
        case moved
        case animating
        case accessDenied
        case unavailable
    }

    private struct Controls {
        let app: AXUIElement
        let window: AXUIElement
        let button: AXUIElement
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
        var failure = Result.unavailable
        return controls(for: home.window, owner: home.pid, failure: &failure)?.child
    }

    // Never wait for a different app's AX server in the input tap or main run loop.
    private nonisolated func controls(for id: CGWindowID, owner: pid_t, failure: inout Result) -> Controls? {
        guard !Task.isCancelled, AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(app, 0.08)
        let window: AXUIElement
        do {
            window = try WindowControl.focusedWindow(in: app)
        } catch WindowControl.Failure.accessDenied {
            failure = .accessDenied
            return nil
        } catch { return nil }
        AXUIElementSetMessagingTimeout(window, 0.08)
        guard WindowControl.number(of: window) == id,
              read(window, "AXFullScreen") as? Bool == true,
              let button = element(window, "AXFullScreenButton") ?? element(window, kAXZoomButtonAttribute)
                  ?? element(window, kAXCloseButtonAttribute),
              let child = WindowControl.number(of: button), child != id,
              let group = element(button, kAXParentAttribute),
              read(group, kAXRoleAttribute) as? String == kAXGroupRole,
              WindowControl.number(of: group) == child else { return nil }
        return Controls(app: app, window: window, button: button, group: group, child: child)
    }

    func canHit(_ buttons: EmbeddedControls, in lease: SpaceLease, offset: CGFloat) -> Bool {
        buttons.canHit(in: lease.window, owner: lease.pid, offset: offset)
    }

    func place(_ lease: SpaceLease, on panel: CGRect, menuHeight: CGFloat, fromKeyboard: Bool) -> Result {
        let result = moved.withLock { record in
            position(lease, on: panel, menuHeight: menuHeight, fromKeyboard: fromKeyboard, record: &record)
        }
        if case .embedded = result { restoreBeforeLayoutChange() }
        return result
    }

    private nonisolated func position(_ lease: SpaceLease, on panel: CGRect, menuHeight: CGFloat,
                                      fromKeyboard: Bool, record: inout MovedToolbar?) -> Result {
        var failure = Result.unavailable
        guard let bar = controls(for: lease.window, owner: lease.pid, failure: &failure),
              let (frame, alpha) = WindowControl.geometry(of: bar.child, owner: lease.pid) else { return failure }
        // A plain title bar can be fully transparent. AX cannot change its
        // opacity. Leave it to AppKit until a real pointer reaches the edge.
        if fromKeyboard && alpha == 0 { return .unavailable }
        guard alpha == 1, frame.minY >= panel.minY || (fromKeyboard && frame.maxY == panel.minY)
            else { return .animating }
        let atMenu = frame.minY == panel.minY + menuHeight
        var hit = EmbeddedControls.Hit.other
        if atMenu, let rect = EmbeddedControls.frame(bar.button), frame.contains(rect) {
            hit = EmbeddedControls.hit(in: bar.app, id: bar.child, at: rect,
                roles: [kAXCloseButtonSubrole, "AXFullScreenButton", kAXZoomButtonSubrole], document: lease.window)
            if hit == .button { return .placed(frame.height) }
        }
        // An app may keep a mouse-transparent AppKit toolbar and animate a
        // second set of buttons in its own document. Skip moving the invisible
        // toolbar when that entire set is already present.
        if lease.pinnedToolbar == nil, frame.width == panel.width, frame.minX == panel.minX,
           frame.minY == panel.minY || atMenu, frame.height >= 12, frame.height < panel.height / 3,
           let buttons = EmbeddedControls.find(in: bar.window, id: lease.window, panel: panel, menuHeight: menuHeight) {
            return .embedded(buttons, frame.height)
        }
        if atMenu { return hit == .document ? .covered(frame.height) : .unavailable }
        guard let move = Move(from: frame, on: panel, menuHeight: menuHeight, fromKeyboard: fromKeyboard),
              let document = WindowControl.geometry(of: lease.window, owner: lease.pid)?.frame,
              read(bar.app, kAXFrontmostAttribute) as? Bool == true, !Task.isCancelled else { return .unavailable }
        var point = move.shown.origin
        guard !Task.isCancelled, let value = AXValueCreate(.cgPoint, &point) else { return .unavailable }
        let status = AXUIElementSetAttributeValue(bar.group, kAXPositionAttribute as CFString, value)
        guard status == .success else { return status == .apiDisabled ? .accessDenied : .unavailable }
        // Zen can hide the bar by changing only its opacity. Keep the
        // original position until the menu and its controls have retracted.
        if record?.controls.child != bar.child || record?.owner != lease || record?.move.shown != move.shown {
            record = MovedToolbar(controls: bar, owner: lease, document: document, move: move)
        }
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
