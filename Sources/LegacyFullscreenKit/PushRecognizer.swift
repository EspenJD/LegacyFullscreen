import CoreGraphics
import Foundation

/// AppKit windows and external Spaces share the same Dock tuning and monotonic timer.
@MainActor
final class PushRecognizer {
    private var gesture: DockPush
    private var delay: Int?
    private var deadline: DispatchSourceTimer?
    var reveal: (() -> Void)?

    init(delay: Int?) {
        self.delay = delay
        gesture = DockPush(tuning: .system(overrideMilliseconds: delay))
    }

    func updateDelay(_ delay: Int?) {
        guard self.delay != delay else { return }
        self.delay = delay
        let tuning = DockPush.Tuning.system(overrideMilliseconds: delay)
        guard gesture.tuning != tuning else { return }
        reset()
        gesture = DockPush(tuning: tuning)
    }

    func move(_ event: CGEvent) {
        let action = gesture.move(at: Double(event.timestamp) / 1_000_000_000,
                                  dx: event.getIntegerValueField(.mouseEventDeltaX),
                                  dy: event.getIntegerValueField(.mouseEventDeltaY))
        switch action {
        case .reveal: reveal?()
        case .hold: break
        case let .arm(delay): arm(after: delay)
        }
    }

    func reset() {
        guard gesture.lastMovement != nil || deadline != nil else { return }
        deadline?.cancel()
        deadline = nil
        gesture.exit()
    }

    private func arm(after seconds: Double) {
        // Restart from dispatch time. Gap and drift checks use event timestamps.
        let time = DispatchTime.now() + .nanoseconds(Int(seconds * 1_000_000_000))
        if let deadline {
            deadline.schedule(deadline: time, leeway: .nanoseconds(0))
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                let now = Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
                guard let self, self.gesture.timerFired(at: now) == .reveal else { return }
                self.reveal?()
            }
        }
        timer.schedule(deadline: time, leeway: .nanoseconds(0))
        deadline = timer
        timer.activate()
    }
}
