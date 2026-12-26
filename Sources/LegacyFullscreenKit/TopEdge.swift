import AppKit
import FullscreenAppKit

/// Only the active fullscreen window participates. Pointer tracking stays local.
@MainActor
final class TopEdge {
    private weak var window: NSWindow?
    private let menu: SpaceMenu
    let space: UInt64
    private let display: CGDirectDisplayID
    private let bounds: CGRect
    private let cameraInset: CGFloat
    private let topDepth: CGFloat
    private let push: PushRecognizer
    private var originalOptions: NSApplication.PresentationOptions?
    private var heldOptions: NSApplication.PresentationOptions?
    private var originalMouseEvents = false
    private var monitor: Any?
    private var settling: Task<Void, Never>?
    private var forcingReveal = false
    private var keyboardReveal = false
    private var raisedControls = false
    private var reachedControls = false
    private var permitted = false
    private var active = false
    private var opaque = true
    private weak var hiddenToolbar: NSWindow?
    private var toolbarAlphaObservation: NSKeyValueObservation?
    private var toolbarAlpha: CGFloat = 1
    private var toolbarIgnoredMouse = false

    init?(window: NSWindow, menu: SpaceMenu, space: UInt64, menuHeight: CGFloat, delay: Int?) {
        guard let screen = window.screen, let id = screen.cgDirectDisplayID else { return nil }
        self.window = window
        self.menu = menu
        self.space = space
        display = id
        bounds = CGDisplayBounds(id)
        cameraInset = screen.safeAreaInsets.top
        let controls = window.standardWindowButton(.closeButton)?.window
        let titleHeight = controls?.parent == window ? controls?.frame.height ?? 0 : 0
        topDepth = max(menuHeight, cameraInset) + titleHeight
        push = PushRecognizer(delay: delay)
        push.reveal = { [weak self] in self?.allow($0) }
    }

    func matches(_ screen: NSScreen) -> Bool {
        display == screen.cgDirectDisplayID && bounds == CGDisplayBounds(display)
            && cameraInset == screen.safeAreaInsets.top
    }

    func updateDelay(_ delay: Int?) {
        push.updateDelay(delay)
    }

    func start() -> Bool {
        guard let window, !active, menu.setBackdrop(in: space, opaque: false) else { return false }
        active = true
        opaque = false
        hideToolbar()
        originalMouseEvents = window.acceptsMouseMovedEvents
        window.acceptsMouseMovedEvents = true
        NotificationCenter.default.addObserver(self, selector: #selector(menuTrackingEnded),
            name: NSMenu.didEndTrackingNotification, object: nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged,
            .rightMouseDragged, .otherMouseDragged, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.process(event) }
            return event
        }
        if let point = CGEvent(source: nil)?.location { evaluateZone(point) }
        return true
    }

    func stop() {
        guard active else { return }
        active = false
        retractControls()
        endOverride()
        NotificationCenter.default.removeObserver(self, name: NSMenu.didEndTrackingNotification, object: nil)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        window?.acceptsMouseMovedEvents = originalMouseEvents
        push.reset()
        settling?.cancel()
        settling = nil
        releaseMenu()
        showToolbar()
        setBackdrop(opaque: true)
    }

    private func process(_ event: NSEvent) {
        guard active, window?.isKeyWindow == true, let cg = event.cgEvent else { return }
        if event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown {
            push.reset()
            return
        }
        let location = cg.location
        evaluateZone(location)
        guard active, !permitted, originalOptions != nil else { return }
        guard TopEdgeRegion(location, on: bounds) == .edge, event.type == .mouseMoved else {
            push.reset()
            return
        }
        push.move(cg, withholding: false)
    }

    // Menu tracking consumes the movement back into the document. Escape
    // can then dismiss the dropdown without sending another mouse event.
    @objc private func menuTrackingEnded() {
        guard active, permitted else { return }
        if let point = CGEvent(source: nil)?.location { evaluateZone(point) }
        if permitted && !forcingReveal { awaitRetraction() }
    }

    private func evaluateZone(_ point: CGPoint) {
        if keyboardReveal, bounds.contains(point) {
            if point.y <= bounds.minY + topDepth { reachedControls = true }
            if !reachedControls { return }
        }
        guard point.y <= bounds.minY + topDepth, bounds.contains(point) else {
            guard permitted || originalOptions != nil else { return }
            push.reset()
            releaseMenu()
            if permitted {
                endOverride()
                awaitRetraction()
            }
            return
        }
        if permitted, !forcingReveal {
            // A fresh contact needs a fresh push, even if AppKit is still
            // animating the previous menu away.
            let returning = settling != nil && TopEdgeRegion(point, on: bounds) != .outside
            if returning || menu.revealAmount(in: space) == 0 { finishRetraction() }
        }
        if !permitted { holdMenu() }
    }

    private func holdMenu() {
        guard originalOptions == nil, window?.isKeyWindow == true, NSApp.isActive else { return }
        let options = NSApp.presentationOptions
        originalOptions = options
        // AppKit requires hideDock with hideMenuBar. Restore the exact original
        // options as soon as the pointer leaves the top strip.
        var hidden = options.subtracting([.autoHideToolbar, .autoHideMenuBar, .autoHideDock])
        hidden.formUnion([.fullScreen, .hideMenuBar, .hideDock])
        NSApp.presentationOptions = hidden
        heldOptions = NSApp.presentationOptions
    }

    private func releaseMenu() {
        guard let originalOptions else { return }
        self.originalOptions = nil
        if NSApp.presentationOptions == heldOptions { NSApp.presentationOptions = originalOptions }
        heldOptions = nil
    }

    private func allow(_ trigger: PushRecognizer.Trigger) {
        guard active, window?.isKeyWindow == true, NSApp.isActive,
              NSEvent.pressedMouseButtons == 0, TopEdgeRegion(trigger.location, on: bounds) == .edge else { return }
        reveal()
    }

    func revealFromKeyboard() {
        guard active, window?.isKeyWindow == true, NSApp.isActive, NSEvent.pressedMouseButtons == 0 else { return }
        if keyboardReveal {
            endOverride()
            awaitRetraction()
            return
        }
        if permitted && !forcingReveal && menu.revealAmount(in: space) <= 0 { finishRetraction() }
        reveal(fromKeyboard: true)
    }

    private func retractControls() {
        if raisedControls, let window { _ = LFSRevealWindowControls(window, false) }
        raisedControls = false
    }

    private func reveal(fromKeyboard: Bool = false) {
        guard !permitted else { return }
        push.reset()
        permitted = true
        reachedControls = false
        releaseMenu()
        showToolbar()
        setBackdrop(opaque: true)
        forcingReveal = menu.beginReveal(on: display, keyboard: fromKeyboard) { [weak self] in
            guard let self, self.active else { return }
            self.forcingReveal = false
            self.keyboardReveal = false
            self.awaitRetraction()
        }
        keyboardReveal = forcingReveal && fromKeyboard
        if keyboardReveal, let window { raisedControls = LFSRevealWindowControls(window, true) }
        if !forcingReveal { awaitRetraction() }
    }

    private func endOverride() {
        if forcingReveal { menu.endReveal(on: display) }
        forcingReveal = false
        keyboardReveal = false
    }

    private func awaitRetraction() {
        guard settling == nil else { return }
        settling = Task { [weak self] in
            // A held dropdown resumes this check when menu tracking ends.
            // There is no polling loop while a fullscreen window is idle.
            for _ in 0..<24 {
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                guard let self, self.active else { return }
                if self.menu.revealAmount(in: self.space) <= 0 {
                    self.finishRetraction()
                    return
                }
            }
            self?.settling = nil
        }
    }

    private func finishRetraction() {
        retractControls()
        settling?.cancel()
        settling = nil
        permitted = false
        hideToolbar()
        setBackdrop(opaque: false)
    }

    // A detached AppKit toolbar normally rests behind the black menu strip.
    // While that strip is transparent, hide the toolbar's own child window too.
    private func hideToolbar() {
        guard hiddenToolbar == nil, let window, window.toolbar?.isVisible == true,
              let toolbar = window.standardWindowButton(.closeButton)?.window,
              toolbar != window, toolbar.parent == window else { return }
        hiddenToolbar = toolbar
        toolbarAlpha = toolbar.alphaValue
        toolbarIgnoredMouse = toolbar.ignoresMouseEvents
        toolbar.ignoresMouseEvents = true
        toolbarAlphaObservation = toolbar.observe(\.alphaValue, options: [.new]) { [weak self] _, change in
            guard let value = change.newValue, value != 0 else { return }
            Task { @MainActor [weak self] in self?.keepToolbarHidden() }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(keepToolbarHidden),
            name: NSWindow.didMoveNotification, object: toolbar)
        toolbar.alphaValue = 0
        Task { @MainActor [weak self] in self?.keepToolbarHidden() }
    }

    @objc private func keepToolbarHidden() {
        guard active, !permitted, let hiddenToolbar, hiddenToolbar.alphaValue != 0 else { return }
        hiddenToolbar.alphaValue = 0
    }

    private func showToolbar() {
        toolbarAlphaObservation?.invalidate()
        toolbarAlphaObservation = nil
        guard let toolbar = hiddenToolbar else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didMoveNotification, object: toolbar)
        toolbar.alphaValue = toolbarAlpha
        toolbar.ignoresMouseEvents = toolbarIgnoredMouse
        hiddenToolbar = nil
    }

    private func setBackdrop(opaque value: Bool) {
        guard opaque != value else { return }
        if menu.setBackdrop(in: space, opaque: value) { opaque = value }
    }
}
