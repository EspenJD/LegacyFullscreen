import AppKit
import LegacyFullscreenKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers

@Observable
@MainActor
final class Controller {
    var policy: FullscreenPolicy {
        didSet {
            guard oldValue != policy else { return }
            do {
                try policy.save(to: .standard)
                manager.update(policy: policy)
                syncFullscreenShortcut()
                notifyWindows()
                if oldValue.enabled != policy.enabled { didChange?() }
            } catch { issue = error.localizedDescription }
        }
    }

    var presentation: Presentation {
        didSet {
            UserDefaults.standard.set(presentation.rawValue, forKey: "presentation")
            didChange?()
        }
    }
    var issue: String?
    private(set) var loginStatus = SMAppService.mainApp.status
    private(set) var changingLogin = false
    private(set) var apps: [ApplicationInfo] = []
    private(set) var shortcuts: [ShortcutAction: Shortcut] = [:]
    private(set) var panel: NSScreen?
    private(set) var dockDelay = FullscreenPolicy.dockDelayMilliseconds
    private(set) var managedCount = 0
    private(set) var lastResult = "Waiting for fullscreen"
    private(set) var accessibilityGranted = WindowControl.granted
    private(set) var motionFilterFailed = false
    @ObservationIgnored private let manager = FullscreenManager()
    @ObservationIgnored var didChange: (() -> Void)?
    @ObservationIgnored var showSettings: (() -> Void)?
    @ObservationIgnored private let hotkeys = GlobalShortcuts()

    init() {
        do {
            policy = try FullscreenPolicy.load(from: .standard)
        } catch {
            var paused = FullscreenPolicy()
            paused.enabled = false
            policy = paused
            issue = "Could not read settings. \(error.localizedDescription)"
        }
        presentation = UserDefaults.standard.string(forKey: "presentation").flatMap(Presentation.init(rawValue:)) ?? .menuBar
    }

    var previewURL: URL {
        Bundle.main.bundleURL.appending(path: "Contents/Helpers/FullscreenProbe.app")
    }

    var integrationStatus: String {
        guard FullscreenManager.available else { return "Unavailable on this macOS build" }
        guard policy.enabled else { return "Disabled" }
        guard panel != nil else { return "No eligible display" }
        guard policy.defaultMode == .extend else {
            return policy.overrides.values.contains(.extend) ? "Selected apps" :
                (policy.defaultMode == .protect ? "Integrated windows" : "System fullscreen")
        }
        let count = policy.overrides.values.filter { $0 == .exclude }.count
        return count == 0 ? "All apps" : "All except \(count)"
    }

    var revealStatus: String {
        if motionFilterFailed { return "Push unavailable" }
        return accessibilityGranted ? "Push at top edge" : "macOS hover"
    }

    func start() {
        NotificationCenter.default.addObserver(self, selector: #selector(refreshAccess),
            name: NSApplication.didBecomeActiveNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(syncFullscreenShortcut),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        manager.didChange = { [weak self] in
            guard let self else { return }
            self.managedCount = self.manager.managedCount
            self.lastResult = self.manager.lastResult
            self.motionFilterFailed = self.manager.motionFilterFailed
        }
        manager.start(policy: policy)
        hotkeys.perform = { [weak self] action in
            switch action {
            case .settings: self?.showSettings?()
            case .toggle: self?.toggle()
            case .fullscreen:
                do { try self?.manager.toggleFrontmostFullscreen() }
                catch {
                    self?.issue = error.localizedDescription
                    self?.showSettings?()
                }
            }
        }
        for action in [ShortcutAction.settings, .toggle] {
            guard let data = UserDefaults.standard.data(forKey: shortcutKey(for: action)) else { continue }
            do {
                let shortcut = try PropertyListDecoder().decode(Shortcut.self, from: data)
                shortcuts[action] = shortcut
                try hotkeys.assign(shortcut, to: action)
            } catch { issue = "\(action.label) unavailable. \(error.localizedDescription)" }
        }
        shortcuts[.fullscreen] = policy.fullscreenShortcut
        syncFullscreenShortcut()
        refresh()
        notifyWindows()
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        manager.stop()
        hotkeys.stop()
    }

    @objc func refreshAccess() {
        let granted = WindowControl.granted
        guard granted != accessibilityGranted else { return }
        accessibilityGranted = granted
        manager.refreshAccess()
        syncFullscreenShortcut()
    }

    func requestAccess() {
        WindowControl.requestAccess()
        refreshAccess()
        if #available(macOS 27.3, *), !accessibilityGranted, !WindowControl.openPrivacySettings() {
            issue = "Open System Settings → Privacy & Security → \(WindowControl.permissionName) and select LegacyFullscreen."
            showSettings?()
        }
    }

    @objc private func syncFullscreenShortcut() {
        do {
            let shortcut = policy.fullscreenShortcut != nil && policy.enabled && accessibilityGranted
                && manager.needsFullscreenHotKey ? policy.fullscreenShortcut : nil
            try hotkeys.assign(shortcut, to: .fullscreen)
        } catch { issue = "Fullscreen shortcut unavailable. \(error.localizedDescription)" }
    }

    func refresh() {
        refreshAccess()
        loginStatus = SMAppService.mainApp.status
        dockDelay = FullscreenPolicy.dockDelayMilliseconds
        panel = NSScreen.screens.first { LegacyFullscreenWindow.supportsDisplay($0) }
    }

    func refreshApplications() {
        let workspace = NSWorkspace.shared
        var entries = [String: ApplicationInfo]()
        for app in workspace.runningApplications where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier, id != FullscreenPolicy.controllerID, let url = app.bundleURL else { continue }
            entries[id] = ApplicationInfo(id: id, url: url)
        }
        for id in policy.overrides.keys where entries[id] == nil { entries[id] = ApplicationInfo(id: id) }
        let demoID = FullscreenPolicy.controllerID + ".Probe"
        entries[demoID] = ApplicationInfo(id: demoID, url: previewURL)
        entries[FullscreenPolicy.controllerID] = ApplicationInfo(id: FullscreenPolicy.controllerID, url: Bundle.main.bundleURL)
        apps = entries.values.sorted {
            if $0.declared != $1.declared { return $0.declared }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func setLogin(_ enabled: Bool) {
        guard !changingLogin else { return }
        changingLogin = true
        Task {
            defer {
                self.loginStatus = SMAppService.mainApp.status
                self.changingLogin = false
            }
            do {
                if enabled { try SMAppService.mainApp.register() }
                else { try await SMAppService.mainApp.unregister() }
            } catch { issue = "Login item. \(error.localizedDescription)" }
        }
    }

    func addApps() {
        let picker = NSOpenPanel()
        picker.title = "Add applications"
        picker.prompt = "Add"
        picker.allowedContentTypes = [.application]
        picker.directoryURL = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).first
        picker.allowsMultipleSelection = true
        picker.canChooseDirectories = false
        guard picker.runModal() == .OK else { return }
        var updated = policy
        for url in picker.urls {
            guard let id = Bundle(url: url)?.bundleIdentifier, id != FullscreenPolicy.controllerID else {
                issue = "Unable to add \(url.lastPathComponent)."
                continue
            }
            if updated.overrides[id] == nil {
                let integrated = ApplicationInfo(id: id, url: url).declared
                updated.overrides[id] = !integrated && updated.defaultMode == .protect ? .exclude : updated.defaultMode
            }
        }
        policy = updated
        refreshApplications()
    }

    func openPreview() {
        guard Bundle(url: previewURL)?.bundleIdentifier == FullscreenPolicy.controllerID + ".Probe" else {
            issue = "The test app is missing from this build."
            return
        }
        Task {
            do { _ = try await NSWorkspace.shared.openApplication(at: previewURL, configuration: .init()) }
            catch { issue = error.localizedDescription }
        }
    }

    func toggle() { policy.enabled.toggle() }

    func record(_ shortcut: Shortcut?, for action: ShortcutAction) {
        if let shortcut {
            if let other = shortcuts.first(where: { $0.key != action && $0.value.keyCode == shortcut.keyCode && $0.value.modifiers == shortcut.modifiers }) {
                issue = "\(shortcut.label) already runs “\(other.key.label)”."
                return
            }
            if shortcut == shortcuts[action] { return }
        }
        do {
            if action == .fullscreen {
                if policy.enabled && accessibilityGranted { try hotkeys.assign(shortcut, to: action) }
                policy.fullscreenShortcut = shortcut
            } else {
                let data = try shortcut.map { try PropertyListEncoder().encode($0) }
                try hotkeys.assign(shortcut, to: action)
                UserDefaults.standard.set(data, forKey: shortcutKey(for: action))
            }
            shortcuts[action] = shortcut
        } catch {
            issue = "Shortcut unavailable. \(error.localizedDescription)"
        }
    }

    private func shortcutKey(for action: ShortcutAction) -> String { "shortcut.\(action.rawValue)" }

    private func notifyWindows() {
        DistributedNotificationCenter.default().postNotificationName(FullscreenPolicy.updated,
            object: nil, userInfo: nil, deliverImmediately: true)
    }
}
