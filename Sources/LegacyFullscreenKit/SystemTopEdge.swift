import AppKit
import ApplicationServices
import OSLog

/// WindowServer uses top-left coordinates. The menu agent detects motion
/// within five points, including fractional positions beyond its 4 pt report.
enum TopEdgeRegion {
    case outside, hover, edge

    init(_ point: CGPoint, on panel: CGRect) {
        let depth = point.y - panel.minY
        guard panel.contains(point), depth < 5 else { self = .outside; return }
        self = depth < 1 ? .edge : .hover
    }
}

/// Input is rearmed as soon as the pointer leaves the controls. The native
/// hide animation can still be running when a second push starts.
enum TopEdgeReveal {
    case hidden, native, pointer, keyboard, retracting, tracking

    var acceptsPush: Bool { self == .hidden || self == .retracting }
    var ownsOverride: Bool { self == .pointer || self == .keyboard }

    /// A positive sample can be the tail of the *last* reveal. On re-entry
    /// require an actual reversal before adopting a native opening.
    func openedNatively(previous: Double, current: Double) -> Bool {
        switch self {
        case .hidden: current > 0
        case .retracting: current > previous
        case .native, .pointer, .keyboard, .tracking: false
        }
    }
}

/// A dropdown can keep the menu fully visible after we release the override.
/// Allow the usual hide to start before treating a stationary bar as tracking.
struct MenuObservation {
    enum Action { case wait, adopt, tracking, finished }
    private var previous = 1.0
    private var fullSince: ContinuousClock.Instant?

    mutating func sample(_ amount: Double, during phase: TopEdgeReveal, at now: ContinuousClock.Instant) -> Action {
        defer { previous = amount }
        if amount <= 0, phase != .hidden { return .finished }
        if phase.openedNatively(previous: previous, current: amount) { return .adopt }
        if phase == .retracting, amount >= 0.999 {
            if let fullSince {
                if now - fullSince >= .milliseconds(160) { return .tracking }
            } else { fullSince = now }
        } else { fullSince = nil }
        return .wait
    }
}

/// MenuBarAgent can process a delivered move several frames later and read
/// the *current* position. Keep the latest edge position for that interval.
/// This also gives macOS time to register a departure from the controls.
/// The push timer always uses the original input.
struct TopEdgeCursor {
    private(set) var position: CGPoint?
    private var lastPassed: DispatchTime?

    mutating func passed(at now: DispatchTime) {
        position = nil
        lastPassed = now
    }

    mutating func hold(_ point: CGPoint, at now: DispatchTime) -> Duration? {
        guard position != point else { return nil }
        position = point
        guard let lastPassed else { return .zero }
        let earliest = lastPassed + .milliseconds(40)
        guard earliest > now else { return .zero }
        return .nanoseconds(earliest.uptimeNanoseconds - now.uptimeNanoseconds)
    }
}

/// Mouse motion for the one foreground, extended Space. Dragging can cancel a
/// push or finish a reveal. No drag is intercepted or used to start a push.
@MainActor
final class SystemTopEdge {
    let lease: SpaceLease
    var space: UInt64 { lease.space }
    let panel: NativeSpaces.Panel
    private let native: NativeSpaces
    private var menu: SpaceMenu { native.menu }
    private let push: PushRecognizer
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private let cursorSource = CGEventSource(stateID: .combinedSessionState)
    private var cursor = TopEdgeCursor()
    private var cursorTask: Task<Void, Never>?
    private var monitor: Any?
    private var menuObserver: Task<Void, Never>?
    private var observeUntil = ContinuousClock.now
    private var placement: Task<Void, Never>?
    private var movingAlongEdge = false
    private let toolbar: ToolbarPlacement
    private var lights: TrafficLights { toolbar.lights }
    var controlsResult: ((String) -> Void)?
    var needsRecovery: (() -> Void)?
    var filterLost: (() -> Void)?
    private var reveal = TopEdgeReveal.hidden
    private var reachedControls = false
    private var controlsHeight: CGFloat = 0
    private var running = false
    private var inTrigger = false
    private let trace = CommandLine.arguments.contains("--trace-fullscreen")

    var filtersMotion: Bool { tap != nil }
    var tracksMotion: Bool { tap != nil || monitor != nil }

    init(lease: SpaceLease, panel: NativeSpaces.Panel, native: NativeSpaces, delay: Int?, toolbar: ToolbarPlacement) {
        self.lease = lease
        self.panel = panel
        self.native = native
        self.toolbar = toolbar
        push = PushRecognizer(delay: delay)
        push.reveal = { [weak self] in self?.allowPush($0) }
    }

    func start() -> Bool {
        guard !running else { return false }
        running = true
        if AXIsProcessTrusted(), CGPreflightPostEventAccess() { installTap() }
        if tap == nil { installHoverMonitor() }
        if trace { print("EDGE \(space) accessibility=\(AXIsProcessTrusted()) tap=\(tap != nil) monitor=\(monitor != nil)") }
        guard tracksMotion else {
            running = false
            return false
        }
        cursor.passed(at: .now())
        if menu.revealAmount(in: space) > 0 {
            allow(force: false)
            guard reveal == .native else { stop(); return false }
            observeRetraction()
        } else {
            guard menu.setBackdrop(in: space, opaque: false) else { stop(); return false }
            // A Space switch can move a stationary pointer into the hot region.
            observeNativeReveal()
        }
        return true
    }

    func updateDelay(_ delay: Int?) { push.updateDelay(delay) }

    func stop(restoringLayout: Bool = false) {
        running = false
        cancelCursor()
        push.reset()
        menuObserver?.cancel()
        menuObserver = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        removeTap()
        placement?.cancel()
        if !restoringLayout { toolbar.restoreAfterReveal() }
        if reveal != .hidden { finishRetraction(restoringLayout: restoringLayout) }
    }

    private func installHoverMonitor() {
        // Without a working tap the native menu can still open on a move or a drag.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged,
            .rightMouseDragged, .otherMouseDragged]) { [weak self] event in
            MainActor.assumeIsolated {
                if let cg = event.cgEvent { _ = self?.motion(cg, at: cg.location) }
            }
        }
    }

    private func removeTap() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
    }

    private func installTap() {
        guard cursorSource != nil else { return }
        let callback: CGEventTapCallBack = { _, type, event, ref in
            guard let ref else { return Unmanaged.passUnretained(event) }
            let consume = MainActor.assumeIsolated {
                let owner = Unmanaged<SystemTopEdge>.fromOpaque(ref).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    owner.push.reset()
                    owner.cancelCursor()
                    owner.inTrigger = false
                    if owner.reveal.ownsOverride {
                        owner.releaseOverride()
                        owner.observeRetraction()
                    }
                    owner.observeNativeReveal()
                    if owner.running, let tap = owner.tap {
                        if type == .tapDisabledByTimeout, AXIsProcessTrusted(), CGPreflightPostEventAccess() {
                            CGEvent.tapEnable(tap: tap, enable: true)
                        }
                        if !CGEvent.tapIsEnabled(tap: tap) {
                            owner.removeTap()
                            owner.installHoverMonitor()
                            owner.filterLost?()
                            if owner.monitor == nil { owner.needsRecovery?() }
                        }
                    }
                    return false
                }
                return owner.filter(event)
            }
            return consume ? nil : Unmanaged.passUnretained(event)
        }
        let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                                    .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                           options: .defaultTap, eventsOfInterest: mask,
                                           callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return }
        self.tap = port
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        if !CGEvent.tapIsEnabled(tap: port) { removeTap() }
    }

    private func cancelCursor() {
        cursorTask?.cancel()
        cursorTask = nil
        cursor = TopEdgeCursor()
    }

    private func filter(_ event: CGEvent) -> Bool {
        let point = event.location
        if push.cancelForButtonDown(event.type) {
            // A complete press and release can fall between movement and timer
            // expiry. Cancel the pre-click movement and always pass the click.
            inTrigger = false
            cancelCursor()
            cursor.passed(at: .now())
            return false
        }
        guard motion(event, at: point) else {
            cursorTask?.cancel()
            cursorTask = nil
            cursor.passed(at: .now())
            return false
        }
        guard let delay = cursor.hold(point, at: .now()), cursorTask == nil else { return true }
        if delay == .zero { return displayPointer(at: point) }
        cursorTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.cursorTask = nil
            guard let point = self.cursor.position, self.inTrigger,
                  NSEvent.pressedMouseButtons == 0, self.isCurrent else {
                self.cancelCursor()
                self.push.reset()
                return
            }
            _ = self.displayPointer(at: point)
        }
        return true
    }

    // Withholding a relative move at the session tap also holds the cursor.
    // Display that exact point without sending a hover. Disable suppression
    // for this one update so the next physical movement is never stalled.
    private func displayPointer(at point: CGPoint) -> Bool {
        guard let cursorSource else { return false }
        let previous = cursorSource.localEventsSuppressionInterval
        cursorSource.localEventsSuppressionInterval = 0
        let result = CGWarpMouseCursorPosition(point)
        cursorSource.localEventsSuppressionInterval = previous
        guard result == .success else {
            Logger(subsystem: FullscreenPolicy.controllerID, category: "TopEdge")
                .error("Could not display a held pointer move (\(result.rawValue)).")
            cancelCursor()
            push.reset()
            observeNativeReveal()
            return false
        }
        return true
    }

    private func motion(_ event: CGEvent, at point: CGPoint) -> Bool {
        guard running else { return false }
        let region = TopEdgeRegion(point, on: panel.bounds)
        let trigger = region != .outside
        if reveal == .native || reveal == .tracking, trigger, !inTrigger, menu.revealAmount(in: space) == 0 {
            finishRetraction()
        }
        // The system can reveal during a Space transition or a native gesture
        // even with a working tap. Track that animation independently of the
        // push. A drag still passes through without starting a push.
        if !reveal.acceptsPush {
            let depth = point.y - panel.bounds.minY
            let inside = panel.bounds.contains(point)
            let inControls = inside && depth <= panel.menuHeight + max(controlsHeight, panel.menuHeight)
            if trigger, placement != nil, event.getIntegerValueField(.mouseEventDeltaX) != 0 {
                movingAlongEdge = true
            }
            defer { inTrigger = trigger }
            if reveal == .native && filtersMotion {
                if region == .edge && event.type == .mouseMoved { push.move(event, withholding: false) }
                else { push.reset() }
            }
            if reveal == .keyboard {
                if trigger && !inTrigger {
                    // The app may now animate a previously transparent toolbar.
                    placeControls(fromKeyboard: false)
                }
                if inControls { reachedControls = true }
                if inside && !reachedControls { return false }
            }
            if !inControls && reveal != .tracking {
                releaseOverride()
                observeRetraction()
            }
            return false
        }
        if !trigger || event.type != .mouseMoved {
            if trigger { observeNativeReveal() }
            if inTrigger {
                push.reset()
                inTrigger = false
            }
            return false
        }
        guard filtersMotion else { observeNativeReveal(); return false }
        // Check the complete Space once on contact, and again before deferred
        // delivery. Don't copy the entire Space tree for routine movement.
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == lease.pid,
              inTrigger || isCurrent else {
            inTrigger = false
            push.reset()
            return false
        }
        inTrigger = true
        if region == .edge { push.move(event, withholding: true) } else { push.reset() }
        if reveal.acceptsPush { observeNativeReveal() }
        return reveal.acceptsPush
    }

    private var isCurrent: Bool {
        running && NSWorkspace.shared.frontmostApplication?.processIdentifier == lease.pid &&
            native.homes()?.contains(where: { $0.current && $0.matches(lease) && panel.contains($0) }) == true &&
            menu.tileIDs(in: space) == [lease.tile] && native.isExtended(lease)
    }

    func revealFromKeyboard() {
        guard isCurrent, NSEvent.pressedMouseButtons == 0 else { return }
        if reveal == .keyboard {
            releaseOverride()
            observeRetraction()
            return
        }
        allow(force: true, fromKeyboard: true)
    }

    private func allowPush(_ trigger: PushRecognizer.Trigger) {
        // Relative movement arrives at y = 0 while a separate cursor query
        // can still report the last delivered position, several points away.
        // Any motion off the edge cancels the recognizer before expiry.
        let alreadyVisible = reveal == .native
        guard inTrigger, reveal.acceptsPush || alreadyVisible, TopEdgeRegion(trigger.location, on: panel.bounds) == .edge,
              NSEvent.pressedMouseButtons == 0, isCurrent else { return }
        allow(force: true)
        // A zero-delay push passes through the current callback. For a timed
        // push AppKit needs just the final real move, unmodified, once.
        if case .delayed(let last) = trigger, !alreadyVisible, !reveal.acceptsPush {
            last.post(tap: .cgSessionEventTap)
        }
    }

    private func observeNativeReveal() {
        guard running, reveal.acceptsPush else { return }
        // Re-entering after the fast sampling window should not have to wait
        // for a slow dropdown check. There is only one reader of menu progress.
        if .now >= observeUntil {
            menuObserver?.cancel()
            menuObserver = nil
        }
        observeUntil = .now + .milliseconds(500)
        observeRetraction()
    }

    private func observeRetraction() {
        guard running, menuObserver == nil else { return }
        menuObserver = Task { [weak self] in
            defer { if !Task.isCancelled { self?.menuObserver = nil } }
            var observation = MenuObservation()
            var fastChecks = 24
            while let self, self.running, !Task.isCancelled, !self.reveal.ownsOverride {
                let now = ContinuousClock.now
                let amount = self.menu.revealAmount(in: self.space)
                switch observation.sample(amount, during: self.reveal, at: now) {
                case .finished:
                    self.finishRetraction()
                    return
                case .tracking:
                    self.reveal = .tracking
                    self.flushHeldMovement()
                    self.push.reset()
                case .adopt:
                    guard self.isCurrent else { return }
                    self.allow(force: false)
                case .wait: break
                }
                let nearEdge = self.reveal.acceptsPush && now < self.observeUntil
                if !nearEdge && self.reveal == .hidden { return }
                // An external dropdown can close with Escape long after the
                // animation. There may be no subsequent pointer movement.
                let delay = nearEdge ? 16 : (fastChecks > 0 ? 40 : 160)
                if !nearEdge && fastChecks > 0 { fastChecks -= 1 }
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            }
        }
    }

    private func flushHeldMovement() {
        if cursorTask != nil, let point = cursor.position, inTrigger, NSEvent.pressedMouseButtons == 0, isCurrent {
            _ = displayPointer(at: point)
        }
        cancelCursor()
    }

    private func allow(force: Bool, fromKeyboard: Bool = false) {
        guard reveal.acceptsPush || (force && reveal == .native),
              menu.setBackdrop(in: space, opaque: true) else { return }
        // A custom short delay can win the race with the preceding hide.
        // A native or keyboard reveal can overtake the 40 ms cursor hold.
        // Only an actual, outstanding physical move should update the cursor.
        if !force || fromKeyboard { flushHeldMovement() } else { cancelCursor() }
        if force {
            menuObserver?.cancel()
            menuObserver = nil
            push.reset()
            inTrigger = false
        }
        reveal = .native
        reachedControls = false
        if force {
            let started = menu.beginReveal(on: panel.id, keyboard: fromKeyboard) { [weak self] in
                guard let self, self.running else { return }
                self.reveal = .native
                self.observeRetraction()
            }
            if started { reveal = fromKeyboard ? .keyboard : .pointer }
            else { observeRetraction() }
        }
        placeControls(fromKeyboard: fromKeyboard)
        if trace { print("SHOW \(space) forced=\(reveal.ownsOverride)") }
    }

    private func placeControls(fromKeyboard: Bool) {
        guard WindowControl.granted, native.slide?.lease != lease else { return }
        toolbar.cancelRestore()
        placement?.cancel()
        movingAlongEdge = false
        placement = Task { [weak self] in
            defer { if !Task.isCancelled { self?.placement = nil } }
            // Wait until AppKit is done positioning the child. A keyboard
            // reveal may start the toolbar a little later than the menu.
            var moves = 0
            var misses = 0
            var sentLocation = false
            var animatingChild: CGWindowID?
            for attempt in 0..<22 {
                do {
                    // AppKit can defer its toolbar until lateral movement stops.
                    // Save the last few checks for that animation. Don't keep
                    // asking the other app for its controls during a long slide.
                    while attempt >= 12, self?.movingAlongEdge == true {
                        self?.movingAlongEdge = false
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    try await Task.sleep(for: .milliseconds(moves == 0 ? 32 : 64))
                } catch { return }
                guard let self, self.running, !self.reveal.acceptsPush else { return }
                guard self.menu.revealAmount(in: self.space) >= 0.999 else { continue }
                // Avoid re-walking the same hidden toolbar on every animation
                // frame. Periodically discover again in case AppKit replaced it.
                if let child = animatingChild, !attempt.isMultiple(of: 4),
                   let geometry = WindowControl.geometry(of: child, owner: self.lease.pid),
                   geometry.alpha < 1 { continue }
                animatingChild = nil
                guard self.isCurrent else { return }
                let result = await self.lights.place(self.lease, on: self.panel.bounds,
                    menuHeight: self.panel.menuHeight, fromKeyboard: fromKeyboard)
                guard !Task.isCancelled, self.running, !self.reveal.acceptsPush else { return }
                if self.trace { print("CONTROLS \(self.space) \(result)") }
                switch result {
                case .placed(let height):
                    self.controlsHeight = height
                    self.controlsResult?("Title bar")
                    return
                case .embedded(let buttons, let height):
                    self.controlsHeight = height
                    await self.placeEmbedded(buttons)
                    return
                case .covered(let height):
                    self.controlsHeight = height
                    if !fromKeyboard, !sentLocation, self.deliverEdgeLocation() {
                        sentLocation = true
                        // Let the app animate its toolbar into its AX hierarchy.
                        do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                        continue
                    }
                    misses += 1
                    if misses < 3 { continue }
                    self.controlsResult?("Menu only")
                    return
                case .moved:
                    moves += 1
                    if moves == 3 {
                        self.controlsResult?("Controls did not settle")
                        return
                    }
                case .animating(let child):
                    animatingChild = child
                    continue
                case .accessDenied:
                    self.controlsResult?("Access denied")
                    return
                case .unavailable:
                    // During a transition AX can briefly have no focused
                    // window or no native toolbar. Never spin on a denial.
                    misses += 1
                    if misses < 3 { continue }
                    self.controlsResult?(fromKeyboard ? "Menu only" : "Controls unavailable")
                    return
                }
            }
            self?.controlsResult?("Controls did not settle")
        }
    }

    /// A Space switch can put the menu in front of the new window before
    /// the app receives a single move. An unqualified global move just goes
    /// to the menu again. Deliver the actual edge position once to the same
    /// window that answered the hit test. Never move the pointer or click.
    private func deliverEdgeLocation() -> Bool {
        guard !Task.isCancelled, isCurrent, !reveal.acceptsPush, native.slide == nil,
              lease.pinnedToolbar == nil, NSEvent.pressedMouseButtons == 0,
              menu.revealAmount(in: space) >= 0.999,
              let point = CGEvent(source: nil)?.location,
              TopEdgeRegion(point, on: panel.bounds) == .edge,
              WindowControl.geometry(of: lease.window, owner: lease.pid)?.frame == panel.bounds else { return false }
        let local = CGPoint(x: point.x - panel.bounds.minX, y: panel.bounds.maxY - point.y)
        guard let move = NSEvent.mouseEvent(with: .mouseMoved, location: local, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(lease.window),
                    context: nil, eventNumber: 0, clickCount: 0, pressure: 0)?.cgEvent,
              CGEvent(source: nil)?.location == point, NSEvent.pressedMouseButtons == 0 else { return false }
        move.location = point
        move.postToPid(lease.pid)
        return true
    }

    private func placeEmbedded(_ buttons: EmbeddedControls) async {
        guard isCurrent, menu.revealAmount(in: space) >= 0.999,
              native.beginSlide(lease, on: panel) else {
            controlsResult?("Window position unchanged")
            return
        }
        // Revalidation can fail before the first sample, including during a
        // focus change. Only a confirmed placement may outlive this task.
        var confirmed = false
        let generation = native.slideGeneration
        defer { if !confirmed, native.slideGeneration == generation { endSlide() } }
        // Confirm both the document size and the actual event targets.
        // WindowServer can finish its move before the app lays out its buttons.
        for _ in 0..<5 {
            do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
            guard !Task.isCancelled, isCurrent, !reveal.acceptsPush else { return }
            guard let frame = WindowControl.geometry(of: lease.window, owner: lease.pid)?.frame,
                  frame.size == panel.bounds.size else { break }
            if frame == panel.bounds.offsetBy(dx: 0, dy: panel.menuHeight),
               await lights.canHit(buttons, in: lease, offset: panel.menuHeight) {
                guard !Task.isCancelled, isCurrent, !reveal.acceptsPush else { return }
                confirmed = true
                controlsResult?("Embedded buttons")
                return
            }
        }
        guard !Task.isCancelled else { return }
        controlsResult?("Embedded buttons unavailable")
    }

    private func endSlide() {
        guard native.slide?.lease == lease else { return }
        native.endSlide(for: lease)
        if native.pendingSlide != nil { needsRecovery?() }
    }

    private func releaseOverride() {
        push.reset()
        if reveal.ownsOverride { menu.endReveal(on: panel.id) }
        reveal = .retracting
        placement?.cancel()
        placement = nil
    }

    private func finishRetraction(restoringLayout: Bool = false) {
        menuObserver?.cancel()
        menuObserver = nil
        placement?.cancel()
        placement = nil
        endSlide()
        if running { toolbar.restoreAfterReveal() }
        if reveal.ownsOverride { menu.endReveal(on: panel.id) }
        // Preserve an edge contact that arrived during the hide animation.
        if !reveal.acceptsPush { inTrigger = false }
        reveal = .hidden
        if !restoringLayout {
            // Preserve the backdrop of a visible menu across a focus handoff.
            _ = menu.setBackdrop(in: space, opaque: !running && menu.revealAmount(in: space) > 0)
        }
        if trace { print("HIDE \(space)") }
    }
}
