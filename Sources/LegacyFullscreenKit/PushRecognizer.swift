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
        case forwarded(CGPoint)

        var location: CGPoint {
            switch self {
            case .current(let event), .delayed(let event): event.location
            case .forwarded(let point): point
            }
        }
    }

    private var gesture: DockPush
    private var delay: Int?
    private let tuningForDelay: (Int?) -> DockPush.Tuning
    private var deadline: DispatchSourceTimer?
    private var lastMove: Trigger?
    var reveal: ((Trigger) -> Void)?

    init(delay: Int?, tuning: @escaping (Int?) -> DockPush.Tuning = DockPush.Tuning.system) {
        self.delay = delay
        tuningForDelay = tuning
        gesture = DockPush(tuning: tuning(delay))
    }

    func updateDelay(_ delay: Int?) {
        guard self.delay != delay else { return }
        self.delay = delay
        let tuning = tuningForDelay(delay)
        guard gesture.tuning != tuning else { return }
        reset()
        gesture = DockPush(tuning: tuning)
    }

    func move(_ event: CGEvent, withholding: Bool) {
        let action = gesture.move(at: Double(event.timestamp) / 1_000_000_000,
                                  dx: event.getIntegerValueField(.mouseEventDeltaX),
                                  dy: event.getIntegerValueField(.mouseEventDeltaY))
        if action == .reveal {
            reset()
            reveal?(.current(event))
            return
        }
        // Local monitors and already-visible menus forward the original movement.
        // Only a withheld event can ever need to be replayed.
        lastMove = withholding ? event.copy().map(Trigger.delayed) : .forwarded(event.location)
        if case let .arm(delay) = action { arm(after: delay) }
    }

    func reset() {
        guard gesture.lastMovement != nil || deadline != nil else { return }
        deadline?.cancel()
        deadline = nil
        lastMove = nil
        gesture.exit()
    }

    func cancelForButtonDown(_ type: CGEventType) -> Bool {
        guard type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown else { return false }
        reset()
        return true
    }

    func deadlineReached(at now: TimeInterval) {
        let action = gesture.timerFired(at: now)
        let move = lastMove
        reset()
        if action == .reveal, let move { reveal?(move) }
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
