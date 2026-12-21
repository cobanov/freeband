import Foundation

/// Differences in model points, never a causal explanation of a physiological change.
struct ScoreChange: Equatable {
    struct Input {
        let id: String
        let weight: Double
        let value: Double?
        init(_ id: String, _ weight: Double, _ value: Double?) {
            self.id = id
            self.weight = weight
            self.value = value
        }
    }

    struct Effect: Identifiable, Equatable {
        let id: String
        let points: Double
    }

    let effects: [Effect]

    init?(before: [Input], now: [Input], durationLead: Double? = nil) {
        let previous = before.filter { $0.weight > 0 && $0.value != nil }
        let current = now.filter { $0.weight > 0 && $0.value != nil }
        let total = current.reduce(0) { $0 + $1.weight }
        guard total.isFinite, total > 0, previous.count == current.count,
              Set(current.map(\.id)).count == current.count else { return nil }
        var rows: [Effect] = []
        for item in current {
            guard let old = previous.first(where: { $0.id == item.id && $0.weight == item.weight }),
                  let a = old.value, let b = item.value, a.isFinite, b.isFinite else { return nil }
            rows.append(Effect(id: item.id, points: (b - a) * item.weight / total))
        }
        if let durationLead {
            func adjustment(_ items: [Input]) -> Double {
                guard let duration = items.first(where: { $0.id == "duration" })?.value else { return 0 }
                let mean = items.reduce(0.0) { $0 + ($1.value ?? 0) * $1.weight } / total
                return min(0, duration + durationLead - mean)
            }
            rows.append(Effect(id: "durationLimit", points: adjustment(current) - adjustment(previous)))
        }
        effects = rows.filter { abs($0.points) >= 0.05 }.sorted {
            abs($0.points) == abs($1.points) ? $0.id < $1.id : abs($0.points) > abs($1.points)
        }
    }
}
