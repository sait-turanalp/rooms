import Foundation

/// Milliseconds each step of a room switch took, for one log line.
struct StepClock {
    private var last = Date()
    private(set) var text = ""

    mutating func mark(_ step: String) {
        let now = Date()
        text += (text.isEmpty ? "" : " · ") + "\(step) \(Int(now.timeIntervalSince(last) * 1000))"
        last = now
    }
}
