import AppKit
import OSLog

/// Controls native fullscreen Spaces for apps without a LegacyFullscreen window class.
/// A change of Space, policy, or display starts a bounded series of layout checks.
/// No window enumeration or timers run during steady-state use.
@MainActor
public final class FullscreenManager: NSObject {
    public static var available: Bool { NativeSpaces.shared != nil }
    public private(set) var managedCount = 0
    public private(set) var lastResult = "Waiting for fullscreen"
    public var didChange: (() -> Void)?

    private static let leaseKey = "activeSpaceReservations.v1"
    private let log = Logger(subsystem: FullscreenPolicy.controllerID, category: "Spaces")
    private let trace = CommandLine.arguments.contains("--trace-fullscreen")
    private let native = NativeSpaces.shared
    private var policy = FullscreenPolicy()
    private var running = false
    private var settling: Task<Void, Never>?
    private var leases: [UInt64: SpaceLease] = [:]
    private var recovered = Set<UInt64>()
    private var connected = Set<UInt64>()
    private var declined = Set<String>()
    private var activeSpace: UInt64?
    private var edge: SystemTopEdge?
    private let restoration = FullscreenRestoration()
    public private(set) var motionFilterFailed = false

    public func start(policy: FullscreenPolicy) {
        guard !running else { return }
        running = true
        self.policy = policy
        native?.menu.recoverInterruptedReveal()
        restoration.onError = { [weak self] in self?.result($0) }
        restoration.update(policy)
        if let data = UserDefaults.standard.data(forKey: Self.leaseKey) {
            do {
                for lease in try PropertyListDecoder().decode([SpaceLease].self, from: data) {
                    leases[lease.space] = lease
                    recovered.insert(lease.space)
                }
            } catch {
                log.error("Could not recover previous reservations. \(error.localizedDescription)")
                result("Could not recover previous reservations")
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification,
                     NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(self, selector: #selector(changed), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(changed),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        changed()
    }

    public func update(policy: FullscreenPolicy) {
        guard running, policy != self.policy else { return }
        let previous = self.policy
        self.policy = policy
        if policy.delayMilliseconds != previous.delayMilliseconds { edge?.updateDelay(policy.delayMilliseconds) }
        guard policy.enabled != previous.enabled || policy.defaultMode != previous.defaultMode
                || policy.overrides != previous.overrides || policy.rememberFullscreen != previous.rememberFullscreen else { return }
        restoration.update(policy)
        declined.removeAll()
        changed()
    }

    public func stop() {
        running = false
        restoration.stop()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        settling?.cancel()
        settling = nil
        policy.enabled = false
        edge?.stop(restoringLayout: true)
        edge = nil
        reconcile(final: true)
    }

    public func refreshAccess() {
        if motionFilterFailed {
            motionFilterFailed = false
            didChange?()
        }
        restoration.update(policy)
        edge?.stop()
        edge = nil
        changed()
    }

    /// Integrated windows handle the configured key locally. Release the
    /// global registration while those or excluded apps are frontmost.
    public var needsFullscreenHotKey: Bool {
        guard running, let app = NSWorkspace.shared.frontmostApplication else { return false }
        return shouldExtend(app)
    }

    public func toggleFrontmostFullscreen() throws {
        guard running, let app = NSWorkspace.shared.frontmostApplication, shouldExtend(app) else { return }
        try WindowControl.setFullscreen(nil, in: app)
    }

    @objc private func changed() {
        guard running else { return }
        settling?.cancel()
        settling = nil
        if !policy.enabled && leases.isEmpty { return }
        guard !reconcile(final: false), policy.enabled || !leases.isEmpty else { return }
        // AppKit starts its Space animation before all tile and window data are available.
        // Stop as soon as geometry is confirmed, or after the last transition check.
        settling = Task { [weak self] in
            // The last pass only confirms or rolls back. Never issue a new
            // reservation without leaving at least one chance to verify it.
            for delay in [60, 150, 260, 420, 650, 1000] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, self.running else { return }
                if self.reconcile(final: false) { return }
            }
            do { try await Task.sleep(for: .milliseconds(360)) } catch { return }
            self?.reconcile(final: true)
        }
    }

    @discardableResult
    private func reconcile(final: Bool) -> Bool {
        guard let native else { result("Native Space controls unavailable"); return true }
        guard let homes = native.homes() else {
            edge?.stop()
            edge = nil
            if final { result("Space information unavailable") }
            return false
        }
        let before = leases
        let panel = policy.enabled && !homes.isEmpty ? native.panel() : nil
        var active: UInt64?
        var settled = true
        declined.formIntersection(homes.map(\.uuid))
        for lease in leases.values where !homes.contains(where: { $0.id == lease.space && $0.uuid == lease.uuid }) {
            forget(lease)
        }
        defer {
            activeSpace = active
            updateEdge(space: active, panel: panel, native: native)
            if before != leases { persist() }
            if managedCount != connected.count {
                managedCount = connected.count
                didChange?()
            }
        }
        for home in homes {
            var lease = leases[home.id]
            guard home.current || lease != nil else { continue }
            guard let panel, panel.contains(home), !declined.contains(home.uuid),
                  home.pid > 0, home.window != 0,
                  let app = NSRunningApplication(processIdentifier: home.pid),
                  !app.isTerminated,
                  shouldExtend(app) else {
                if let lease { restore(lease, native: native) }
                if home.current, panel?.contains(home) == true, home.pid == 0 || home.window == 0 {
                    if final { result("No single fullscreen window") }
                    settled = false
                }
                continue
            }
            guard let tiles = native.menu.tileIDs(in: home.id),
                  let top = native.reservedTop(in: home.id) else {
                if final {
                    if let lease { restore(lease, native: native) }
                    result("Fullscreen layout unavailable")
                }
                settled = false
                continue
            }
            guard tiles.count == 1, let tile = tiles.first else {
                if let lease { restore(lease, native: native) }
                if home.current {
                    if tiles.isEmpty { settled = false }
                    else { result("Split View · unchanged") }
                }
                continue
            }
            if let lease, lease.tile != tile || !home.matches(lease) {
                restore(lease, native: native)
                settled = false
                continue
            }
            // If the process quit during a reveal, the menu already has its
            // normal reservation. Measure the live window again on this launch.
            let reconnecting = recovered.remove(home.id) != nil
            let released = connected.contains(home.id) && !(edge?.space == home.id && edge?.showingControls == true)
            if top == 0, reconnecting || released, let interrupted = lease {
                restore(interrupted, native: native)
                lease = nil
            }
            if !home.current, let lease, connected.contains(home.id), top == lease.top {
                restoration.entered(app)
                continue
            }
            guard let layout = native.layout(home, on: panel, tile: tile, top: top) else {
                if final {
                    if let lease { restore(lease, native: native) }
                    result("Window geometry unavailable")
                }
                settled = false
                continue
            }
            if trace {
                print("SPACE \(home.id) active=\(home.current) top=\(top) window=\(layout.window) tile=\(layout.tile)")
            }
            if let lease {
                if top == 0, edge?.lease == lease, edge?.showingControls == true {
                    if home.current { active = home.id }
                    continue
                }
                guard lease.owns(space: home.id, uuid: home.uuid, top: top),
                      layout.matches(reservation: lease.top) else {
                    if final {
                        restore(lease, native: native)
                        declined.insert(home.uuid)
                        result("App did not accept the full display")
                    }
                    settled = false
                    continue
                }
                if !connected.contains(home.id) || (home.current && activeSpace != home.id) {
                    guard native.menu.setBackdrop(in: home.id, opaque: false) else {
                        restore(lease, native: native)
                        result("Could not clear the menu backdrop")
                        continue
                    }
                    connected.insert(home.id)
                }
                restoration.entered(app)
                if home.current {
                    active = home.id
                    result("Full height · \(Int(panel.bounds.height)) pt")
                }
                continue
            }
            guard home.current else { continue }
            guard let offset = layout.topReservation else {
                if layout.usesCompatibilityMode { result("Camera compatibility mode") }
                else if top != 0 { result("Existing top reservation") }
                else if final && layout.window == layout.display { result("Already full height") }
                else if final { result("Custom window layout · unchanged") }
                else { settled = false }
                continue
            }
            guard !final else { result("Window still entering fullscreen"); continue }
            let claim = SpaceLease(space: home.id, uuid: home.uuid, tile: tile,
                                   pid: home.pid, window: home.window, top: offset)
            leases[home.id] = claim
            native.setTop(offset, in: home.id)
            guard native.menu.setBackdrop(in: home.id, opaque: false) else {
                restore(claim, native: native)
                result("Could not clear the menu backdrop")
                continue
            }
            settled = false
        }
        return settled
    }

    private func shouldExtend(_ app: NSRunningApplication) -> Bool {
        guard policy.mode(for: app.bundleIdentifier ?? "") == .extend,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
        // The included windows resize during AppKit's transition and own their toolbar.
        if let url = app.bundleURL,
           Bundle(url: url)?.object(forInfoDictionaryKey: "LegacyFullscreenIntegrationVersion") as? Int == 1 {
            return false
        }
        return true
    }

    private func updateEdge(space: UInt64?, panel: NativeSpaces.Panel?, native: NativeSpaces) {
        guard running, let space, let panel, let lease = leases[space],
              NSWorkspace.shared.frontmostApplication?.processIdentifier == lease.pid else {
            edge?.stop()
            edge = nil
            return
        }
        if let edge, edge.space == space, edge.panel.bounds == panel.bounds,
           edge.panel.id == panel.id {
            edge.updateDelay(policy.delayMilliseconds)
            return
        }
        edge?.stop()
        let new = SystemTopEdge(lease: lease, panel: panel, native: native, delay: policy.delayMilliseconds)
        guard new.start() else {
            restore(lease, native: native)
            declined.insert(lease.uuid)
            result("Menu tracking unavailable")
            return
        }
        edge = new
        let failed = WindowControl.granted && !new.filtersMotion
        if motionFilterFailed != failed {
            motionFilterFailed = failed
            didChange?()
        }
    }

    private func restore(_ lease: SpaceLease, native: NativeSpaces) {
        if edge?.space == lease.space {
            edge?.stop(restoringLayout: true)
            edge = nil
        }
        if let top = native.reservedTop(in: lease.space), top == lease.top {
            native.setTop(0, in: lease.space)
        }
        _ = native.menu.setBackdrop(in: lease.space, opaque: true)
        forget(lease)
        if trace { print("RESTORE \(lease.space)") }
    }

    private func forget(_ lease: SpaceLease) {
        if edge?.space == lease.space {
            edge?.stop(restoringLayout: true)
            edge = nil
        }
        leases.removeValue(forKey: lease.space)
        recovered.remove(lease.space)
        connected.remove(lease.space)
        if !leases.values.contains(where: { $0.pid == lease.pid }) { restoration.left(lease) }
    }

    private func persist() {
        do {
            if leases.isEmpty { UserDefaults.standard.removeObject(forKey: Self.leaseKey) }
            else {
                let data = try PropertyListEncoder().encode(Array(leases.values))
                UserDefaults.standard.set(data, forKey: Self.leaseKey)
            }
        } catch {
            log.error("Could not save reservations. \(error.localizedDescription)")
            result("Could not save reservations")
        }
    }

    private func result(_ text: String) {
        guard lastResult != text else { return }
        if trace { print("RESULT \(text)") }
        lastResult = text
        didChange?()
    }
}
