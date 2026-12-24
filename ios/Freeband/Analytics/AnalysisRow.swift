import Foundation

/// One calendar day as the analysis charts draw it, or the average day of a week or month.
struct AnalysisRow: Identifiable, Equatable {
    var day: AnalysisDay
    /// Local midnight; of a week or month, its first day.
    var date: Date
    /// The night's stages, minutes; nil when the band sent none.
    var deep: Double?
    var rem: Double?
    var light: Double?
    /// Minutes in heart-rate zones 1...5.
    var zones: [Int]?

    var id: Int { day.day.index }

    /// The average day of each calendar week or month of `rows` (consecutive days, oldest first).
    /// Every value is the mean of the days that have it, so a missing day never counts as zero.
    static func averaged(_ rows: [AnalysisRow], by step: PlotStep, calendar: Calendar = .current) -> [AnalysisRow] {
        guard step != .day else { return rows }
        // One side of the clock for all nights before any mean: noon is where it wraps.
        let nights = rows.indices.compactMap { i in
            rows[i].day.bedMinute.flatMap { bed in rows[i].day.wakeMinute.map { (index: i, bed: bed, wake: $0) } }
        }
        var clock: [Int: (bed: Double, wake: Double)] = [:]
        for (night, moved) in zip(nights, Analysis.aligned(nights.map { ($0.bed, $0.wake) })) { clock[night.index] = moved }

        var out: [AnalysisRow] = []
        var from = 0
        while from < rows.count {
            let interval = step.interval(of: rows[from].date, calendar: calendar)
            var to = from + 1
            while to < rows.count, rows[to].date < interval.end { to += 1 }
            let part = rows[from ..< to]
            func mean(_ value: (AnalysisRow) -> Double?) -> Double? { Stats.mean(part.compactMap(value)) }

            var day = AnalysisDay(day: rows[from].day.day)
            day.sleepMinutes = mean { $0.day.sleepMinutes }
            // Naps are drawn on top of the night, so they are averaged over the same days.
            day.napMinutes = mean { $0.day.sleepMinutes == nil ? nil : $0.day.napMinutes } ?? 0
            let clocks = (from ..< to).compactMap { clock[$0] }
            day.bedMinute = Stats.mean(clocks.map(\.bed))
            day.wakeMinute = Stats.mean(clocks.map(\.wake))
            day.recovery = mean { $0.day.recovery }
            day.strain = mean { $0.day.strain }
            day.restingHR = mean { $0.day.restingHR }
            day.hrv = mean { $0.day.hrv }
            day.steps = mean { $0.day.steps }

            var row = AnalysisRow(day: day, date: interval.start)
            // The mix of the nights with stages, stretched to the mean of all nights.
            let staged = part.compactMap { r -> (Double, Double, Double)? in
                guard let deep = r.deep, let rem = r.rem, let light = r.light, deep + rem + light > 0 else { return nil }
                return (deep, rem, light)
            }
            let all = staged.reduce(0) { $0 + $1.0 + $1.1 + $1.2 }
            if let sleep = day.sleepMinutes, all > 0 {
                row.deep = staged.reduce(0) { $0 + $1.0 } / all * sleep
                row.rem = staged.reduce(0) { $0 + $1.1 } / all * sleep
                row.light = staged.reduce(0) { $0 + $1.2 } / all * sleep
            }
            let zoned = part.compactMap(\.zones)
            if let count = zoned.map(\.count).min() {
                row.zones = (0 ..< count).map { zone in Int((Double(zoned.reduce(0) { $0 + $1[zone] }) / Double(zoned.count)).rounded()) }
            }
            out.append(row)
            from = to
        }
        return out
    }
}
