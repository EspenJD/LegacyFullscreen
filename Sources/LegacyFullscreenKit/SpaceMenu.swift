import AppKit

/// Per-Space backdrop only. No screen reads, image compositing or permanent system settings.
@MainActor
struct SpaceMenu {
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

    func beginReveal(on display: CGDirectDisplayID) -> Bool {
        guard visibility(connection(), display) == 0 else { return false }
        setVisibility(connection(), display, 1)
        return true
    }

    func endReveal(on display: CGDirectDisplayID) {
        let connection = connection()
        if visibility(connection, display) == 1 { setVisibility(connection, display, 0) }
    }

    func revealAmount(in space: UInt64) -> Double { reveal(space) }

    func setBackdrop(in space: UInt64, opaque: Bool) -> Bool {
        guard let transaction = create(connection())?.takeRetainedValue() else { return false }
        alpha(transaction, space, opaque ? 1 : 0)
        commit(transaction, 1)
        return true
    }
}
