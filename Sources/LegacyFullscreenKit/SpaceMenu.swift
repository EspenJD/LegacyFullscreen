import AppKit

/// Per-Space backdrop only. No screen reads, image compositing or permanent system settings.
@MainActor
final class SpaceMenu {
    private typealias Connection = @convention(c) () -> Int32
    private typealias WindowSpaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias Kind = @convention(c) (Int32, UInt64) -> Int32
    private typealias Tiles = @convention(c) (Int32, UInt64) -> Unmanaged<CFArray>?
    private typealias Create = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?
    private typealias SetAlpha = @convention(c) (CFTypeRef, UInt64, Float) -> Void
    private typealias Commit = @convention(c) (CFTypeRef, Int32) -> Void
    private typealias Visibility = @convention(c) (Int32, UInt32) -> UInt8
    private typealias SetVisibility = @convention(c) (Int32, UInt32, UInt8) -> Void
    private typealias Reveal = @convention(c) (UInt64) -> Double

    static let shared = SpaceMenu()

    private let connection: Connection
    private let spaces: WindowSpaces
    private let kind: Kind
    private let tiles: Tiles
    private let create: Create
    private let alpha: SetAlpha
    private let commit: Commit
    private let reveal: Reveal
    private let visibility: Visibility
    private let setVisibility: SetVisibility
    private let revealKey = "LegacyFullscreen.interruptedReveal.v1"
    private var overrideDisplay: CGDirectDisplayID?
    private var release: Task<Void, Never>?
    var connectionID: Int32 { connection() }

    private init?() {
        guard let framework = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL) else { return nil }
        func get<T>(_ symbol: String, _: T.Type) -> T? {
            guard let address = dlsym(framework, symbol) else { return nil }
            return unsafeBitCast(address, to: T.self)
        }
        guard let connection = get("SLSMainConnectionID", Connection.self),
              let spaces = get("SLSCopySpacesForWindows", WindowSpaces.self),
              let kind = get("SLSSpaceGetType", Kind.self),
              let tiles = get("SLSSpaceCopyTileSpaces", Tiles.self),
              let create = get("SLSTransactionCreate", Create.self),
              let alpha = get("SLSTransactionSetMenuBarSystemOverrideAlpha", SetAlpha.self),
              let commit = get("SLSTransactionCommit", Commit.self),
              let visibility = get("SLSGetMenuBarVisibilityOverrideOnDisplay", Visibility.self),
              let setVisibility = get("SLSSetMenuBarVisibilityOverrideOnDisplay", SetVisibility.self),
              let reveal = get("SLSGetSpaceMenuBarReveal", Reveal.self) else {
            dlclose(framework)
            return nil
        }
        self.connection = connection
        self.spaces = spaces
        self.kind = kind
        self.tiles = tiles
        self.create = create
        self.alpha = alpha
        self.commit = commit
        self.reveal = reveal
        self.visibility = visibility
        self.setVisibility = setVisibility
    }

    func soleFullscreenSpace(of window: NSWindow) -> UInt64? {
        let connection = connection()
        let ids = [NSNumber(value: window.windowNumber)] as CFArray
        guard let homes = spaces(connection, 7, ids)?.takeRetainedValue() as? [NSNumber],
              homes.count == 1, let home = homes.first?.uint64Value,
              kind(connection, home) == 4,
              let tileIDs = tiles(connection, home)?.takeRetainedValue() as? [NSNumber],
              tileIDs.count == 1 else { return nil }
        return home
    }

    func tileIDs(in space: UInt64) -> [UInt64]? {
        let cid = connection()
        guard kind(cid, space) == 4,
              let list = tiles(cid, space)?.takeRetainedValue() as? [NSNumber] else { return nil }
        return list.map(\.uint64Value)
    }

    func isOnDesktop(_ window: CGWindowID) -> Bool {
        let cid = connection()
        let ids = [NSNumber(value: window)] as CFArray
        guard let homes = spaces(cid, 7, ids)?.takeRetainedValue() as? [NSNumber] else { return false }
        return homes.contains { kind(cid, $0.uint64Value) == 0 }
    }

    /// The visibility override can outlive the process, even across Space changes.
    /// Only undo an override we started on the built-in panel.
    func recoverInterruptedReveal(in defaults: UserDefaults = .standard) {
        guard overrideDisplay == nil,
              let saved = defaults.object(forKey: revealKey) as? NSNumber else { return }
        let display = saved.uint32Value
        if CGDisplayIsBuiltin(display) != 0, visibility(connection(), display) == 1 {
            setVisibility(connection(), display, 0)
            guard visibility(connection(), display) == 0 else { return }
        }
        defaults.removeObject(forKey: revealKey)
    }

    /// The bundled test window journals in its own defaults. It may never
    /// launch again after a crash, so the controller also checks at termination.
    func recoverPreviewReveal() {
        let identifier = FullscreenPolicy.controllerID + ".Probe"
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .contains(where: { !$0.isTerminated }),
            let defaults = UserDefaults(suiteName: identifier) else { return }
        recoverInterruptedReveal(in: defaults)
    }

    func beginReveal(on display: CGDirectDisplayID, keyboard: Bool = false,
                     onExpiry: (@MainActor () -> Void)? = nil) -> Bool {
        guard overrideDisplay == nil, visibility(connection(), display) == 0 else { return false }
        overrideDisplay = display
        UserDefaults.standard.set(Int(display), forKey: revealKey)
        setVisibility(connection(), display, 1)
        // Native dwell can be postponed indefinitely by movement along the
        // edge. Keep a push visible until departure or deactivation. Only the
        // stationary keyboard gesture needs a timer.
        guard keyboard else { return true }
        release = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            self?.endReveal(on: display)
            onExpiry?()
        }
        return true
    }

    func endReveal(on display: CGDirectDisplayID) {
        guard overrideDisplay == display else { return }
        release?.cancel()
        release = nil
        let connection = connection()
        overrideDisplay = nil
        if visibility(connection, display) == 1 {
            setVisibility(connection, display, 0)
            // Retain the journal for startup recovery if the write failed.
            guard visibility(connection, display) == 0 else { return }
        }
        UserDefaults.standard.removeObject(forKey: revealKey)
    }

    func revealAmount(in space: UInt64) -> Double { reveal(space) }

    func syncBackdrop(in space: UInt64) -> Bool {
        setBackdrop(in: space, opaque: revealAmount(in: space) > 0)
    }

    func setBackdrop(in space: UInt64, opaque: Bool) -> Bool {
        guard let transaction = create(connection())?.takeRetainedValue() else { return false }
        alpha(transaction, space, opaque ? 1 : 0)
        commit(transaction, 1)
        return true
    }
}
