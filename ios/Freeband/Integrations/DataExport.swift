import Foundation
import SwiftData

/// Everything stored on the phone, for other programs: a zip with one CSV per table, or with one
/// JSON file (docs/API.md, "Telefondan dışa aktarma"). What Freeband itself reads back is the full
/// backup (BackupStore.swift).
///
/// Rows are read on the main context a few days at a time, with a pause after each page. Minutes and
/// nights, by far the most work, are turned into text off the main thread, like all the packing.
@MainActor
struct DataExport {
    enum Format: String, Sendable {
        case csv, json
    }

    /// The lists of the JSON file and the tables of the CSV one, in the order they are written.
    /// `days` is last: which days there are is known once everything else was read.
    enum Table: String, CaseIterable, Sendable {
        case samples, minutes, sleep, scores, workouts, readings, days

        /// CSV columns: the names of the JSON fields. "column=a.b" is field b of field a.
        var columns: [String] {
            let own: String = switch self {
            case .samples: "local_time ts tz_offset_min type steps calories heart_rate standing_hours level"
            case .minutes: "local_time ts tz_offset_min source steps heart_rate spo2 stress active_calories distance_m"
            case .sleep: "local_time local_end ts end tz_offset_min source is_nap asleep_min deep_min=minutes.deep light_min=minutes.light "
                + "rem_min=minutes.rem awake_min=minutes.awake wake_count efficiency hr_min spo2_avg spo2_min hrv_rmssd stages"
            case .scores: "ts tz_offset_min sleep recovery strain rhr hrv_rmssd sleep_confidence=confidence.sleep "
                + "recovery_confidence=confidence.recovery strain_confidence=confidence.strain algo contributors"
            case .workouts: "local_time local_end ts end tz_offset_min source sport active_s distance_m steps active_calories total_calories "
                + "hr_avg hr_max hr_min pace_avg pace_best speed_avg speed_max cadence_avg cadence_max aerobic_effect anaerobic_effect "
                + "vo2max recovery_h load vitality"
            case .readings: "local_time ts tz_offset_min source kind value"
            case .days: "ts tz_offset_min source steps active_calories total_calories moving_min active_min stood_hours sleep_min nap_min "
                + "sleep_score recovery strain rhr hrv_rmssd hr_avg hr_min hr_max stress_avg stress_min stress_max spo2_avg spo2_min spo2_max "
                + "training_load training_load_week vitality recovery_h workouts workout_s"
            }
            return ["device_id", "device_name", "date"] + own.split(separator: " ").map(String.init)
        }
    }

    /// Whether a record came from the band or with an import, as the screens say it.
    enum Source: String, Sendable {
        case band, mifitness, mixed

        init(_ sourceFileID: String) { self = ImportSource.isImported(sourceFileID) ? .mifitness : .band }

        init(_ day: MinuteDay) { self = day.isImported ? .mifitness : day.hasImported ? .mixed : .band }
    }

    let context: ModelContext
    /// The phone's, for what has no time zone of its own.
    var zone = TimeZone.current

    // MARK: reading the store

    /// `progress`: 0 to 1.
    func write(_ format: Format, to url: URL, app: String, now: Date = Date(), progress: (Double) -> Void = { _ in }) async throws {
        try context.save()
        let bands = try context.fetch(FetchDescriptor<Band>(sortBy: [SortDescriptor(\.addedAt)]))
        let marks = Marks(format: format, names: Dictionary(bands.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }))
        let output = try Output(url, marks: marks, head: [
            "schema": "freeband.v1", "exported_at": Payload.iso.string(from: now), "app_version": app, "tz": zone.identifier,
            "devices": bands.map { ["id": $0.id.uuidString, "name": $0.name, "model": $0.model] },
        ])

        // Roughly what a row of each costs.
        let minuteDays = try context.fetchCount(FetchDescriptor<MinuteDay>())
        let total = try context.fetchCount(FetchDescriptor<Sample>()) + minuteDays * 110 + context.fetchCount(FetchDescriptor<SleepRecord>()) * 5
            + context.fetchCount(FetchDescriptor<DailyScore>()) * 5 + context.fetchCount(FetchDescriptor<ManualReading>())
        var done = 0
        func step(_ cost: Int) {
            done += cost
            progress(min(Double(done) / Double(max(total, 1)), 1))
        }

        var days = Days()
        for row in try offsets(MinuteDay.self, [\.bandID, \.dayIndex, \.tzOffsetMinutes]) { days.add(row.bandID, row.dayIndex, offset: row.tzOffsetMinutes) }
        for row in try offsets(DaySummary.self, [\.bandID, \.dayIndex, \.tzOffsetMinutes]) { days.add(row.bandID, row.dayIndex, offset: row.tzOffsetMinutes) }

        try await output.open(.samples)
        try await pages(1, [SortDescriptor(\Sample.ts), SortDescriptor(\Sample.kind)], day: { DayKey(date: $0.ts, offsetMinutes: 0).index }, within: { lo, hi in
            let from = DayKey(index: lo).start(offsetMinutes: 0), to = DayKey(index: hi + 1).start(offsetMinutes: 0)
            return #Predicate<Sample> { $0.ts >= from && $0.ts < to }
        }) { rows in
            try await output.add(Records(rows.map { row in
                let offset = zone.secondsFromGMT(for: row.ts) / 60, day = DayKey(date: row.ts, offsetMinutes: offset)
                days.add(row.bandID, day.index, .band)
                return marks.mark(Payload.sample(SampleDraft(sample: row)), row.bandID, day, offset, from: row.ts)
            }))
            step(rows.count)
        }

        try await output.open(.minutes)
        try await pages(5, [SortDescriptor(\MinuteDay.dayIndex)], day: \.dayIndex, within: { lo, hi in
            #Predicate<MinuteDay> { $0.dayIndex >= lo && $0.dayIndex <= hi }
        }) { rows in
            try await output.add(rows.map { Minutes(band: $0.bandID, series: $0.series, source: Source($0)) })
            step(rows.count * 100)
        }

        try await output.open(.sleep)
        try await pages(10, [SortDescriptor(\SleepRecord.dayIndex), SortDescriptor(\SleepRecord.bedTime)], day: \.dayIndex, within: { lo, hi in
            #Predicate<SleepRecord> { $0.isPrimary && $0.dayIndex >= lo && $0.dayIndex <= hi }
        }) { rows in
            var beats: [String: [RRSegment]] = [:]
            if rows.contains(where: \.hasRR), let lo = rows.first?.dayIndex, let hi = rows.last?.dayIndex {
                for row in try context.fetch(FetchDescriptor<SleepRR>(predicate: #Predicate { $0.dayIndex >= lo && $0.dayIndex <= hi })) {
                    beats["\(row.bandID) \(row.sourceFileID)"] = row.segments
                }
            }
            for row in rows { days.add(row.bandID, row.dayIndex, Source(row.sourceFileID), offset: row.tzOffsetMinutes) }
            try await output.add(rows.map { Night(band: $0.bandID, sleep: $0.draft(rr: beats["\($0.bandID) \($0.sourceFileID)"] ?? [])) })
            step(rows.count * 5)
        }

        try await output.open(.scores)
        try await pages(10, [SortDescriptor(\DailyScore.dayIndex)], day: \.dayIndex, within: { lo, hi in
            #Predicate<DailyScore> { $0.dayIndex >= lo && $0.dayIndex <= hi }
        }) { rows in
            try await output.add(Records(rows.map { row in
                let offset = phoneOffset(row.dayKey)
                days.add(row.bandID, row.dayIndex)
                return marks.mark(Payload.scoreRecord(row, tzOffsetMinutes: offset), row.bandID, row.dayKey, offset)
            }))
            step(rows.count * 5)
        }

        try await output.open(.workouts)
        try await pages(30, [SortDescriptor(\Workout.dayIndex), SortDescriptor(\Workout.start)], day: \.dayIndex, within: { lo, hi in
            #Predicate<Workout> { $0.dayIndex >= lo && $0.dayIndex <= hi }
        }) { rows in
            try await output.add(Records(rows.map { row in
                let source = Source(row.sourceFileID)
                days.add(row.bandID, row.dayIndex, source, offset: row.tzOffsetMinutes)
                return marks.mark(Payload.workoutRecord(row), row.bandID, DayKey(index: row.dayIndex), row.tzOffsetMinutes, source, from: row.start, to: row.end)
            }))
        }

        try await output.open(.readings)
        try await pages(2, [SortDescriptor(\ManualReading.dayIndex), SortDescriptor(\ManualReading.ts), SortDescriptor(\ManualReading.kind)],
                        day: \.dayIndex, within: { lo, hi in
            #Predicate<ManualReading> { $0.dayIndex >= lo && $0.dayIndex <= hi }
        }) { rows in
            try await output.add(Records(rows.map { row in
                let source = Source(row.sourceFileID), day = DayKey(index: row.dayIndex)
                days.add(row.bandID, row.dayIndex, source)
                let offset = days.offsets[row.bandID]?[row.dayIndex] ?? phoneOffset(day)
                return marks.mark(Payload.readingRecord(row), row.bandID, day, offset, source, from: row.ts)
            }))
            step(rows.count)
        }

        try await output.open(.days)
        for band in days.found.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            let found = days.found[band]?.keys.sorted() ?? []
            for start in stride(from: 0, to: found.count, by: 10) {
                let part = Array(found[start ..< min(start + 10, found.count)])
                try await output.add(Records(dayRecords(band, part, days, now: now).map { marks.mark($0.record, band, $0.day, $0.offset, $0.source) }))
                step(part.count * 10)
                await Task.yield()
            }
        }
        try await output.finish()
        progress(1)
    }

    private func phoneOffset(_ day: DayKey) -> Int { zone.secondsFromGMT(for: day.start(offsetMinutes: 0)) / 60 }

    private func offsets<Row: PersistentModel>(_ type: Row.Type, _ columns: [PartialKeyPath<Row>]) throws -> [Row] {
        var all = FetchDescriptor<Row>()
        all.propertiesToFetch = columns
        return try context.fetch(all)
    }

    /// Every row, `size` days at a time from the oldest on, skipping stretches without any. By day
    /// and not by a row offset: rows of two bands that sort alike could then come twice or not at all.
    private func pages<Row: PersistentModel>(_ size: Int, _ sort: [SortDescriptor<Row>], day: (Row) -> Int,
                                             within: (Int, Int) -> Predicate<Row>, _ take: ([Row]) async throws -> Void) async throws {
        // Far outside any date a file can hold.
        var from = -1_000_000
        while true {
            var next = FetchDescriptor<Row>(predicate: within(from, 1_000_000), sortBy: sort)
            next.fetchLimit = 1
            guard let start = try context.fetch(next).first.map(day) else { return }
            try await take(context.fetch(FetchDescriptor<Row>(predicate: within(start, start + size - 1), sortBy: sort)))
            from = start + size
            await Task.yield()
        }
    }

    // MARK: the day's totals

    /// Which days there are, collected while the other tables are written.
    private struct Days {
        /// Per band and day, where its samples, sleeps, workouts and readings came from: what is
        /// left to go by on a day without minutes, totals or a night.
        var found: [UUID: [Int: Set<Source>]] = [:]
        /// Minutes east of UTC, from the first row that says it: minutes, totals, sleep, workout.
        var offsets: [UUID: [Int: Int]] = [:]

        mutating func add(_ band: UUID, _ day: Int, _ source: Source? = nil, offset: Int? = nil) {
            found[band, default: [:]][day, default: []].formUnion(source.map { [$0] } ?? [])
            if let offset, offsets[band]?[day] == nil { offsets[band, default: [:]][day] = offset }
        }
    }

    /// The numbers Today, Sleep and Trends show for these days (ShownDay, HealthHistory).
    private func dayRecords(_ band: UUID, _ part: [Int], _ days: Days, now: Date) throws
        -> [(day: DayKey, offset: Int, source: Source, record: [String: Any])] {
        guard let lo = part.first, let hi = part.last else { return [] }
        let minutes = Dictionary(grouping: try context.fetch(FetchDescriptor<MinuteDay>(
            predicate: #Predicate { $0.bandID == band && $0.dayIndex >= lo && $0.dayIndex <= hi })), by: \.dayIndex)
        let summaries = Dictionary(grouping: try context.fetch(FetchDescriptor<DaySummary>(
            predicate: #Predicate { $0.bandID == band && $0.dayIndex >= lo && $0.dayIndex <= hi })), by: \.dayIndex)
        let sleeps = Dictionary(grouping: try context.fetch(FetchDescriptor<SleepRecord>(
            predicate: #Predicate { $0.bandID == band && $0.isPrimary && $0.dayIndex >= lo && $0.dayIndex <= hi },
            sortBy: [SortDescriptor(\.bedTime)])), by: \.dayIndex)
        let scores = Dictionary(grouping: try context.fetch(FetchDescriptor<DailyScore>(
            predicate: #Predicate { $0.bandID == band && $0.dayIndex >= lo && $0.dayIndex <= hi })), by: \.dayIndex)
        let workouts = Dictionary(grouping: try context.fetch(FetchDescriptor<Workout>(
            predicate: #Predicate { $0.bandID == band && $0.dayIndex >= lo && $0.dayIndex <= hi })), by: \.dayIndex)
        let today = DayKey.current(now, timeZone: zone)

        return part.map { index in
            let day = DayKey(index: index)
            let row = minutes[index]?.first, summary = ShownDay.summary(summaries[index] ?? []), night = ShownDay.mainSleep(sleeps[index] ?? [])
            let score = scores[index]?.last, result = score?.result, sessions = workouts[index] ?? []
            let shown = score.map { Payload.scoreRecord($0, tzOffsetMinutes: 0) } ?? [:]

            let offset = days.offsets[band]?[index] ?? phoneOffset(day)
            var source = Source.band
            if row == nil, summary == nil, night == nil {
                let others = days.found[band]?[index] ?? []
                if others.contains(.mifitness) { source = others.count > 1 ? .mixed : .mifitness }
            } else if let partly = ShownDay.partlyImported(minutes: row, summary: summary, night: night) {
                source = partly ? .mixed : .mifitness
            }

            func whole(_ v: Double?) -> Int? { v.flatMap { $0.isFinite ? Int($0.rounded()) : nil } }
            // Today goes on: like the app, with what the band said last.
            let steps: Int? = day == today ? DailyRollup.steps(context: context, bandID: band, day: day, now: now) : summary?.steps
            let asleep = whole(ShownDay.sleepMinutes(result, night))
            let napped: Int? = whole(result.map { shown in shown.naps.reduce(0.0) { $0 + $1.minutes } })
            let rhr = whole(ShownDay.restingHR(score, summary))
            let oxygen: Double? = ShownDay.bloodOxygen(result, summary).map { ($0 * 10).rounded() / 10 }
            let trained: Int = sessions.reduce(0) { $0 + $1.activeSeconds }
            let values: [String: Any?] = [
                "steps": steps,
                "active_calories": summary?.activeCalories, "total_calories": summary?.calories,
                "moving_min": row?.series.movingMinutes, "active_min": ShownDay.activeMinutes(result),
                "stood_hours": summary?.standingMask?.nonzeroBitCount,
                "sleep_min": asleep, "nap_min": napped,
                "sleep_score": shown["sleep"], "recovery": shown["recovery"], "strain": shown["strain"], "hrv_rmssd": shown["hrv_rmssd"],
                "rhr": rhr,
                "hr_avg": summary?.hrAvg, "hr_min": summary?.hrMin, "hr_max": summary?.hrMax,
                "stress_avg": summary?.stressAvg, "stress_min": summary?.stressMin, "stress_max": summary?.stressMax,
                "spo2_avg": oxygen, "spo2_min": summary?.spo2Min, "spo2_max": summary?.spo2Max,
                "training_load": summary?.trainingLoadDay, "training_load_week": summary?.trainingLoadWeek,
                "vitality": summary?.vitalityCurrent, "recovery_h": summary?.recoveryHours,
                "workouts": sessions.count, "workout_s": trained,
            ]
            var record: [String: Any] = values.mapValues { $0 ?? NSNull() }
            record["type"] = "day"
            record["ts"] = Payload.iso.string(from: day.start(offsetMinutes: offset))
            return (day, offset, source, record)
        }
    }

    // MARK: writing the file

    /// Finished records on their way to the output.
    private struct Records: @unchecked Sendable {
        let rows: [[String: Any]]
        init(_ rows: [[String: Any]]) { self.rows = rows }
    }

    private struct Minutes: Sendable {
        let band: UUID
        let series: MinuteSeries
        let source: Source
    }

    private struct Night: Sendable {
        let band: UUID
        let sleep: SleepDraft
    }

    /// Adds what every record of an export has besides the fields of its type.
    private struct Marks: Sendable {
        let format: Format
        let names: [UUID: String]

        func mark(_ record: [String: Any], _ band: UUID, _ day: DayKey, _ offset: Int, _ source: Source? = nil,
                  from start: Date? = nil, to end: Date? = nil) -> [String: Any] {
            var out = record
            out["device_id"] = band.uuidString
            out["date"] = day.string
            out["tz_offset_min"] = offset
            if let source { out["source"] = source.rawValue }
            if format == .csv {
                out["device_name"] = names[band] ?? ""
                if let start { out["local_time"] = Self.wall(start, offset) }
                if let end { out["local_end"] = Self.wall(end, offset) }
            }
            return out
        }

        /// "2026-10-13 10:42:00", which spreadsheets take for a time.
        private static func wall(_ date: Date, _ offset: Int) -> String {
            let day = DayKey(date: date, offsetMinutes: offset)
            let second = Int(date.timeIntervalSince(day.start(offsetMinutes: offset)).rounded(.down))
            func two(_ v: Int) -> String { v < 10 ? "0\(v)" : "\(v)" }
            return "\(day.string) \(two(second / 3600)):\(two(second / 60 % 60)):\(two(second % 60))"
        }
    }

    /// Turns records into text and packs it, off the main thread.
    private actor Output {
        private let zip: ZipWriter
        private let marks: Marks
        private var table: Table?
        /// Rows of the open table, for the commas.
        private var rows = 0
        /// The minute file that is open.
        private var year: Substring?

        private var isCSV: Bool { marks.format == .csv }

        init(_ url: URL, marks: Marks, head: [String: Any]) throws {
            self.marks = marks
            if marks.format == .csv {
                zip = try ZipWriter(url, entry: "devices.csv")
                let devices = head["devices"] as? [[String: Any]] ?? []
                try zip.write(Self.line(["id", "name", "model"]))
                for device in devices { try zip.write(Self.line(["id", "name", "model"].map { Self.cell(device[$0]) })) }
            } else {
                zip = try ZipWriter(url, entry: "freeband.json")
                // Left open for the lists.
                try zip.write(Self.json(head).dropLast() + Data(",".utf8))
            }
        }

        func open(_ next: Table) throws {
            if isCSV {
                // Minute files open with their first row.
                if next != .minutes {
                    try zip.next("\(next.rawValue).csv")
                    try zip.write(Self.header(next))
                }
            } else {
                try zip.write(Data("\(table == nil ? "" : "\n],")\n\"\(next.rawValue)\":[".utf8))
            }
            table = next
            rows = 0
        }

        func finish() throws {
            if !isCSV { try zip.write(Data("\n]\n}\n".utf8)) }
            try zip.finish()
        }

        func add(_ records: Records) throws { try add(records.rows) }

        private func add(_ records: [[String: Any]]) throws {
            guard let table else { return }
            var out = Data()
            let columns = table.columns.map { column in (column.split(separator: "=").last ?? "").split(separator: ".").map(String.init) }
            for record in records {
                if isCSV {
                    out += Self.line(columns.map { path in
                        Self.cell(path.dropFirst().reduce(record[path[0]]) { ($0 as? [String: Any])?[$1] })
                    })
                } else {
                    out += Data((rows == 0 ? "\n" : ",\n").utf8) + (try Self.json(record))
                }
                rows += 1
            }
            try zip.write(out)
        }

        func add(_ nights: [Night]) throws {
            try add(nights.compactMap { night in
                let d = night.sleep
                guard var record = Payload.sleepRecord(d) else { return nil }
                let m = SleepMetricsCalc.compute(d.input, minutes: [], awakeHRMean: nil)
                record["asleep_min"] = Int(m.totalSleepMinutes.rounded())
                // A webhook's record has a number for everything. Here what the band didn't tell apart stays
                // empty, as in the app: a 0 would count as "no REM" in an average.
                var parts = record["minutes"] as? [String: Any] ?? [:]
                for (name, value) in [("deep", m.deepMinutes), ("light", m.lightMinutes), ("rem", m.remMinutes), ("awake", m.awakeMinutes)]
                where value == nil {
                    parts[name] = NSNull()
                }
                record["minutes"] = parts
                if m.wakeCount == nil { record["wake_count"] = NSNull() }
                return marks.mark(record, night.band, d.day, d.tzOffsetMinutes, Source(d.sourceFileID), from: d.bedTime, to: d.wakeTime)
            })
        }

        /// The same as `add(Records)` would write, put together by hand: there can be a million.
        func add(_ days: [Minutes]) throws {
            for day in days {
                let minutes = Payload.minutes(day.series)
                guard !minutes.isEmpty else { continue }
                let date = day.series.day.string, offset = day.series.tzOffsetMinutes
                let start: String, middle: String, names: [String]
                if isCSV {
                    if year != date.prefix(4) {
                        year = date.prefix(4)
                        try zip.next("minutes-\(date.prefix(4)).csv")
                        try zip.write(Self.header(.minutes))
                    }
                    start = "\(day.band.uuidString),\(Self.cell(marks.names[day.band])),\(date),\(date) "
                    middle = ",\(offset),\(day.source.rawValue),"
                    names = [",", ",", ",", ",", ","]
                } else {
                    start = "{\"device_id\":\"\(day.band.uuidString)\",\"date\":\"\(date)\",\"tz_offset_min\":\(offset),"
                        + "\"source\":\"\(day.source.rawValue)\",\"type\":\"minute\",\"ts\":\""
                    middle = "\",\"steps\":"
                    names = ["heart_rate", "spo2", "stress", "active_calories", "distance_m"].map { ",\"\($0)\":" }
                }

                var text = Text()
                text.bytes.reserveCapacity(minutes.count * 200)
                let base = Int(day.series.start.timeIntervalSince1970)
                var utc = (day: Int.min, name: "")
                for m in minutes {
                    if !isCSV { text.add(rows == 0 ? "\n" : ",\n") }
                    rows += 1
                    text.add(start)
                    if isCSV {
                        text.clock(m.slot)
                        text.add(",")
                    }
                    let seconds = base + m.slot * 60
                    let index = Int((Double(seconds) / 86_400).rounded(.down))
                    if utc.day != index { utc = (index, DayKey(index: index).string + "T") }
                    text.add(utc.name)
                    text.clock((seconds - index * 86_400) / 60)
                    text.add("Z")
                    text.add(middle)
                    text.add(m.steps)
                    for (name, value) in Swift.zip(names, [m.heartRate, m.spo2, m.stress, m.kcal, m.distance]) where isCSV || value != nil {
                        text.add(name)
                        if let value { text.add(value) }
                    }
                    text.add(isCSV ? "\r\n" : "}")
                }
                try zip.write(Data(text.bytes))
            }
        }

        private struct Text {
            var bytes: [UInt8] = []

            mutating func add(_ s: String) { bytes.append(contentsOf: s.utf8) }

            /// Not below 0.
            mutating func add(_ v: Int) {
                if v >= 10 { add(v / 10) }
                bytes.append(UInt8(48 + v % 10))
            }

            /// "07:42:00" of a minute of the day.
            mutating func clock(_ minute: Int) {
                let h = minute / 60, m = minute % 60
                add(h / 10)
                add(h % 10)
                add(":")
                add(m / 10)
                add(m % 10)
                add(":00")
            }
        }

        // MARK: text

        private static func json(_ record: Any) throws -> Data {
            try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys, .withoutEscapingSlashes])
        }

        private static func header(_ table: Table) -> Data { line(table.columns.map { String($0.prefix { $0 != "=" }) }) }

        /// RFC 4180.
        private static func line(_ cells: [String]) -> Data { Data((cells.joined(separator: ",") + "\r\n").utf8) }

        private static func cell(_ value: Any?) -> String {
            guard let value, !(value is NSNull) else { return "" }
            let text: String
            switch value {
            case let v as String: text = v
            case let v as Bool: text = v ? "true" : "false"
            case let v as Int: text = String(v)
            case let v as Double: text = "\(v)"
            default: text = (try? json(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            }
            guard text.utf8.contains(where: { [0x2C, 0x22, 0x0A, 0x0D].contains($0) }) else { return text }
            return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
    }
}
