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
                if policy.enabled != oldValue.enabled || policy.defaultMode != oldValue.defaultMode ||
                    policy.overrides != oldValue.overrides || policy.fullscreenShortcut != oldValue.fullscreenShortcut ||
                    policy.controlsShortcut != oldValue.controlsShortcut {
                    syncWindowShortcuts()
                }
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
    private(set) var lastControls = "Not checked"
    private(set) var accessibilityGranted = WindowControl.granted
    @ObservationIgnored private var canPostEvents = CGPreflightPostEventAccess()
    private(set) var motionFilterFailed = false
    @ObservationIgnored private let manager = FullscreenManager()
    @ObservationIgnored var didChange: (() -> Void)?
    @ObservationIgnored var showSettings: (() -> Void)?
    @ObservationIgnored private let hotkeys = GlobalShortcuts()
    @ObservationIgnored private var recording = false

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
        if !policy.overrideGreenButton && policy.hasActiveLayouts {
            return policy.fullscreenShortcut.map { "Shortcut only · \($0.label)" } ?? "No fullscreen shortcut"
        }
        guard policy.defaultMode == .extend else {
            return policy.overrides.values.contains(where: { $0 != .exclude }) ? "Selected apps" :
                (policy.defaultMode == .protect ? "Integrated windows" : "System fullscreen")
        }
        let count = policy.overrides.values.filter { $0 == .exclude }.count
        return count == 0 ? "All apps" : "All except \(count)"
    }

    var revealStatus: String {
        guard policy.enabled else { return "Disabled" }
        guard policy.extendsOrdinaryApps else { return "System fullscreen" }
        guard panel != nil, FullscreenManager.available else { return "Unavailable" }
        if motionFilterFailed { return "Push unavailable" }
        return accessibilityGranted ? "Push at top edge" : "macOS hover"
    }

    func start() {
        NotificationCenter.default.addObserver(self, selector: #selector(refreshAccess),
            name: NSApplication.didBecomeActiveNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(frontmostChanged),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        manager.didChange = { [weak self] in
            guard let self else { return }
            self.managedCount = self.manager.managedCount
            self.lastResult = self.manager.lastResult
            self.lastControls = self.manager.lastControls
            self.motionFilterFailed = self.manager.motionFilterFailed
        }
        manager.shortcutsDidChange = { [weak self] in self?.syncWindowShortcuts() }
        manager.start(policy: policy)
        hotkeys.perform = { [weak self] action in
            switch action {
            case .settings: self?.showSettings?()
            case .toggle: self?.toggle()
            case .controls: self?.manager.revealControls()
            case .fullscreen:
                self?.manager.toggleFrontmostFullscreen { [weak self] error in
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
            } catch { issue = "\(action.label) unavailable. \(error.localizedDescription)" }
        }
        // A pre-existing global shortcut takes precedence over new defaults.
        var next = policy
        if let key = next.fullscreenShortcut, shortcuts.values.contains(where: key.hasSameKeys) {
            next.fullscreenShortcut = nil
        }
        if let key = next.controlsShortcut, shortcuts.values.contains(where: key.hasSameKeys) {
            next.controlsShortcut = nil
        }
        policy = next
        shortcuts[.fullscreen] = policy.fullscreenShortcut
        shortcuts[.controls] = policy.controlsShortcut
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
        let posting = CGPreflightPostEventAccess()
        guard granted != accessibilityGranted || posting != canPostEvents else { return }
        accessibilityGranted = granted
        canPostEvents = posting
        manager.refreshAccess()
        syncWindowShortcuts()
    }

    func requestAccess() {
        WindowControl.requestAccess()
        refreshAccess()
        if #available(macOS 27.3, *), !accessibilityGranted, !WindowControl.openPrivacySettings() {
            issue = "Open System Settings → Privacy & Security → \(WindowControl.permissionName) and select LegacyFullscreen."
            showSettings?()
        }
    }

    // The user can grant permission in System Settings and switch directly to
    // a document without ever activating the menu bar app.
    @objc private func frontmostChanged() {
        refreshAccess()
        syncWindowShortcuts()
    }

    private func syncWindowShortcuts() {
        guard !recording else { return }
        for action in [ShortcutAction.fullscreen, .controls] {
            let shortcut = action == .fullscreen ? policy.fullscreenShortcut : policy.controlsShortcut
            let needed = policy.enabled && shortcut != nil && (action == .fullscreen
                ? accessibilityGranted && manager.needsFullscreenHotKey : manager.needsControlsHotKey)
            do { try hotkeys.assign(needed ? shortcut : nil, to: action) }
            catch { issue = "\(action.label) unavailable. \(error.localizedDescription)" }
        }
    }

    private func syncGlobalShortcuts() {
        guard !recording else { return }
        for action in [ShortcutAction.settings, .toggle] {
            do { try hotkeys.assign(shortcuts[action], to: action) }
            catch { issue = "\(action.label) unavailable. \(error.localizedDescription)" }
        }
    }

    // Carbon delivers a registered chord before the recorder's local monitor.
    // Temporarily unregister all four actions, including on the Settings window.
    func beginRecording() {
        recording = true
        hotkeys.stop()
    }

    func endRecording() {
        guard recording else { return }
        recording = false
        syncGlobalShortcuts()
        syncWindowShortcuts()
    }

    func refresh() {
        refreshAccess()
        loginStatus = SMAppService.mainApp.status
        dockDelay = FullscreenPolicy.dockDelayMilliseconds
        panel = NSScreen.screens.first { LegacyFullscreenWindow.supportsDisplay($0) }
        syncGlobalShortcuts()
        syncWindowShortcuts()
    }

    func refreshDiagnostics() {
        refresh()
        if manager.motionFilterFailed { manager.refreshAccess() }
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
            showSettings?()
            return
        }
        Task {
            do { _ = try await NSWorkspace.shared.openApplication(at: previewURL, configuration: .init()) }
            catch {
                issue = error.localizedDescription
                showSettings?()
            }
        }
    }

    func toggle() { policy.enabled.toggle() }

    func record(_ shortcut: Shortcut?, for action: ShortcutAction) {
        if let shortcut {
            if let other = shortcuts.first(where: { $0.key != action && $0.value.hasSameKeys(as: shortcut) }) {
                issue = "\(shortcut.label) already runs “\(other.key.label)”."
                return
            }
        }
        do {
            if action == .fullscreen || action == .controls {
                if policy.enabled && (accessibilityGranted || action == .controls) {
                    try hotkeys.assign(shortcut, to: action)
                }
                if action == .fullscreen { policy.fullscreenShortcut = shortcut }
                else { policy.controlsShortcut = shortcut }
                syncWindowShortcuts()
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
