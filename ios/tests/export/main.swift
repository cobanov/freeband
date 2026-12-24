import Foundation
import SwiftData

// The files for other programs (docs/API.md, "Telefondan dışa aktarma"): fills made-up stores, writes
// their CSV and JSON with the app's code, and next to them every stored row as it is. export_ref.py
// works out from the rows what the files have to say.
//
//   /tmp/export DIR | python3 export_ref.py check DIR        (the whole command is in AGENTS.md)

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/export-sample", isDirectory: true)
let berlin = TimeZone(identifier: "Europe/Berlin")!
/// 18:00 in Berlin.
let now = Payload.iso.date(from: "2025-10-15T16:00:00Z")!

func fail(_ text: String) -> Never {
    print("FAIL \(text)")
    exit(1)
}

func time(_ s: String) -> Date {
    guard let date = Payload.iso.date(from: s) else { fail("not a time: \(s)") }
    return date
}

/// The stores stay open until the end.
@MainActor
enum Stores {
    static var open: [ModelContainer] = []
}

func container(_ file: URL? = nil) -> ModelContainer {
    // swiftlint:disable:next force_try
    try! ModelContainer(for: Band.self, Sample.self, Webhook.self, ActivityBlob.self, MinuteDay.self, DaySummary.self,
                        SleepRecord.self, SleepRR.self, ManualReading.self, DailyScore.self, Workout.self, ImportedDay.self,
                        configurations: file.map { ModelConfiguration(url: $0) } ?? ModelConfiguration(isStoredInMemoryOnly: true))
}

/// The band's files, from ios/tests/activity/fixtures.
func fixture(_ name: String) -> Data {
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../activity/fixtures").standardized
    for f in ["synthetic.json", "gb_daily_summary.json", "gb_manual_samples_v1.json"] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(f)),
              let cases = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["cases"] as? [[String: Any]],
              let c = cases.first(where: { ($0["name"] as? String ?? "").contains(name) }) else { continue }
        let hex = Array((c["hex"] as? String ?? "").filter(\.isHexDigit))
        var bytes = stride(from: 0, to: hex.count - 1, by: 2).compactMap { UInt8(String(hex[$0 ... $0 + 1]), radix: 16) }
        if c["has_crc"] as? Bool == false {
            let crc = ActivityCRC32.checksum(bytes)
            bytes += (0 ..< 4).map { UInt8(crc >> (8 * $0) & 0xFF) }
        }
        return Data(bytes)
    }
    fail("no fixture \(name)")
}

// MARK: made-up rows

func night(_ id: String, _ day: String, tz: Int, from: String, to: String, stages: [(StageKind, Int)], isNap: Bool = false,
           awake: Int = 0, spo2: [Int] = [], rr: Bool = false) -> SleepDraft {
    let bed = time(from), wake = time(to)
    var at = bed
    let segments = stages.map { stage, minutes in
        defer { at += Double(minutes * 60) }
        return StageSegment(start: at, minutes: minutes, stage: stage)
    }
    func total(_ kind: StageKind) -> Int? { stages.isEmpty ? nil : stages.filter { $0.0 == kind }.reduce(0) { $0 + $1.1 } }
    let minutes = Int(wake.timeIntervalSince(bed) / 60)
    // Stages without REM: the band didn't measure it, as on many nights of a Mi Fitness history.
    let rem = stages.contains { $0.0 == .rem } ? total(.rem) : nil
    return SleepDraft(
        sourceFileID: id, kind: ImportSource.isImported(id) ? .imported : .details, fileVersion: 5, day: DayKey(string: day)!, tzOffsetMinutes: tz,
        bedTime: bed, wakeTime: wake, deepMinutes: total(.deep), lightMinutes: total(.light), remMinutes: rem,
        awakeMinutes: stages.isEmpty ? awake : total(.awake), segments: segments, hrStart: bed, hrIntervalSeconds: 60,
        hrValues: (0 ..< minutes).map { [0, 255].contains($0 % 97) ? 0 : 48 + $0 * 7 % 23 }, spo2Start: spo2.isEmpty ? nil : bed.addingTimeInterval(600),
        spo2IntervalSeconds: 60, spo2Values: spo2, wakeCount: nil, sleepQuality: nil, isNap: isNap,
        rr: rr ? [RRSegment(tsRaw: Int64(bed.timeIntervalSince1970), intervalsMs: (0 ..< minutes * 60).map { 980 + ($0 * 37 % 11 - 5) * 10 })] : [])
}

func minutes(_ day: String, tz: Int, _ values: [Int: (steps: Int?, hr: Int?)], moving: [Int] = [], fill: (inout MinuteSeries) -> Void = { _ in }) -> MinuteSeries {
    var s = MinuteSeries(day: DayKey(string: day)!, tzOffsetMinutes: tz)
    for (m, v) in values {
        s.steps[m] = v.steps
        s.heartRate[m] = v.hr
    }
    for m in moving { s.activityLevel[m] = 3 + m % 3 }
    fill(&s)
    return s
}

func walk(_ id: String, _ day: String, tz: Int, _ start: String, seconds: Int, active: Int, meters: Int?) -> WorkoutDraft {
    var w = WorkoutDraft(sourceFileID: id, sport: "outdoor_walking", start: time(start), end: time(start).addingTimeInterval(Double(seconds)),
                         day: DayKey(string: day)!, tzOffsetMinutes: tz, activeSeconds: active)
    w.distanceMeters = meters
    return w
}

@MainActor
func mixed() async -> ModelContext {
    let store = container(), c = store.mainContext
    Stores.open.append(store)
    let first = Band(name: "Xiaomi Smart Band 10 Pro 5E6F, \"left\"", mac: "AA:BB:CC:DD:5E:6F"), second = Band(name: "Redmi Watch 5 Active 1A2B", mac: "1A2B")
    first.id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    second.id = UUID(uuidString: "99999999-2222-3333-4444-555555555555")!
    first.addedAt = now.addingTimeInterval(-9e6)
    second.addedAt = now.addingTimeInterval(-8e6)
    c.insert(first)
    c.insert(second)

    // The first band: its files, read as the app reads them, and an import beside and over them.
    for name in ["daily details v4", "sleep details v5", "sleep details v2", "sleep stages v2, five", "manual samples v2", "v5 all bits set",
                 "v1 SpO2 97", "daily details v3"] {
        let data = fixture(name)
        c.insert(ActivityBlob(bandID: first.id, id: ActivityFileID(data.prefix(7))!, data: data))
    }
    try? c.save()
    let ingest = ActivityIngest(context: c)
    _ = await ingest.ingestPending()
    let filed = ((try? c.fetch(FetchDescriptor<MinuteDay>(sortBy: [SortDescriptor(\.dayIndex)]))) ?? []).last!
    func imported(_ series: MinuteSeries, _ records: ImportedRecords) -> ImportedDayDraft {
        ImportedDayDraft(day: series.day, tzOffsetMinutes: series.tzOffsetMinutes, steps: Packed.pack16(series.steps), distance: Data(), kcal: Data(),
                         heartRate: Packed.pack8(series.heartRate), records: records)
    }
    var old = ImportedRecords()
    old.summary = DaySummaryDraft(day: DayKey(string: "2024-12-31")!, tzOffsetMinutes: 180, sourceFileID: "mifitness-day-2024-12-31", fileVersion: 0,
                                  steps: 4321, activeCalories: 210, hrResting: 57, hrMin: 49, hrMax: 141, hrAvg: 72)
    old.sleeps = [night("mifitness-sleep-1", "2024-12-31", tz: 180, from: "2024-12-30T20:30:00Z", to: "2024-12-31T04:00:00Z",
                        stages: [(.light, 200), (.deep, 80), (.awake, 10), (.light, 160)])]
    old.workouts = [walk("mifitness-workout-1", "2024-12-31", tz: 180, "2024-12-31T09:00:00Z", seconds: 1900, active: 1800, meters: 2400)]
    old.readings = [ManualReadingDraft(sourceFileID: "mifitness-spo2-1", ts: time("2024-12-31T10:00:07Z"), day: DayKey(string: "2024-12-31")!, kind: "spo2", value: 97)]
    old.moving = [720, 721]
    _ = await ingest.store(imported: [
        // The last minute of one year and the first of the next, both 2024 in UTC.
        imported(minutes("2024-12-31", tz: 180, [720: (90, 101), 721: (95, 104), 1439: (12, 80)]), old),
        imported(minutes("2025-01-01", tz: 180, [0: (13, 81), 600: (0, nil)]), ImportedRecords()),
        imported(minutes(filed.day, tz: filed.tzOffsetMinutes, Dictionary(uniqueKeysWithValues: (0 ..< 1440).map { ($0, (steps: 2, hr: 70)) })), ImportedRecords()),
    ], bandID: first.id)
    await ingest.applyImports()

    // The second band, in India: rows the way ingest leaves them.
    let b = second.id, tz = 330
    c.insert(MinuteDay(bandID: b, draft: MinuteDayDraft(series: minutes("2025-10-10", tz: tz, [600: (100, 90), 601: (120, 250), 602: (0, nil), 603: (nil, 29)],
                                                                        moving: [600, 601, 700]) { s in
        s.spo2[610] = 96
        s.stress[611] = 0
        s.stress[612] = 41
        s.kcal[601] = 7
        s.distance[601] = 84
    }, sourceFileIDs: ["file"])))
    var totals = DaySummaryDraft(day: DayKey(string: "2025-10-10")!, tzOffsetMinutes: tz, sourceFileID: "file-day", fileVersion: 5, steps: 5000,
                                 activeCalories: 320, calories: 1900, hrResting: 58, hrMin: 47, hrMax: 151, hrAvg: 74, stressAvg: 33, stressMin: 4,
                                 stressMax: 80, standingMask: 0b1111_0000_0001, spo2Avg: 96, spo2Min: 91, spo2Max: 99, trainingLoadDay: 40, trainingLoadWeek: 210,
                                 trainingLoadLevel: 2, vitalityCurrent: 77, recoveryHours: 9)
    c.insert(DaySummary(bandID: b, draft: totals))
    // A second summary of the day, written earlier: the larger one counts.
    totals.steps = 3100
    totals.sourceFileID = "file-day-early"
    c.insert(DaySummary(bandID: b, draft: totals))
    // Over midnight in India and in UTC, then the same night from another file, and a nap.
    let main = night("file-night", "2025-10-10", tz: tz, from: "2025-10-09T17:40:00Z", to: "2025-10-10T01:10:00Z",
                     stages: [(.light, 100), (.deep, 90), (.awake, 25), (.light, 140), (.rem, 80), (.awake, 15)], spo2: Array(repeating: 95, count: 60) + [92, 60, 98], rr: true)
    c.insert(SleepRecord(bandID: b, draft: main))
    c.insert(SleepRR(bandID: b, draft: main))
    var twice = main
    twice.sourceFileID = "file-night-stages"
    twice.isPrimary = false
    c.insert(SleepRecord(bandID: b, draft: twice))
    c.insert(SleepRecord(bandID: b, draft: night("file-nap", "2025-10-10", tz: tz, from: "2025-10-10T08:30:00Z", to: "2025-10-10T09:05:00Z", stages: [], isNap: true, awake: 5)))
    c.insert(Workout(bandID: b, draft: walk("file-walk-1", "2025-10-10", tz: tz, "2025-10-10T12:30:00Z", seconds: 2000, active: 1800, meters: 5000)))
    var run = walk("file-walk-2", "2025-10-10", tz: tz, "2025-10-10T18:20:00Z", seconds: 1200, active: 1200, meters: nil)
    (run.sport, run.steps, run.calories, run.totalCalories) = ("outdoor_running", 3300, 180, 205)
    (run.hrAvg, run.hrMax, run.hrMin, run.paceAvg, run.paceBest) = (148, 171, 96, 374, 338)
    (run.speedAvg, run.speedMax, run.cadenceAvg, run.cadenceMax) = (9.6123, 11.005, 165, 180)
    (run.aerobicEffect, run.anaerobicEffect, run.vo2max, run.recoveryHours, run.load, run.vitality) = (3.1, 0.449, 44, 20, 88, 12)
    c.insert(Workout(bandID: b, draft: run))
    // Partly from the band; a night without a day; a summary alone; a reading alone; a workout alone.
    c.insert(MinuteDay(bandID: b, draft: MinuteDayDraft(series: minutes("2025-10-11", tz: tz, [5: (50, 88), 1439: (51, 89)]), sourceFileIDs: ["file", "mifitness"])))
    c.insert(DaySummary(bandID: b, draft: DaySummaryDraft(day: DayKey(string: "2025-10-11")!, tzOffsetMinutes: tz, sourceFileID: "mifitness-day-2025-10-11",
                                                          fileVersion: 0, steps: 777)))
    c.insert(SleepRecord(bandID: b, draft: night("mifitness-sleep-2", "2025-10-12", tz: tz, from: "2025-10-11T18:40:00Z", to: "2025-10-12T00:10:00Z", stages: [], awake: 20)))
    c.insert(DaySummary(bandID: b, draft: DaySummaryDraft(day: DayKey(string: "2025-10-13")!, tzOffsetMinutes: tz, sourceFileID: "file-13", fileVersion: 5, steps: nil, hrResting: 250)))
    c.insert(ManualReading(bandID: b, draft: ManualReadingDraft(sourceFileID: "mifitness-stress-1", ts: time("2025-06-01T07:00:00Z"), day: DayKey(string: "2025-06-01")!,
                                                                kind: "stress", value: 30)))
    c.insert(ManualReading(bandID: b, draft: ManualReadingDraft(sourceFileID: "file-t", ts: time("2025-06-01T08:00:00Z"), day: DayKey(string: "2025-06-01")!,
                                                                kind: "temperature", value: 0x2_0E4C, celsius: 36.6)))
    c.insert(Workout(bandID: b, draft: walk("mifitness-workout-2", "2025-05-20", tz: 60, "2025-05-19T23:30:00Z", seconds: 600, active: 600, meters: 700)))
    // Today: the band's last word is ahead of its files.
    c.insert(MinuteDay(bandID: b, draft: MinuteDayDraft(series: minutes("2025-10-15", tz: tz, [500: (400, 90), 501: (80, 91)]), sourceFileIDs: ["file"])))
    c.insert(DaySummary(bandID: b, draft: DaySummaryDraft(day: DayKey(string: "2025-10-15")!, tzOffsetMinutes: tz, sourceFileID: "file-15", fileVersion: 5, steps: 300)))
    for (ts, steps) in [("2025-10-15T08:00:00Z", 350), ("2025-10-15T15:00:00Z", 3456), ("2025-10-14T21:59:59Z", 9000), ("2025-10-14T22:00:00Z", 1)] {
        c.insert(Sample(bandID: b, draft: SampleDraft(kind: "live", ts: time(ts).addingTimeInterval(ts.hasSuffix("59Z") ? 0.75 : 0.25), steps: steps, calories: steps / 20,
                                                      heartRate: steps == 1 ? 0 : 80, standingHours: 3)))
    }
    // Winter time, and a day with nothing else.
    c.insert(Sample(bandID: first.id, draft: .battery(61, at: time("2025-01-20T23:30:00Z"))))
    try? c.save()
    for band in [first.id, second.id] {
        DailyRollup.recompute(context: c, bandID: band, from: DayKey(string: "2023-11-01")!, now: now, profile: Profile(age: 40))
    }
    try? c.save()
    return c
}

@MainActor
func large(_ file: URL) -> ModelContext {
    let store = container(file), c = store.mainContext
    Stores.open.append(store)
    let band = Band(name: "Xiaomi Smart Band 9 5E6F", mac: "5E6F")
    c.insert(band)
    for i in 0 ..< 730 {
        let day = DayKey(string: "2025-10-15")!.adding(days: -i), start = day.start(offsetMinutes: 120)
        var s = MinuteSeries(day: day, tzOffsetMinutes: 120)
        for m in 0 ..< 1440 {
            s.steps[m] = m > 420 ? (m * 7 + i) % 60 : 0
            s.heartRate[m] = 55 + (m + i) % 70
            if m % 10 == 0 { s.spo2[m] = 95 + m % 5 }
            if m % 5 == 0 { s.stress[m] = 20 + m % 40 }
            s.activityLevel[m] = m % 6
        }
        c.insert(MinuteDay(bandID: band.id, draft: MinuteDayDraft(series: s, sourceFileIDs: ["file-\(i)"])))
        c.insert(DaySummary(bandID: band.id, draft: DaySummaryDraft(day: day, tzOffsetMinutes: 120, sourceFileID: "day-\(i)", fileVersion: 5, steps: 40_000 + i, hrResting: 55)))
        let sleep = night("night-\(i)", day.string, tz: 120, from: Payload.iso.string(from: start.addingTimeInterval(-3600)),
                          to: Payload.iso.string(from: start.addingTimeInterval(23_400)), stages: [(.light, 210), (.deep, 90), (.rem, 90), (.awake, 10), (.light, 50)], rr: true)
        c.insert(SleepRecord(bandID: band.id, draft: sleep))
        c.insert(SleepRR(bandID: band.id, draft: sleep))
        for k in 0 ..< 60 { c.insert(Sample(bandID: band.id, draft: SampleDraft(kind: "live", ts: start.addingTimeInterval(Double(25_000 + k * 900)), steps: k * 100, heartRate: 70))) }
    }
    try? c.save()
    DailyRollup.recompute(context: c, bandID: band.id, from: DayKey(string: "2023-10-01")!, now: now, profile: Profile(age: 40))
    try? c.save()
    // As after a launch: nothing in memory yet.
    let fresh = container(file)
    Stores.open.append(fresh)
    return fresh.mainContext
}

// MARK: writing

@MainActor
func dump(_ c: ModelContext, to url: URL) throws {
    func all<T: PersistentModel>(_ type: T.Type) throws -> [T] { try c.fetch(FetchDescriptor<T>()) }
    func b64(_ d: Data) -> String { d.base64EncodedString() }
    func t(_ d: Date?) -> Any { d?.timeIntervalSince1970 ?? NSNull() }
    /// The stored properties by name; numbers and texts only.
    func plain(_ pairs: [(String, Any?)]) -> [String: Any] { Dictionary(uniqueKeysWithValues: pairs.map { ($0.0, $0.1 ?? NSNull()) }) }
    var rows: [String: Any] = ["now": now.timeIntervalSince1970]
    rows["bands"] = try all(Band.self).map { (r: Band) -> [String: Any] in
        plain([("id", r.id.uuidString), ("name", r.name), ("model", r.model), ("mac", r.mac)])
    }
    rows["minutes"] = try all(MinuteDay.self).map { (r: MinuteDay) -> [String: Any] in
        plain([("band", r.bandID.uuidString), ("day", r.day), ("index", r.dayIndex), ("tz", r.tzOffsetMinutes), ("files", r.sourceFileIDs), ("steps", b64(r.steps)),
               ("distance", b64(r.distance)), ("hr", b64(r.heartRate)), ("spo2", b64(r.spo2)), ("stress", b64(r.stress)), ("kcal", b64(r.kcal)), ("activity", b64(r.activity))])
    }
    rows["summaries"] = try all(DaySummary.self).map { (r: DaySummary) -> [String: Any] in
        var row = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(r.draft))) as? [String: Any] ?? [:]
        row["day"] = r.day
        row["band"] = r.bandID.uuidString
        return row
    }
    rows["sleeps"] = try all(SleepRecord.self).map { (r: SleepRecord) -> [String: Any] in
        plain([("band", r.bandID.uuidString), ("file", r.sourceFileID), ("day", r.day), ("tz", r.tzOffsetMinutes), ("bed", t(r.bedTime)), ("wake", t(r.wakeTime)),
               ("deep", r.deepMinutes), ("light", r.lightMinutes), ("rem", r.remMinutes), ("awake", r.awakeMinutes), ("stages", b64(r.stageTimeline)),
               ("hrStart", t(r.hrStart)), ("hrEvery", r.hrIntervalSeconds), ("hr", b64(r.hrValues)), ("spo2Start", t(r.spo2Start)), ("spo2Every", r.spo2IntervalSeconds),
               ("spo2", b64(r.spo2Values)), ("wakeCount", r.wakeCount), ("nap", r.isNap), ("primary", r.isPrimary), ("hasRR", r.hasRR)])
    }
    rows["readings"] = try all(ManualReading.self).map { (r: ManualReading) -> [String: Any] in
        plain([("band", r.bandID.uuidString), ("file", r.sourceFileID), ("ts", t(r.ts)), ("day", r.day), ("kind", r.kind), ("value", r.value), ("celsius", r.celsius)])
    }
    rows["samples"] = try all(Sample.self).map { (r: Sample) -> [String: Any] in
        plain([("band", r.bandID.uuidString), ("kind", r.kind), ("ts", t(r.ts)), ("steps", r.steps), ("calories", r.calories), ("hr", r.heartRate),
               ("standing", r.standingHours), ("level", r.level)])
    }
    rows["workouts"] = try all(Workout.self).map { (r: Workout) -> [String: Any] in
        plain([("band", r.bandID.uuidString), ("file", r.sourceFileID), ("sport", r.sport), ("start", t(r.start)), ("end", t(r.end)), ("day", r.day), ("tz", r.tzOffsetMinutes),
               ("active_s", r.activeSeconds), ("distance_m", r.distanceMeters), ("steps", r.steps), ("active_calories", r.calories), ("total_calories", r.totalCalories),
               ("hr_avg", r.hrAvg), ("hr_max", r.hrMax), ("hr_min", r.hrMin), ("pace_avg", r.paceAvg), ("pace_best", r.paceBest), ("speed_avg", r.speedAvg),
               ("speed_max", r.speedMax), ("cadence_avg", r.cadenceAvg), ("cadence_max", r.cadenceMax), ("aerobic_effect", r.aerobicEffect),
               ("anaerobic_effect", r.anaerobicEffect), ("vo2max", r.vo2max), ("recovery_h", r.recoveryHours), ("load", r.load), ("vitality", r.vitality)])
    }
    rows["scores"] = try all(DailyScore.self).map { (r: DailyScore) -> [String: Any] in
        plain([("band", r.bandID.uuidString), ("day", r.day), ("sleep", r.sleepScore), ("recovery", r.recoveryScore), ("strain", r.strain), ("rhr", r.rhr), ("hrv", r.hrv),
               ("sleepConfidence", r.sleepConfidence), ("recoveryConfidence", r.recoveryConfidence), ("strainConfidence", r.strainConfidence), ("algo", r.algoVersion),
               ("result", String(decoding: r.contributors, as: UTF8.self))])
    }
    try JSONSerialization.data(withJSONObject: rows).write(to: url)
}

/// The most memory this process has had, MB.
func peak() -> Int {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Int(usage.ru_maxrss) / 1_048_576
}

@MainActor
func scenario(_ name: String, _ c: ModelContext) async throws {
    let folder = out.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for format in [DataExport.Format.csv, .json] {
        // Whatever else the main thread has to do meanwhile: how long it waits at most.
        let ticks = Task { @MainActor in
            var longest = 0.0, last = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1))
                longest = max(longest, Date().timeIntervalSince(last))
                last = Date()
            }
            return longest
        }
        var shares: [Double] = []
        let started = Date(), before = peak()
        try await DataExport(context: c, zone: berlin).write(format, to: folder.appendingPathComponent("\(format.rawValue).zip"), app: "test", now: now) { shares.append($0) }
        let seconds = Date().timeIntervalSince(started)
        ticks.cancel()
        let longest = await ticks.value
        guard shares.last == 1, shares == shares.sorted(), shares.allSatisfy({ (0 ... 1).contains($0) }) else { fail("\(name): progress \(shares)") }
        if c.hasChanges { fail("\(name): the export changed the store") }
        print(String(format: "   \(name) \(format.rawValue): %.2f s, main thread busy at most %.3f s at once, %d MB more memory at the peak", seconds, longest, peak() - before))
    }
    // After the export: the rows it left behind.
    try dump(c, to: folder.appendingPathComponent("rows.json"))
}

@MainActor
func run() async throws {
    guard TimeZone.current.identifier == berlin.identifier else { fail("run with TZ=Europe/Berlin") }
    try? FileManager.default.removeItem(at: out)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

    // First, while the memory is still low.
    let file = out.appendingPathComponent("large.store")
    try await scenario("large", large(file))
    try await scenario("mixed", mixed())

    let demo = container()
    Stores.open.append(demo)
    DemoData.seed(demo.mainContext, .full, now: now)
    try await scenario("demo", demo.mainContext)

    let empty = container()
    Stores.open.append(empty)
    empty.mainContext.insert(Band(name: "Xiaomi Smart Band 9 5E6F", mac: "5E6F"))
    try await scenario("empty", empty.mainContext)
    let nothing = container()
    Stores.open.append(nothing)
    try await scenario("nothing", nothing.mainContext)
}

Task { @MainActor in
    do { try await run() } catch { fail("\(error)") }
    exit(0)
}
dispatchMain()
