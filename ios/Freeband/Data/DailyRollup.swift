import Foundation
import SwiftData

/// Recomputes the scores of the days a sync touched, and every later day (their baselines and
/// "yesterday's strain" depend on the earlier ones). Writes one DailyScore per band and day; days
/// without any data lose their row. A sync's few days are done at once (`recompute`); years of
/// them, after an import, in steps (`recomputeHistory`).
@MainActor
enum DailyRollup {
    /// The most days scored in one go (plan section 4).
    static let maxDays = 90
    /// Days per step of `recomputeHistory`, so that the screen keeps up.
    static let stepDays = 15

    /// - from: the earliest touched day.
    /// - through: the last day to score; today when nil.
    /// - now: the clock (today is the phone's current day; minutes after `now` are not counted).
    @discardableResult
    static func recompute(context: ModelContext, bandID: UUID, from start: DayKey, through: DayKey? = nil, now: Date = Date(),
                          profile: Profile = .load()) -> [DayScoreResult] {
        let today = DayKey.current(now)
        let last = min(through ?? today, today)
        guard start <= last else { return [] }
        let lo = start.index - 1, hi = last.index

        let minuteRows = (try? context.fetch(FetchDescriptor<MinuteDay>(
            predicate: #Predicate { $0.bandID == bandID && $0.dayIndex >= lo && $0.dayIndex <= hi }))) ?? []
        var minutes: [Int: MinuteSeries] = [:]
        for row in minuteRows where minutes[row.dayIndex] == nil { minutes[row.dayIndex] = row.series }

        let sleepRows = (try? context.fetch(FetchDescriptor<SleepRecord>(
            predicate: #Predicate { $0.bandID == bandID && $0.isPrimary && $0.dayIndex >= lo && $0.dayIndex <= hi },
            sortBy: [SortDescriptor(\.bedTime)]))) ?? []
        let rrRows = (try? context.fetch(FetchDescriptor<SleepRR>(
            predicate: #Predicate { $0.bandID == bandID && $0.dayIndex >= lo && $0.dayIndex <= hi }))) ?? []
        var rr: [String: [RRSegment]] = [:]
        for row in rrRows { rr[row.sourceFileID] = row.segments }
        var sleeps: [Int: [SleepInput]] = [:]
        for row in sleepRows {
            sleeps[row.dayIndex, default: []].append(row.draft(rr: rr[row.sourceFileID] ?? []).input)
        }

        let summaryRows = (try? context.fetch(FetchDescriptor<DaySummary>(
            predicate: #Predicate { $0.bandID == bandID && $0.dayIndex >= lo && $0.dayIndex <= hi }))) ?? []
        var restingHR: [Int: Int] = [:]
        for row in summaryRows { if let v = row.hrResting { restingHR[row.dayIndex] = v } }
        let summaryDays = Set(summaryRows.map(\.dayIndex))

        let historyLo = start.index - Baseline.lookbackDays, historyHi = start.index - 1
        let historyRows = (try? context.fetch(FetchDescriptor<DailyScore>(
            predicate: #Predicate { $0.bandID == bandID && $0.dayIndex >= historyLo && $0.dayIndex <= historyHi }))) ?? []
        let history = historyRows.map(\.historyPoint)

        var inputs: [DayInputs] = []
        for index in start.index ... last.index {
            let hasData = minutes[index] != nil || sleeps[index] != nil || summaryDays.contains(index)
            guard hasData else { continue }
            inputs.append(DayInputs(day: DayKey(index: index), minutes: minutes[index], previousMinutes: minutes[index - 1],
                                    sleeps: sleeps[index] ?? [], previousSleeps: sleeps[index - 1] ?? [],
                                    bandRestingHR: restingHR[index], now: index == today.index ? now : nil))
        }
        let results = ScoreEngine.scoreRange(inputs, history: history, profile: profile)

        let first = start.index
        let existing = (try? context.fetch(FetchDescriptor<DailyScore>(
            predicate: #Predicate { $0.bandID == bandID && $0.dayIndex >= first && $0.dayIndex <= hi }))) ?? []
        var rows: [Int: DailyScore] = [:]
        for row in existing {
            if rows[row.dayIndex] == nil { rows[row.dayIndex] = row } else { context.delete(row) }
        }
        let computed = Set(results.map(\.day.index))
        for result in results {
            if let row = rows[result.day.index] {
                row.update(from: result)
            } else {
                context.insert(DailyScore(bandID: bandID, result: result))
            }
        }
        for (index, row) in rows where !computed.contains(index) { context.delete(row) }
        try? context.save()
        return results
    }

    /// The same result as `recompute`, oldest day first and with a pause after every few days: each
    /// step reads the scores before it from the store. Stretches without records are skipped.
    /// Stops when `goOn` says so (the band was removed).
    static func recomputeHistory(context: ModelContext, bandID: UUID, from: DayKey, now: Date = Date(), profile: Profile = .load(),
                                 goOn: () -> Bool = { true }, progress: (Double) -> Void = { _ in }) async {
        let today = DayKey.current(now).index
        let days = recordedDays(context: context, bandID: bandID).filter { $0 >= from.index && $0 <= today }.sorted()
        // Scores of days that have no records left.
        let recorded = Set(days), first = from.index
        for row in (try? context.fetch(FetchDescriptor<DailyScore>(
            predicate: #Predicate { $0.bandID == bandID && $0.dayIndex >= first && $0.dayIndex <= today }))) ?? []
        where !recorded.contains(row.dayIndex) { context.delete(row) }
        var next = 0
        while next < days.count, goOn() {
            let start = days[next], end = start + stepDays - 1
            recompute(context: context, bandID: bandID, from: DayKey(index: start), through: DayKey(index: end), now: now, profile: profile)
            while next < days.count, days[next] <= end { next += 1 }
            progress(Double(next) / Double(days.count))
            await Task.yield()
        }
        try? context.save()
    }

    /// The days a band has minutes, a summary or a sleep for: the ones that get scores.
    static func recordedDays(context: ModelContext, bandID: UUID) -> Set<Int> {
        var minutes = FetchDescriptor<MinuteDay>(predicate: #Predicate { $0.bandID == bandID })
        minutes.propertiesToFetch = [\.dayIndex]
        var summaries = FetchDescriptor<DaySummary>(predicate: #Predicate { $0.bandID == bandID })
        summaries.propertiesToFetch = [\.dayIndex]
        var sleeps = FetchDescriptor<SleepRecord>(predicate: #Predicate { $0.bandID == bandID && $0.isPrimary })
        sleeps.propertiesToFetch = [\.dayIndex]
        var days = Set(((try? context.fetch(minutes)) ?? []).map(\.dayIndex))
        days.formUnion(((try? context.fetch(summaries)) ?? []).map(\.dayIndex))
        days.formUnion(((try? context.fetch(sleeps)) ?? []).map(\.dayIndex))
        return days
    }

    /// The first day up to today that has records and no score: an import whose scoring was cut
    /// short, or history from before older days were scored.
    static func firstUnscored(context: ModelContext, bandID: UUID, now: Date = Date()) -> DayKey? {
        var scores = FetchDescriptor<DailyScore>(predicate: #Predicate { $0.bandID == bandID })
        scores.propertiesToFetch = [\.dayIndex]
        let scored = Set(((try? context.fetch(scores)) ?? []).map(\.dayIndex)), today = DayKey.current(now).index
        return recordedDays(context: context, bandID: bandID).filter { $0 <= today && !scored.contains($0) }.min().map(DayKey.init(index:))
    }

    /// True when some stored score was computed by an older algorithm version.
    static func isStale(context: ModelContext) -> Bool {
        let current = ScoreEngine.algoVersion
        var descriptor = FetchDescriptor<DailyScore>(predicate: #Predicate { $0.algoVersion < current })
        descriptor.fetchLimit = 1
        return ((try? context.fetchCount(descriptor)) ?? 0) > 0
    }

    /// Today's steps: the larger of the band's files (minute sum or daily summary) and the latest
    /// live reading (plan: "Today's steps = max(file sum, live)").
    static func steps(context: ModelContext, bandID: UUID, day: DayKey, now: Date = Date()) -> Int? {
        let index = day.index
        let minute = (try? context.fetch(FetchDescriptor<MinuteDay>(
            predicate: #Predicate { $0.bandID == bandID && $0.dayIndex == index })))?.first?.series.stepTotal
        let summary = (try? context.fetch(FetchDescriptor<DaySummary>(
            predicate: #Predicate { $0.bandID == bandID && $0.dayIndex == index })))?.compactMap(\.steps).max()
        let start = day.start(offsetMinutes: TimeZone.current.secondsFromGMT(for: now) / 60)
        let end = start.addingTimeInterval(86_400)
        var descriptor = FetchDescriptor<Sample>(predicate: #Predicate { $0.bandID == bandID && $0.kind == "live" && $0.ts >= start && $0.ts < end },
                                                 sortBy: [SortDescriptor(\.ts, order: .reverse)])
        descriptor.fetchLimit = 1
        let live = (try? context.fetch(descriptor))?.first?.steps
        return [minute, summary, live].compactMap { $0 }.max()
    }
}
