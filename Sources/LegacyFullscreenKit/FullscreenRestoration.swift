import AppKit

/// Remembers app IDs only. macOS chooses which document and window to reopen.
/// Never launch an app, raise a background window, or repeat a toggle.
@MainActor
final class FullscreenRestoration: NSObject {
    private let key = "reopenFullscreen.v1"
    private var observed: [pid_t: String] = [:]
    private var exiting: [pid_t: Task<Void, Never>] = [:]
    private var starting: [pid_t: Task<Void, Never>] = [:]
    private var saved = Set<String>()
    private var policy = FullscreenPolicy()
    var onError: ((String) -> Void)?
    var onRequest: ((FullscreenRequest) -> Void)?

    override init() {
        super.init()
        saved = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(launched(_:)),
                           name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(terminated(_:)),
                           name: NSWorkspace.didTerminateApplicationNotification, object: nil)
    }

    func update(_ policy: FullscreenPolicy) {
        self.policy = policy
        if !policy.rememberFullscreen {
            if !saved.isEmpty { saved.removeAll(); persist() }
        } else if policy.enabled {
            let excluded = saved.filter { policy.mode(for: $0) != .extend }
            if !excluded.isEmpty { saved.subtract(excluded); persist() }
        }
        if !policy.rememberFullscreen || !policy.enabled || !WindowControl.granted { stop() }
    }

    func stop() {
        exiting.values.forEach { $0.cancel() }
        starting.values.forEach { $0.cancel() }
        exiting.removeAll()
        starting.removeAll()
        observed.removeAll()
    }

    func entered(_ app: NSRunningApplication) {
        guard policy.rememberFullscreen, WindowControl.granted, let id = app.bundleIdentifier,
              policy.mode(for: id) == .extend else { return }
        let pid = app.processIdentifier
        exiting.removeValue(forKey: pid)?.cancel()
        starting.removeValue(forKey: pid)?.cancel()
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
        starting.removeValue(forKey: pid)?.cancel()
        exiting.removeValue(forKey: pid)?.cancel()
        rememberQuit(pid)
    }

    private func rememberQuit(_ pid: pid_t) {
        guard let id = observed.removeValue(forKey: pid), policy.rememberFullscreen,
              policy.mode(for: id) == .extend else { return }
        if saved.insert(id).inserted { persist() }
    }

    private func persist() {
        if saved.isEmpty { UserDefaults.standard.removeObject(forKey: key) }
        else { UserDefaults.standard.set(saved.sorted(), forKey: key) }
    }

    @objc private func launched(_ note: Notification) {
        guard policy.rememberFullscreen, policy.enabled, WindowControl.granted,
              let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let id = app.bundleIdentifier, saved.contains(id), policy.mode(for: id) == .extend else { return }
        let pid = app.processIdentifier
        starting[pid]?.cancel()
        starting[pid] = Task { [weak self] in
            defer { self?.starting[pid] = nil }
            for _ in 0..<20 {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard let self, self.saved.contains(id), self.policy.mode(for: id) == .extend,
                      !app.isTerminated else { return }
                guard app.isFinishedLaunching, app.isActive else { continue }
                do {
                    if let request = try WindowControl.setFullscreen(true, in: app) {
                        self.onRequest?(request)
                    }
                    self.saved.remove(id)
                    self.persist()
                    return
                } catch WindowControl.Failure.noWindow {
                    continue
                } catch {
                    self.onError?(error.localizedDescription)
                    return
                }
            }
        }
    }
}
