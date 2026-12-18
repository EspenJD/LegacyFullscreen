import AppKit

/// Only the active fullscreen window participates. All pointer events remain local and unmodified.
@MainActor
final class TopEdge {
    private weak var window: NSWindow?
    private let menu: SpaceMenu
    let space: UInt64
    private let display: CGDirectDisplayID
    private let bounds: CGRect
    private let cameraInset: CGFloat
    private let topDepth: CGFloat
    private var gesture: DockPush
    private var originalOptions: NSApplication.PresentationOptions?
    private var heldOptions: NSApplication.PresentationOptions?
    private var originalMouseEvents = false
    private var monitor: Any?
    private var deadline: DispatchSourceTimer?
    private var settling: Task<Void, Never>?
    private var forcingReveal = false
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
        gesture = DockPush(tuning: .system(overrideMilliseconds: delay))
    }

    func matches(_ screen: NSScreen) -> Bool {
        display == screen.cgDirectDisplayID && bounds == CGDisplayBounds(display)
            && cameraInset == screen.safeAreaInsets.top
    }

    func updateDelay(_ delay: Int?) {
        let tuning = DockPush.Tuning.system(overrideMilliseconds: delay)
        guard gesture.tuning != tuning else { return }
        reset()
        gesture = DockPush(tuning: tuning)
    }

    func start() -> Bool {
        guard let window, !active, menu.setBackdrop(in: space, opaque: false) else { return false }
        active = true
        opaque = false
        hideToolbar()
        originalMouseEvents = window.acceptsMouseMovedEvents
        window.acceptsMouseMovedEvents = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]) { [weak self] event in
            MainActor.assumeIsolated { self?.process(event) }
            return event
        }
        if let point = CGEvent(source: nil)?.location { evaluateZone(point) }
        return true
    }

    func stop() {
        guard active else { return }
        active = false
        endOverride()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        window?.acceptsMouseMovedEvents = originalMouseEvents
        reset()
        settling?.cancel()
        settling = nil
        releaseMenu()
        showToolbar()
        setBackdrop(opaque: true)
    }

    private func process(_ event: NSEvent) {
        guard active, window?.isKeyWindow == true, let cg = event.cgEvent else { return }
        let location = cg.location
        evaluateZone(location)
        guard active, !permitted, originalOptions != nil else { return }
        guard location.y - bounds.minY < 1, event.type == .mouseMoved else {
            reset()
            return
        }
        let action = gesture.move(at: Double(cg.timestamp) / 1_000_000_000,
                                  dx: cg.getIntegerValueField(.mouseEventDeltaX),
                                  dy: cg.getIntegerValueField(.mouseEventDeltaY))
        switch action {
        case .reveal: allow()
        case .hold: break
        case let .arm(delay): arm(after: delay)
        }
    }

    private func arm(after seconds: Double) {
        // The Dock reschedules one timer from dispatch time on each restart.
        // Its gap checks use event timestamps, independently of that timer.
        let time = DispatchTime.now() + .nanoseconds(Int(seconds * 1_000_000_000))
        if let deadline {
            deadline.schedule(deadline: time, leeway: .nanoseconds(0))
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                let now = Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
                guard let self, self.gesture.timerFired(at: now) == .reveal else { return }
                self.allow()
            }
        }
        timer.schedule(deadline: time, leeway: .nanoseconds(0))
        deadline = timer
        timer.activate()
    }

    private func evaluateZone(_ point: CGPoint) {
        guard point.y <= bounds.minY + topDepth, bounds.contains(point) else {
            guard permitted || originalOptions != nil else { return }
            reset()
            releaseMenu()
            if permitted {
                endOverride()
                awaitRetraction()
            }
            return
        }
        if permitted, !forcingReveal {
            if menu.revealAmount(in: space) == 0 { finishRetraction() }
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

    private func reset() {
        deadline?.cancel()
        deadline = nil
        gesture.exit()
    }

    private func allow() {
        guard active, window?.isKeyWindow == true, NSApp.isActive,
              let point = CGEvent(source: nil)?.location, bounds.contains(point),
              point.y - bounds.minY < 1 else { return }
        reset()
        permitted = true
        releaseMenu()
        showToolbar()
        setBackdrop(opaque: true)
        forcingReveal = menu.beginReveal(on: display)
    }

    private func endOverride() {
        if forcingReveal { menu.endReveal(on: display) }
        forcingReveal = false
    }

    private func awaitRetraction() {
        guard settling == nil else { return }
        settling = Task { [weak self] in
            // If a menu is held open, stop sampling and resume on the next event.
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
