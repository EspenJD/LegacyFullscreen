import AppKit

/// Optional delegate base class for the window animation preference and transition failures.
/// AppKit owns the Space transition in both modes. No additional window is created.
@MainActor
open class LegacyFullscreenDelegate: NSObject, NSWindowDelegate {
    open func window(_ window: NSWindow, willUseFullScreenPresentationOptions options: NSApplication.PresentationOptions)
        -> NSApplication.PresentationOptions {
        guard let host = window as? LegacyFullscreenWindow, host.extendsCurrentDisplay,
              options.contains(.fullScreen), !options.contains(.hideMenuBar) else { return options }
        var result = options
        if !result.contains(.hideDock) { result.insert(.autoHideDock) }
        result.insert(.autoHideMenuBar)
        if window.toolbar != nil { result.insert(.autoHideToolbar) }
        return result
    }

    open func customWindowsToEnterFullScreen(for window: NSWindow, on screen: NSScreen) -> [NSWindow]? {
        guard let host = window as? LegacyFullscreenWindow, !host.usesSystemWindowAnimation,
              LegacyFullscreenWindow.supportsDisplay(screen), host.screen == screen else { return nil }
        return [host]
    }

    open func window(_ window: NSWindow, startCustomAnimationToEnterFullScreenOn screen: NSScreen,
                     withDuration duration: TimeInterval) {
        (window as? LegacyFullscreenWindow)?.enterWithoutWindowAnimation(on: screen)
    }

    open func customWindowsToExitFullScreen(for window: NSWindow) -> [NSWindow]? {
        guard let host = window as? LegacyFullscreenWindow, !host.usesSystemWindowAnimation,
              host.fullscreenState == .extended || host.fullscreenState == .protected else { return nil }
        return [host]
    }

    open func window(_ window: NSWindow, startCustomAnimationToExitFullScreenWithDuration duration: TimeInterval) {
        (window as? LegacyFullscreenWindow)?.exitWithoutWindowAnimation()
    }

    open func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        (window as? LegacyFullscreenWindow)?.transitionFailed(entering: true)
    }

    open func windowDidFailToExitFullScreen(_ window: NSWindow) {
        (window as? LegacyFullscreenWindow)?.transitionFailed(entering: false)
    }
}
