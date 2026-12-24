import Foundation

/// Daily readings. Empty days occupy the same space as measured days.
struct TrendPoint: Identifiable, Hashable, Sendable {
    let date: Date
    let value: Double?
    var id: Date { date }
}

/// What one point or bar of a chart stands for.
enum PlotStep: Sendable {
    case day, week, month

    var component: Calendar.Component {
        switch self {
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        }
    }

    /// The calendar day, week or month `date` is in.
    func interval(of date: Date, calendar: Calendar = .current) -> DateInterval {
        calendar.dateInterval(of: component, for: date) ?? DateInterval(start: date, duration: 86_400)
    }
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

    /// The spans the charts offer, in days: a week, a month and a quarter, half a year, one and two years.
    static let spans = [7, 30, 90, 182, 365, 730]

    /// Align by local calendar days, including daylight-saving transitions. A partial
    /// week or month compares with the same number of days in the earlier window.
    init(points: [TrendPoint], days: Int, step: PlotStep, hrv: Bool, calendar: Calendar = .current) {
        guard days > 0, let newest = points.map(\.date).max() else {
            buckets = []
            current = TrendWindow([], length: 0)
            prior = TrendWindow([], length: 0)
            return
        }
        var known: [Date: Double] = [:]
        for point in points {
            if let value = point.value, value.isFinite { known[calendar.startOfDay(for: point.date)] = value }
        }
        let last = calendar.startOfDay(for: newest)
        // Every day once, worked out up front: two years ask for the same ones again and again.
        let lowest = 1 - days * 2 - (hrv ? Baseline.lookbackDays : 0)
        let dates = (lowest...0).map { calendar.date(byAdding: .day, value: $0, to: last) ?? last }
        let values = dates.map { known[$0] }
        func date(_ offset: Int) -> Date { dates[offset - lowest] }
        func value(_ offset: Int) -> Double? { values[offset - lowest] }
        let series = ((1 - days * 2)...0).map(value)
        current = TrendWindow(series, length: days)
        prior = TrendWindow(Array(series.prefix(days)), length: days)
        var output: [Bucket] = []
        var run = 0, previousRun = 0
        var first = 1 - days
        while first <= 0 {
            let start = date(first)
            let whole = step == .day ? nil : step.interval(of: start, calendar: calendar)
            var end = first
            if let whole {
                while end < 0 && date(end + 1) < whole.end { end += 1 }
            }
            let mean = Stats.mean((first...end).compactMap(value))
            let previous = Stats.mean((first...end).compactMap { value($0 - days) })
            if mean != nil && output.last?.value == nil { run += 1 }
            if previous != nil && output.last?.previous == nil { previousRun += 1 }
            // Each band uses only the nights preceding that point, week or month.
            var reference: VitalRange?
            if hrv {
                let earlier = (1...Baseline.lookbackDays).compactMap { value(first - $0) }
                reference = Analysis.range(mean, previous: earlier, floor: .hrv, bounds: 0...Double.greatestFiniteMagnitude)
            }
            output.append(Bucket(date: whole?.start ?? start, start: start, end: date(end),
                                 value: mean, run: run, previous: previous, previousRun: previousRun,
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
        if scale > 1.18 { return spans.last { $0 < days } ?? spans[0] }
        if scale < 0.85 { return spans.first { $0 > days } ?? spans[spans.count - 1] }
        return days
    }

    /// Fewer values for a very small chart: the mean of each run of neighbours. Empty runs stay empty.
    static func thinned(_ values: [Double?], to count: Int) -> [Double?] {
        guard count > 0, values.count > count else { return values }
        return (0 ..< count).map { i in
            Stats.mean(values[(i * values.count / count) ..< ((i + 1) * values.count / count)].compactMap { $0 })
        }
    }
}
