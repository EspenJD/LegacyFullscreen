import ApplicationServices
import CoreGraphics

/// Some apps hide AppKit's fullscreen toolbar and put another set of
/// standard window buttons in the document. The hidden toolbar still has
/// alpha 1 and responds to AXPosition. Its frame alone cannot prove a hit.
struct EmbeddedControls: Equatable, Sendable {
    enum Hit {
        case button, document, other
    }

    let close: CGRect
    let zoom: CGRect

    init?(close: CGRect, minimize: CGRect, zoom: CGRect, panel: CGRect, menuHeight: CGFloat) {
        let row = [close, minimize, zoom]
        guard menuHeight > 0, menuHeight <= panel.height / 10,
              close.maxX < minimize.minX, minimize.maxX < zoom.minX,
              zoom.maxX - close.minX <= 4 * menuHeight,
              close.minX <= panel.minX + 2 * menuHeight,
              row.allSatisfy({ panel.contains($0) && $0.width >= 8 && $0.width <= menuHeight &&
                  $0.size == close.size && $0.minY == close.minY && $0.height == $0.width &&
                  $0.midY < panel.minY + menuHeight }) else { return nil }
        self.close = close
        self.zoom = zoom
    }

    /// Inspect only native window chrome. Follow a single chain of document-
    /// sized wrapper groups, never web, text, tab or scroll view content.
    static func find(in window: AXUIElement, id: CGWindowID, panel: CGRect, menuHeight: CGFloat) throws -> Self? {
        var container = window
        for depth in 0...4 {
            var values: CFArray?
            try Task.checkCancellation()
            let status = AXUIElementCopyAttributeValues(container, kAXChildrenAttribute as CFString, 0, 12, &values)
            try checkTransport(status)
            guard status == .success,
                  let children = values as? [AXUIElement], !children.isEmpty else { return nil }
            if children.count == 1, let group = children.first {
                AXUIElementSetMessagingTimeout(group, 0.08)
                guard read(group, kAXRoleAttribute) as? String == kAXGroupRole,
                      frame(group) == panel, WindowControl.number(of: group) == id else { return nil }
                container = group
                continue
            }
            // AppKit's own direct children can include buttons that it has
            // already moved into a detached toolbar. Their parent alone is
            // insufficient evidence for shifting an entire fullscreen tile.
            guard depth > 0, children.count >= 3 else { return nil }
            var close: CGRect?, minimize: CGRect?, zoom: CGRect?
            let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXParentAttribute, kAXEnabledAttribute, "AXFrame"] as CFArray
            for item in children {
                try Task.checkCancellation()
                AXUIElementSetMessagingTimeout(item, 0.08)
                var result: CFArray?
                let status = AXUIElementCopyMultipleAttributeValues(item, names, [], &result)
                try checkTransport(status)
                guard status == .success, let attrs = result as? [AnyObject], attrs.count == 5,
                      attrs[0] as? String == kAXButtonRole, let role = attrs[1] as? String,
                      CFEqual(attrs[2], window), WindowControl.number(of: item) == id,
                      let rect = rectangle(attrs[4]) else { continue }
                switch role {
                case kAXCloseButtonSubrole: close = rect
                case kAXMinimizeButtonSubrole: minimize = rect
                case "AXFullScreenButton", kAXZoomButtonSubrole:
                    if attrs[3] as? Bool == true { zoom = rect }
                default: continue
                }
            }
            guard let close, let minimize, let zoom else { return nil }
            return Self(close: close, minimize: minimize, zoom: zoom, panel: panel, menuHeight: menuHeight)
        }
        return nil
    }

    func canHit(in window: CGWindowID, owner: pid_t, offset: CGFloat) -> Bool {
        let app = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(app, 0.08)
        return Self.hit(in: app, id: window, at: zoom.offsetBy(dx: 0, dy: offset),
                        roles: ["AXFullScreenButton", kAXZoomButtonSubrole]) == .button &&
            Self.hit(in: app, id: window, at: close.offsetBy(dx: 0, dy: offset),
                     roles: [kAXCloseButtonSubrole]) == .button
    }

    static func hit(in app: AXUIElement, id: CGWindowID, at rect: CGRect, roles: [String],
                    document: CGWindowID? = nil) -> Hit {
        var item: AXUIElement?
        guard !Task.isCancelled,
              AXUIElementCopyElementAtPosition(app, Float(rect.midX), Float(rect.midY), &item) == .success,
              let item else { return .other }
        AXUIElementSetMessagingTimeout(item, 0.08)
        guard let target = WindowControl.number(of: item) else { return .other }
        if target == document { return .document }
        guard target == id, let role = read(item, kAXSubroleAttribute) as? String,
              roles.contains(role) else { return .other }
        return .button
    }

    static func frame(_ item: AXUIElement) -> CGRect? {
        guard let value = read(item, "AXFrame") else { return nil }
        return rectangle(value)
    }

    static func checkTransport(_ status: AXError) throws {
        if status == .cannotComplete { throw WindowControl.Failure.timedOut }
        if status == .apiDisabled { throw WindowControl.Failure.accessDenied }
    }

    private static func rectangle(_ value: CFTypeRef) -> CGRect? {
        var frame = CGRect.zero
        guard CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cgRect, &frame) else { return nil }
        return frame
    }

    private static func read(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(item, key as CFString, &value) == .success else { return nil }
        return value
    }
}
