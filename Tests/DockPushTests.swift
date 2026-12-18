import Testing
@testable import LegacyFullscreenKit

struct DockPushTests {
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
