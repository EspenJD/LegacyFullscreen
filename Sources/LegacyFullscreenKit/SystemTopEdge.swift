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
    case hidden, native, pointer, keyboard, retracting

    var acceptsPush: Bool { self == .hidden || self == .retracting }
    var ownsOverride: Bool { self == .pointer || self == .keyboard }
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
    private var retracting: Task<Void, Never>?
    private var waitingForMenu: Task<Void, Never>?
    private var placement: Task<Void, Never>?
    private var movingAlongEdge = false
    private let lights = TrafficLights()
    private var reveal = TopEdgeReveal.hidden
    private var reachedControls = false
    private var controlsHeight: CGFloat = 0
    private var running = false
    private var inTrigger = false
    private let trace = CommandLine.arguments.contains("--trace-fullscreen")

    var filtersMotion: Bool { tap != nil }

    init(lease: SpaceLease, panel: NativeSpaces.Panel, native: NativeSpaces, delay: Int?) {
        self.lease = lease
        self.panel = panel
        self.native = native
        push = PushRecognizer(delay: delay)
        push.reveal = { [weak self] in self?.allowPush($0) }
    }

    func start() -> Bool {
        guard !running else { return false }
        running = true
        if AXIsProcessTrusted(), CGPreflightPostEventAccess() { installTap() }
        if tap == nil {
            // macOS still reveals on hover without Accessibility. Restore the real
            // menu's opacity before that happens so the menu remains usable.
            monitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                MainActor.assumeIsolated {
                    if let cg = event.cgEvent { _ = self?.motion(cg) }
                }
            }
        }
        if trace { print("EDGE \(space) accessibility=\(AXIsProcessTrusted()) tap=\(tap != nil) monitor=\(monitor != nil)") }
        guard tap != nil || monitor != nil else {
            running = false
            return false
        }
        if menu.revealAmount(in: space) > 0 {
            allow(force: false)
            observeRetraction()
        }
        return true
    }

    func updateDelay(_ delay: Int?) { push.updateDelay(delay) }

    func stop(restoringLayout: Bool = false) {
        running = false
        cancelCursor()
        push.reset()
        retracting?.cancel()
        retracting = nil
        waitingForMenu?.cancel()
        waitingForMenu = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        placement?.cancel()
        lights.restoreBeforeLayoutChange()
        if reveal != .hidden { finishRetraction(restoringLayout: restoringLayout) }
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
                    if owner.reveal.ownsOverride {
                        owner.releaseOverride()
                        owner.observeRetraction()
                    }
                    if owner.running, let tap = owner.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                    return false
                }
                return owner.filter(event)
            }
            return consume ? nil : Unmanaged.passUnretained(event)
        }
        let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                           options: .defaultTap, eventsOfInterest: mask,
                                           callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return }
        self.tap = port
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    private func cancelCursor() {
        cursorTask?.cancel()
        cursorTask = nil
        cursor = TopEdgeCursor()
    }

    private func filter(_ event: CGEvent) -> Bool {
        guard motion(event) else {
            cursorTask?.cancel()
            cursorTask = nil
            cursor.passed(at: .now())
            return false
        }
        let point = event.location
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

    private func motion(_ event: CGEvent) -> Bool {
        guard running else { return false }
        let point = event.location
        let depth = point.y - panel.bounds.minY
        let inside = panel.bounds.contains(point)
        let region = TopEdgeRegion(point, on: panel.bounds)
        let trigger = region != .outside
        if reveal == .native, trigger, !inTrigger, menu.revealAmount(in: space) == 0 {
            finishRetraction()
        }
        if reveal == .retracting, retracting == nil {
            // A menu may have been held open beyond the observation period.
            observeRetraction()
        }
        if !reveal.acceptsPush {
            let inControls = inside && depth <= panel.menuHeight + max(controlsHeight, panel.menuHeight)
            if trigger, placement != nil, event.getIntegerValueField(.mouseEventDeltaX) != 0 {
                movingAlongEdge = true
            }
            defer { inTrigger = trigger }
            if reveal == .keyboard {
                if trigger && !inTrigger {
                    // The app may now animate a previously transparent toolbar.
                    placeControls(fromKeyboard: false)
                }
                if inControls { reachedControls = true }
                if inside && !reachedControls { return false }
            }
            if !inControls {
                releaseOverride()
                observeRetraction()
            }
            return false
        }
        if !trigger || event.type != .mouseMoved {
            if inTrigger {
                push.reset()
                inTrigger = false
            }
            return false
        }
        inTrigger = true
        guard filtersMotion else {
            observeNativeReveal()
            return false
        }
        if region == .edge { push.move(event) } else { push.reset() }
        return reveal.acceptsPush
    }

    private var isCurrent: Bool {
        running && NSWorkspace.shared.frontmostApplication?.processIdentifier == lease.pid &&
            native.homes()?.contains(where: { $0.current && $0.matches(lease) && panel.contains($0) }) == true &&
            menu.tileIDs(in: space) == [lease.tile] && native.reservedTop(in: space) == lease.top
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
        guard inTrigger, reveal.acceptsPush, TopEdgeRegion(trigger.location, on: panel.bounds) == .edge,
              NSEvent.pressedMouseButtons == 0, isCurrent else { return }
        allow(force: true)
        // A zero-delay push passes through the current callback. For a timed
        // push AppKit needs just the final real move, unmodified, once.
        if case .delayed(let last) = trigger, !reveal.acceptsPush {
            last.post(tap: .cgSessionEventTap)
        }
    }

    private func observeNativeReveal() {
        guard waitingForMenu == nil else { return }
        waitingForMenu = Task { [weak self] in
            for _ in 0..<24 {
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                guard let self, self.running else { return }
                if self.menu.revealAmount(in: self.space) > 0 {
                    self.allow(force: false)
                    self.observeRetraction()
                    break
                }
            }
            self?.waitingForMenu = nil
        }
    }

    private func allow(force: Bool, fromKeyboard: Bool = false) {
        guard reveal.acceptsPush, menu.setBackdrop(in: space, opaque: true) else { return }
        // A custom short delay can win the race with the preceding hide.
        retracting?.cancel()
        retracting = nil
        push.reset()
        inTrigger = false
        cancelCursor()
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
        guard WindowControl.granted else { return }
        placement?.cancel()
        movingAlongEdge = false
        placement = Task { [weak self] in
            defer { if !Task.isCancelled { self?.placement = nil } }
            // Wait until AppKit is done positioning the child. A keyboard
            // reveal may start the toolbar a little later than the menu.
            var moves = 0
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
                guard self.isCurrent else { return }
                let result = await self.lights.place(self.lease, on: self.panel.bounds,
                    menuHeight: self.panel.menuHeight, fromKeyboard: fromKeyboard)
                guard !Task.isCancelled, self.running, !self.reveal.acceptsPush else { return }
                if self.trace { print("CONTROLS \(self.space) \(result)") }
                switch result {
                case .placed(let height): self.controlsHeight = height; return
                case .moved:
                    moves += 1
                    if moves == 3 { return }
                case .animating: continue
                case .unavailable: return
                }
            }
        }
    }

    private func releaseOverride() {
        if reveal.ownsOverride { menu.endReveal(on: panel.id) }
        reveal = .retracting
        placement?.cancel()
        placement = nil
    }

    private func finishRetraction(restoringLayout: Bool = false) {
        retracting?.cancel()
        retracting = nil
        placement?.cancel()
        placement = nil
        if running { Task { [lights] in await lights.restore() } }
        if reveal.ownsOverride { menu.endReveal(on: panel.id) }
        // Preserve an edge contact that arrived during the hide animation.
        if !reveal.acceptsPush { inTrigger = false }
        reveal = .hidden
        if !restoringLayout { _ = menu.setBackdrop(in: space, opaque: false) }
        if trace { print("HIDE \(space)") }
    }

    private func observeRetraction() {
        guard retracting == nil else { return }
        retracting = Task { [weak self] in
            for _ in 0..<24 {
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                guard let self, self.running else { return }
                if self.menu.revealAmount(in: self.space) <= 0 {
                    self.retracting = nil
                    self.finishRetraction()
                    return
                }
            }
            self?.retracting = nil
        }
    }
}
