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
