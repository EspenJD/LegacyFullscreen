import CoreGraphics
import Dispatch
import Testing
@testable import LegacyFullscreenKit

struct DockPushTests {
    @Test func adoptsNativeDwellWithoutMistakingAnOldHideForAnOpening() {
        // Two successive physical reveals in the same fullscreen browser.
        // The second completed without ever setting the display override.
        #expect(TopEdgeReveal.hidden.openedNatively(previous: 0, current: 0.075))
        #expect(TopEdgeReveal.hidden.openedNatively(previous: 1, current: 1))
        #expect(!TopEdgeReveal.hidden.openedNatively(previous: 0, current: 0))
        for phase in [TopEdgeReveal.pointer, .keyboard, .native] {
            #expect(!phase.openedNatively(previous: 0, current: 0.5))
        }
        #expect(!TopEdgeReveal.retracting.openedNatively(previous: 1, current: 1))
        #expect(!TopEdgeReveal.retracting.openedNatively(previous: 0.624, current: 0.436))
        #expect(TopEdgeReveal.retracting.openedNatively(previous: 0.436, current: 0.62))
    }

    @Test func returningDuringRetractionRequiresAnotherPush() {
        for phase in [TopEdgeReveal.hidden, .retracting] {
            #expect(phase.acceptsPush)
            #expect(!phase.ownsOverride)
        }
        for phase in [TopEdgeReveal.pointer, .keyboard] {
            #expect(!phase.acceptsPush)
            #expect(phase.ownsOverride)
        }
        #expect(!TopEdgeReveal.native.acceptsPush)
        #expect(!TopEdgeReveal.native.ownsOverride)
    }

    @Test func aHeldDropdownKeepsHoverUntilEscape() {
        var menu = MenuObservation()
        let start = ContinuousClock.now
        #expect(menu.sample(1, during: .retracting, at: start) == .wait)
        #expect(menu.sample(1, during: .retracting, at: start + .milliseconds(80)) == .wait)
        #expect(menu.sample(1, during: .retracting, at: start + .milliseconds(160)) == .tracking)
        #expect(!TopEdgeReveal.tracking.acceptsPush)
        #expect(!TopEdgeReveal.tracking.ownsOverride)
        #expect(menu.sample(1, during: .tracking, at: start + .seconds(6)) == .wait)
        #expect(menu.sample(0, during: .tracking, at: start + .seconds(7)) == .finished)
    }

    @Test func rapidReturnDistinguishesClosingFromReopening() {
        var menu = MenuObservation()
        let start = ContinuousClock.now
        #expect(menu.sample(1, during: .retracting, at: start) == .wait)
        #expect(menu.sample(0.78, during: .retracting, at: start + .milliseconds(40)) == .wait)
        #expect(menu.sample(0.45, during: .retracting, at: start + .milliseconds(80)) == .wait)
        #expect(menu.sample(0.62, during: .retracting, at: start + .milliseconds(96)) == .adopt)
        #expect(menu.sample(0, during: .native, at: start + .seconds(1)) == .finished)
        #expect(menu.sample(0, during: .hidden, at: start + .seconds(2)) == .wait)
        #expect(menu.sample(0.2, during: .hidden, at: start + .seconds(3)) == .adopt)
    }

    @Test func cursorCoalescesAgainstTheLastDeliveredMove() {
        var cursor = TopEdgeCursor()
        let start = DispatchTime(uptimeNanoseconds: 1_000_000_000)
        let edge = CGPoint(x: 580, y: 0)
        #expect(cursor.hold(edge, at: start) == .zero)
        cursor.passed(at: start)
        #expect(cursor.hold(CGPoint(x: 580, y: 4), at: start + .milliseconds(1)) == .milliseconds(39))
        #expect(cursor.hold(edge, at: start + .milliseconds(6)) == .milliseconds(34))
        #expect(cursor.position == edge)
        #expect(cursor.hold(edge, at: start + .milliseconds(18)) == nil)
        #expect(cursor.hold(CGPoint(x: 583, y: 0), at: start + .milliseconds(40)) == .zero)
        cursor.passed(at: start + .milliseconds(45))
        #expect(cursor.position == nil)
    }

    @Test func leavingCancelsThePendingPositionAndStartsANewInterval() {
        var cursor = TopEdgeCursor()
        let start = DispatchTime(uptimeNanoseconds: 1_000_000_000)
        cursor.passed(at: start)
        #expect(cursor.hold(.zero, at: start + .milliseconds(15)) == .milliseconds(25))
        cursor.passed(at: start + .milliseconds(24))
        #expect(cursor.position == nil)
        #expect(cursor.hold(.zero, at: start + .milliseconds(40)) == .milliseconds(24))
    }

    @Test func menuAgentCanReadTheCursorDuringASlowApproach() {
        var cursor = TopEdgeCursor()
        let lastPassed = DispatchTime(uptimeNanoseconds: 1_000_000_000)
        cursor.passed(at: lastPassed)
        // Replay the 5 → 4 → 3 → 2 pt approach. On the built-in display the
        // system handled the 5 pt move when the input had already reached 2.
        for (ms, depth) in [(8, 4), (18, 3), (29, 2)] {
            let point = CGPoint(x: 580, y: depth)
            let remaining = cursor.hold(point, at: lastPassed + .milliseconds(ms))
            #expect(remaining == .milliseconds(40 - ms))
            #expect(cursor.position == point)
        }
        #expect(cursor.hold(.zero, at: lastPassed + .milliseconds(49)) == .zero)
    }

    @Test func onlyTheOutermostPointCountsAsAPush() {
        let panel = CGRect(x: -1512, y: 90, width: 1512, height: 982)
        func region(_ depth: CGFloat) -> TopEdgeRegion {
            TopEdgeRegion(CGPoint(x: panel.midX, y: panel.minY + depth), on: panel)
        }
        #expect(region(-0.1) == .outside)
        #expect(region(0) == .edge)
        #expect(region(0.9) == .edge)
        #expect(region(1) == .hover)
        #expect(region(4.8) == .hover)
        #expect(region(5) == .outside)
        #expect(TopEdgeRegion(CGPoint(x: panel.maxX, y: panel.minY), on: panel) == .outside)
    }

    private func movement(at milliseconds: UInt64, x: CGFloat = 580) throws -> CGEvent {
        let move = try #require(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
            mouseCursorPosition: CGPoint(x: x, y: 0), mouseButton: .left))
        move.timestamp = milliseconds * 1_000_000
        move.setIntegerValueField(.mouseEventDeltaY, value: -4)
        return move
    }

    @MainActor private func recognizer(delay: Int) -> PushRecognizer {
        PushRecognizer(delay: delay) { .init(preferences: [:], overrideMilliseconds: $0) }
    }

    @Test @MainActor func forwardedPushKeepsOnlyTheOriginalLocation() throws {
        let push = recognizer(delay: 250)
        var triggers: [PushRecognizer.Trigger] = []
        push.reveal = { triggers.append($0) }
        for time: UInt64 in [0, 60, 120] { push.move(try movement(at: time), withholding: false) }
        let last = try movement(at: 190, x: 635)
        push.move(last, withholding: false)
        last.location = .zero
        push.deadlineReached(at: 0.25)
        push.deadlineReached(at: 0.26)
        #expect(triggers.count == 1)
        guard case let .forwarded(location) = triggers.first else {
            Issue.record("An already delivered event must never be reposted.")
            return
        }
        #expect(location == CGPoint(x: 635, y: 0))
    }

    @Test @MainActor func timedPushUsesTheLastWithheldMovementOnce() throws {
        let push = recognizer(delay: 250)
        var triggers: [PushRecognizer.Trigger] = []
        push.reveal = { triggers.append($0) }
        for time: UInt64 in [0, 60, 120] { push.move(try movement(at: time), withholding: true) }
        let last = try movement(at: 190, x: 581)
        push.move(last, withholding: true)
        // Mimic the position seen by a separate cursor query. Relative input
        // can reach the edge before any movement there has been delivered.
        last.location = CGPoint(x: 580, y: 5)
        #expect(triggers.isEmpty)
        push.deadlineReached(at: 0.250)
        push.deadlineReached(at: 0.251)
        #expect(triggers.count == 1)
        guard case let .delayed(held) = triggers.first else {
            Issue.record("Missing the last withheld movement")
            return
        }
        #expect(held.location == CGPoint(x: 581, y: 0))
        #expect(held.timestamp == 190_000_000)
        #expect(held.getIntegerValueField(.mouseEventDeltaY) == -4)
    }

    @Test @MainActor func cancelledOrExpiredPushCannotDeliverAStaleMove() throws {
        let push = recognizer(delay: 250)
        var count = 0
        push.reveal = { _ in count += 1 }
        push.move(try movement(at: 0), withholding: true)
        push.deadlineReached(at: 0.25)
        for time: UInt64 in [500, 560, 620, 680] { push.move(try movement(at: time), withholding: true) }
        push.reset()
        push.deadlineReached(at: 0.75)
        for time: UInt64 in [1000, 1060, 1120, 1180] { push.move(try movement(at: time), withholding: true) }
        push.updateDelay(500)
        push.deadlineReached(at: 1.25)
        #expect(count == 0)
    }

    @Test @MainActor func aClickBetweenMovementAndExpiryCancelsThePreClickPush() throws {
        for button in [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown] {
            let push = recognizer(delay: 250)
            var count = 0
            push.reveal = { _ in count += 1 }
            for time: UInt64 in [0, 60, 120, 190] {
                push.move(try movement(at: time), withholding: true)
            }
            #expect(!push.cancelForButtonDown(.mouseMoved))
            #expect(push.cancelForButtonDown(button))
            push.deadlineReached(at: 0.25)
            #expect(count == 0)
        }
    }

    @Test @MainActor func zeroDelayUsesTheCurrentEventWithoutReposting() throws {
        let push = recognizer(delay: 0)
        var triggers: [PushRecognizer.Trigger] = []
        push.reveal = { triggers.append($0) }
        let original = try movement(at: 500)
        push.move(original, withholding: true)
        push.deadlineReached(at: 0.501)
        #expect(triggers.count == 1)
        guard case let .current(event) = triggers.first else {
            Issue.record("Immediate push must pass through")
            return
        }
        #expect(event === original)
    }

    @Test func dockSettingsAndCustomDuration() {
        let values: [String: Any] = ["digduration-duration": "0.4", "digduration-perframe": 0.08,
                                     "digduration-angle": 18]
        let match = DockPush.Tuning(preferences: values, overrideMilliseconds: nil)
        #expect(match == .init(duration: Double(Float(0.4)), maximumGap: Double(Float(0.08)), driftLimit: 18))
        let custom = DockPush.Tuning(preferences: values, overrideMilliseconds: 140)
        #expect(custom == .init(duration: 0.14, maximumGap: match.maximumGap, driftLimit: match.driftLimit))
        let invalid: [String: Any] = ["digduration-duration": "-1", "digduration-perframe": "nan",
                                      "digduration-angle": "invalid"]
        #expect(DockPush.Tuning(preferences: invalid, overrideMilliseconds: nil) == .init())
    }

    @Test func expirationUsesTheLastMovementEvenIfThePushStopped() {
        var push = DockPush(tuning: .init())
        _ = push.move(at: 0, dx: 0, dy: -4)
        _ = push.move(at: 0.08, dx: 0, dy: -3)
        _ = push.move(at: 0.16, dx: 0, dy: -1)
        #expect(push.timerFired(at: 0.25) == .reveal)
        #expect(push.timerFired(at: 0.261) == .hold)
        #expect(push.move(at: 0.1, dx: 0, dy: -10) == .arm(after: 0.25))
    }

    @Test func stationaryPointerStaysHidden() {
        var push = DockPush(tuning: .init())
        #expect(push.move(at: 0, dx: 0, dy: -40) == .arm(after: 0.25))
        #expect(push.timerFired(at: 0.25) == .hold)
        #expect(push.move(at: 3, dx: 0, dy: -1) == .arm(after: 0.25))
    }

    @Test func steadyPushRevealsEvenBetweenSamples() {
        var push = DockPush(tuning: .init())
        _ = push.move(at: 4, dx: 24, dy: -1)
        for i in 1...4 {
            #expect(push.move(at: 4 + Double(i) * 0.05, dx: 1, dy: -3) == .hold)
        }
        #expect(push.timerFired(at: 4.25) == .reveal)
    }

    @Test func checksPreviousSlopeInsteadOfAtanOrPhysicalDistance() {
        var push = DockPush(tuning: .init())
        _ = push.move(at: 0, dx: 0, dy: -1)
        #expect(push.move(at: 0.02, dx: 45, dy: -100) == .hold)
        #expect(push.move(at: 0.04, dx: 0, dy: -100) == .arm(after: 0.25))
        #expect(push.move(at: 0.06, dx: -43, dy: -100) == .hold)
        #expect(push.move(at: 0.08, dx: 0, dy: -1) == .hold)
    }

    @Test func gapIsStrictAndRearmsFromLastSample() {
        var push = DockPush(tuning: .init())
        _ = push.move(at: 0, dx: 0, dy: 0)
        #expect(push.move(at: 0.1, dx: 0, dy: -1) == .hold)
        #expect(push.move(at: 0.201, dx: 0, dy: -1) == .arm(after: 0.25))
        #expect(push.timerFired(at: 0.451) == .hold)
        push.exit()
        #expect(push.timerFired(at: 0.452) == .hold)
        #expect(push.move(at: 0.46, dx: 0, dy: -1) == .arm(after: 0.25))
    }

    @Test func zeroDelayAndZeroNormal() {
        var instant = DockPush(tuning: .init(duration: 0))
        #expect(instant.move(at: 1, dx: 0, dy: 0) == .reveal)
        var push = DockPush(tuning: .init())
        _ = push.move(at: 0, dx: 0, dy: 0)
        _ = push.move(at: 0.04, dx: 40, dy: 0)
        #expect(push.move(at: 0.05, dx: 0, dy: -1) == .hold)
        #expect(push.move(at: 0.08, dx: 0, dy: -1) == .arm(after: 0.25))
    }
}
