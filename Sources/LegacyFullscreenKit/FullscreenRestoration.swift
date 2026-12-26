import AppKit

/// Remembers app IDs only. macOS chooses which document and window to reopen.
/// Never launch an app, raise a background window, or repeat a toggle.
@MainActor
final class FullscreenRestoration: NSObject {
    private let key = "reopenFullscreen.v1"
    private let defaults: UserDefaults
    private var observed: [pid_t: String] = [:]
    private var exiting: [pid_t: Task<Void, Never>] = [:]
    private var starting: [pid_t: (id: String, task: Task<Void, Never>)] = [:]
    private var saved = Set<String>()
    private var policy = FullscreenPolicy()
    private var observing = false
    var onError: ((String) -> Void)?
    var onRequest: ((FullscreenRequest) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
        saved = Set(defaults.stringArray(forKey: key) ?? [])
    }

    private func startObserving() {
        guard !observing else { return }
        observing = true
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(launched(_:)),
                           name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(terminated(_:)),
                           name: NSWorkspace.didTerminateApplicationNotification, object: nil)
    }

    func update(_ policy: FullscreenPolicy) {
        self.policy = policy
        // Pausing also covers an unreadable policy. Never erase the journal
        // until a valid, enabled policy explicitly opts out.
        guard policy.enabled else { stop(); return }
        if !policy.rememberFullscreen {
            if !saved.isEmpty { saved.removeAll(); persist() }
        } else {
            let excluded = saved.filter { policy.mode(for: $0) != .extend }
            if !excluded.isEmpty { saved.subtract(excluded); persist() }
            for (pid, id) in observed where policy.mode(for: id) != .extend {
                observed[pid] = nil
                exiting.removeValue(forKey: pid)?.cancel()
            }
            for (pid, launch) in starting where policy.mode(for: launch.id) != .extend {
                starting.removeValue(forKey: pid)?.task.cancel()
            }
        }
        guard policy.rememberFullscreen, WindowControl.granted else { stop(); return }
        startObserving()
    }

    func stop() {
        observing = false
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        exiting.values.forEach { $0.cancel() }
        starting.values.forEach { $0.task.cancel() }
        exiting.removeAll()
        starting.removeAll()
        observed.removeAll()
    }

    func entered(_ app: NSRunningApplication) {
        guard observing, let id = app.bundleIdentifier,
              policy.mode(for: id) == .extend else { return }
        let pid = app.processIdentifier
        exiting.removeValue(forKey: pid)?.cancel()
        starting.removeValue(forKey: pid)?.task.cancel()
        observed[pid] = id
        if saved.remove(id) != nil { persist() }
    }

    func left(_ lease: SpaceLease) {
        let pid = lease.pid
        guard observed[pid] != nil, exiting[pid] == nil else { return }
        // A regular exit moves the same window back to a desktop. It can be
        // followed immediately by quit, so a timeout alone is ambiguous.
        if SpaceMenu.shared?.isOnDesktop(lease.window) == true {
            observed[pid] = nil
            return
        }
        exiting[pid] = Task { [weak self] in
            for delay in [40, 80, 160, 320, 400] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                if SpaceMenu.shared?.isOnDesktop(lease.window) == true {
                    self?.observed[pid] = nil
                    self?.exiting[pid] = nil
                    return
                }
            }
            guard let self else { return }
            self.exiting[pid] = nil
            if NSRunningApplication(processIdentifier: pid)?.isTerminated != false {
                self.rememberQuit(pid)
            } else {
                self.observed[pid] = nil
            }
        }
    }

    @objc private func terminated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        let pid = app.processIdentifier
        starting.removeValue(forKey: pid)?.task.cancel()
        exiting.removeValue(forKey: pid)?.cancel()
        rememberQuit(pid)
    }

    private func rememberQuit(_ pid: pid_t) {
        guard let id = observed.removeValue(forKey: pid), policy.rememberFullscreen,
              policy.mode(for: id) == .extend else { return }
        if saved.insert(id).inserted { persist() }
    }

    private func persist() {
        if saved.isEmpty { defaults.removeObject(forKey: key) }
        else { defaults.set(saved.sorted(), forKey: key) }
    }

    // A request is for the next launch only. A timeout, a document on a
    // different screen or an upgrade to an integrated app must consume it too.
    func consumeLaunch(for id: String, integrated: Bool) -> Bool {
        guard saved.remove(id) != nil else { return false }
        persist()
        return !integrated && policy.rememberFullscreen && policy.mode(for: id) == .extend
    }

    @objc private func launched(_ note: Notification) {
        guard observing, WindowControl.granted,
              let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let id = app.bundleIdentifier, saved.contains(id),
              consumeLaunch(for: id, integrated: WindowControl.isIntegrated(app)) else { return }
        let pid = app.processIdentifier
        starting[pid]?.task.cancel()
        let deadline = ContinuousClock.now + .seconds(4)
        let task = Task { [weak self] in
            defer { if !Task.isCancelled { self?.starting[pid] = nil } }
            while ContinuousClock.now < deadline {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard let self, self.observing, ContinuousClock.now < deadline, self.policy.mode(for: id) == .extend,
                      !app.isTerminated else { return }
                guard app.isFinishedLaunching, app.isActive else { continue }
                do {
                    if let request = try await WindowControl.setFullscreen(true, in: app, deadline: deadline),
                       !Task.isCancelled, self.observing, self.policy.mode(for: id) == .extend {
                        self.onRequest?(request)
                    }
                    return
                } catch WindowControl.Failure.noWindow {
                    continue
                } catch WindowControl.Failure.timedOut {
                    continue
                } catch {
                    if !Task.isCancelled { self.onError?(error.localizedDescription) }
                    return
                }
            }
        }
        starting[pid] = (id, task)
    }
}
