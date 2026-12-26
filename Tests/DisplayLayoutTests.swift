import AppKit
import Testing
@testable import LegacyFullscreenKit

struct DisplayLayoutTests {
    private let bounds = CGRect(x: -1512, y: 144, width: 1512, height: 982)
    private let left = CGRect(x: -1512, y: 1094, width: 663.5, height: 32)
    private let right = CGRect(x: -663.5, y: 1094, width: 663.5, height: 32)

    private var panel: DisplayLayout {
        DisplayLayout(bounds: bounds, inset: 32, builtIn: true, mirrored: false, leading: left, trailing: right)
    }

    @Test(arguments: [32.0, 33.0, 34.0])
    func fullWidthOnAnOffsetInternalDisplay(missing: Double) {
        var proposed = bounds
        proposed.size.height -= missing
        #expect(panel.extendedFrame(for: proposed) == bounds)
    }

    @Test func ordinaryWindowsAndSplitViewKeepTheirProposal() {
        var fullWidth = bounds
        fullWidth.size.height -= 33
        var tile = fullWidth
        tile.size.width /= 2
        for proposal in [bounds, tile, tile.offsetBy(dx: tile.width, dy: 0),
                         fullWidth.offsetBy(dx: 1, dy: 0), fullWidth.offsetBy(dx: 0, dy: 1),
                         fullWidth.insetBy(dx: 0, dy: 2), bounds.insetBy(dx: 10, dy: 10), .zero] {
            #expect(panel.extendedFrame(for: proposal) == nil)
        }
        for missing in [31.0, 35.0, 48.0] {
            var proposal = bounds
            proposal.size.height -= missing
            #expect(panel.extendedFrame(for: proposal) == nil)
        }
    }

    @Test func rejectsExternalMirroredMissingAndMalformedCameraAreas() {
        for other in [
            DisplayLayout(bounds: bounds, inset: 32, builtIn: false, mirrored: false, leading: left, trailing: right),
            DisplayLayout(bounds: bounds, inset: 32, builtIn: true, mirrored: true, leading: left, trailing: right),
            DisplayLayout(bounds: bounds, inset: 0, builtIn: true, mirrored: false, leading: nil, trailing: nil),
            DisplayLayout(bounds: bounds, inset: 32, builtIn: true, mirrored: false, leading: nil, trailing: right),
            DisplayLayout(bounds: bounds, inset: 32, builtIn: true, mirrored: false, leading: left, trailing: left),
            DisplayLayout(bounds: bounds, inset: 32, builtIn: true, mirrored: false,
                          leading: left.offsetBy(dx: 0, dy: -2), trailing: right)
        ] {
            #expect(!other.eligible)
        }
    }

    @Test func restoringAfterUnplugKeepsTitleBarOnTheRemainingDisplay() {
        let normal = CGRect(x: -1480, y: 500, width: 800, height: 500)
        let screen = CGRect(origin: .zero, size: bounds.size)
        let visible = CGRect(x: 0, y: 70, width: 1512, height: 879)
        #expect(DisplayLayout.restoredFrame(normal, from: bounds, to: bounds, visible: bounds) == normal)
        #expect(DisplayLayout.restoredFrame(normal, from: bounds, to: screen, visible: visible)
                == CGRect(x: 32, y: 356, width: 800, height: 500))
        let large = CGRect(x: -1650, y: 400, width: 1660, height: 930)
        let restored = DisplayLayout.restoredFrame(large, from: bounds, to: screen, visible: visible)
        #expect(restored.size == large.size)
        #expect(restored.minX == visible.minX)
        #expect(restored.maxY == visible.maxY)
    }
}
