import AppKit

/// The menu backdrop and the reservation belong to the fullscreen Space.
/// All operations go through our own WindowServer connection.
@MainActor
struct NativeSpaces {
    struct Home {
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
        guard let list = copyDisplays(menu.connectionID)?.takeRetainedValue() as? [[String: Any]],
              !list.isEmpty else { return nil }
        var result: [Home] = []
        for display in list {
            guard let key = display["Display Identifier"] as? String,
                  let current = display["Current Space"] as? [String: Any],
                  let activeID = (current["id64"] as? NSNumber)?.uint64Value,
                  let spaces = display["Spaces"] as? [[String: Any]] else { return nil }
            for space in spaces where (space["type"] as? NSNumber)?.intValue == 4 {
                guard let id = (space["id64"] as? NSNumber)?.uint64Value, id > 0,
                      let uuid = space["uuid"] as? String, !uuid.isEmpty else { continue }
                let pid = (space["pid"] as? NSNumber)?.int32Value ?? 0
                let window = (space["fs_wid"] as? NSNumber)?.uint32Value ?? 0
                result.append(Home(id: id, uuid: uuid, display: key, current: activeID == id,
                                   pid: pid, window: window))
            }
        }
        return result
    }

    func reservedTop(in space: UInt64) -> CGFloat? {
        guard let values = copyValues(menu.connectionID, space)?.takeRetainedValue() as? [String: Any],
              let manager = values["TileLayoutManager"] as? [String: Any],
              let area = manager["ReservedArea"] as? [String: Any],
              let top = area["Top"] as? NSNumber else { return nil }
        return CGFloat(top.doubleValue)
    }

    func layout(_ home: Home, on panel: Panel, tile: UInt64, top: CGFloat) -> SpaceLayout? {
        guard home.window != 0, home.pid > 0, panel.contains(home),
              let records = CGWindowListCopyWindowInfo(.optionIncludingWindow, home.window) as? [[String: Any]],
              let record = records.first,
              (record[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == home.pid,
              (record[kCGWindowNumber as String] as? NSNumber)?.uint32Value == home.window,
              let fields = record[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: fields) else { return nil }
        let cid = menu.connectionID
        return SpaceLayout(display: panel.bounds, camera: panel.camera, menuHeight: panel.menuHeight,
                           space: spaceRect(cid, home.id), tile: spaceRect(cid, tile), window: frame,
                           reservedTop: top, tileCount: 1, usesCompatibilityMode: needsSafeArea(cid, home.id))
    }

    func setTop(_ value: CGFloat, in space: UInt64) {
        // SkyLight's mask is left 1, top 2, right 4, bottom 8. Never write the other edges.
        setReservation(menu.connectionID, space, 2, 0, 0, Double(value), 0)
    }
}
