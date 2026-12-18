import AppKit
import SwiftUI
import LegacyFullscreenKit

@main
@MainActor
final class LegacyFullscreenApp: LegacyFullscreenDelegate, NSApplicationDelegate, NSMenuDelegate {
    private let controller = Controller()
    private var item: NSStatusItem?
    private var settings: LegacyFullscreenWindow?
    private let settingsID = NSUserInterfaceItemIdentifier("Settings")

    static func main() {
        let app = NSApplication.shared
        let delegate = LegacyFullscreenApp()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.didChange = { [weak self] in self?.updatePresentation() }
        controller.showSettings = { [weak self] in self?.showSettings() }
        controller.start()
        buildMainMenu()
        updatePresentation()
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let defaults = UserDefaults.standard
        let restore = controller.policy.rememberFullscreen
            && controller.policy.mode(for: FullscreenPolicy.controllerID) != .exclude
            && controller.panel != nil && LegacyFullscreenWindow.wasFullscreen(settingsID)
        if !defaults.bool(forKey: "didShowSettings") || controller.presentation == .application
            || restore || controller.issue != nil || CommandLine.arguments.contains("--settings") {
            showSettings()
            defaults.set(true, forKey: "didShowSettings")
        }
    }

    func applicationWillTerminate(_ notification: Notification) { controller.stop() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    func windowDidBecomeKey(_ notification: Notification) { refresh() }
    @objc private func refresh() { controller.refresh() }

    private func buildMainMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        menu.addItem(appItem)
        let submenu = NSMenu()
        submenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        submenu.addItem(.separator())
        submenu.addItem(withTitle: "Quit LegacyFullscreen", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = submenu
        let file = NSMenuItem()
        menu.addItem(file)
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Open Test Window", action: #selector(preview), keyEquivalent: "n").target = self
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        file.submenu = fileMenu
        let view = NSMenuItem()
        menu.addItem(view)
        let viewMenu = NSMenu(title: "View")
        let full = viewMenu.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        full.keyEquivalentModifierMask = [.command, .control]
        view.submenu = viewMenu
        NSApp.mainMenu = menu
    }

    private func updatePresentation() {
        let policy: NSApplication.ActivationPolicy = controller.presentation == .application ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
        if controller.presentation == .background {
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            return
        }
        if item == nil {
            let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            let menu = NSMenu()
            menu.delegate = self
            status.menu = menu
            item = status
        }
        let name = controller.policy.enabled ? "arrow.up.left.and.arrow.down.right" : "pause.circle"
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "LegacyFullscreen")
        image?.isTemplate = true
        item?.button?.image = image
        item?.button?.toolTip = controller.policy.enabled ? "LegacyFullscreen" : "LegacyFullscreen paused"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        controller.refreshAccess()
        menu.removeAllItems()
        let text = controller.policy.enabled ? "Disable LegacyFullscreen" : "Enable LegacyFullscreen"
        menu.addItem(withTitle: text, action: #selector(toggleEnabled), keyEquivalent: "").target = self
        if !controller.accessibilityGranted && controller.policy.enabled {
            menu.addItem(withTitle: WindowControl.permissionAction, action: #selector(requestAccess), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: "Open Test Window", action: #selector(preview), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Quit LegacyFullscreen", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func preview() { controller.openPreview() }
    @objc private func toggleEnabled() { controller.toggle() }
    @objc private func requestAccess() { controller.requestAccess() }

    @objc private func showSettings() {
        let firstOpen = settings == nil
        if settings == nil {
            let view = SettingsView(controller: controller)
            let window = LegacyFullscreenWindow(contentRect: .init(x: 0, y: 0, width: 790, height: 560),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.identifier = settingsID
            window.title = "LegacyFullscreen"
            window.delegate = self
            window.contentViewController = NSHostingController(rootView: view)
            window.collectionBehavior = [.fullScreenPrimary]
            window.toolbarStyle = .unified
            window.center()
            window.setFrameAutosaveName("LegacyFullscreen.Settings")
            settings = window
        }
        settings?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        if firstOpen { settings?.restoreFullscreenIfNeeded() }
    }
}
