import AppKit

/// A separate executable with an ordinary NSWindow. This target must never
/// link the kit, declare an integration, or change the fullscreen proposal.
@main
@MainActor
final class StockWindow: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private var original = CGRect.zero
    private var panel = CGRect.zero
    private var camera: CGFloat = 0
    private var scale: CGFloat = 0
    private var reachedEdge = false
    private let checkControls = CommandLine.arguments.contains("--controls")
    private var verifiedControls = false
    private var instruction: NSTextField?
    private var checkingFrame = false
    private var changedFrame = false

    static func main() {
        let app = NSApplication.shared
        let delegate = StockWindow()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let screen = NSScreen.screens.first(where: { screen in
            guard let number = screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber else { return false }
            let id = number.uint32Value
            return CGDisplayIsBuiltin(id) != 0 && CGDisplayIsInMirrorSet(id) == 0 && screen.safeAreaInsets.top > 0
        }) else { return finish("No unmirrored notched built-in display.") }
        panel = screen.frame
        camera = screen.safeAreaInsets.top
        scale = screen.backingScaleFactor
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 480),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false, screen: screen)
        self.window = window
        window.delegate = self
        window.title = "LegacyFullscreen · Standard AppKit window"
        window.collectionBehavior = [.fullScreenPrimary]
        window.isReleasedWhenClosed = false
        window.backgroundColor = .init(srgbRed: 0.09, green: 0.33, blue: 0.51, alpha: 1)
        if let view = window.contentView {
            let stripe = NSView(frame: .init(x: 0, y: view.bounds.height - 8, width: view.bounds.width, height: 8))
            stripe.autoresizingMask = [.minYMargin, .width]
            stripe.wantsLayer = true
            stripe.layer?.backgroundColor = NSColor(srgbRed: 0.08, green: 0.95, blue: 0.55, alpha: 1).cgColor
            view.addSubview(stripe)
            let label = NSTextField(labelWithString: "Standard NSWindow  ·  Native fullscreen test")
            instruction = label
            label.textColor = .white
            label.font = .systemFont(ofSize: 21, weight: .medium)
            label.sizeToFit()
            label.setFrameOrigin(.init(x: view.bounds.midX - label.frame.width / 2, y: view.bounds.midY))
            label.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
            view.addSubview(label)
        }
        window.setFrameOrigin(.init(x: screen.visibleFrame.midX - window.frame.width / 2,
                                    y: screen.visibleFrame.midY - window.frame.height / 2))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        original = window.frame
        print("READY window=\(original) panel=\(panel) camera=\(camera) scale=\(scale)")
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard NSApp.isActive, window.isKeyWindow else { return finish("Test window lost focus.") }
            window.toggleFullScreen(nil)
            try? await Task.sleep(for: .seconds(checkControls ? 30 : 12))
            finish("Timed out waiting for AppKit.")
        }
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        Task {
            try? await Task.sleep(for: .seconds(2))
            guard let window, let screen = window.screen, let content = window.contentView,
                  NSApp.isActive, window.isKeyWindow, window.styleMask.contains(.fullScreen)
            else { return finish("Test window left fullscreen or lost focus.") }
            reachedEdge = window.frame == panel && content.bounds.size == panel.size
                && screen.frame == panel && screen.safeAreaInsets.top == camera && screen.backingScaleFactor == scale
            print("NATIVE window=\(window.frame) content=\(content.bounds) gap=\(panel.maxY - window.frame.maxY)")
            if reachedEdge, checkControls {
                guard await verifyControls(window, content: content) else { return }
                verifiedControls = true
            }
            window.toggleFullScreen(nil)
        }
    }

    func windowDidResize(_ notification: Notification) {
        if checkingFrame { changedFrame = true }
    }

    func windowDidMove(_ notification: Notification) {
        if checkingFrame { changedFrame = true }
    }

    private func verifyControls(_ window: NSWindow, content: NSView) async -> Bool {
        // NSMenu.menuBarVisible() stayed false during an actual fullscreen
        // reveal. Read the progress for this test window's Space directly.
        typealias Connection = @convention(c) () -> Int32
        typealias Spaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
        typealias Progress = @convention(c) (UInt64) -> Double
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        else { finish("WindowServer measurement unavailable."); return false }
        defer { dlclose(handle) }
        let ids = [NSNumber(value: window.windowNumber)] as CFArray
        guard let connection = dlsym(handle, "SLSMainConnectionID"),
              let spaces = dlsym(handle, "SLSCopySpacesForWindows"),
              let progress = dlsym(handle, "SLSGetSpaceMenuBarReveal"),
              let homes = unsafeBitCast(spaces, to: Spaces.self)(unsafeBitCast(connection, to: Connection.self)(),
                  7, ids)?.takeRetainedValue() as? [NSNumber], homes.count == 1 else {
            finish("Could not measure the test window's fullscreen Space.")
            return false
        }
        let reveal = unsafeBitCast(progress, to: Progress.self)
        let space = homes[0].uint64Value
        guard reveal(space) == 0 else { finish("The menu must start hidden."); return false }
        let pointer = NSEvent.mouseLocation
        let before = content.bounds
        let layout = window.contentLayoutRect
        var shown = false
        var hiddenSamples = 0
        checkingFrame = true
        defer { checkingFrame = false }
        instruction?.stringValue = "Press the menu shortcut now"
        print("READY_FOR_CONTROLS")
        for _ in 0..<1000 {
            try? await Task.sleep(for: .milliseconds(20))
            guard window.isKeyWindow, NSApp.isActive, window.styleMask.contains(.fullScreen),
                  NSEvent.mouseLocation == pointer else {
                finish("Window lost focus or pointer moved.")
                return false
            }
            guard !changedFrame, window.frame == panel, content.bounds == before,
                  window.contentLayoutRect == layout else {
                finish("Window or content moved during reveal.")
                return false
            }
            let amount = reveal(space)
            if !shown && amount >= 0.999 {
                shown = true
                instruction?.stringValue = "Waiting for the menu to hide"
            } else if shown && amount == 0 {
                hiddenSamples += 1
                if hiddenSamples == 20 {
                    print("CONTROLS shown=true hidden=true frameStable=true pointerStable=true")
                    return true
                }
            } else {
                hiddenSamples = 0
            }
        }
        finish(shown ? "The menu did not hide." : "No menu reveal observed.")
        return false
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        guard let window, !window.styleMask.contains(.fullScreen), window.frame == original
        else { return finish("Window did not return to the original frame.") }
        guard reachedEdge else { return finish("Window or content missed the top edge, or the display changed.") }
        guard !checkControls || verifiedControls else { return finish("Exited before the controls check finished.") }
        finish("PASS Stock NSWindow filled the original panel and restored its frame.")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func finish(_ message: String) {
        print(message)
        NSApp.terminate(nil)
    }
}
