import Foundation

/// Daily readings. Empty days occupy the same space as measured days.
struct TrendPoint: Identifiable, Hashable, Sendable {
    let date: Date
    let value: Double?
    var id: Date { date }
}

struct PlotPeriod {
    struct Bucket: Identifiable {
        let date: Date
        let start: Date
        let end: Date
        let value: Double?
        let run: Int
        let previous: Double?
        let previousRun: Int
        let previousStart: Date
        let previousEnd: Date
        let reference: VitalRange?
        var id: Date { date }
    }

    let buckets: [Bucket]
    let current: TrendWindow
    let prior: TrendWindow

    /// Align by local calendar days, including daylight-saving transitions. A partial
    /// week compares with the same number of days in the earlier window.
    init(points: [TrendPoint], days: Int, weekly: Bool, hrv: Bool, calendar: Calendar = .current) {
        guard days > 0, let newest = points.map(\.date).max() else {
            buckets = []
            current = TrendWindow([], length: 0)
            prior = TrendWindow([], length: 0)
            return
        }
        var values: [Date: Double] = [:]
        for point in points {
            if let value = point.value, value.isFinite { values[calendar.startOfDay(for: point.date)] = value }
        }
        let last = calendar.startOfDay(for: newest)
        func date(_ offset: Int) -> Date {
            calendar.date(byAdding: .day, value: offset, to: last) ?? last
        }
        let series = ((1 - days * 2)...0).map { values[date($0)] }
        current = TrendWindow(series, length: days)
        prior = TrendWindow(Array(series.prefix(days)), length: days)
        var output: [Bucket] = []
        var run = 0, previousRun = 0
        var first = 1 - days
        while first <= 0 {
            let start = date(first)
            let week = weekly ? calendar.dateInterval(of: .weekOfYear, for: start) : nil
            var end = first
            if let week {
                while end < 0 && date(end + 1) < week.end { end += 1 }
            }
            let value = Stats.mean((first...end).compactMap { values[date($0)] })
            let previous = Stats.mean((first...end).compactMap { values[date($0 - days)] })
            if value != nil && output.last?.value == nil { run += 1 }
            if previous != nil && output.last?.previous == nil { previousRun += 1 }
            // Each band uses only the nights preceding that point or week.
            var reference: VitalRange?
            if hrv {
                let earlier = (1...Baseline.lookbackDays).compactMap { values[date(first - $0)] }
                reference = Analysis.range(value, previous: earlier, floor: .hrv, bounds: 0...Double.greatestFiniteMagnitude)
            }
            output.append(Bucket(date: week?.start ?? start, start: start, end: date(end),
                                 value: value, run: run, previous: previous, previousRun: previousRun,
                                 previousStart: date(first - days), previousEnd: date(end - days), reference: reference))
            first = end + 1
        }
        buckets = output
    }

    func bucket(at date: Date, calendar: Calendar = .current) -> Bucket? {
        let local = calendar.startOfDay(for: date)
        return buckets.first { $0.date <= local && local <= $0.end }
    }

    static func zoom(days: Int, scale: Double) -> Int {
        if scale > 1.18 { return days > 30 ? 30 : 7 }
        if scale < 0.85 { return days < 30 ? 30 : 90 }
        return days
    }
}
