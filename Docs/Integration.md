# Integrate a native window

Ordinary apps already receive the controller’s system-wide layout. This optional integration adds safe-area control, per-window restoration, direct control of the window animation and local push recognition without an Accessibility grant.

Use the included Swift package and link the `LegacyFullscreenKit` product. A regular AppKit content view and a SwiftUI view hosted by `NSHostingController` both work.

## Create the window

Adopt `LegacyFullscreenWindow` at construction. Give windows separate, stable identifiers. Use `LegacyFullscreenDelegate` for toolbar and animation choices and to recover if AppKit cancels a transition. Keep a strong reference to the delegate and the window for their lifetime.

```swift
import AppKit
import LegacyFullscreenKit

@MainActor
final class DocumentPresenter: LegacyFullscreenDelegate {
    private var documentWindow: LegacyFullscreenWindow?

    func show(viewController: NSViewController, identifier: String) {
        let window = LegacyFullscreenWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .resizable, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.identifier = NSUserInterfaceItemIdentifier(identifier)
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.contentViewController = viewController
        window.delegate = self
        documentWindow = window
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.restoreFullscreenIfNeeded()
    }
}
```

Use the existing green button or `window.toggleFullScreen(nil)`. Call `restoreFullscreenIfNeeded()` only on initial presentation. The kit never relaunches another process. An app with its own state restoration can omit this call.

If your app already implements `NSWindowDelegate`, forward the failure callbacks so a cancelled transition restores the original window state.

```swift
func windowDidFailToEnterFullScreen(_ window: NSWindow) {
    (window as? LegacyFullscreenWindow)?.transitionFailed(entering: true)
}

func windowDidFailToExitFullScreen(_ window: NSWindow) {
    (window as? LegacyFullscreenWindow)?.transitionFailed(entering: false)
}
```

The window handles `fullscreenShortcut` and `controlsShortcut` locally. Both can be changed or cleared. With `overrideGreenButton` off, ordinary AppKit entry keeps system fullscreen. The configured fullscreen shortcut requests extension for this window until exit. Disable a shortcut by assigning `nil`.

Keyboard reveal leaves the pointer in place. In an integrated window the kit checks the AppKit fullscreen companion controller's method signatures before requesting the real toolbar and menu. If those methods are unavailable the menu still opens. The toolbar can then follow a physical push at the edge. Neither action changes the document frame.

## Choose a policy source

By default, a window follows the running LegacyFullscreen controller. Add the following integer to your app’s Info.plist after adopting and testing the window class. This key tells the controller to leave the entire app’s Space reservations to the integration. Every fullscreen window in that app needs to use the integrated class for extension.

```xml
<key>LegacyFullscreenIntegrationVersion</key>
<integer>1</integer>
```

To make an independent integration, set `window.localPolicy` to a `FullscreenPolicy` value before showing the window. Assigning `nil` resumes controller discovery. The controller and Preview are unsandboxed. A sandboxed host needs an authorized way to share settings or its own local policy. Cross-app settings have only been exercised with the included targets.

## Protect controls

Draw backgrounds or media to the full bounds of the content view. Pin controls to its safe area if you want **Protect controls** to reposition them. The kit preserves pre-existing top insets and restores them on exit. An app that deliberately ignores the safe area remains responsible for its own controls. The physical camera cutout cannot display content.

## Compatibility

Check `LegacyFullscreenWindow.hasNativeSupport` and `LegacyFullscreenWindow.supportsDisplay(_:)` before offering the feature. Observe `LegacyFullscreenWindow.stateDidChange` on your own window to inspect `fullscreenState`. It distinguishes system fullscreen, entry, extension, protected controls, an unavailable extension and a normal window.

The kit declares a private AppKit method and overrides it on the participating subclass. It checks the method's argument count and return type and resolves the required SkyLight functions at runtime. A matching signature does not guarantee unchanged behavior. Test each macOS release on hardware. This approach is unsuitable for an App Store build that requires public APIs.

The [Preview app](../Probe/ProbeApp.swift) shows an AppKit integration. The [controller](../Sources/App/LegacyFullscreenApp.swift) hosts a SwiftUI sidebar and a detached toolbar.
