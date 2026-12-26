import CoreGraphics
import Foundation

/// Time only the recognizer. The events never enter the system event stream.
@main
@MainActor
struct PushBenchmark {
    static func main() {
        let events = (0..<250).map { index -> CGEvent in
            let point = CGPoint(x: index, y: 0)
            guard let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                                      mouseCursorPosition: point, mouseButton: .left) else {
                fatalError("Could not create a pointer sample")
            }
            event.timestamp = UInt64(index) * 1_000_000
            event.setIntegerValueField(.mouseEventDeltaY, value: -4)
            return event
        }
        let gestures = 2_000
        func trial(withholding: Bool) -> Double {
            let push = PushRecognizer(delay: 250, tuning: { _ in .init() })
            var reveals = 0
            push.reveal = { trigger in
                precondition(trigger.location == CGPoint(x: 249, y: 0))
                reveals += 1
            }
            let start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<gestures {
                for event in events { push.move(event, withholding: withholding) }
                push.deadlineReached(at: 0.25)
            }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            precondition(reveals == gestures)
            return Double(elapsed) / Double(gestures * events.count)
        }

        // Alternate the order and exclude the first pair for warm-up.
        var forwarded = [Double]()
        var withheld = [Double]()
        for round in 0...13 {
            let first = round.isMultiple(of: 2)
            let a = trial(withholding: first)
            let b = trial(withholding: !first)
            if round > 0 {
                forwarded.append(first ? b : a)
                withheld.append(first ? a : b)
            }
        }
        func report(_ label: String, _ samples: [Double]) {
            let middle = samples.count / 2
            let median = samples.sorted()[middle]
            let deviation = samples.map { abs($0 - median) }.sorted()[middle]
            print(label, String(format: "%.1f ns/event (median absolute deviation %.1f ns)", median, deviation))
        }
        print("\(forwarded.count) trials of \(gestures * events.count) moves per path")
        report("Forwarded", forwarded)
        report("Withheld", withheld)
    }
}
