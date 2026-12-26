import AppKit
import OSLog
import FullscreenAppKit

/// An application opts in by using this class for its own main window.
/// The green button, window delegate, Space and backing surface remain AppKit's.
@MainActor
open class LegacyFullscreenWindow: NSWindow {
    public enum State: String, Sendable {
        case windowed, system, entering, extended, protected, unavailable
    }

    public static let stateDidChange = Notification.Name("LegacyFullscreenWindow.stateDidChange")
    public private(set) var fullscreenState: State = .windowed {
        didSet {
            if oldValue != fullscreenState {
                NotificationCenter.default.post(name: Self.stateDidChange, object: self)
            }
        }
    }
    public static let hasNativeSupport = LFSHasTileFrameAPI() && SpaceMenu.shared != nil
    public static func supportsDisplay(_ screen: NSScreen) -> Bool {
        DisplayLayout(screen)?.eligible == true
    }

    /// Leave nil to follow the LegacyFullscreen controller. An embedding application
    /// may supply its own explicit policy without launching a separate controller.
    public var localPolicy: FullscreenPolicy? {
        didSet { refreshPolicy() }
    }

    open override var contentView: NSView? {
        didSet {
            if entered, oldValue !== contentView { reconcile() }
        }
    }

    private var policy = FullscreenPolicy()
    private var mode: FullscreenPolicy.Mode = .exclude
    private var controller: NSRunningApplication?
    private var terminationObservation: NSKeyValueObservation?
    private var session: TopEdge?
    private var madeTitlebarTransparent = false
    private var originalAnimation: AnimationBehavior?
    private var priorFrame: NSRect?
    private var priorScreen: NSRect?
    private enum DirectTransition { case entry, exit }
    private var directTransition: DirectTransition?
    private var previousInset: CGFloat?
    private weak var insetOwner: NSView?
    private var entered = false
    private var requested = false
    private var leaving = false
    private var appID: String { Bundle.main.bundleIdentifier ?? "" }
    private let logger = Logger(subsystem: FullscreenPolicy.controllerID, category: "NativeWindow")

    var extendsCurrentDisplay: Bool {
        guard mode != .exclude, Self.hasNativeSupport, let screen else { return false }
        return Self.supportsDisplay(screen)
    }

    /// Applications with a custom AppKit transition can read this in their delegate.
    public var usesSystemWindowAnimation: Bool {
        !extendsCurrentDisplay || policy.animateEntry
    }

    public override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask,
                         backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        prepare()
    }

    private func prepare() {
        SpaceMenu.shared?.recoverInterruptedReveal()
        let center = NotificationCenter.default
        for (name, selector) in [
            (NSWindow.willEnterFullScreenNotification, #selector(willEnter)),
            (NSWindow.didEnterFullScreenNotification, #selector(didEnter)),
            (NSWindow.willExitFullScreenNotification, #selector(willExit)),
            (NSWindow.didExitFullScreenNotification, #selector(didExit)),
            (NSWindow.didBecomeKeyNotification, #selector(activate)),
            (NSWindow.didResignKeyNotification, #selector(deactivate)),
            (NSWindow.didChangeScreenNotification, #selector(reconcile)),
            (NSWindow.didResizeNotification, #selector(reconcile)),
            (NSWindow.willCloseNotification, #selector(closing))
        ] {
            center.addObserver(self, selector: selector, name: name, object: self)
        }
        center.addObserver(self, selector: #selector(deactivate), name: NSApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(activate), name: NSApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(reconcile), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        center.addObserver(self, selector: #selector(closing), name: NSApplication.willTerminateNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(refreshPolicy),
            name: FullscreenPolicy.updated, object: nil, suspensionBehavior: .deliverImmediately)
        refreshPolicy()
    }

    // Accessory apps can terminate without a workspace launch/quit notification.
    // Watch the actual controller instance. Each new instance announces its startup.
    private func currentController() -> NSRunningApplication? {
        if let controller, !controller.isTerminated { return controller }
        terminationObservation?.invalidate()
        terminationObservation = nil
        controller = NSRunningApplication.runningApplications(withBundleIdentifier: FullscreenPolicy.controllerID)
            .first { !$0.isTerminated }
        terminationObservation = controller?.observe(\.isTerminated, options: [.new]) { [weak self] _, change in
            guard change.newValue == true else { return }
            Task { @MainActor [weak self] in self?.refreshPolicy() }
        }
        return controller
    }

    private func readPolicy() -> FullscreenPolicy? {
        if let localPolicy { return localPolicy }
        let defaults: UserDefaults
        if appID == FullscreenPolicy.controllerID {
            defaults = .standard
        } else {
            guard !appID.isEmpty, currentController() != nil,
                  let shared = UserDefaults(suiteName: FullscreenPolicy.controllerID) else { return nil }
            defaults = shared
        }
        do { return try FullscreenPolicy.load(from: defaults) }
        catch {
            logger.error("Invalid fullscreen preferences: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    @objc private func refreshPolicy() {
        let available = readPolicy()
        var next = available ?? FullscreenPolicy()
        if available == nil { next.enabled = false }
        // A pause doesn't end a shortcut-only fullscreen session. The window's
        // identity becomes available after init, even if policy hasn't changed.
        if available != nil, !next.rememberFullscreen || (next.overrides[appID] ?? next.defaultMode) == .exclude,
           let restorationKey, UserDefaults.standard.bool(forKey: restorationKey) {
            UserDefaults.standard.removeObject(forKey: restorationKey)
        }
        let nextMode = next.mode(for: appID, requested: requested)
        if next == policy && mode == nextMode { return }
        let previousMode = mode
        let delayChanged = policy.delayMilliseconds != next.delayMilliseconds
        let memoryChanged = policy.rememberFullscreen != next.rememberFullscreen
        policy = next
        mode = nextMode
        guard entered, !leaving else { return }
        if delayChanged { session?.updateDelay(policy.delayMilliseconds) }
        guard previousMode != mode || memoryChanged else { return }
        if previousMode != mode {
            removeInset()
            if mode == .exclude {
                deactivate()
                if let screen, frame == screen.frame, Self.hasNativeSupport,
                   SpaceMenu.shared?.soleFullscreenSpace(of: self) != nil {
                    let systemFrame = super.visibleFullscreenTileFrame()
                    if DisplayLayout(screen)?.extendedFrame(for: systemFrame) == frame {
                        super.setFrame(systemFrame, display: true)
                    }
                }
            } else if previousMode == .exclude, Self.hasNativeSupport, let screen, let layout = DisplayLayout(screen),
                      layout.extendedFrame(for: frame) != nil, let menu = SpaceMenu.shared,
                      menu.soleFullscreenSpace(of: self) != nil {
                setFrame(layout.bounds, display: true)
            }
        }
        reconcile()
    }

    open override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard policy.mode(for: appID) != .exclude, isKeyWindow,
              let screen, DisplayLayout(screen)?.eligible == true else {
            return super.performKeyEquivalent(with: event)
        }
        if policy.fullscreenShortcut?.matches(event) == true {
            if !event.isARepeat { toggleRequestedFullscreen() }
            return true
        }
        if let session, policy.controlsShortcut?.matches(event) == true {
            if !event.isARepeat { session.revealFromKeyboard() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func toggleRequestedFullscreen() {
        if !styleMask.contains(.fullScreen) {
            requested = true
            refreshPolicy()
        }
        toggleFullScreen(nil)
    }

    @objc private func willEnter() {
        refreshPolicy()
        leaving = false
        priorFrame = frame
        priorScreen = screen?.frame
        fullscreenState = .entering
        if extendsCurrentDisplay, toolbar?.isVisible == true, !titlebarAppearsTransparent {
            madeTitlebarTransparent = true
            titlebarAppearsTransparent = true
        }
        if !usesSystemWindowAnimation {
            originalAnimation = animationBehavior
            animationBehavior = .none
        }
    }

    /// This method is dispatched on this subclass alone. AppKit asks for the tile
    /// during entry, for later frame changes and during a live Split View resize.
    open override func visibleFullscreenTileFrame() -> NSRect {
        let proposal = super.visibleFullscreenTileFrame()
        guard !leaving, mode != .exclude, Self.hasNativeSupport,
              let screen, let layout = DisplayLayout(screen),
              let full = layout.extendedFrame(for: proposal) else { return proposal }
        return full
    }

    @objc private func didEnter() {
        directTransition = nil
        entered = true
        reconcile()
    }

    @objc private func reconcile() {
        guard entered, !leaving else { return }
        guard mode != .exclude, let screen, DisplayLayout(screen)?.eligible == true else {
            deactivate()
            removeInset()
            fullscreenState = .system
            return
        }
        guard Self.hasNativeSupport, frame.equalTo(screen.frame), let menu = SpaceMenu.shared,
              let space = menu.soleFullscreenSpace(of: self) else {
            deactivate()
            removeInset()
            fullscreenState = frame.width < screen.frame.width ? .system : .unavailable
            return
        }
        if let session, session.space != space || !session.matches(screen) {
            deactivate()
            removeInset()
        }
        if insetOwner !== contentView { removeInset() }
        if mode == .protect, let view = contentView, previousInset == nil {
            let delta = max(0, screen.safeAreaInsets.top - view.safeAreaInsets.top)
            previousInset = view.additionalSafeAreaInsets.top
            insetOwner = view
            view.additionalSafeAreaInsets.top += delta
        }
        if session == nil { beginSession(menu: menu, space: space) }
        if session != nil { fullscreenState = mode == .protect ? .protected : .extended }
        // A fullscreen window can be on another Space without owning the menu.
        if policy.rememberFullscreen, let restorationKey, !UserDefaults.standard.bool(forKey: restorationKey) {
            UserDefaults.standard.set(true, forKey: restorationKey)
        }
    }

    @objc private func activate() {
        guard entered, !leaving, session == nil else { return }
        reconcile()
    }

    private func beginSession(menu: SpaceMenu, space: UInt64) {
        guard isKeyWindow, NSApp.isActive else { return }
        let height = frame.maxY - super.visibleFullscreenTileFrame().maxY
        guard let edge = TopEdge(window: self, menu: menu, space: space,
                                 menuHeight: height, delay: policy.delayMilliseconds),
              edge.start() else { fullscreenState = .unavailable; return }
        session = edge
    }

    @objc private func deactivate() {
        session?.stop()
        session = nil
    }

    private func removeInset() {
        if let previousInset, let insetOwner { insetOwner.additionalSafeAreaInsets.top = previousInset }
        previousInset = nil
        insetOwner = nil
    }

    @objc private func closing() {
        deactivate()
        removeInset()
        entered = false
        directTransition = nil
        if let originalAnimation { animationBehavior = originalAnimation }
        originalAnimation = nil
        if madeTitlebarTransparent { titlebarAppearsTransparent = false }
        madeTitlebarTransparent = false
    }

    @objc private func willExit() {
        leaving = true
        deactivate()
        removeInset()
    }

    @objc private func didExit() {
        closing()
        leaving = false
        requested = false
        refreshPolicy()
        fullscreenState = .windowed
        priorFrame = nil
        priorScreen = nil
        if let restorationKey { UserDefaults.standard.removeObject(forKey: restorationKey) }
    }

    func enterWithoutWindowAnimation(on screen: NSScreen) {
        if priorFrame == nil { priorFrame = frame }
        if priorScreen == nil { priorScreen = screen.frame }
        directTransition = .entry
        styleMask.insert(.fullScreen)
        setFrame(screen.frame, display: true)
    }

    func exitWithoutWindowAnimation() {
        directTransition = .exit
        let target = screen
        styleMask.remove(.fullScreen)
        guard var destination = priorFrame else { return }
        if let target, let priorScreen {
            destination = DisplayLayout.restoredFrame(destination, from: priorScreen, to: target.frame,
                                                      visible: target.visibleFrame)
        }
        setFrame(destination, display: true, animate: false)
    }

    /// Forward both NSWindowDelegate failure callbacks here when using a
    /// delegate other than LegacyFullscreenDelegate.
    public func transitionFailed(entering: Bool) {
        if entering {
            if directTransition == .entry { exitWithoutWindowAnimation() }
            didExit()
        } else {
            leaving = false
            if directTransition == .exit, let screen { enterWithoutWindowAnimation(on: screen) }
            didEnter()
        }
    }

    private static func restorationKey(for identifier: NSUserInterfaceItemIdentifier) -> String {
        return "LegacyFullscreen.restore." + identifier.rawValue
    }

    private var restorationKey: String? {
        identifier.map(Self.restorationKey(for:))
    }

    /// For applications that normally launch without creating a window.
    public static func wasFullscreen(_ identifier: NSUserInterfaceItemIdentifier) -> Bool {
        UserDefaults.standard.bool(forKey: restorationKey(for: identifier))
    }

    /// Call after showing a stable, identified window when its application launches.
    public func restoreFullscreenIfNeeded() {
        refreshPolicy()
        guard let restorationKey, policy.rememberFullscreen, policy.mode(for: appID) != .exclude,
              UserDefaults.standard.bool(forKey: restorationKey), !styleMask.contains(.fullScreen),
              let screen, DisplayLayout(screen)?.eligible == true, isVisible else { return }
        toggleRequestedFullscreen()
    }
}
