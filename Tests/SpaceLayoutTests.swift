import Foundation
import Testing
@testable import LegacyFullscreenKit

struct SpaceLayoutTests {
    // The internal panel need not be the primary screen or have origin zero.
    private let panel = CGRect(x: -1512, y: 90, width: 1512, height: 982)

    private func layout(gap: CGFloat = 33, top: CGFloat = 0, count: Int = 1, scaled: Bool = false,
                        space: CGRect? = nil, tile: CGRect? = nil, frame: CGRect? = nil) -> SpaceLayout {
        SpaceLayout(display: panel, camera: 32, menuHeight: 33,
                    space: space ?? panel, tile: tile ?? panel,
                    window: frame ?? CGRect(x: panel.minX, y: panel.minY + gap,
                                             width: panel.width, height: panel.height - gap),
                    reservedTop: top, tileCount: count, usesCompatibilityMode: scaled)
    }

    @Test(arguments: [32.0, 33.0, 34.0])
    func counteractsOnlyTheMeasuredMenuGap(gap: Double) {
        #expect(layout(gap: gap).topReservation == CGFloat(-gap))
        let expanded = CGRect(x: panel.minX, y: panel.minY - gap,
                              width: panel.width, height: panel.height + gap)
        let result = layout(gap: 0, top: -gap, tile: expanded)
        #expect(result.matches(reservation: -gap))
        #expect(result.topReservation == nil)
        #expect(!layout(gap: gap, top: -gap, tile: expanded).matches(reservation: -gap))
    }

    @Test func rejectsUnrelatedLayoutsAndExistingReservations() {
        let narrow = panel.insetBy(dx: 1, dy: 0)
        for candidate in [
            layout(count: 0), layout(count: 2), layout(scaled: true), layout(top: 12),
            layout(top: -33), layout(gap: 0), layout(gap: 29), layout(gap: 41),
            layout(space: narrow), layout(tile: narrow), layout(frame: .zero),
            layout(frame: layout().window.offsetBy(dx: 0, dy: 1)),
            layout(frame: layout().window.insetBy(dx: 1, dy: 0))
        ] {
            #expect(candidate.topReservation == nil)
        }
    }

    @Test(arguments: [32.0, 52.0, 66.0, 88.0])
    func pinnedToolbarsKeepTheirHeightAndOnlyRemoveTheCameraGap(height: CGFloat) {
        let bar = CGRect(x: panel.minX, y: panel.minY + 33, width: panel.width, height: height)
        let initial = layout(gap: 33 + height)
        #expect(initial.mayHavePinnedToolbar)
        #expect(initial.topReservation == nil)
        #expect(initial.reservation(including: bar) == -33)
        #expect(initial.reservation(including: bar.insetBy(dx: 1, dy: 0)) == nil)
        #expect(initial.reservation(including: bar.offsetBy(dx: 0, dy: 1)) == nil)
        #expect(initial.reservation(including: bar.offsetBy(dx: 1, dy: 0)) == nil)
        #expect(layout(gap: height + 40).reservation(including: bar.offsetBy(dx: 0, dy: 7)) == nil)
        #expect(layout(gap: height + 33, count: 2).reservation(including: bar) == nil)
        #expect(layout(gap: height + 33, scaled: true).reservation(including: bar) == nil)
        let expanded = CGRect(x: panel.minX, y: panel.minY - 33,
                              width: panel.width, height: panel.height + 33)
        let result = layout(gap: height, top: -33, tile: expanded)
        #expect(result.matches(reservation: -33, toolbar: bar.offsetBy(dx: 0, dy: -33)))
        #expect(result.matches(reservation: -33, toolbar: bar))
        #expect(!result.matches(reservation: -33, toolbar: bar.offsetBy(dx: 0, dy: -10)))
        #expect(!result.matches(reservation: -33, toolbar: bar.insetBy(dx: 0, dy: 1)))
        #expect(!result.matches(reservation: -33))
    }

    @Test func rejectsReusedSpaceAndAnotherTopReservation() throws {
        let claim = SpaceLease(space: 13, uuid: "A", tile: 14, pid: 18, window: 73, top: -33)
        let encoded = try PropertyListEncoder().encode(claim)
        let restored = try PropertyListDecoder().decode(SpaceLease.self, from: encoded)
        #expect(restored.owns(space: 13, uuid: "A", top: -33))
        #expect(!restored.owns(space: 13, uuid: "B", top: -33))
        #expect(!restored.owns(space: 13, uuid: "A", top: -32))
        #expect(!restored.owns(space: 27, uuid: "A", top: -33))
    }

    @Test func shortcutsOnlyActOnWindowsCenteredOnThePanel() {
        #expect(WindowControl.belongsToPanel(panel.insetBy(dx: 50, dy: 90), panel: panel))
        #expect(!WindowControl.belongsToPanel(panel.offsetBy(dx: 1510, dy: 0), panel: panel))
        #expect(!WindowControl.belongsToPanel(.zero, panel: panel))
    }

    @Test func shortcutRequestsExpireAndNeverSelectAnotherWindow() {
        let request = FullscreenRequest(pid: 41, window: 174, issued: 25)
        func home(pid: Int32 = 41, window: UInt32 = 174) -> NativeSpaces.Home {
            .init(id: 4, uuid: "A", display: "D", current: true, pid: pid, window: window)
        }
        #expect(request.matches(home(), now: 25))
        #expect(request.matches(home(), now: 27.999))
        #expect(!request.matches(home(), now: 24))
        #expect(!request.matches(home(), now: 28))
        #expect(!request.matches(home(pid: 40), now: 26))
        #expect(!request.matches(home(window: 175), now: 26))
        #expect(!request.matches(home(window: 0), now: 26))
        #expect(!FullscreenRequest(pid: 41, window: 0, issued: 25).matches(home(window: 0), now: 26))
    }

    @Test func positionsOnlyTheDetachedControlsRow() {
        func destination(_ rect: CGRect, fromKeyboard: Bool = false) -> CGPoint? {
            TrafficLights.Move(from: rect, on: panel, menuHeight: 33, fromKeyboard: fromKeyboard)?.shown.origin
        }
        for height in [32, 66, 88] {
            let bar = CGRect(origin: panel.origin, size: CGSize(width: panel.width, height: CGFloat(height)))
            #expect(destination(bar) == CGPoint(x: panel.minX, y: panel.minY + 33))
            #expect(destination(bar.offsetBy(dx: 0, dy: -1)) == nil)
            let parked = bar.offsetBy(dx: 0, dy: -bar.height)
            #expect(destination(parked) == nil)
            #expect(destination(parked, fromKeyboard: true) == destination(bar))
            #expect(destination(parked.offsetBy(dx: 0, dy: 1), fromKeyboard: true) == nil)
            #expect(destination(bar.offsetBy(dx: 0, dy: 33)) == nil)
            #expect(destination(bar.offsetBy(dx: 1, dy: 0)) == nil)
            #expect(destination(bar.insetBy(dx: 20, dy: 0)) == nil)
        }
        #expect(destination(panel) == nil)
        #expect(destination(.zero) == nil)
    }

    @Test func restoresZenAndParkedToolbarsOnlyWhileStillAtOurDestination() throws {
        let row = CGRect(origin: panel.origin, size: CGSize(width: panel.width, height: 68))
        let shown = row.offsetBy(dx: 0, dy: 33)
        for parked in [false, true] {
            let original = parked ? row.offsetBy(dx: 0, dy: -row.height) : row
            let move = try #require(TrafficLights.Move(from: original, on: panel,
                                                       menuHeight: 33, fromKeyboard: parked))
            #expect(move.shown == shown)
            #expect(move.restorePoint(for: shown) == original.origin)
            #expect(move.restorePoint(for: original) == nil)
            #expect(move.restorePoint(for: shown.offsetBy(dx: 0, dy: 1)) == nil)
            #expect(move.restorePoint(for: shown.insetBy(dx: 1, dy: 0)) == nil)
        }
    }

    @Test func pendingMovesBelongToOneWindowInOneSpace() {
        let lease = SpaceLease(space: 42, uuid: "original", tile: 43, pid: 7, window: 98, top: -33)
        func home(space: UInt64 = 42, uuid: String = "original", pid: Int32 = 7,
                  window: UInt32 = 98) -> NativeSpaces.Home {
            .init(id: space, uuid: uuid, display: "display", current: true, pid: pid, window: window)
        }
        #expect(home().matches(lease))
        #expect(!home(space: 44).matches(lease))
        #expect(!home(uuid: "new").matches(lease))
        #expect(!home(pid: 8).matches(lease))
        #expect(!home(window: 99).matches(lease))
    }
}
