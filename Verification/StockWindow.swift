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
            try? await Task.sleep(for: .seconds(12))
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
            window.toggleFullScreen(nil)
        }
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        guard let window, !window.styleMask.contains(.fullScreen), window.frame == original
        else { return finish("Window did not return to the original frame.") }
        guard reachedEdge else { return finish("Window or content missed the top edge, or the display changed.") }
        finish("PASS Stock NSWindow filled the original panel and restored its frame.")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func finish(_ message: String) {
        print(message)
        NSApp.terminate(nil)
    }
}
