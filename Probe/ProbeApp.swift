import AppKit
import LegacyFullscreenKit

/// Native AppKit fixture. --plain uses an unmodified NSWindow for comparison.
@main
@MainActor
final class ProbeApp: LegacyFullscreenDelegate, NSApplicationDelegate {
    private var window: NSWindow?
    private var before = CGRect.zero
    private let args = CommandLine.arguments

    static func main() {
        let app = NSApplication.shared
        let delegate = ProbeApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let item = NSMenuItem()
        menu.addItem(item)
        let applicationMenu = NSMenu()
        item.submenu = applicationMenu
        applicationMenu.addItem(withTitle: "Quit LegacyFullscreen Preview", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let view = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        view.submenu = viewMenu
        menu.addItem(view)
        viewMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        viewMenu.addItem(.separator())
        let fullscreen = viewMenu.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullscreen.keyEquivalentModifierMask = [.command, .control]
        NSApp.mainMenu = menu
        guard let screen = NSScreen.screens.first(where: { LegacyFullscreenWindow.supportsDisplay($0) })
        else { print("NO_NOTCHED_DISPLAY"); NSApp.terminate(nil); return }

        let windowClass: NSWindow.Type = args.contains("--plain") ? NSWindow.self : LegacyFullscreenWindow.self
        let window = windowClass.init(contentRect: NSRect(x: 0, y: 0, width: 800, height: 480),
                              styleMask: [.titled, .resizable, .closable, .miniaturizable],
                              backing: .buffered, defer: false, screen: screen)
        // Automated cycles must never consume the interactive Preview's saved session.
        if !args.contains("--cycle") { window.identifier = NSUserInterfaceItemIdentifier("Probe") }
        if args.contains("--standalone"), let integrated = window as? LegacyFullscreenWindow {
            var policy = FullscreenPolicy()
            if args.contains("--protect") { policy.defaultMode = .protect }
            if args.contains("--exclude") { policy.defaultMode = .exclude }
            if args.contains("--instant") { policy.delayMilliseconds = 0 }
            if args.contains("--no-animation") { policy.animateEntry = false }
            integrated.localPolicy = policy
        }
        window.title = "LegacyFullscreen Preview"
        window.contentMinSize = NSSize(width: 420, height: 300)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.collectionBehavior = [.fullScreenPrimary]
        window.contentView = TestPattern()
        self.window = window
        window.setFrameOrigin(CGPoint(x: screen.visibleFrame.midX - window.frame.width / 2,
                                      y: screen.visibleFrame.midY - window.frame.height / 2))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        before = window.frame
        if !args.contains("--cycle") { (window as? LegacyFullscreenWindow)?.restoreFullscreenIfNeeded() }
        report("READY")
        if args.contains("--cycle") {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                guard !window.styleMask.contains(.fullScreen) else { return }
                window.toggleFullScreen(nil)
            }
        }
        if args.contains("--cycle") || args.contains("--auto-quit") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(25))
                self.report("TIMEOUT")
                NSApp.terminate(nil)
            }
        }
    }

    private func report(_ stage: String) {
        guard let window else { return }
        let frame = window.frame
        let local = window.contentView?.bounds ?? .zero
        let mode = (window as? LegacyFullscreenWindow)?.fullscreenState.rawValue ?? "plain"
        let edge = window.screen?.frame == frame && local.size == frame.size
        let inset = window.contentView?.safeAreaInsets.top ?? -1
        let protected = inset > 0 && inset >= (window.screen?.safeAreaInsets.top ?? 0)
        let stock = window.screen.map { screen in
            let gap = screen.frame.maxY - frame.maxY
            let camera = screen.safeAreaInsets.top
            return camera > 0 && gap >= camera && gap <= camera + 2 &&
                frame.origin == screen.frame.origin && frame.width == screen.frame.width &&
                local == CGRect(origin: .zero, size: frame.size) && inset == 0
        } ?? false
        let line = [
            stage, "pid=\(ProcessInfo.processInfo.processIdentifier)", "id=\(window.windowNumber)",
            "fs=\(window.styleMask.contains(.fullScreen))", "frame=\(frame)", "content=\(local)",
            "mode=\(mode)", "edge=\(edge)", "inset=\(inset)", "protected=\(protected)",
            "stock=\(stock)", "restored=\(frame == before)"
        ].joined(separator: " ") + "\n"
        FileHandle.standardOutput.write(Data(line.utf8))
    }

    override func window(_ window: NSWindow, startCustomAnimationToEnterFullScreenOn screen: NSScreen,
                         withDuration duration: TimeInterval) {
        super.window(window, startCustomAnimationToEnterFullScreenOn: screen, withDuration: duration)
        report("DIRECT_ENTER")
    }

    override func window(_ window: NSWindow, startCustomAnimationToExitFullScreenWithDuration duration: TimeInterval) {
        super.window(window, startCustomAnimationToExitFullScreenWithDuration: duration)
        report("DIRECT_EXIT")
    }

    private func exercisePolicy() async {
        guard let host = window as? LegacyFullscreenWindow, var policy = host.localPolicy else { return }
        for mode in [FullscreenPolicy.Mode.protect, .extend, .exclude, .extend] {
            try? await Task.sleep(for: .milliseconds(250))
            guard host.styleMask.contains(.fullScreen) else { return }
            policy.defaultMode = mode
            host.localPolicy = policy
            try? await Task.sleep(for: .milliseconds(100))
            report("POLICY_" + mode.rawValue.uppercased())
            if mode == .protect, let original = host.contentView {
                host.contentView = TestPattern()
                try? await Task.sleep(for: .milliseconds(100))
                if original.additionalSafeAreaInsets.top == 0 { report("REPLACED_CONTENT") }
            }
        }
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        report("ENTER")
        guard args.contains("--cycle") else { return }
        Task { @MainActor in
            if args.contains("--policy-cycle") { await exercisePolicy() }
            let duration = args.contains("--extended") ? 17 : (args.contains("--brief") ? 1 : 4)
            try? await Task.sleep(for: .seconds(duration))
            report("SETTLED")
            if let window, window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        }
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        report("EXIT")
        if args.contains("--cycle") || args.contains("--auto-quit") { NSApp.terminate(nil) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
