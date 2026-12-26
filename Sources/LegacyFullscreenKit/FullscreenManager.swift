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
    public private(set) var lastControls = "Not checked"
    public var didChange: (() -> Void)?
    public var shortcutsDidChange: (() -> Void)?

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
    private var releasing = Set<UInt64>()
    // Pausing relinquishes the reservation, not the user's choice for this session.
    private var requestedSessions: [UInt64: SpaceLease] = [:]
    private var declined = Set<String>()
    private var activeSpace: UInt64?
    private var pending: FullscreenRequest?
    private var requiresWindowFocus = false
    private var focus: WindowFocus?
    private var focusCheck: Task<Void, Never>?
    private var controlsCheck: Task<Void, Never>?
    private var fullscreenCommand: Task<Void, Never>?
    private var backgroundMenu: Task<Void, Never>?
    private var toolbarLookup: Task<Void, Never>?
    private var toolbars: [UInt64: ToolbarPlacement] = [:]
    private var detectedToolbar: (home: NativeSpaces.Home, id: CGWindowID)?
    private var edge: SystemTopEdge? {
        didSet {
            if oldValue?.lease != edge?.lease { shortcutsDidChange?() }
        }
    }
    private let restoration = FullscreenRestoration()
    public private(set) var motionFilterFailed = false

    public func start(policy: FullscreenPolicy) {
        guard !running else { return }
        running = true
        self.policy = policy
        native?.menu.recoverInterruptedReveal()
        native?.menu.recoverPreviewReveal()
        restoration.onError = { [weak self] in self?.result($0) }
        restoration.onRequest = { [weak self] in self?.requested($0) }
        restoration.update(policy)
        if let data = UserDefaults.standard.data(forKey: Self.leaseKey) {
            do {
                for lease in try PropertyListDecoder().decode([SpaceLease].self, from: data) {
                    leases[lease.space] = lease
                    if lease.requested == true { requestedSessions[lease.space] = lease }
                    recovered.insert(lease.space)
                }
            } catch {
                log.error("Could not recover previous reservations. \(error.localizedDescription)")
                result("Could not recover previous reservations")
            }
        }
        native?.loadInterruptedSlide(leases: leases)
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification,
                     NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(self, selector: #selector(changed), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(terminated(_:)),
                           name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(changed),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshShortcutFocus),
            name: WindowAccess.focusChanged, object: nil)
        changed()
    }

    public func update(policy: FullscreenPolicy) {
        guard running, policy != self.policy else { return }
        let previous = self.policy
        self.policy = policy
        if policy.delayMilliseconds != previous.delayMilliseconds { edge?.updateDelay(policy.delayMilliseconds) }
        guard policy.enabled != previous.enabled || policy.defaultMode != previous.defaultMode
                || policy.overrides != previous.overrides || policy.rememberFullscreen != previous.rememberFullscreen
                || policy.overrideGreenButton != previous.overrideGreenButton else { return }
        if !policy.enabled || policy.defaultMode != previous.defaultMode || policy.overrides != previous.overrides {
            pending = nil
            cancelCommands()
        }
        restoration.update(policy)
        declined.removeAll()
        changed()
    }

    public func stop() {
        running = false
        pending = nil
        requestedSessions.removeAll()
        backgroundMenu?.cancel()
        backgroundMenu = nil
        cancelCommands()
        refreshShortcutFocus()
        resetToolbarLookup()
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
        cancelCommands()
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
        guard running, policy.enabled, let app = NSWorkspace.shared.frontmostApplication,
              app.activationPolicy == .regular, let panel = native?.panel(), shouldExtend(app) else { return false }
        guard requiresWindowFocus else { return true }
        guard let focus, focus.pid == app.processIdentifier else { return false }
        return WindowControl.belongsToPanel(focus.frame, panel: panel.bounds)
    }

    public var needsControlsHotKey: Bool {
        guard running, policy.enabled, let edge,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == edge.lease.pid else { return false }
        return !requiresWindowFocus || focus?.matches(edge.lease) == true
    }

    public func revealControls() {
        guard needsControlsHotKey, let edge else { return }
        guard requiresWindowFocus else { edge.revealFromKeyboard(); return }
        controlsCheck?.cancel()
        controlsCheck = Task { [weak self, weak edge] in
            guard let edge, let target = await WindowAccess.shared.focusedWindow(edge.lease.pid),
                  !Task.isCancelled, self?.edge === edge, target.matches(edge.lease) else { return }
            edge.revealFromKeyboard()
        }
    }

    public func toggleFrontmostFullscreen(onError: @escaping (Error) -> Void) {
        guard fullscreenCommand == nil, needsFullscreenHotKey,
              let app = NSWorkspace.shared.frontmostApplication else { return }
        fullscreenCommand = Task { [weak self] in
            defer { if !Task.isCancelled { self?.fullscreenCommand = nil } }
            do {
                let request = try await WindowControl.setFullscreen(nil, in: app)
                guard !Task.isCancelled, let self, self.running, self.shouldExtend(app) else { return }
                if let request { self.requested(request) } else { self.pending = nil }
            } catch WindowControl.Failure.changed {
                self?.refreshShortcutFocus()
            } catch {
                if !Task.isCancelled { onError(error) }
            }
        }
    }

    private func cancelCommands() {
        fullscreenCommand?.cancel()
        fullscreenCommand = nil
        controlsCheck?.cancel()
        controlsCheck = nil
    }

    @objc private func refreshShortcutFocus() {
        let app = NSWorkspace.shared.frontmostApplication
        // Without access we cannot disambiguate two focused documents of the
        // same process on separate displays. Leave the shortcut to that app.
        let multiple = running && policy.enabled && NSScreen.screens.count > 1
        guard multiple || requiresWindowFocus else { return }
        let changedRequirement = multiple != requiresWindowFocus
        requiresWindowFocus = multiple
        let canObserve = multiple && WindowControl.granted && app.map(shouldExtend) == true
        let pid = canObserve ? app?.processIdentifier : nil
        if focus?.pid != pid { focus = nil }
        focusCheck?.cancel()
        if changedRequirement { shortcutsDidChange?() }
        focusCheck = Task { [weak self] in
            let next = await WindowAccess.shared.observeFocus(of: pid)
            guard !Task.isCancelled, let self else { return }
            self.focus = next
            self.shortcutsDidChange?()
        }
    }

    private func requested(_ request: FullscreenRequest) {
        pending = request
        changed()
    }

    @objc private func terminated(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        if app.bundleIdentifier == FullscreenPolicy.controllerID + ".Probe" {
            native?.menu.recoverPreviewReveal()
        }
        if leases.values.contains(where: { $0.pid == app.processIdentifier }) { changed() }
    }

    @objc private func changed() {
        guard running else { return }
        refreshShortcutFocus()
        resetToolbarLookup()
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

    private func resetToolbarLookup() {
        toolbarLookup?.cancel()
        toolbarLookup = nil
        detectedToolbar = nil
    }

    // Only the unusual larger gap needs an AX lookup. Let the next bounded
    // layout check re-read both rectangles and verify their exact alignment.
    private func identifyToolbar(_ home: NativeSpaces.Home) {
        guard toolbarLookup == nil, WindowControl.granted else { return }
        toolbarLookup = Task { [weak self] in
            let id = await TrafficLights().toolbarID(for: home)
            guard !Task.isCancelled, let self else { return }
            self.toolbarLookup = nil
            if let id { self.detectedToolbar = (home, id) }
        }
    }

    private func toolbarFrame(_ id: CGWindowID?, in home: NativeSpaces.Home) -> CGRect? {
        guard let id, id != home.window,
              let info = WindowControl.geometry(of: id, owner: home.pid), info.alpha == 1 else { return nil }
        return info.frame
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
        native.recoverSlide(in: homes)
        let panel = policy.enabled && !homes.isEmpty ? native.panel() : nil
        var active: UInt64?
        var settled = true
        let now = ProcessInfo.processInfo.systemUptime
        if let pending, final || now - pending.issued >= 3 { self.pending = nil }
        declined.formIntersection(homes.map(\.uuid))
        requestedSessions = requestedSessions.filter { id, session in
            let home = homes.first { $0.id == id }
            return session.ownership(home: home, tiles: nil) != .lost
        }
        for lease in leases.values where !homes.contains(where: { $0.id == lease.space && $0.uuid == lease.uuid }) {
            forget(lease)
        }
        defer {
            activeSpace = active
            updateEdge(space: active, panel: panel, native: native)
            if managedCount != connected.count {
                managedCount = connected.count
                didChange?()
            }
        }
        for home in homes {
            var lease = leases[home.id]
            guard home.current || lease != nil else { continue }
            if native.pendingSlide?.lease.space == home.id {
                if final { result("Waiting to restore window position") }
                settled = false
                continue
            }
            if let lease, releasing.contains(home.id) {
                restore(lease, native: native)
                settled = false
                continue
            }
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
                if !tiles.isEmpty { requestedSessions[home.id] = nil }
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
            // A shortcut belongs to this exact Space until the window exits.
            if let session = requestedSessions[home.id], session.tile != tile {
                requestedSessions[home.id] = nil
            }
            let requested = requestedSessions[home.id] != nil || pending?.matches(home, now: now) == true
            guard policy.overrideGreenButton || requested else {
                if let lease { restore(lease, native: native) }
                if home.current { result("System fullscreen · green button") }
                continue
            }
            // A menu over embedded buttons temporarily moves both vertical
            // reservations. A policy or focus notification during that move
            // must not interpret top == 0 as the app leaving fullscreen.
            if let lease, let slide = native.slide, slide.lease == lease,
               slide.owns(home: home, tiles: tiles, edges: native.reservation(in: home.id)) {
                if home.current { active = home.id }
                continue
            }
            // Re-measure a released reservation, including older journals
            // that gave the menu its own row during a reveal.
            let reconnecting = recovered.remove(home.id) != nil
            let released = connected.contains(home.id)
            if top == 0, reconnecting || released, let interrupted = lease {
                restore(interrupted, native: native)
                guard leases[home.id] == nil else { settled = false; continue }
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
                guard lease.owns(space: home.id, uuid: home.uuid, top: top),
                      layout.matches(reservation: lease.top, toolbar: toolbarFrame(lease.pinnedToolbar, in: home)) else {
                    if final {
                        restore(lease, native: native)
                        declined.insert(home.uuid)
                        result("App did not accept the full display")
                    }
                    settled = false
                    continue
                }
                if !connected.contains(home.id) || (home.current && activeSpace != home.id) {
                    // The foreground tracker synchronizes the backdrop during start.
                    let attaching = home.current && NSWorkspace.shared.frontmostApplication?.processIdentifier == home.pid
                    guard attaching || native.menu.syncBackdrop(in: home.id) else {
                        restore(lease, native: native)
                        result("Could not clear the menu backdrop")
                        continue
                    }
                    connected.insert(home.id)
                }
                restoration.entered(app)
                if home.current {
                    active = home.id
                    // An app on another display can stay frontmost indefinitely.
                    // Activation notifications handle the eventual focus handoff.
                    result("Full height · \(Int(panel.bounds.height)) pt")
                }
                continue
            }
            guard home.current else { continue }
            var toolbar: CGWindowID?
            if layout.mayHavePinnedToolbar, app.isActive {
                if detectedToolbar?.home == home { toolbar = detectedToolbar?.id }
                if toolbar == nil, !final { identifyToolbar(home) }
            }
            guard let offset = layout.reservation(including: toolbarFrame(toolbar, in: home)) else {
                if layout.usesCompatibilityMode { result("Camera compatibility mode") }
                else if top != 0 { result("Existing top reservation") }
                else if final && layout.window == layout.display { result("Already full height") }
                else if final { result("Custom window layout · unchanged") }
                else { settled = false }
                continue
            }
            guard !final else { result("Window still entering fullscreen"); continue }
            let claim = SpaceLease(space: home.id, uuid: home.uuid, tile: tile,
                                   pid: home.pid, window: home.window, top: offset,
                                   requested: requested ? true : nil, pinnedToolbar: toolbar)
            leases[home.id] = claim
            // Journal before the first WindowServer write, including when a
            // previous reservation was released and remeasured in this pass.
            guard persist() else {
                leases[home.id] = nil
                continue
            }
            if requested { requestedSessions[home.id] = claim }
            if pending?.matches(home, now: now) == true { pending = nil }
            native.setTop(offset, in: home.id)
            guard native.menu.syncBackdrop(in: home.id) else {
                restore(claim, native: native)
                result("Could not clear the menu backdrop")
                continue
            }
            settled = false
        }
        return settled && pending == nil && releasing.isEmpty
    }

    private func shouldExtend(_ app: NSRunningApplication) -> Bool {
        guard policy.mode(for: app.bundleIdentifier ?? "") == .extend,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
        // The included windows resize during AppKit's transition and own their toolbar.
        return !WindowControl.isIntegrated(app)
    }

    private func updateEdge(space: UInt64?, panel: NativeSpaces.Panel?, native: NativeSpaces) {
        guard running, let space, let panel, let lease = leases[space],
              NSWorkspace.shared.frontmostApplication?.processIdentifier == lease.pid else {
            let previous = edge?.lease
            edge?.stop()
            edge = nil
            if running, let previous, previous.space == space, native.menu.revealAmount(in: previous.space) > 0 {
                trackBackgroundMenu(previous, native: native)
            }
            return
        }
        backgroundMenu?.cancel()
        backgroundMenu = nil
        if let edge, edge.tracksMotion, edge.lease == lease, edge.panel.bounds == panel.bounds,
           edge.panel.id == panel.id, edge.panel.menuHeight == panel.menuHeight {
            edge.updateDelay(policy.delayMilliseconds)
            return
        }
        edge?.stop()
        edge = nil
        let toolbar = toolbars[space] ?? ToolbarPlacement()
        toolbars[space] = toolbar
        let new = SystemTopEdge(lease: lease, panel: panel, native: native,
                                delay: policy.delayMilliseconds, toolbar: toolbar)
        new.filterLost = { [weak self] in
            guard let self, self.edge?.lease == lease else { return }
            self.motionFilterFailed = true
            self.didChange?()
        }
        new.needsRecovery = { [weak self] in
            // A stop can run inside reconcile. Retry on the next turn.
            Task { [weak self] in self?.changed() }
        }
        new.controlsResult = { [weak self] status in
            guard let self, self.edge?.lease == lease else { return }
            let app = NSRunningApplication(processIdentifier: lease.pid)?.localizedName ?? "App"
            let message = "\(app) · \(status)"
            guard self.lastControls != message else { return }
            self.lastControls = message
            self.didChange?()
        }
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

    // Another display can take focus without hiding this Space. Clear its
    // temporary backdrop when the native menu has finished retracting.
    private func trackBackgroundMenu(_ lease: SpaceLease, native: NativeSpaces) {
        backgroundMenu?.cancel()
        backgroundMenu = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
                guard let self, self.running, self.activeSpace == lease.space, self.edge == nil,
                      self.leases[lease.space] == lease else { return }
                guard native.menu.revealAmount(in: lease.space) == 0 else { continue }
                guard let homes = native.homes(),
                      let home = homes.first(where: { $0.current && $0.matches(lease) }),
                      lease.ownership(home: home, tiles: native.menu.tileIDs(in: lease.space)) == .confirmed,
                      native.isExtended(lease) else { return }
                _ = native.menu.setBackdrop(in: lease.space, opaque: false)
                return
            }
        }
    }

    private func restore(_ lease: SpaceLease, native: NativeSpaces) {
        if edge?.space == lease.space {
            edge?.stop(restoringLayout: true)
            edge = nil
        }
        releasing.insert(lease.space)
        connected.remove(lease.space)
        guard native.pendingSlide?.lease != lease, let homes = native.homes() else { return }
        let home = homes.first { $0.id == lease.space }
        let tiles = home?.matches(lease) == true ? native.menu.tileIDs(in: lease.space) : nil
        if let toolbar = toolbars[lease.space], lease.ownership(home: home, tiles: tiles) == .confirmed,
           !toolbar.prepareForRelease() {
            result("Could not restore the title bar")
            // Give a busy app bounded retries before releasing the Space. A
            // revoked AX grant must never prevent returning to system layout.
            if running, WindowControl.granted, toolbar.releaseFailures < 3 { return }
        }
        guard lease.release(home: home, tiles: tiles,
                            readTop: { native.reservedTop(in: lease.space) },
                            clearTop: { native.setTop(0, in: lease.space) },
                            restoreBackdrop: { native.menu.setBackdrop(in: lease.space, opaque: true) }) else {
            result("Waiting to restore fullscreen layout")
            return
        }
        forget(lease)
        if trace { print("RESTORE \(lease.space)") }
    }

    private func forget(_ lease: SpaceLease) {
        if edge?.space == lease.space {
            edge?.stop(restoringLayout: true)
            edge = nil
        }
        leases.removeValue(forKey: lease.space)
        toolbars.removeValue(forKey: lease.space)?.cancelRestore()
        releasing.remove(lease.space)
        recovered.remove(lease.space)
        connected.remove(lease.space)
        persist()
        if !leases.values.contains(where: { $0.pid == lease.pid }) { restoration.left(lease) }
    }

    @discardableResult
    private func persist() -> Bool {
        do {
            if leases.isEmpty { UserDefaults.standard.removeObject(forKey: Self.leaseKey) }
            else {
                let data = try PropertyListEncoder().encode(Array(leases.values))
                UserDefaults.standard.set(data, forKey: Self.leaseKey)
            }
            return true
        } catch {
            log.error("Could not save reservations. \(error.localizedDescription)")
            result("Could not save reservations")
            return false
        }
    }

    private func result(_ text: String) {
        guard lastResult != text else { return }
        if trace { print("RESULT \(text)") }
        lastResult = text
        didChange?()
    }
}
