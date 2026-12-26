import AppKit

/// The menu backdrop and the reservation belong to the fullscreen Space.
/// All operations go through our own WindowServer connection.
@MainActor
final class NativeSpaces {
    struct Home: Equatable, Sendable {
        let id: UInt64
        let uuid: String
        let display: String
        let current: Bool
        let pid: Int32
        let window: CGWindowID

        func matches(_ lease: SpaceLease) -> Bool {
            id == lease.space && uuid == lease.uuid && pid == lease.pid && window == lease.window
        }
    }

    struct Panel {
        let id: CGDirectDisplayID
        let uuid: String
        let bounds: CGRect
        let camera: CGFloat
        let menuHeight: CGFloat

        func contains(_ home: Home) -> Bool {
            home.display.caseInsensitiveCompare(uuid) == .orderedSame ||
                (home.display == "Main" && id == CGMainDisplayID())
        }
    }

    private typealias Displays = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias Values = @convention(c) (Int32, UInt64) -> Unmanaged<CFDictionary>?
    private typealias Rect = @convention(c) (Int32, UInt64) -> CGRect
    private typealias SetReservation = @convention(c) (Int32, UInt64, UInt64, Double, Double, Double, Double) -> Void
    private typealias NeedsSafeArea = @convention(c) (Int32, UInt64) -> Bool
    private typealias SafeArea = @convention(c) (CGDirectDisplayID) -> Bool
    private typealias Height = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Int32>) -> Int32

    static let shared = NativeSpaces()
    let menu: SpaceMenu
    private let slideKey = "LegacyFullscreen.interruptedMenuSlide.v1"
    private(set) var slide: MenuSlide?
    private(set) var slideGeneration: UInt64 = 0
    private(set) var pendingSlide: MenuSlide?
    private let copyDisplays: Displays
    private let copyValues: Values
    private let spaceRect: Rect
    private let setReservation: SetReservation
    private let needsSafeArea: NeedsSafeArea
    private let usesSafeArea: SafeArea
    private let height: Height

    private init?() {
        guard let menu = SpaceMenu.shared,
              let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
                                  RTLD_LAZY | RTLD_LOCAL) else { return nil }
        func symbol<T>(_ name: String, _: T.Type) -> T? {
            guard let address = dlsym(handle, name) else { return nil }
            return unsafeBitCast(address, to: T.self)
        }
        guard let displays = symbol("SLSCopyManagedDisplaySpaces", Displays.self),
              let values = symbol("SLSSpaceCopyValues", Values.self),
              let rect = symbol("SLSSpaceGetRect", Rect.self),
              let set = symbol("SLSSpaceSetEdgeReservation", SetReservation.self),
              let safe = symbol("SLSGetSpaceNeedsSafeAperture", NeedsSafeArea.self),
              let scaled = symbol("SLSDisplayIsSafeAperture", SafeArea.self),
              let height = symbol("SLSGetDisplayMenubarHeight", Height.self) else {
            dlclose(handle)
            return nil
        }
        self.menu = menu
        self.copyDisplays = displays
        self.copyValues = values
        self.spaceRect = rect
        self.setReservation = set
        self.needsSafeArea = safe
        self.usesSafeArea = scaled
        self.height = height
    }

    func panel() -> Panel? {
        guard let screen = NSScreen.screens.first(where: { DisplayLayout($0)?.eligible == true }),
              let id = screen.cgDirectDisplayID, !usesSafeArea(id),
              let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
              let key = CFUUIDCreateString(nil, uuid) as String? else { return nil }
        var value: Int32 = 0
        guard height(id, &value) == 0, value > 0 else { return nil }
        return Panel(id: id, uuid: key, bounds: CGDisplayBounds(id),
                     camera: screen.safeAreaInsets.top, menuHeight: CGFloat(value))
    }

    func homes() -> [Home]? {
        guard let list = copyDisplays(menu.connectionID)?.takeRetainedValue() as? [[String: Any]] else { return nil }
        return Self.parseHomes(list)
    }

    // A missing entry is proof of exit only in a complete snapshot. In particular
    // a fullscreen Space can temporarily lack its UUID during a transition.
    nonisolated static func parseHomes(_ list: [[String: Any]]) -> [Home]? {
        guard !list.isEmpty else { return nil }
        var result: [Home] = []
        for display in list {
            guard let key = display["Display Identifier"] as? String, !key.isEmpty,
                  let current = display["Current Space"] as? [String: Any],
                  let activeID = (current["id64"] as? NSNumber)?.uint64Value,
                  let spaces = display["Spaces"] as? [[String: Any]], !spaces.isEmpty else { return nil }
            for space in spaces {
                guard let type = space["type"] as? NSNumber else { return nil }
                guard type.intValue == 4 else { continue }
                guard let id = (space["id64"] as? NSNumber)?.uint64Value, id > 0,
                      let uuid = space["uuid"] as? String, !uuid.isEmpty else { return nil }
                let pid = (space["pid"] as? NSNumber)?.int32Value ?? 0
                let window = (space["fs_wid"] as? NSNumber)?.uint32Value ?? 0
                result.append(Home(id: id, uuid: uuid, display: key, current: activeID == id,
                                   pid: pid, window: window))
            }
        }
        return result
    }

    func reservedTop(in space: UInt64) -> CGFloat? {
        guard let top = reservedArea(in: space)?["Top"] as? NSNumber, top.doubleValue.isFinite else { return nil }
        return CGFloat(top.doubleValue)
    }

    private func reservedArea(in space: UInt64) -> [String: Any]? {
        guard let values = copyValues(menu.connectionID, space)?.takeRetainedValue() as? [String: Any],
              let manager = values["TileLayoutManager"] as? [String: Any] else { return nil }
        return manager["ReservedArea"] as? [String: Any]
    }

    func reservation(in space: UInt64) -> VerticalReservation? {
        guard let area = reservedArea(in: space),
              let top = area["Top"] as? NSNumber, let bottom = area["Bottom"] as? NSNumber,
              top.doubleValue.isFinite, bottom.doubleValue.isFinite else { return nil }
        return VerticalReservation(top: CGFloat(top.doubleValue), bottom: CGFloat(bottom.doubleValue))
    }

    func layout(_ home: Home, on panel: Panel, tile: UInt64, top: CGFloat) -> SpaceLayout? {
        guard home.window != 0, home.pid > 0, panel.contains(home),
              let frame = WindowControl.geometry(of: home.window, owner: home.pid)?.frame else { return nil }
        let cid = menu.connectionID
        return SpaceLayout(display: panel.bounds, camera: panel.camera, menuHeight: panel.menuHeight,
                           space: spaceRect(cid, home.id), tile: spaceRect(cid, tile), window: frame,
                           reservedTop: top, tileCount: 1, usesCompatibilityMode: needsSafeArea(cid, home.id))
    }

    func setTop(_ value: CGFloat, in space: UInt64) {
        // Ordinary extensions own just the top edge.
        setReservation(menu.connectionID, space, 2, 0, 0, Double(value), 0)
    }

    private func setVertical(_ edges: VerticalReservation, in space: UInt64) {
        // Top (2) and bottom (8) change together. Two writes would resize the
        // document twice and reflow the page even if both landed in one frame.
        setReservation(menu.connectionID, space, 2 | 8, 0, 0, Double(edges.top), Double(edges.bottom))
    }

    func beginSlide(_ lease: SpaceLease, on panel: Panel) -> Bool {
        guard slide == nil, pendingSlide == nil, let edges = reservation(in: lease.space),
              let document = WindowControl.geometry(of: lease.window, owner: lease.pid)?.frame,
              let move = MenuSlide(lease: lease, distance: panel.menuHeight, panel: panel.bounds,
                                   document: document, edges: edges),
              let data = try? PropertyListEncoder().encode(move) else { return false }
        // The native reservation can survive a forced quit. Record exactly
        // what we are about to change before touching the WindowServer.
        UserDefaults.standard.set(data, forKey: slideKey)
        slideGeneration &+= 1
        slide = move
        setVertical(move.shown, in: lease.space)
        return true
    }

    func isExtended(_ lease: SpaceLease) -> Bool {
        guard let edges = reservation(in: lease.space) else { return false }
        if let slide, slide.lease == lease { return edges == slide.shown }
        return edges.top == lease.top
    }

    func endSlide(for lease: SpaceLease) {
        guard let move = slide, move.lease == lease else { return }
        slide = nil
        pendingSlide = move
        if let homes = homes() { recoverSlide(in: homes) }
    }

    func loadInterruptedSlide(leases: [UInt64: SpaceLease]) {
        guard slide == nil, let data = UserDefaults.standard.data(forKey: slideKey) else { return }
        guard let move = try? PropertyListDecoder().decode(MenuSlide.self, from: data),
              move.distance.isFinite, move.distance > 0, move.lease.top < 0,
              move.lease.pinnedToolbar == nil,
              leases[move.lease.space] == move.lease else {
            UserDefaults.standard.removeObject(forKey: slideKey)
            return
        }
        pendingSlide = move
    }

    func recoverSlide(in homes: [Home]) {
        guard let move = pendingSlide else { return }
        let space = move.lease.space
        let home = homes.first { $0.id == space }
        let matches = home?.matches(move.lease) == true
        switch move.recovery(home: home, tiles: matches ? menu.tileIDs(in: space) : nil,
                             edges: matches ? reservation(in: space) : nil) {
        case .retry: return
        case .restore:
            setVertical(move.hidden, in: space)
            guard reservation(in: space) == move.hidden else { return }
        case .discard: break
        }
        pendingSlide = nil
        UserDefaults.standard.removeObject(forKey: slideKey)
    }
}
