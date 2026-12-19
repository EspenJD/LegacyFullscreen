import AppKit
import ApplicationServices

/// Geometry is available without Accessibility. Inspecting detached controls,
/// filtering the top-edge push and requesting fullscreen require access.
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
        case permission, accessDenied, noWindow, unsupported, wrongDisplay, changed
        case declined(AXError)

        var errorDescription: String? {
            switch self {
            case .permission: "Check LegacyFullscreen in System Settings → Privacy & Security → \(WindowControl.permissionName)."
            case .accessDenied: "macOS denied access to this app. Try reopening the affected app."
            case .noWindow: "No focused window is available."
            case .unsupported: "This window does not offer native fullscreen."
            case .wrongDisplay: "The focused window is outside the built-in notched display."
            case .changed: "The active app changed."
            case .declined(let error): "The app declined the fullscreen request (\(error.rawValue))."
            }
        }
    }

    nonisolated static func focusedWindow(in client: AXUIElement) throws -> AXUIElement {
        var object: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(client, kAXFocusedWindowAttribute as CFString, &object)
        if status == .apiDisabled { throw Failure.accessDenied }
        guard status == .success, let object, CFGetTypeID(object) == AXUIElementGetTypeID() else {
            throw Failure.noWindow
        }
        return object as! AXUIElement
    }

    private typealias WindowNumber = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private nonisolated static let getWindowNumber: WindowNumber? = {
        guard let handle = dlopen(nil, RTLD_LAZY),
              let symbol = dlsym(handle, "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: WindowNumber.self)
    }()

    nonisolated static func number(of element: AXUIElement) -> CGWindowID? {
        var number: CGWindowID = 0
        guard getWindowNumber?(element, &number) == .success, number != 0 else { return nil }
        return number
    }

    nonisolated static func geometry(of window: CGWindowID, owner: pid_t) -> (frame: CGRect, alpha: Double)? {
        guard window != 0, owner > 0,
              let record = (CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[String: Any]])?.first,
              (record[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == owner,
              (record[kCGWindowNumber as String] as? NSNumber)?.uint32Value == window,
              let alpha = record[kCGWindowAlpha as String] as? NSNumber,
              let bounds = record[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
        return (frame, alpha.doubleValue)
    }

    /// Supply true for a relaunch. If the app already restored its own window,
    /// return its identity without sending a second fullscreen request.
    static func setFullscreen(_ requested: Bool?, in app: NSRunningApplication) throws -> FullscreenRequest? {
        guard granted else { throw Failure.permission }
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              app.isActive, !app.isTerminated else { throw Failure.changed }
        let client = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(client, 0.25)
        let window = try focusedWindow(in: client)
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
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(values[1] as! AXValue, .cgPoint, &origin),
              AXValueGetValue(values[2] as! AXValue, .cgSize, &size),
              let panel = NativeSpaces.shared?.panel(),
              belongsToPanel(CGRect(origin: origin, size: size), panel: panel.bounds) else {
            throw Failure.wrongDisplay
        }
        let enter = requested ?? !current
        guard let number = number(of: window) else { throw Failure.unsupported }
        if enter != current {
            var writable = DarwinBoolean(false)
            guard AXUIElementIsAttributeSettable(window, key, &writable) == .success,
                  writable.boolValue else { throw Failure.unsupported }
            guard app.isActive, !app.isTerminated else { throw Failure.changed }
            let status = AXUIElementSetAttributeValue(window, key, enter as CFBoolean)
            if status != .success { throw Failure.declined(status) }
        }
        return enter ? FullscreenRequest(pid: app.processIdentifier, window: number,
                                          issued: ProcessInfo.processInfo.systemUptime) : nil
    }

    nonisolated static func belongsToPanel(_ window: CGRect, panel: CGRect) -> Bool {
        !window.isEmpty && panel.contains(CGPoint(x: window.midX, y: window.midY))
    }
}
