import Foundation
import SwiftData

// Imported Mi Fitness history in the store: next to the band's own files, imported twice, parsed
// again, cut short, taken away. The days are made up; those the fixture files cover are chosen so
// that both have something.

private let tz = 180

private func importedDay(_ day: String, minutes: [Int: (steps: Int, hr: Int)] = [:], steps: Int? = nil,
                         sleep: (from: Date, to: Date)? = nil, workouts: [(Date, Date)] = [],
                         readings: [(ts: Date, kind: String, value: Int)] = [], moving: [Int] = []) -> ImportedDayDraft {
    let key = DayKey(string: day)!
    var s = MinuteSeries(day: key, tzOffsetMinutes: tz)
    for (m, v) in minutes {
        s.steps[m] = v.steps
        s.heartRate[m] = v.hr
    }
    var records = ImportedRecords()
    if let steps {
        records.summary = DaySummaryDraft(day: key, tzOffsetMinutes: tz, sourceFileID: ImportSource.summaryID(key), fileVersion: 0,
                                          steps: steps, activeCalories: 300, hrResting: 55, hrMin: 48, hrMax: 140, hrAvg: 71)
    }
    if let sleep {
        // No REM measured, as on half of a real copy's nights.
        let half = Int(sleep.to.timeIntervalSince(sleep.from) / 120)
        records.sleeps = [SleepDraft(
            sourceFileID: ImportSource.sleepID(sleep.from), kind: .imported, fileVersion: 0, day: key, tzOffsetMinutes: tz, bedTime: sleep.from,
            wakeTime: sleep.to, deepMinutes: half / 2, lightMinutes: half * 2 - half / 2, remMinutes: nil, awakeMinutes: 0,
            segments: [StageSegment(start: sleep.from, minutes: half / 2, stage: .deep)], hrStart: sleep.from, hrIntervalSeconds: 60,
            hrValues: (0 ..< half * 2).map { 50 + $0 % 5 }, spo2Start: nil, spo2IntervalSeconds: 60, spo2Values: [], wakeCount: 1,
            sleepQuality: nil, isNap: false, rr: [])]
    }
    records.workouts = workouts.map { start, end in
        WorkoutDraft(sourceFileID: ImportSource.workoutID(start), sport: "outdoor_walking", start: start, end: end,
                     day: DayKey(date: start, offsetMinutes: tz), tzOffsetMinutes: tz, activeSeconds: Int(end.timeIntervalSince(start)))
    }
    if !readings.isEmpty {
        records.readings = readings.map {
            ManualReadingDraft(sourceFileID: ImportSource.readingID($0.kind, $0.ts), ts: $0.ts, day: key, kind: $0.kind, value: $0.value)
        }
    }
    if !moving.isEmpty { records.moving = moving }
    let has = !minutes.isEmpty
    return ImportedDayDraft(day: key, tzOffsetMinutes: tz, steps: has ? Packed.pack16(s.steps) : Data(), distance: Data(), kcal: Data(),
                            heartRate: has ? Packed.pack8(s.heartRate) : Data(), records: records)
}

/// Every row the screens read, as text, without the time it was written.
@MainActor
private func snapshot(_ context: ModelContext, _ band: UUID) -> [String] {
    var out: [String] = []
    for r in (try? context.fetch(FetchDescriptor<MinuteDay>())) ?? [] where r.bandID == band {
        out.append("minutes \(r.day) \(r.recordCount) \(r.sourceFileIDs) \(r.series.steps.compactMap { $0 }) \(r.series.heartRate.compactMap { $0 }) \(r.series.movingMinutes ?? -1)")
    }
    for r in (try? context.fetch(FetchDescriptor<ManualReading>())) ?? [] where r.bandID == band {
        out.append("reading \(r.day) \(r.sourceFileID) \(r.kind) \(r.value) \(r.ts.timeIntervalSince1970)")
    }
    for r in (try? context.fetch(FetchDescriptor<DaySummary>())) ?? [] where r.bandID == band {
        out.append("summary \(r.day) \(r.sourceFileID) \(r.steps ?? -1) \(r.hrResting ?? -1)")
    }
    for r in (try? context.fetch(FetchDescriptor<SleepRecord>())) ?? [] where r.bandID == band {
        out.append("sleep \(r.day) \(r.sourceFileID) \(r.isPrimary) \(r.totalSleepMinutes ?? -1)")
    }
    for r in (try? context.fetch(FetchDescriptor<Workout>())) ?? [] where r.bandID == band {
        out.append("workout \(r.day) \(r.sourceFileID) \(r.sport)")
    }
    return out.sorted()
}

@MainActor
private func same(_ name: String, _ got: [String], _ want: [String]) {
    let extra = Set(got).subtracting(want), missing = Set(want).subtracting(got)
    check(name, got == want, "\(got.count) rows, want \(want.count); extra \(extra.map { $0.prefix(90) }.prefix(3)) missing \(missing.map { $0.prefix(90) }.prefix(3))")
}

@MainActor
func runImports(files: [Data]) async {
    section("import beside the band's files")
    let band = UUID()
    let bandOnly = container()
    for f in files { store(bandOnly.mainContext, band: band, f) }
    _ = await ActivityIngest(context: bandOnly.mainContext).ingestPending()
    let own = snapshot(bandOnly.mainContext, band)
    let ownMinutes = ((try? bandOnly.mainContext.fetch(FetchDescriptor<MinuteDay>(sortBy: [SortDescriptor(\.dayIndex)]))) ?? []).first!
    let ownNight = ((try? bandOnly.mainContext.fetch(FetchDescriptor<SleepRecord>())) ?? []).first { $0.hasRR }!
    let ownSummary = ((try? bandOnly.mainContext.fetch(FetchDescriptor<DaySummary>())) ?? []).first!
    let ownWorkout = ((try? bandOnly.mainContext.fetch(FetchDescriptor<Workout>())) ?? []).first!

    // A minute the band has and one it hasn't.
    let taken = (0 ..< 1440).first { ownMinutes.series.hasRecord($0) }!
    let free = (0 ..< 1440).last { !ownMinutes.series.hasRecord($0) }!
    // The fixture's daily summary is of 14 November 2023, the earliest of these days.
    let firstDay = DayKey(string: "2023-11-14")!
    let oldDay = DayKey(string: "2025-09-01")!
    let oldNight = (oldDay.start(offsetMinutes: tz).addingTimeInterval(-3600), oldDay.start(offsetMinutes: tz).addingTimeInterval(6 * 3600))
    let days = [
        importedDay("2025-09-01", minutes: [600: (50, 90), 601: (60, 95)], steps: 4321, sleep: oldNight,
                    workouts: [(oldDay.start(offsetMinutes: tz).addingTimeInterval(36_000), oldDay.start(offsetMinutes: tz).addingTimeInterval(37_800))],
                    readings: [(oldDay.start(offsetMinutes: tz).addingTimeInterval(30_007), "spo2", 97)], moving: [600, 601]),
        importedDay(ownMinutes.day, minutes: [taken: (111, 199), free: (33, 77)], steps: 9999, moving: [taken, free]),
        // Half an hour off the band's night.
        importedDay(ownNight.day, sleep: (ownNight.bedTime.addingTimeInterval(1800), ownNight.wakeTime.addingTimeInterval(1800))),
        importedDay(ownSummary.day, steps: 5555),
        importedDay(ownWorkout.day, workouts: [(ownWorkout.start.addingTimeInterval(60), ownWorkout.end.addingTimeInterval(60)),
                                               (ownWorkout.end.addingTimeInterval(3600), ownWorkout.end.addingTimeInterval(5400))]),
    ]

    // The import first, on its own.
    let c = container()
    let ctx = c.mainContext
    let ingest = ActivityIngest(context: ctx)
    equal("five days are new", await ingest.store(imported: days, bandID: band), 5)
    equal("earliest day", await ingest.applyImports()[band], firstDay)
    let alone = snapshot(ctx, band)
    equal("rows of the import alone", [count(MinuteDay.self, ctx), count(DaySummary.self, ctx), count(SleepRecord.self, ctx), count(Workout.self, ctx)], [2, 3, 2, 3])
    check("marked as imported", alone.allSatisfy { $0.contains(ImportSource.miFitness) })
    equal("the import's minute", ((try? ctx.fetch(FetchDescriptor<MinuteDay>())) ?? []).first { $0.day == ownMinutes.day }?.series.steps[taken], 111)

    equal("the same copy again: nothing new", await ingest.store(imported: days, bandID: band), 0)
    equal("and nothing to do", await ingest.applyImports().count, 0)
    same("and the same rows", snapshot(ctx, band), alone)

    // A source that has lost most of a day, and one that knows more of it.
    let partly = importedDay("2025-09-01", minutes: [600: (50, 90)], steps: 50)
    equal("less of a day: nothing new", await ingest.store(imported: [partly], bandID: band), 0)
    same("and the rows stay", snapshot(ctx, band), alone)
    let g = container()
    let gctx = g.mainContext
    let growing = ActivityIngest(context: gctx)
    _ = await growing.store(imported: [partly], bandID: band)
    await growing.applyImports()
    equal("the whole day after a part of it", await growing.store(imported: days, bandID: band), 5)
    await growing.applyImports()
    same("gives the same rows", snapshot(gctx, band), alone)

    // Then the band's files arrive.
    for f in files { store(ctx, band: band, f) }
    let summary = await ingest.ingestPending()
    let both = snapshot(ctx, band)
    let mixed = ((try? ctx.fetch(FetchDescriptor<MinuteDay>())) ?? []).first { $0.day == ownMinutes.day }!
    equal("the band's minute stays the band's", mixed.series.steps[taken], ownMinutes.series.steps[taken])
    equal("its pulse too", mixed.series.heartRate[taken], ownMinutes.series.heartRate[taken])
    equal("a minute the band has nothing for", [mixed.series.steps[free], mixed.series.heartRate[free]], [33, 77])
    equal("how active each was", [mixed.series.activityLevel[taken], mixed.series.activityLevel[free]], [ownMinutes.series.activityLevel[taken], 3])
    equal("one minute more than the band's", mixed.recordCount, ownMinutes.recordCount + 1)
    check("marked as both", mixed.hasImported && !mixed.isImported)
    check("reports get the band's own minutes", summary.minuteDays[band]?.allSatisfy { $0.sourceFileIDs.allSatisfy { !ImportSource.isImported($0) } } == true)
    for row in own where !row.hasPrefix("minutes \(ownMinutes.day)") { check("the band's row is as without an import", both.contains(row), String(row.prefix(90))) }
    let nights = ((try? ctx.fetch(FetchDescriptor<SleepRecord>())) ?? []).filter { $0.day == ownNight.day }
    equal("only the band's night counts", nights.filter(\.isPrimary).map(\.sourceFileID), [ownNight.sourceFileID])
    equal("the overlapping workout is left out, the later one kept", ((try? ctx.fetch(FetchDescriptor<Workout>())) ?? []).filter { $0.day == ownWorkout.day }.count, 2)

    // The other way round gives the same.
    let d = container()
    let dctx = d.mainContext
    let other = ActivityIngest(context: dctx)
    for f in files { store(dctx, band: band, f) }
    _ = await other.ingestPending()
    _ = await other.store(imported: days.reversed(), bandID: band)
    await other.applyImports()
    same("band first, import second", snapshot(dctx, band), both)

    // The band writes its night again with nothing in it: the import's then counts.
    let night = ((try? dctx.fetch(FetchDescriptor<SleepRecord>())) ?? []).first { $0.sourceFileID == ownNight.sourceFileID }!
    let nightFile = ((try? dctx.fetch(FetchDescriptor<ActivityBlob>())) ?? []).first { $0.fileID == night.sourceFileID }!
    let nightData = nightFile.data
    var stub = Data(nightData.prefix(8))
    stub.append(contentsOf: [UInt8](repeating: 0, count: 8))
    nightFile.data = stub
    nightFile.parserVersion = 0
    try? dctx.save()
    _ = await other.ingestPending()
    equal("without the band's night the import's counts", ((try? dctx.fetch(FetchDescriptor<SleepRecord>())) ?? [])
        .filter { $0.day == ownNight.day && $0.isPrimary }.map(\.kind), ["imported"])
    nightFile.data = nightData
    nightFile.parserVersion = 0
    try? dctx.save()
    _ = await other.ingestPending()
    same("and back", snapshot(dctx, band), both)

    section("import and readings started by hand")
    let ownReadings = (try? bandOnly.mainContext.fetch(FetchDescriptor<ManualReading>())) ?? []
    let e = container()
    let ectx = e.mainContext
    let hand = ActivityIngest(context: ectx)
    if let mine = ownReadings.first {
        // One the band's own files have too, with another value, and one they don't.
        let later = mine.ts.addingTimeInterval(61)
        _ = await hand.store(imported: [importedDay(mine.day, readings: [(mine.ts, mine.kind, mine.value + 1), (later, mine.kind, mine.value + 2)])], bandID: band)
        await hand.applyImports()
        func readings() -> [ManualReading] { (try? ectx.fetch(FetchDescriptor<ManualReading>(sortBy: [SortDescriptor(\.ts)]))) ?? [] }
        equal("both of the import's", readings().map(\.value), [mine.value + 1, mine.value + 2])
        for f in files { store(ectx, band: band, f) }
        _ = await hand.ingestPending()
        equal("the band's reading replaces the import's", readings().filter { $0.ts == mine.ts && $0.kind == mine.kind }.map(\.value), [mine.value])
        equal("one more than the band's", readings().count, ownReadings.count + 1)
        _ = await hand.reparseAll()
        equal("the same after parsing again", readings().count, ownReadings.count + 1)
        _ = hand.removeImports(bandID: band)
        equal("the band's own stay when the import goes", Set(readings().map(\.sourceFileID)), Set(ownReadings.map(\.sourceFileID)))
        equal("all of them", readings().count, ownReadings.count)
    } else {
        check("a fixture with readings", false)
    }

    section("import and parsing again")
    _ = await ingest.reparseAll()
    same("parse all files again", snapshot(ctx, band), both)
    for blob in (try? ctx.fetch(FetchDescriptor<ActivityBlob>())) ?? [] { blob.parserVersion = 0 }
    try? ctx.save()
    _ = await ingest.ingestPending()
    same("a new parser version", snapshot(ctx, band), both)
    // The app was closed after everything had been dropped: the next launch finishes.
    for row in (try? ctx.fetch(FetchDescriptor<ImportedDay>())) ?? [] { row.appliedVersion = 0 }
    ActivityIngest.deleteDerived(context: ctx, bandID: nil, includingScores: true, keepingManual: true)
    for blob in (try? ctx.fetch(FetchDescriptor<ActivityBlob>())) ?? [] { blob.parserVersion = 0 }
    try? ctx.save()
    let relaunched = ActivityIngest(context: ctx)
    _ = await relaunched.ingestPending()
    await relaunched.applyImports()
    same("cut short and finished at the next launch", snapshot(ctx, band), both)

    section("import scores")
    // September's night: no REM, HRV, blood oxygen or stress.
    let then = oldDay.start(offsetMinutes: tz).addingTimeInterval(20 * 3600)
    let scored = DailyRollup.recompute(context: ctx, bandID: band, from: oldDay, now: then, profile: .unknown).first { $0.day == oldDay }
    check("the night is scored", scored?.sleep.score != nil)
    let rows = scored?.sleep.contributors ?? []
    check("REM is missing, not zero", !rows.isEmpty && rows.filter { $0.name == .rem }.allSatisfy { $0.value == nil && $0.subscore == nil }, "\(rows)")
    check("no HRV", scored?.hrv == nil && scored?.hasRR == false)
    check("no recovery out of nothing", scored?.recovery.usesHRV != true)

    // Days years apart, and a score left over from a day without records.
    if var orphan = scored {
        orphan.day = DayKey(string: "2024-06-01")!
        ctx.insert(DailyScore(bandID: band, result: orphan))
        try? ctx.save()
    }
    let due = DailyRollup.recordedDays(context: ctx, bandID: band).filter { $0 <= oldDay.index }
    equal("the first day without a score", DailyRollup.firstUnscored(context: ctx, bandID: band, now: then), firstDay)
    await DailyRollup.recomputeHistory(context: ctx, bandID: band, from: firstDay, now: then, profile: .unknown, goOn: { false })
    equal("a removed band is left alone", DailyRollup.firstUnscored(context: ctx, bandID: band, now: then), firstDay)
    await DailyRollup.recomputeHistory(context: ctx, bandID: band, from: firstDay, now: then, profile: .unknown)
    equal("every day with records up to now has one score", ((try? ctx.fetch(FetchDescriptor<DailyScore>())) ?? []).map(\.dayIndex).sorted(), due.sorted())
    equal("none left to do", DailyRollup.firstUnscored(context: ctx, bandID: band, now: then), nil)

    section("import and two bands")
    let second = UUID()
    equal("moved", ActivityIngest.moveImports(context: dctx, from: band, to: second), true)
    try? dctx.save()
    ActivityIngest.deleteDerived(context: dctx, bandID: band, includingScores: true)
    await other.applyImports()
    same("the other band gets the import's rows", snapshot(dctx, second), alone)
    equal("nothing left to move", ActivityIngest.moveImports(context: dctx, from: band, to: second), false)

    section("taking an import away")
    equal("first day", ingest.removeImports(bandID: UUID()), nil)
    same("another band's removal changes nothing", snapshot(ctx, band), both)
    equal("first day it covered", ingest.removeImports(bandID: band), firstDay)
    same("the band's own rows are as before the import", snapshot(ctx, band), own)
    equal("nothing imported left", count(ImportedDay.self, ctx), 0)
    equal("nor its scores", ((try? ctx.fetch(FetchDescriptor<DailyScore>())) ?? []).filter { $0.dayIndex == oldDay.index }.count, 0)

    section("an older store")
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("freeband-old-\(UUID().uuidString).store")
    do {
        // As the version before imports wrote it.
        do {
            let old = try ModelContainer(for: Band.self, Sample.self, Webhook.self, ActivityBlob.self, MinuteDay.self, DaySummary.self,
                                         SleepRecord.self, SleepRR.self, ManualReading.self, DailyScore.self, Workout.self,
                                         configurations: ModelConfiguration(url: url))
            for f in files { store(old.mainContext, band: band, f) }
            _ = await ActivityIngest(context: old.mainContext).ingestPending()
        }
        let new = try ModelContainer(for: Band.self, Sample.self, Webhook.self, ActivityBlob.self, MinuteDay.self, DaySummary.self,
                                     SleepRecord.self, SleepRR.self, ManualReading.self, DailyScore.self, Workout.self, ImportedDay.self,
                                     configurations: ModelConfiguration(url: url))
        same("opens with everything in it", snapshot(new.mainContext, band), own)
        let later = ActivityIngest(context: new.mainContext)
        _ = await later.store(imported: days, bandID: band)
        await later.applyImports()
        same("and takes an import", snapshot(new.mainContext, band), both)
    } catch {
        check("opens", false, "\(error)")
    }

    section("a large import")
    let diskURL = FileManager.default.temporaryDirectory.appendingPathComponent("freeband-large-\(UUID().uuidString).store")
    guard let disk = try? ModelContainer(for: Band.self, Sample.self, Webhook.self, ActivityBlob.self, MinuteDay.self, DaySummary.self,
                                         SleepRecord.self, SleepRR.self, ManualReading.self, DailyScore.self, Workout.self, ImportedDay.self,
                                         configurations: ModelConfiguration(url: diskURL)) else { return check("large store", false) }
    let full = (0 ..< 7).map { v in Dictionary(uniqueKeysWithValues: (0 ..< 1440).filter { $0 % 3 != 0 }.map { ($0, (steps: $0 % 90, hr: 60 + v * 2 + $0 % 60)) }) }
    let many = (0 ..< 620).map { n -> ImportedDayDraft in
        let day = DayKey(string: "2024-01-01")!.adding(days: n), start = day.start(offsetMinutes: tz)
        return importedDay(day.string, minutes: full[n % 7], steps: 8000 + n, sleep: (start.addingTimeInterval(-3600 - Double(n % 5) * 1200), start.addingTimeInterval(25_200)))
    }
    let large = ActivityIngest(context: disk.mainContext)
    var longest = 0.0, last = Date()
    let pause: (Double) -> Void = { _ in
        longest = max(longest, Date().timeIntervalSince(last))
        last = Date()
    }
    let started = Date()
    equal("all stored", await large.store(imported: many, bandID: band, progress: pause), 620)
    let stored = Date()
    await large.applyImports(progress: pause)
    let applied = Date()
    print(String(format: "   620 days: stored in %.2f s, applied in %.2f s, longest stretch without a pause %.3f s",
                 stored.timeIntervalSince(started), applied.timeIntervalSince(stored), longest))
    equal("a row for every day", [count(MinuteDay.self, disk.mainContext), count(SleepRecord.self, disk.mainContext), count(DaySummary.self, disk.mainContext)], [620, 620, 620])
    // Scores for all of it, in steps and in one go.
    let firstOfMany = DayKey(string: "2024-01-01")!
    let atEnd = firstOfMany.adding(days: 619).start(offsetMinutes: tz).addingTimeInterval(20 * 3600)
    func scoreLines() -> [String] {
        ((try? disk.mainContext.fetch(FetchDescriptor<DailyScore>(sortBy: [SortDescriptor(\.dayIndex)]))) ?? []).map {
            "\($0.day) \($0.sleepScore ?? -1) \($0.recoveryScore ?? -1) \($0.recoveryConfidence) \($0.strain ?? -1) \($0.rhr ?? -1)"
        }
    }
    let scoring = Date()
    (longest, last) = (0, scoring)
    await DailyRollup.recomputeHistory(context: disk.mainContext, bandID: band, from: firstOfMany, now: atEnd, profile: .unknown, progress: pause)
    print(String(format: "   scores for 620 days in %.2f s, longest stretch %.3f s", Date().timeIntervalSince(scoring), longest))
    let scoredRows = (try? disk.mainContext.fetch(FetchDescriptor<DailyScore>(sortBy: [SortDescriptor(\.dayIndex)]))) ?? []
    equal("a score for every day", scoredRows.count, 620)
    check("every night", scoredRows.allSatisfy { $0.sleepScore != nil })
    check("strain every day", scoredRows.allSatisfy { $0.strain != nil })
    check("recovery once there is something to compare with", scoredRows.dropFirst(3).allSatisfy { $0.recoveryScore != nil },
          "\(scoredRows.filter { $0.recoveryScore == nil }.map(\.day).prefix(8))")
    let looking = Date()
    equal("nothing left to score", DailyRollup.firstUnscored(context: disk.mainContext, bandID: band, now: atEnd), nil)
    print(String(format: "   looking for days without a score: %.3f s", Date().timeIntervalSince(looking)))
    let inSteps = scoreLines()
    DailyRollup.recompute(context: disk.mainContext, bandID: band, from: firstOfMany, now: atEnd, profile: .unknown)
    same("in one go", scoreLines(), inSteps)
    check("they differ from day to day", Set(scoredRows.compactMap(\.recoveryScore)).count > 3)
    let again = Date()
    equal("again", await large.store(imported: many, bandID: band), 0)
    print(String(format: "   the same again: %.2f s", Date().timeIntervalSince(again)))
    // The band's files arriving with all that in the store, and in an empty one.
    let nothing = container()
    for f in files { store(nothing.mainContext, band: band, f) }
    let small = Date()
    _ = await ActivityIngest(context: nothing.mainContext).ingestPending()
    print(String(format: "   a sync into an empty store: %.2f s", Date().timeIntervalSince(small)))
    for f in files { store(disk.mainContext, band: band, f) }
    let sync = Date()
    _ = await large.ingestPending()
    print(String(format: "   a sync afterwards: %.2f s", Date().timeIntervalSince(sync)))
    let reparse = Date()
    _ = await large.reparseAll()
    print(String(format: "   parse all files again: %.2f s", Date().timeIntervalSince(reparse)))
    check("still there", count(MinuteDay.self, disk.mainContext) >= 620)
    for u in [url, diskURL] { for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: u.path + end) } }
}
