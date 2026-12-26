import CoreGraphics
import Foundation

/// WindowServer geometry uses a top-left origin, unlike NSWindow.frame.
/// The visible content starts one menu height below the top of its tile.
struct SpaceLayout: Equatable {
    let display: CGRect
    let camera: CGFloat
    let menuHeight: CGFloat
    let space: CGRect
    let tile: CGRect
    let window: CGRect
    let reservedTop: CGFloat
    let tileCount: Int
    let usesCompatibilityMode: Bool

    private var aligned: Bool {
        tileCount == 1 && !usesCompatibilityMode && camera > 0 && camera < display.height &&
            display == space && !window.isEmpty && window.minX == display.minX &&
            window.width == display.width && window.maxY == display.maxY
    }

    var mayHavePinnedToolbar: Bool {
        let gap = window.minY - display.minY
        return aligned && reservedTop == 0 && tile == space &&
            gap >= camera + 12 && gap < max(camera + 2, menuHeight) + display.height / 3
    }

    var topReservation: CGFloat? { reservation(including: nil) }

    // A permanently visible AppKit toolbar occupies its own window directly
    // above the document. Only remove the gap above that pair.
    func reservation(including toolbar: CGRect?) -> CGFloat? {
        guard aligned, reservedTop == 0, tile == space else { return nil }
        if let toolbar {
            guard mayHavePinnedToolbar, validToolbar(toolbar), toolbar.maxY == window.minY else { return nil }
        }
        let gap = (toolbar ?? window).minY - display.minY
        guard gap >= camera, gap <= max(camera + 2, menuHeight),
              gap <= display.height / 10 else { return nil }
        return -gap
    }

    private func validToolbar(_ frame: CGRect) -> Bool {
        frame.minX == display.minX && frame.width == display.width &&
            frame.height >= 12 && frame.height < display.height / 3
    }

    func matches(reservation: CGFloat, toolbar: CGRect? = nil) -> Bool {
        guard aligned, reservation < 0, reservedTop == reservation else { return false }
        if window != display {
            // While the menu is visible only the toolbar can be lower.
            guard let toolbar, validToolbar(toolbar), window.minY == display.minY + toolbar.height,
                  toolbar.minY == display.minY || toolbar.minY == display.minY + menuHeight else { return false }
        }
        return tile == CGRect(x: display.minX, y: display.minY + reservation,
                              width: display.width, height: display.height - reservation)
    }
}

/// A Space can survive a controller crash. Match both the Space and its actual
/// owner before reclaiming it. IDs alone can be reused when the user logs in.
struct SpaceLease: Codable, Equatable {
    let space: UInt64
    let uuid: String
    let tile: UInt64
    let pid: Int32
    let window: UInt32
    let top: CGFloat
    // Absent in older journals and automatic entries.
    var requested: Bool? = nil
    var pinnedToolbar: CGWindowID? = nil

    func owns(space: UInt64, uuid: String, top: CGFloat) -> Bool {
        self.space == space && self.uuid == uuid && self.top == top && top < 0
    }

    enum Ownership { case unknown, lost, confirmed }

    func ownership(home: NativeSpaces.Home?, tiles: [UInt64]?) -> Ownership {
        guard let home, home.id == space, home.uuid == uuid else { return .lost }
        guard home.pid > 0, home.window != 0 else { return .unknown }
        guard home.matches(self) else { return .lost }
        guard let tiles, !tiles.isEmpty else { return .unknown }
        return tiles == [tile] ? .confirmed : .lost
    }

    /// Never clear another window's reservation. A zero top can mean that
    /// only the backdrop still needs restoring after an interrupted cleanup.
    func release(home: NativeSpaces.Home?, tiles: [UInt64]?, readTop: () -> CGFloat?,
                 clearTop: () -> Void, restoreBackdrop: () -> Bool) -> Bool {
        switch ownership(home: home, tiles: tiles) {
        case .unknown: return false
        case .lost: return true
        case .confirmed: break
        }
        guard let current = readTop() else { return false }
        if current != 0 {
            guard owns(space: space, uuid: uuid, top: current) else { return true }
            clearTop()
            guard readTop() == 0 else { return false }
        }
        return restoreBackdrop()
    }
}

struct VerticalReservation: Equatable {
    let top: CGFloat
    let bottom: CGFloat
}

/// Move a single fullscreen tile without changing its height. Only a window
/// with verified controls inside its document needs this during a reveal.
struct MenuSlide: Codable, Equatable {
    let lease: SpaceLease
    let distance: CGFloat

    var hidden: VerticalReservation { .init(top: lease.top, bottom: 0) }
    var shown: VerticalReservation { .init(top: lease.top + distance, bottom: -distance) }

    init?(lease: SpaceLease, distance: CGFloat, panel: CGRect, document: CGRect, edges: VerticalReservation) {
        guard lease.pinnedToolbar == nil, lease.top < 0, document == panel, !panel.isEmpty,
              distance > 0, distance <= panel.height / 10,
              edges == VerticalReservation(top: lease.top, bottom: 0) else { return nil }
        self.lease = lease
        self.distance = distance
    }

    func owns(home: NativeSpaces.Home, tiles: [UInt64]?, edges: VerticalReservation?) -> Bool {
        home.matches(lease) && tiles == [lease.tile] && edges == shown
    }

    enum Recovery { case retry, restore, discard }

    /// Missing transition data is different from a definite change of owner.
    /// Never interpret an unreadable reservation as a completed restoration.
    func recovery(home: NativeSpaces.Home?, tiles: [UInt64]?, edges: VerticalReservation?) -> Recovery {
        switch lease.ownership(home: home, tiles: tiles) {
        case .lost: return .discard
        case .unknown: return .retry
        case .confirmed:
            guard let edges else { return .retry }
            return edges == shown ? .restore : .discard
        }
    }
}

/// AX accepts the request before the fullscreen Space exists. Match only the
/// requested window during that transition, even when one app has many Spaces.
struct FullscreenRequest: Equatable {
    let pid: Int32
    let window: CGWindowID
    let issued: TimeInterval

    func matches(_ home: NativeSpaces.Home, now: TimeInterval) -> Bool {
        window != 0 && home.window == window && home.pid == pid && now >= issued && now - issued < 3
    }
}
