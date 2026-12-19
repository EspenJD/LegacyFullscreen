import CoreGraphics
import Foundation

/// AppKit windows and external Spaces share the same Dock tuning and monotonic timer.
@MainActor
final class PushRecognizer {
    /// An immediate push is still in the input callback. A timed push owns
    /// the final movement that reached the edge, even if delivery was withheld.
    enum Trigger {
        case current(CGEvent)
        case delayed(CGEvent)

        var location: CGPoint {
            switch self {
            case .current(let event), .delayed(let event): event.location
            }
        }
    }

    private var gesture: DockPush
    private var delay: Int?
    private var deadline: DispatchSourceTimer?
    private var lastMove: CGEvent?
    var reveal: ((Trigger) -> Void)?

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
        if action == .reveal {
            reset()
            reveal?(.current(event))
            return
        }
        lastMove = event.copy()
        if case let .arm(delay) = action { arm(after: delay) }
    }

    func reset() {
        guard gesture.lastMovement != nil || deadline != nil else { return }
        deadline?.cancel()
        deadline = nil
        lastMove = nil
        gesture.exit()
    }

    func deadlineReached(at now: TimeInterval) {
        let action = gesture.timerFired(at: now)
        let move = lastMove
        reset()
        if action == .reveal, let move { reveal?(.delayed(move)) }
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
                self?.deadlineReached(at: now)
            }
        }
        timer.schedule(deadline: time, leeway: .nanoseconds(0))
        deadline = timer
        timer.activate()
    }
}
