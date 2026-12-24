import Foundation
import SwiftData

/// What reading a backup into the store changed.
struct RestoreOutcome: Equatable, Sendable {
    var newBands = 0
    var files = 0
    var importedDays = 0
    var readings = 0
    var samples = 0
    var scores = 0
    var profile = false
    /// Every band of the backup, as it is called here: the ids on this phone.
    var bands: [UUID] = []
    var createdAt = Date.distantPast

    var changedAnything: Bool { newBands + files + importedDays + readings + samples + scores > 0 || profile }
}

/// Writes the store into a backup and reads one back (docs/BACKUP.md).
///
/// On the main context, like ActivityIngest, and with a pause between batches so the screen keeps
/// up. Turning rows into bytes, packing and reading the file happen off the main thread.
@MainActor
struct BackupStore {
    let context: ModelContext

    /// Rows handled between two pauses.
    private static let batch = 500

    // MARK: writing

    /// Packs lines off the main thread.
    private actor Output {
        private let zip: ZipWriter
        private let encoder = JSONEncoder()
        private var lines = 0

        init(_ url: URL) throws { zip = try ZipWriter(url, entry: FreebandBackup.entry) }

        func add(_ new: [FreebandBackup.Line]) throws {
            for line in new {
                try zip.write(encoder.encode(line) + [0x0A])
                lines += 1
            }
        }

        func finish() throws {
            try zip.write(encoder.encode(FreebandBackup.Line(end: lines)) + [0x0A])
            try zip.finish()
        }
    }

    /// Writes everything to `url`. `progress`: 0 to 1.
    func write(to url: URL, app: String, profile: Profile, now: Date = Date(), progress: (Double) -> Void = { _ in }) async throws {
        try context.save()
        let total = try context.fetchCount(FetchDescriptor<ActivityBlob>()) + context.fetchCount(FetchDescriptor<ImportedDay>())
            + context.fetchCount(FetchDescriptor<ManualReading>()) + context.fetchCount(FetchDescriptor<Sample>())
            + context.fetchCount(FetchDescriptor<DailyScore>())
        var done = 0
        let output = try Output(url)
        try await output.add([FreebandBackup.Line(backup: .init(app: app, createdAt: now))])
        if profile != .unknown { try await output.add([FreebandBackup.Line(profile: profile)]) }
        let bands = try context.fetch(FetchDescriptor<Band>(sortBy: [SortDescriptor(\.addedAt)]))
        try await output.add(bands.map { FreebandBackup.Line(band: .init($0)) })

        /// Fetched a page at a time, oldest first: rows a sync adds meanwhile come after what was read.
        func pages<Row: PersistentModel>(_ sort: [SortDescriptor<Row>], size: Int, _ lines: ([Row]) -> [FreebandBackup.Line]) async throws {
            var offset = 0
            while true {
                var page = FetchDescriptor<Row>(sortBy: sort)
                page.fetchOffset = offset
                page.fetchLimit = size
                let rows = try context.fetch(page)
                guard !rows.isEmpty else { return }
                try await output.add(lines(rows))
                offset += rows.count
                done += rows.count
                progress(min(Double(done) / Double(max(total, 1)), 1))
                await Task.yield()
            }
        }
        // Files are the only large rows: fewer at a time.
        try await pages([SortDescriptor(\ActivityBlob.ts), SortDescriptor(\ActivityBlob.fileID)], size: 20) { rows in
            rows.map { FreebandBackup.Line(file: .init(band: $0.bandID, id: $0.fileID, fetchedAt: $0.fetchedAt, data: $0.data)) }
        }
        try await pages([SortDescriptor(\ImportedDay.dayIndex)], size: 30) { rows in
            rows.map { FreebandBackup.Line(day: .init(band: $0.bandID, $0.draft)) }
        }
        try await pages([SortDescriptor(\ManualReading.ts), SortDescriptor(\ManualReading.kind)], size: Self.batch) { rows in
            [FreebandBackup.Line(readings: rows.map { .init($0) })]
        }
        try await pages([SortDescriptor(\Sample.ts), SortDescriptor(\Sample.kind)], size: Self.batch) { rows in
            [FreebandBackup.Line(samples: rows.map { .init($0) })]
        }
        try await pages([SortDescriptor(\DailyScore.dayIndex)], size: 30) { rows in
            [FreebandBackup.Line(scores: rows.map { .init($0) })]
        }
        try await output.finish()
    }

    // MARK: reading back

    /// Adds what the phone doesn't have; nothing on it is replaced by something older. The caller
    /// then parses the new files, applies the imported days and scores. Rows of a band the file
    /// doesn't describe are left out.
    func restore(_ backup: FreebandBackup, ingest: ActivityIngest, progress: (Double) -> Void = { _ in }) async throws -> RestoreOutcome {
        var outcome = RestoreOutcome(createdAt: backup.header.createdAt)
        let total = Double(max(backup.files.count + backup.days.count + backup.readings.count + backup.samples.count + backup.scores.count, 1))
        var done = 0
        func pause(_ rows: Int) async throws {
            try context.save()
            done += rows
            progress(min(Double(done) / total, 1))
            await Task.yield()
        }

        let ids = matchBands(backup.bands, &outcome)
        try context.save()

        for part in Self.batches(backup.files, 50) {
            for file in part {
                guard let band = ids[file.band], let id = Self.fileID(file.id) else { continue }
                let hex = id.hex
                let own = try context.fetch(FetchDescriptor<ActivityBlob>(predicate: #Predicate { $0.bandID == band && $0.fileID == hex })).first
                if let own {
                    guard file.fetchedAt > own.fetchedAt, file.data != own.data else { continue }
                    own.data = file.data
                    own.fetchedAt = file.fetchedAt
                    own.parsedAt = nil
                    own.parserVersion = 0
                    own.parseStatus = ParseStatus.pending.rawValue
                } else {
                    let blob = ActivityBlob(bandID: band, id: id, data: file.data)
                    blob.fetchedAt = file.fetchedAt
                    context.insert(blob)
                }
                outcome.files += 1
            }
            try await pause(part.count)
        }

        for (from, rows) in Dictionary(grouping: backup.days, by: \.band) {
            guard let band = ids[from] else { continue }
            outcome.importedDays += await ingest.store(imported: rows.compactMap(\.draft), bandID: band, keepingStored: true)
            try await pause(rows.count)
        }

        for (from, rows) in Dictionary(grouping: backup.readings, by: \.band) {
            guard let band = ids[from] else { continue }
            for part in Self.batches(rows.sorted { $0.ts < $1.ts }, Self.batch) {
                guard let first = part.first?.ts, let last = part.last?.ts else { continue }
                var known = Set(try context.fetch(FetchDescriptor<ManualReading>(
                    predicate: #Predicate { $0.bandID == band && $0.ts >= first && $0.ts <= last })).map { Moment(ts: $0.ts, kind: $0.kind) })
                for row in part {
                    guard let day = DayKey(string: row.day), known.insert(Moment(ts: row.ts, kind: row.kind)).inserted else { continue }
                    context.insert(ManualReading(bandID: band, draft: ManualReadingDraft(
                        sourceFileID: row.sourceFileID, ts: row.ts, day: day, kind: row.kind, value: row.value, celsius: row.celsius)))
                    outcome.readings += 1
                }
                try await pause(part.count)
            }
        }

        for (from, rows) in Dictionary(grouping: backup.samples, by: \.band) {
            guard let band = ids[from] else { continue }
            for part in Self.batches(rows.sorted { $0.ts < $1.ts }, Self.batch) {
                guard let first = part.first?.ts, let last = part.last?.ts else { continue }
                var known = Set(try context.fetch(FetchDescriptor<Sample>(
                    predicate: #Predicate { $0.bandID == band && $0.ts >= first && $0.ts <= last })).map { Moment(ts: $0.ts, kind: $0.kind) })
                for row in part where known.insert(Moment(ts: row.ts, kind: row.kind)).inserted {
                    context.insert(Sample(bandID: band, draft: row.draft))
                    outcome.samples += 1
                }
                try await pause(part.count)
            }
        }

        for (from, rows) in Dictionary(grouping: backup.scores, by: \.band) {
            guard let band = ids[from] else { continue }
            var known = Set(try context.fetch(FetchDescriptor<DailyScore>(predicate: #Predicate { $0.bandID == band })).map(\.dayIndex))
            for part in Self.batches(rows, Self.batch) {
                for row in part {
                    guard let day = DayKey(string: row.day), known.insert(day.index).inserted else { continue }
                    context.insert(DailyScore(bandID: band, day: day, row))
                    outcome.scores += 1
                }
                try await pause(part.count)
            }
        }
        progress(1)
        return outcome
    }

    private struct Moment: Hashable {
        let ts: Date
        let kind: String
    }

    /// The band on this phone for each band of the backup, added when there is none. As when a key
    /// is added (AppModel.add): the last four digits of the address say which band it is, and the
    /// name when an address is missing.
    private func matchBands(_ rows: [FreebandBackup.BandRow], _ outcome: inout RestoreOutcome) -> [UUID: UUID] {
        var bands = (try? context.fetch(FetchDescriptor<Band>(sortBy: [SortDescriptor(\.addedAt)]))) ?? []
        var ids: [UUID: UUID] = [:]
        for row in rows {
            let new = Band(name: row.name, mac: row.mac)
            let match = bands.first { $0.id == row.id } ?? bands.first { band in
                if let a = band.macSuffix, let b = new.macSuffix { return a == b }
                return band.name == new.name
            }
            if match == nil {
                new.id = row.id
                new.model = row.model
                new.addedAt = row.addedAt
                new.lastSyncAt = row.lastSyncAt
                new.lastBattery = row.lastBattery
                new.firmware = row.firmware
                new.hardwareModel = row.hardwareModel
                context.insert(new)
                bands.append(new)
                outcome.newBands += 1
            }
            let id = (match ?? new).id
            ids[row.id] = id
            if !outcome.bands.contains(id) { outcome.bands.append(id) }
        }
        return ids
    }

    private static func fileID(_ hex: String) -> ActivityFileID? {
        let digits = hex.compactMap(\.hexDigitValue)
        guard digits.count == 14, hex.count == 14 else { return nil }
        return ActivityFileID(bytes: stride(from: 0, to: 14, by: 2).map { UInt8(digits[$0] << 4 | digits[$0 + 1]) })
    }

    private static func batches<T>(_ rows: [T], _ size: Int) -> [ArraySlice<T>] {
        stride(from: 0, to: rows.count, by: size).map { rows[$0 ..< min($0 + size, rows.count)] }
    }
}

// MARK: rows

private extension FreebandBackup.BandRow {
    init(_ b: Band) {
        self.init(id: b.id, name: b.name, model: b.model, mac: b.mac, addedAt: b.addedAt, lastSyncAt: b.lastSyncAt,
                  lastBattery: b.lastBattery, firmware: b.firmware, hardwareModel: b.hardwareModel)
    }
}

private extension FreebandBackup.DayRow {
    init(band: UUID, _ d: ImportedDayDraft) {
        self.init(band: band, day: d.day.string, tzOffsetMinutes: d.tzOffsetMinutes, steps: d.steps, distance: d.distance,
                  kcal: d.kcal, heartRate: d.heartRate, records: d.records)
    }

    /// Nil when the day or the length of a minute array makes no sense.
    var draft: ImportedDayDraft? {
        let wide = [0, MinuteSeries.slots * 2], narrow = [0, MinuteSeries.slots]
        guard let key = DayKey(string: day), wide.contains(steps.count), wide.contains(distance.count),
              narrow.contains(kcal.count), narrow.contains(heartRate.count) else { return nil }
        return ImportedDayDraft(day: key, tzOffsetMinutes: tzOffsetMinutes, steps: steps, distance: distance, kcal: kcal,
                                heartRate: heartRate, records: records)
    }
}

private extension FreebandBackup.ReadingRow {
    init(_ r: ManualReading) {
        self.init(band: r.bandID, sourceFileID: r.sourceFileID, ts: r.ts, day: r.day, kind: r.kind, value: r.value, celsius: r.celsius)
    }
}

private extension FreebandBackup.SampleRow {
    init(_ s: Sample) {
        self.init(band: s.bandID, kind: s.kind, ts: s.ts, steps: s.steps, calories: s.calories, heartRate: s.heartRate,
                  standingHours: s.standingHours, level: s.level)
    }

    var draft: SampleDraft {
        SampleDraft(kind: kind, ts: ts, steps: steps, calories: calories, heartRate: heartRate, standingHours: standingHours, level: level)
    }
}

private extension FreebandBackup.ScoreRow {
    init(_ s: DailyScore) {
        self.init(band: s.bandID, day: s.day, sleepScore: s.sleepScore, sleepConfidence: s.sleepConfidence, sleepEstimated: s.sleepEstimated,
                  recoveryScore: s.recoveryScore, recoveryConfidence: s.recoveryConfidence, strain: s.strain,
                  strainConfidence: s.strainConfidence, rhr: s.rhr, rhrSource: s.rhrSource, hrv: s.hrv, midSleepMinute: s.midSleepMinute,
                  contributors: s.contributors, algoVersion: s.algoVersion, computedAt: s.computedAt)
    }
}

extension DailyScore {
    fileprivate convenience init(bandID: UUID, day: DayKey, _ r: FreebandBackup.ScoreRow) {
        self.init(bandID: bandID, day: day)
        sleepScore = r.sleepScore
        sleepConfidence = r.sleepConfidence
        sleepEstimated = r.sleepEstimated
        recoveryScore = r.recoveryScore
        recoveryConfidence = r.recoveryConfidence
        strain = r.strain
        strainConfidence = r.strainConfidence
        rhr = r.rhr
        rhrSource = r.rhrSource
        hrv = r.hrv
        midSleepMinute = r.midSleepMinute
        contributors = r.contributors
        algoVersion = r.algoVersion
        computedAt = r.computedAt
    }
}
