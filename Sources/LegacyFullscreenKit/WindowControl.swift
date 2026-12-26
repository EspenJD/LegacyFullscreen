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
        case permission, accessDenied, noWindow, unsupported, wrongDisplay, changed, timedOut
        case declined(AXError)

        var errorDescription: String? {
            switch self {
            case .permission: "Check LegacyFullscreen in System Settings → Privacy & Security → \(WindowControl.permissionName)."
            case .accessDenied: "macOS denied access to this app. Try reopening the affected app."
            case .noWindow: "No focused window is available."
            case .unsupported: "This window does not offer native fullscreen."
            case .wrongDisplay: "The focused window is outside the built-in notched display."
            case .changed: "The focused window changed."
            case .timedOut: "The app did not respond to the fullscreen request."
            case .declined(let error): "The app declined the fullscreen request (\(error.rawValue))."
            }
        }
    }

    nonisolated static func focusedWindow(in client: AXUIElement) throws -> AXUIElement {
        var object: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(client, kAXFocusedWindowAttribute as CFString, &object)
        if status == .apiDisabled { throw Failure.accessDenied }
        if status == .cannotComplete { throw Failure.timedOut }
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

    static func isIntegrated(_ app: NSRunningApplication) -> Bool {
        guard let url = app.bundleURL else { return false }
        return Bundle(url: url)?.object(forInfoDictionaryKey: "LegacyFullscreenIntegrationVersion") as? Int == 1
    }

    static func setFullscreen(_ requested: Bool?, in app: NSRunningApplication,
                              deadline: ContinuousClock.Instant? = nil) async throws -> FullscreenRequest? {
        guard granted else { throw Failure.permission }
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              app.isActive, !app.isTerminated, !isIntegrated(app) else { throw Failure.changed }
        guard let panel = NativeSpaces.shared?.panel() else { throw Failure.wrongDisplay }
        return try await WindowAccess.shared.setFullscreen(requested, pid: app.processIdentifier,
                                                           panel: panel.bounds, deadline: deadline)
    }

    nonisolated static func belongsToPanel(_ window: CGRect, panel: CGRect) -> Bool {
        !window.isEmpty && panel.contains(CGPoint(x: window.midX, y: window.midY))
    }
}

/// Only immutable IDs and rectangles cross from the Accessibility worker to AppKit.
struct WindowFocus: Equatable, Sendable {
    let pid: pid_t
    let window: CGWindowID
    let frame: CGRect

    func matches(_ lease: SpaceLease) -> Bool {
        pid == lease.pid && window == lease.window
    }
}

/// Serialize window commands off the input thread. No AX object escapes the actor.
actor WindowAccess {
    static let shared = WindowAccess()
    static let focusChanged = Notification.Name("LegacyFullscreen.focusChanged")
    private var observer: AXObserver?
    private var observedPID: pid_t?

    /// Multiple documents of one app can be current on separate displays.
    /// Observe focus only while that distinction affects hotkey registration.
    func observeFocus(of pid: pid_t?) -> WindowFocus? {
        guard !Task.isCancelled else { return nil }
        if observedPID != pid {
            if let observer {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            }
            observedPID = nil
            observer = nil
            guard let pid else { return nil }
            var next: AXObserver?
            let status = AXObserverCreate(pid, { _, _, _, _ in
                NotificationCenter.default.post(name: WindowAccess.focusChanged, object: nil)
            }, &next)
            if status == .success, let next {
                let target = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(target, 0.08)
                let focus = AXObserverAddNotification(next, target, kAXFocusedWindowChangedNotification as CFString, nil)
                let moved = AXObserverAddNotification(next, target, kAXWindowMovedNotification as CFString, nil)
                if focus == .success || moved == .success {
                    observer = next
                    observedPID = pid
                    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(next), .commonModes)
                }
            }
        }
        guard let pid, !Task.isCancelled else { return nil }
        return focusedWindow(pid)
    }

    func focusedWindow(_ pid: pid_t) -> WindowFocus? {
        let client = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(client, 0.08)
        guard !Task.isCancelled, let window = try? WindowControl.focusedWindow(in: client),
              let id = WindowControl.number(of: window),
              let frame = WindowControl.geometry(of: id, owner: pid)?.frame else { return nil }
        return WindowFocus(pid: pid, window: id, frame: frame)
    }

    /// If the app restored its own window, return the identity without toggling again.
    func setFullscreen(_ requested: Bool?, pid: pid_t, panel: CGRect,
                       deadline: ContinuousClock.Instant?) throws -> FullscreenRequest? {
        typealias Failure = WindowControl.Failure
        func checkRequest() throws {
            try Task.checkCancellation()
            if let deadline, ContinuousClock.now >= deadline { throw Failure.timedOut }
        }
        try checkRequest()
        let client = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(client, 0.25)
        let window = try WindowControl.focusedWindow(in: client)
        AXUIElementSetMessagingTimeout(window, 0.25)
        try checkRequest()
        let key = "AXFullScreen" as CFString
        let attributes = [key, kAXPositionAttribute as CFString, kAXSizeAttribute as CFString,
                          kAXRoleAttribute as CFString] as CFArray
        var items: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(window, attributes, [], &items)
        if status == .cannotComplete { throw Failure.timedOut }
        guard status == .success, let values = items as? [AnyObject], values.count == 4,
              (values[3] as? String) == kAXWindowRole, let current = values[0] as? Bool,
              CFGetTypeID(values[1]) == AXValueGetTypeID(),
              CFGetTypeID(values[2]) == AXValueGetTypeID() else { throw Failure.unsupported }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(values[1] as! AXValue, .cgPoint, &origin),
              AXValueGetValue(values[2] as! AXValue, .cgSize, &size),
              WindowControl.belongsToPanel(CGRect(origin: origin, size: size), panel: panel) else {
            throw Failure.wrongDisplay
        }
        let enter = requested ?? !current
        guard let number = WindowControl.number(of: window) else { throw Failure.unsupported }
        if enter != current {
            try checkRequest()
            var writable = DarwinBoolean(false)
            guard AXUIElementIsAttributeSettable(window, key, &writable) == .success,
                  writable.boolValue else { throw Failure.unsupported }
        }
        try checkRequest()
        // NSRunningApplication can cache isActive until the next run-loop turn.
        // Re-read both attributes from the target just before the only write.
        var focus: CFArray?
        let keys = [kAXFrontmostAttribute as CFString, kAXFocusedWindowAttribute as CFString] as CFArray
        guard AXUIElementCopyMultipleAttributeValues(client, keys, [], &focus) == .success,
              let latest = focus as? [AnyObject], latest.count == 2, latest[0] as? Bool == true,
              CFGetTypeID(latest[1]) == AXUIElementGetTypeID(),
              WindowControl.number(of: latest[1] as! AXUIElement) == number else { throw Failure.changed }
        try checkRequest()
        if enter != current {
            let result = AXUIElementSetAttributeValue(window, key, enter as CFBoolean)
            if result != .success { throw Failure.declined(result) }
        }
        return enter ? FullscreenRequest(pid: pid, window: number, issued: ProcessInfo.processInfo.systemUptime) : nil
    }
}
