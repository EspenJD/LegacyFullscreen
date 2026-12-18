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

    var topReservation: CGFloat? {
        guard tileCount == 1, !usesCompatibilityMode, reservedTop == 0,
              camera > 0, camera < display.height, display == space, tile == space,
              !window.isEmpty, window.minX == display.minX, window.width == display.width,
              window.maxY == display.maxY else { return nil }
        let gap = window.minY - display.minY
        guard gap >= camera, gap <= max(camera + 2, menuHeight),
              gap <= display.height / 10 else { return nil }
        return -gap
    }

    func matches(reservation: CGFloat) -> Bool {
        guard reservation < 0, tileCount == 1, !usesCompatibilityMode,
              display == space, window == display, reservedTop == reservation else { return false }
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

    func owns(space: UInt64, uuid: String, top: CGFloat) -> Bool {
        self.space == space && self.uuid == uuid && self.top == top && top < 0
    }
}
