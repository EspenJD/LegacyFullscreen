import AppKit
import ApplicationServices
import Synchronization
import OSLog

/// Kept for the duration of one reservation so a quick focus handoff cannot
/// leave two independent tasks moving the same title bar.
@MainActor
final class ToolbarPlacement {
    let lights = TrafficLights()
    private var restoration: Task<Void, Never>?
    private(set) var releaseFailures = 0

    func cancelRestore() {
        restoration?.cancel()
        restoration = nil
    }

    func restoreAfterReveal() {
        cancelRestore()
        restoration = Task { [lights] in
            for delay in [0, 60, 160, 400] {
                if delay > 0 {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                }
                guard !Task.isCancelled else { return }
                if await lights.restore() { return }
            }
            if !Task.isCancelled {
                Logger(subsystem: FullscreenPolicy.controllerID, category: "Toolbar")
                    .error("Title bar restoration is pending after an Accessibility failure.")
            }
        }
    }

    func prepareForRelease() -> Bool {
        cancelRestore()
        guard lights.restoreBeforeLayoutChange() else {
            releaseFailures += 1
            return false
        }
        releaseFailures = 0
        return true
    }
}

/// AppKit puts the fullscreen title bar in a child window. The buttons'
/// accessibility parent is that window's movable group, even though their
/// AXWindow and AXTopLevelUIElement both point to the document.
actor TrafficLights {
    enum Result: Equatable {
        case placed(CGFloat)
        case embedded(EmbeddedControls, CGFloat)
        case covered(CGFloat)
        case moved
        case animating(CGWindowID)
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

        enum Recovery: Equatable { case retry, discard, move(CGPoint) }

        func recovery(document: CGRect?, originalDocument: CGRect, child: CGRect?) -> Recovery {
            guard let document, let child else { return .retry }
            guard document == originalDocument, let point = restorePoint(for: child) else { return .discard }
            return .move(point)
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
        guard !Task.isCancelled, WindowControl.number(of: window) == id else { return nil }
        let names = ["AXFullScreen", "AXFullScreenButton", kAXZoomButtonAttribute, kAXCloseButtonAttribute]
        var values: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(window, names as CFArray, [], &values)
        if status == .apiDisabled { failure = .accessDenied }
        guard !Task.isCancelled, status == .success, let attributes = values as? [AnyObject],
              let button = Self.button(in: attributes) else { return nil }
        AXUIElementSetMessagingTimeout(button, 0.08)
        guard let child = WindowControl.number(of: button), child != id,
              !Task.isCancelled,
              let group = element(button, kAXParentAttribute),
              !Task.isCancelled,
              read(group, kAXRoleAttribute) as? String == kAXGroupRole,
              WindowControl.number(of: group) == child else { return nil }
        return Controls(app: app, window: window, button: button, group: group, child: child)
    }

    // Missing individual attributes are represented by CFNull or an AX error
    // value. Only select a genuine AX element in the documented priority order.
    static func button(in attributes: [AnyObject]) -> AXUIElement? {
        guard attributes.count == 4, attributes[0] as? Bool == true,
              let item = attributes.dropFirst().first(where: { CFGetTypeID($0) == AXUIElementGetTypeID() })
        else { return nil }
        return (item as! AXUIElement)
    }

    func canHit(_ buttons: EmbeddedControls, in lease: SpaceLease, offset: CGFloat) -> Bool {
        buttons.canHit(in: lease.window, owner: lease.pid, offset: offset)
    }

    func place(_ lease: SpaceLease, on panel: CGRect, menuHeight: CGFloat, fromKeyboard: Bool) -> Result {
        let result = position(lease, on: panel, menuHeight: menuHeight, fromKeyboard: fromKeyboard)
        if case .embedded = result, !restoreBeforeLayoutChange() { return .unavailable }
        return result
    }

    private nonisolated func position(_ lease: SpaceLease, on panel: CGRect, menuHeight: CGFloat,
                                      fromKeyboard: Bool) -> Result {
        var failure = Result.unavailable
        guard let bar = controls(for: lease.window, owner: lease.pid, failure: &failure),
              let (frame, alpha) = WindowControl.geometry(of: bar.child, owner: lease.pid) else { return failure }
        // A plain title bar can be fully transparent. AX cannot change its
        // opacity. Leave it to AppKit until a real pointer reaches the edge.
        if fromKeyboard && alpha == 0 { return .unavailable }
        guard alpha == 1, frame.minY >= panel.minY || (fromKeyboard && frame.maxY == panel.minY)
            else { return .animating(bar.child) }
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
           frame.minY == panel.minY || atMenu, frame.height >= 12, frame.height < panel.height / 3 {
            do {
                if let buttons = try EmbeddedControls.find(in: bar.window, id: lease.window,
                                                            panel: panel, menuHeight: menuHeight) {
                    return .embedded(buttons, frame.height)
                }
            } catch WindowControl.Failure.accessDenied { return .accessDenied }
            catch { return .unavailable }
        }
        if atMenu { return hit == .document ? .covered(frame.height) : .unavailable }
        guard let move = Move(from: frame, on: panel, menuHeight: menuHeight, fromKeyboard: fromKeyboard),
              let document = WindowControl.geometry(of: lease.window, owner: lease.pid)?.frame,
              read(bar.app, kAXFrontmostAttribute) as? Bool == true, !Task.isCancelled else { return .unavailable }
        return commit(MovedToolbar(controls: bar, owner: lease, document: document, move: move))
    }

    private nonisolated func commit(_ pending: sending MovedToolbar) -> Result {
        // AXUIElement isn't Sendable. Transfer the prepared operation exactly
        // once so the worker retains no alias to the protected rollback record.
        let transfer = Mutex<MovedToolbar?>(pending)
        // Only the write and its rollback record must be atomic with teardown.
        // Never hold this lock while discovering or walking another app's controls.
        return moved.withLock { record in
            guard let pending = transfer.withLock({ $0.take() }) else { return .unavailable }
            var point = pending.move.shown.origin
            guard !Task.isCancelled, let value = AXValueCreate(.cgPoint, &point) else { return .unavailable }
            let status = AXUIElementSetAttributeValue(pending.controls.group, kAXPositionAttribute as CFString, value)
            guard status == .success else { return status == .apiDisabled ? .accessDenied : .unavailable }
            if record?.controls.child != pending.controls.child || record?.owner != pending.owner ||
                record?.move.shown != pending.move.shown {
                record = pending
            }
            return .moved
        }
    }

    func restore() -> Bool { !Task.isCancelled && restoreBeforeLayoutChange() }

    nonisolated func restoreBeforeLayoutChange() -> Bool {
        moved.withLock { record in
            guard let pending = record else { return true }
            guard restore(pending) else { return false }
            record = nil
            return true
        }
    }

    private nonisolated func restore(_ moved: MovedToolbar) -> Bool {
        guard AXIsProcessTrusted(),
              let window = WindowControl.number(of: moved.controls.window),
              let child = WindowControl.number(of: moved.controls.group) else { return false }
        guard window == moved.owner.window, child == moved.controls.child else { return true }
        guard let fullscreen = read(moved.controls.window, "AXFullScreen") as? Bool else { return false }
        guard fullscreen else { return true }
        let document = WindowControl.geometry(of: window, owner: moved.owner.pid)?.frame
        let current = WindowControl.geometry(of: child, owner: moved.owner.pid)?.frame
        switch moved.move.recovery(document: document, originalDocument: moved.document, child: current) {
        case .retry: return false
        case .discard: return true
        case .move(var point):
            guard let value = AXValueCreate(.cgPoint, &point) else { return false }
            return AXUIElementSetAttributeValue(moved.controls.group, kAXPositionAttribute as CFString, value) == .success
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
