import Foundation

/// A vertical, top-edge version of the Dock's fullscreen "dig" gesture.
/// Timestamps are monotonic seconds. Positive normal deltas point out of the screen.
struct DockPush {
    struct Tuning: Equatable {
        let duration: Double
        let maximumGap: Double
        let driftLimit: Double

        static func system(overrideMilliseconds: Int?) -> Self {
            let dock = UserDefaults.standard.persistentDomain(forName: "com.apple.dock") ?? [:]
            return Self(preferences: dock, overrideMilliseconds: overrideMilliseconds)
        }

        init(duration: Double = 0.25, maximumGap: Double = Double(Float(0.1)), driftLimit: Double = 25) {
            self.duration = duration
            self.maximumGap = maximumGap
            self.driftLimit = driftLimit
        }

        init(preferences dock: [String: Any], overrideMilliseconds: Int?) {
            func read(_ key: String, default fallback: Float) -> Double {
                let number: Float?
                switch dock[key] {
                case let value as NSNumber: number = value.floatValue
                case let value as String: number = Float(value)
                default: number = nil
                }
                guard let number, number.isFinite, number >= 0 else { return Double(fallback) }
                return Double(number)
            }
            self.init(
                duration: overrideMilliseconds.map { Double(min(1000, max(0, $0))) / 1000 }
                    ?? min(86_400, read("digduration-duration", default: 0.25)),
                maximumGap: read("digduration-perframe", default: 0.1),
                driftLimit: read("digduration-angle", default: 25)
            )
        }
    }

    enum Action: Equatable {
        case hold
        case arm(after: Double)
        case reveal
    }

    let tuning: Tuning
    private(set) var lastMovement: Double?
    private var lateral = 0.0
    private var normal = 0.0

    init(tuning: Tuning) { self.tuning = tuning }

    mutating func move(at now: Double, dx: Int64, dy: Int64) -> Action {
        defer { lastMovement = now }
        guard let lastMovement else { return restart() }

        // The Dock checks the previous displacement *before* adding this sample.
        // It approximates the angle with the slope and special-cases zero depth.
        let drift = normal == 0 ? 0 : abs(lateral) / abs(normal) * 57.2957795
        guard now >= lastMovement, now - lastMovement <= tuning.maximumGap,
              drift <= tuning.driftLimit else { return restart() }
        lateral += Double(dx)
        normal -= Double(dy)
        return .hold
    }

    func timerFired(at now: Double) -> Action {
        guard let lastMovement, now >= lastMovement, now - lastMovement <= tuning.maximumGap else {
            return .hold
        }
        return .reveal
    }

    mutating func exit() {
        lastMovement = nil
        lateral = 0
        normal = 0
    }

    private mutating func restart() -> Action {
        lateral = 0
        normal = 0
        return tuning.duration == 0 ? .reveal : .arm(after: tuning.duration)
    }
}
