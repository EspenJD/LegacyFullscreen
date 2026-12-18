import AppKit
import ApplicationServices

/// Accessibility is only needed for the push filter, the optional custom shortcut
/// and reopening an ordinary window in fullscreen. Space sizing is independent.
@MainActor
public enum WindowControl {
    public static var granted: Bool { AXIsProcessTrusted() }

    public nonisolated static var permissionName: String {
        if #available(macOS 27.3, *) { return "System & App Protection Override" }
        if #available(macOS 27, *) { return "Device Control and Data Access" }
        return "Accessibility"
    }

    public static var permissionAction: String {
        if #available(macOS 27.3, *) { return "Open Privacy Settings…" }
        return "Request \(permissionName)…"
    }

    public static func requestAccess() {
        // The SDK exports kAXTrustedCheckOptionPrompt as a mutable global.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// On 27.3 the request can be recorded without presenting an alert.
    /// The existing Accessibility URL now opens System & App Protection Override.
    public static func openPrivacySettings() -> Bool {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return false
        }
        return NSWorkspace.shared.open(url)
    }

    enum Failure: LocalizedError {
        case permission, noWindow, unsupported, wrongDisplay, changed
        case declined(AXError)

        var errorDescription: String? {
            switch self {
            case .permission: "Check LegacyFullscreen in System Settings → Privacy & Security → \(WindowControl.permissionName)."
            case .noWindow: "No focused window is available."
            case .unsupported: "This window does not offer native fullscreen."
            case .wrongDisplay: "The focused window is outside the built-in notched display."
            case .changed: "The active app changed."
            case .declined(let error): "The app declined the fullscreen request (\(error.rawValue))."
            }
        }
    }

    /// Supply true for a relaunch. An app that restored its own window is left alone.
    static func setFullscreen(_ requested: Bool?, in app: NSRunningApplication) throws {
        guard granted else { throw Failure.permission }
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              app.isActive, !app.isTerminated else { throw Failure.changed }
        let client = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(client, 0.25)
        var object: CFTypeRef?
        guard AXUIElementCopyAttributeValue(client, kAXFocusedWindowAttribute as CFString, &object) == .success,
              let object, CFGetTypeID(object) == AXUIElementGetTypeID() else { throw Failure.noWindow }
        let window = object as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.25)
        let key = "AXFullScreen" as CFString
        let attributes = [key, kAXPositionAttribute as CFString, kAXSizeAttribute as CFString,
                          kAXRoleAttribute as CFString] as CFArray
        var items: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(window, attributes, [], &items) == .success,
              let values = items as? [AnyObject], values.count == 4,
              (values[3] as? String) == kAXWindowRole, let current = values[0] as? Bool,
              CFGetTypeID(values[1]) == AXValueGetTypeID(),
              CFGetTypeID(values[2]) == AXValueGetTypeID() else { throw Failure.unsupported }
        if requested == current { return }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(values[1] as! AXValue, .cgPoint, &origin),
              AXValueGetValue(values[2] as! AXValue, .cgSize, &size),
              let panel = NativeSpaces.shared?.panel(),
              belongsToPanel(CGRect(origin: origin, size: size), panel: panel.bounds) else {
            throw Failure.wrongDisplay
        }
        var writable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(window, key, &writable) == .success,
              writable.boolValue else { throw Failure.unsupported }
        guard app.isActive, !app.isTerminated else { throw Failure.changed }
        let state = (requested ?? !current) as CFBoolean
        let status = AXUIElementSetAttributeValue(window, key, state)
        if status != .success { throw Failure.declined(status) }
    }

    nonisolated static func belongsToPanel(_ window: CGRect, panel: CGRect) -> Bool {
        !window.isEmpty && panel.contains(CGPoint(x: window.midX, y: window.midY))
    }
}
