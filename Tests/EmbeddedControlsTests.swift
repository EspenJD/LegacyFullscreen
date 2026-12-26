import ApplicationServices
import Foundation
import Testing
@testable import LegacyFullscreenKit

struct EmbeddedControlsTests {
    private let panel = CGRect(x: -1512, y: 90, width: 1512, height: 982)
    private let owner = SpaceLease(space: 42, uuid: "original", tile: 43, pid: 7, window: 98, top: -33)
    private let extended = VerticalReservation(top: -33, bottom: 0)

    @Test func batchedToolbarAttributesHandlePerItemErrors() {
        let element = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let other = AXUIElementCreateSystemWide()
        let missing = NSNull()
        var error = AXError.attributeUnsupported
        let unavailable = AXValueCreate(.axError, &error)!
        let enabled = NSNumber(value: true)
        #expect(TrafficLights.button(in: [enabled, unavailable, missing, element]) === element)
        #expect(TrafficLights.button(in: [enabled, missing, element, other]) === element)
        #expect(TrafficLights.button(in: [enabled, unavailable, missing, missing]) == nil)
        #expect(TrafficLights.button(in: [NSNumber(value: false), element, element, other]) == nil)
        #expect(TrafficLights.button(in: [enabled, element]) == nil)
    }

    @Test func communicationFailureStopsAScanButMissingAttributesDoNot() throws {
        try EmbeddedControls.checkTransport(.success)
        try EmbeddedControls.checkTransport(.attributeUnsupported)
        try EmbeddedControls.checkTransport(.noValue)
        #expect(throws: WindowControl.Failure.self) { try EmbeddedControls.checkTransport(.cannotComplete) }
        #expect(throws: WindowControl.Failure.self) { try EmbeddedControls.checkTransport(.apiDisabled) }
    }

    @Test func recognizesACompleteRowInsideTheCoveredBandOnly() {
        let close = CGRect(x: panel.minX + 9, y: panel.minY + 9, width: 16, height: 16)
        let minimize = close.offsetBy(dx: 23, dy: 0)
        let zoom = minimize.offsetBy(dx: 23, dy: 0)
        func row(_ a: CGRect, _ b: CGRect, _ c: CGRect) -> EmbeddedControls? {
            EmbeddedControls(close: a, minimize: b, zoom: c, panel: panel, menuHeight: 33)
        }
        #expect(row(close, minimize, zoom)?.zoom == zoom)
        #expect(row(close, minimize, zoom)?.close == close)
        #expect(row(zoom, minimize, close) == nil)
        #expect(row(close, close, zoom) == nil)
        #expect(row(close, minimize.offsetBy(dx: 0, dy: 1), zoom) == nil)
        #expect(row(close, minimize, zoom.insetBy(dx: 3, dy: 3)) == nil)
        #expect(row(close, minimize, zoom.offsetBy(dx: 400, dy: 0)) == nil)
        for offset in [-32.0, 33.0, 90.0] {
            #expect(row(close.offsetBy(dx: 0, dy: offset), minimize.offsetBy(dx: 0, dy: offset),
                        zoom.offsetBy(dx: 0, dy: offset)) == nil)
        }
    }

    @Test(arguments: [32.0, 33.0, 34.0])
    func transferringTheReservationPreservesTheHeight(distance: CGFloat) throws {
        let move = try #require(MenuSlide(lease: owner, distance: distance, panel: panel,
                                          document: panel, edges: extended))
        #expect(move.hidden == extended)
        #expect(move.shown.top - move.hidden.top == distance)
        #expect(move.shown.bottom == -distance)
        #expect(move.shown.top + move.shown.bottom == extended.top + extended.bottom)
        let encoded = try PropertyListEncoder().encode(move)
        #expect(try PropertyListDecoder().decode(MenuSlide.self, from: encoded) == move)
    }

    @Test func neverBorrowsAReservationOrSlidesAPinnedToolbar() {
        var pinned = owner
        pinned.pinnedToolbar = 123
        #expect(MenuSlide(lease: pinned, distance: 33, panel: panel, document: panel, edges: extended) == nil)
        #expect(MenuSlide(lease: owner, distance: 0, panel: panel, document: panel, edges: extended) == nil)
        #expect(MenuSlide(lease: owner, distance: 500, panel: panel, document: panel, edges: extended) == nil)
        for rect in [panel.offsetBy(dx: 0, dy: 1), panel.insetBy(dx: 0, dy: 33), CGRect.zero] {
            #expect(MenuSlide(lease: owner, distance: 33, panel: panel, document: rect, edges: extended) == nil)
        }
        for edges in [VerticalReservation(top: -33, bottom: 1), .init(top: -34, bottom: 0),
                      .init(top: 0, bottom: -33)] {
            #expect(MenuSlide(lease: owner, distance: 33, panel: panel, document: panel, edges: edges) == nil)
        }
    }

    @Test func recoveryRequiresTheSameWindowTileAndBothEdges() throws {
        let move = try #require(MenuSlide(lease: owner, distance: 33, panel: panel, document: panel, edges: extended))
        let home = NativeSpaces.Home(id: 42, uuid: "original", display: "panel", current: false, pid: 7, window: 98)
        let other = NativeSpaces.Home(id: 42, uuid: "reused", display: "panel", current: true, pid: 7, window: 98)
        let expected = VerticalReservation(top: 0, bottom: -33)
        let otherBottom = VerticalReservation(top: 0, bottom: -32)
        let otherTop = VerticalReservation(top: 1, bottom: -33)
        #expect(move.owns(home: home, tiles: [43], edges: expected))
        #expect(!move.owns(home: other, tiles: [43], edges: move.shown))
        #expect(!move.owns(home: home, tiles: [43, 44], edges: move.shown))
        #expect(!move.owns(home: home, tiles: [44], edges: move.shown))
        #expect(!move.owns(home: home, tiles: [43], edges: otherBottom))
        #expect(!move.owns(home: home, tiles: [43], edges: otherTop))
        #expect(!move.owns(home: home, tiles: [43], edges: nil))
    }

    @Test func incompleteSpaceDataCannotEraseAnInterruptedSlide() throws {
        let move = try #require(MenuSlide(lease: owner, distance: 33, panel: panel, document: panel, edges: extended))
        func home(_ pid: Int32, _ window: UInt32, _ uuid: String = "original") -> NativeSpaces.Home {
            .init(id: 42, uuid: uuid, display: "panel", current: false, pid: pid, window: window)
        }
        for incomplete in [home(0, 98), home(7, 0), home(0, 0)] {
            #expect(move.recovery(home: incomplete, tiles: [43], edges: move.shown) == .retry)
        }
        let original = home(7, 98)
        #expect(move.recovery(home: original, tiles: nil, edges: move.shown) == .retry)
        #expect(move.recovery(home: original, tiles: [], edges: move.shown) == .retry)
        #expect(move.recovery(home: original, tiles: [43], edges: nil) == .retry)
        #expect(move.recovery(home: original, tiles: [43], edges: move.shown) == .restore)
        for other in [nil, home(7, 98, "reused"), home(8, 98), home(7, 99)] {
            #expect(move.recovery(home: other, tiles: [43], edges: move.shown) == .discard)
        }
        #expect(move.recovery(home: original, tiles: [43, 44], edges: move.shown) == .discard)
        #expect(move.recovery(home: original, tiles: [43], edges: move.hidden) == .discard)
        #expect(move.recovery(home: original, tiles: [43], edges: .init(top: 0, bottom: -30)) == .discard)
    }
}
