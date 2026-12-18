import AppKit
import ApplicationServices

/// Mouse motion for the one foreground, extended Space. There is no subscription
/// to keys, clicks, scroll wheels or drags, and the cursor is never repositioned.
@MainActor
final class SystemTopEdge {
    let lease: SpaceLease
    var space: UInt64 { lease.space }
    let panel: NativeSpaces.Panel
    private let native: NativeSpaces
    private var menu: SpaceMenu { native.menu }
    private let push: PushRecognizer
    private var heldMove: CGEvent?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var monitor: Any?
    private var retracting: Task<Void, Never>?
    private var waitingForMenu: Task<Void, Never>?
    private var permitted = false
    private var forcingReveal = false
    private var running = false
    private var inTrigger = false
    private(set) var showingControls = false
    private let trace = CommandLine.arguments.contains("--trace-fullscreen")

    var filtersMotion: Bool { tap != nil }

    init(lease: SpaceLease, panel: NativeSpaces.Panel, native: NativeSpaces, delay: Int?) {
        self.lease = lease
        self.panel = panel
        self.native = native
        push = PushRecognizer(delay: delay)
        push.reveal = { [weak self] in self?.allowPush() }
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

    private func resetPush() {
        heldMove = nil
        push.reset()
    }

    func stop(restoringLayout: Bool = false) {
        running = false
        resetPush()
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
        releaseOverride()
        if !restoringLayout && permitted { finishRetraction() }
        permitted = false
    }

    private func installTap() {
        let callback: CGEventTapCallBack = { _, type, event, ref in
            guard let ref else { return Unmanaged.passUnretained(event) }
            let consume = MainActor.assumeIsolated {
                let owner = Unmanaged<SystemTopEdge>.fromOpaque(ref).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    owner.resetPush()
                    if owner.running, let tap = owner.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                    return false
                }
                return type == .mouseMoved && owner.motion(event)
            }
            return consume ? nil : Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                           options: .defaultTap, eventsOfInterest: 1 << CGEventType.mouseMoved.rawValue,
                                           callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return }
        self.tap = port
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    private func motion(_ event: CGEvent) -> Bool {
        guard running else { return false }
        let point = event.location
        let depth = point.y - panel.bounds.minY
        let inside = panel.bounds.contains(point)
        // AppKit observes motion up to four points on either side of the top
        // edge. It reads the real pointer location when processing the event.
        let trigger = inside && depth <= 4
        if permitted {
            if !inside || depth > panel.menuHeight + 10 {
                releaseOverride()
                observeRetraction()
            }
            return false
        }
        if !trigger {
            if inTrigger {
                resetPush()
                inTrigger = false
            }
            return false
        }
        inTrigger = true
        guard filtersMotion else {
            observeNativeReveal()
            return false
        }
        if depth < 1 {
            // Coalesce the withheld motion. A zero-duration push passes the
            // current event straight through, so it needs no delayed delivery.
            heldMove = nil
            push.move(event)
            if !permitted { heldMove = event.copy() }
        } else { resetPush() }
        return !permitted
    }

    private func allowPush() {
        guard running, NSWorkspace.shared.frontmostApplication?.processIdentifier == lease.pid,
              native.homes()?.contains(where: { $0.current && $0.matches(lease) && panel.contains($0) }) == true,
              menu.tileIDs(in: space) == [lease.tile],
              let point = CGEvent(source: nil)?.location,
              panel.bounds.contains(point), point.y - panel.bounds.minY < 1 else { return }
        let last = heldMove
        allow(force: true)
        // AppKit needs a real edge move to keep its toolbar and menu present
        // when the user stops just before expiry. Return only the final held
        // move, unmodified, and only at its original position in the same Space.
        if let last, last.type == .mouseMoved, last.location == point, showingControls,
           CGEvent(source: nil)?.location == point {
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

    private func allow(force: Bool) {
        guard !permitted else { return }
        resetPush()
        inTrigger = false
        permitted = true
        // AppKit anchors its detached traffic lights to the tile, so the
        // unadjusted tile must be in place while the menu occupies the top row.
        if native.reservedTop(in: space) == lease.top {
            native.setTop(0, in: space)
            showingControls = true
        }
        _ = menu.setBackdrop(in: space, opaque: true)
        if force { forcingReveal = menu.beginReveal(on: panel.id) }
        if trace { print("SHOW \(space) forced=\(forcingReveal)") }
    }

    private func releaseOverride() {
        guard forcingReveal else { return }
        menu.endReveal(on: panel.id)
        forcingReveal = false
    }

    private func finishRetraction() {
        if showingControls, native.reservedTop(in: space) == 0,
           native.menu.tileIDs(in: space) == [lease.tile] {
            native.setTop(lease.top, in: space)
        }
        showingControls = false
        permitted = false
        _ = menu.setBackdrop(in: space, opaque: false)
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
