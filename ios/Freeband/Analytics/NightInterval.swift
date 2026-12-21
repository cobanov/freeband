import Foundation

/// Samples at a transition belong to the next stage. Never fill a recording gap.
struct NightInterval {
    let start: Date
    let end: Date

    func contains(_ time: Date) -> Bool { start <= time && time < end }

    func mean(_ samples: [(Date, Double)]) -> Double? {
        Stats.mean(samples.compactMap { contains($0.0) && $0.1.isFinite ? $0.1 : nil })
    }
}
