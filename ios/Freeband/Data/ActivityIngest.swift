import Foundation
import SwiftData

/// What one ingest pass did: the days it touched per band (for DailyRollup) and what the
/// calibration report needs.
struct IngestSummary {
    /// Every local day fed by the parsed files, per band.
    var touchedDays: [UUID: Set<DayKey>] = [:]
    var files: [CalibrationReport.FileEntry] = []
    var minuteFiles: [Calibration.MinuteFile] = []
    /// Merged minute days that were rebuilt, per band.
    var minuteDays: [UUID: [MinuteDayDraft]] = [:]
    var summaries: [DaySummaryDraft] = []
    var sleeps: [SleepDraft] = []
    var fetchedAt: [String: Date] = [:]
    /// A file changed while it was being parsed; run again.
    var stale = false

    var isEmpty: Bool { files.isEmpty }

    var earliestTouched: [UUID: DayKey] {
        touchedDays.compactMapValues { $0.min() }
    }

    mutating func absorb(_ other: IngestSummary) {
        for (band, days) in other.touchedDays { touchedDays[band, default: []].formUnion(days) }
        files += other.files
        minuteFiles += other.minuteFiles
        for (band, days) in other.minuteDays {
            var kept = (minuteDays[band] ?? []).filter { d in !days.contains { $0.day == d.day } }
            kept += days
            minuteDays[band] = kept
        }
        summaries += other.summaries
        sleeps += other.sleeps
        fetchedAt.merge(other.fetchedAt) { _, new in new }
        stale = stale || other.stale
    }
}

/// Parses stored activity files into the derived models (plan section 6, "Çözme").
///
/// Runs on the main context: the volumes are small (a sync brings a handful of files) and it
/// keeps @Query views in step without cross-context merging. The parsing itself, the only heavy
/// part, runs detached on plain values.
///
/// Idempotent: for each file, rows with its sourceFileID are deleted and inserted again. Minute
/// days, which merge several files, are rebuilt from every file that feeds them.
@MainActor
final class ActivityIngest {
    /// Bump when ActivityFiles.swift or IngestMapper changes what a file yields; stored files with
    /// an older version are parsed again at launch.
    /// 3: empty files (id, pad, CRC) parse as empty.
    /// 4: sleep details without a summary or stages take their session from the fell-asleep and
    /// woke-up events (Xiaomi Watch S1 Active).
    /// 5: daily details carry the per-minute activity level (the band's Moving minutes).
    /// 6: workout summaries are parsed into Workout rows.
    static let parserVersion = 6

    let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    // MARK: entry points

    /// Files never parsed by the current parser: new, replaced (today's files grow) or parsed by
    /// an older version.
    func pendingBlobs(bandID: UUID? = nil) -> [ActivityBlob] {
        let current = Self.parserVersion
        let all = (try? context.fetch(FetchDescriptor<ActivityBlob>(predicate: #Predicate { $0.parserVersion < current },
                                                                    sortBy: [SortDescriptor(\.ts)]))) ?? []
        let stale = (try? context.fetch(FetchDescriptor<ActivityBlob>(predicate: #Predicate { $0.parsedAt == nil },
                                                                      sortBy: [SortDescriptor(\.ts)]))) ?? []
        var seen = Set<PersistentIdentifier>()
        return (all + stale).filter { blob in
            guard bandID == nil || blob.bandID == bandID, !seen.contains(blob.persistentModelID) else { return false }
            seen.insert(blob.persistentModelID)
            return true
        }
    }

    func ingestPending(bandID: UUID? = nil) async -> IngestSummary {
        var total = IngestSummary()
        for _ in 0 ..< 3 {  // a file replaced mid-parse is picked up by the next round
            let blobs = pendingBlobs(bandID: bandID)
            guard !blobs.isEmpty else { break }
            let summary = await ingest(blobs)
            total.absorb(summary)
            guard summary.stale else { break }
        }
        return total
    }

    /// The same for a great many files at once (a restored backup), with a pause between batches so
    /// the screen keeps up. Returns the earliest touched day per band.
    func ingestPendingInBatches(of size: Int = 40, progress: (Double) -> Void = { _ in }) async -> [UUID: DayKey] {
        var earliest: [UUID: DayKey] = [:]
        var total = 0
        while true {
            let waiting = pendingBlobs()
            total = max(total, waiting.count)
            guard !waiting.isEmpty else { return earliest }
            let summary = await ingest(Array(waiting.prefix(size)))
            for (band, day) in summary.earliestTouched { earliest[band] = min(earliest[band] ?? day, day) }
            // Nothing read and nothing changed under it: going on would never end.
            guard !summary.isEmpty || summary.stale else { return earliest }
            progress(1 - Double(max(waiting.count - size, 0)) / Double(total))
            await Task.yield()
        }
    }

    /// Moves each stored file that carries another id to that id (`refilePlan`), or drops it when
    /// that id holds its own bytes. Whatever sat under the old id is no longer stored, so the next
    /// sync fetches it if the band still has it. A moved file keeps its fetch time, and
    /// ActivitySyncPlan judges that copy as it does any other. Returns how many files changed.
    @discardableResult
    func refileMisfiled() -> Int {
        let blobs = (try? context.fetch(FetchDescriptor<ActivityBlob>())) ?? []
        var changed = 0
        for (bandID, files) in Dictionary(grouping: blobs, by: \.bandID) {
            let plan = refilePlan(files.map { ($0.fileID, $0.data) })
            for blob in files {
                guard let action = plan[blob.fileID] else { continue }
                deleteRows(bandID: bandID, sourceFileID: blob.fileID)
                switch action {
                case .drop:
                    context.delete(blob)
                case .move(let id):
                    blob.fileID = id.hex
                    blob.ts = id.ts
                    blob.type = Int(id.type)
                    blob.subtype = Int(id.subtype)
                    blob.detailType = Int(id.detailType)
                    blob.version = Int(id.version)
                    blob.parserVersion = 0
                    blob.parsedAt = nil
                    blob.parseStatus = ParseStatus.pending.rawValue
                }
                changed += 1
            }
        }
        if changed > 0 { try? context.save() }
        return changed
    }

    /// Drops every derived row (and scores), marks every file unparsed, parses them all again and
    /// puts imported history back.
    func reparseAll() async -> IngestSummary {
        refileMisfiled()
        // Marked and saved before anything is dropped: should the app be closed in the middle, the
        // next launch finishes both.
        for row in importedDays() { row.appliedVersion = 0 }
        try? context.save()
        Self.deleteDerived(context: context, bandID: nil, includingScores: true, keepingManual: true)
        let blobs = (try? context.fetch(FetchDescriptor<ActivityBlob>())) ?? []
        for blob in blobs {
            blob.parserVersion = 0
            blob.parsedAt = nil
            blob.parseStatus = ParseStatus.pending.rawValue
        }
        try? context.save()
        let summary = await ingestPending()
        await applyImports()
        return summary
    }

    // MARK: ingest

    private struct Job: Sendable {
        let bandID: UUID
        let hex: String
        let fetchedAt: Date
        let data: Data
    }

    private struct Parsed: Sendable {
        let result: ActivityParseResult
        let output: IngestOutput
    }

    func ingest(_ blobs: [ActivityBlob]) async -> IngestSummary {
        guard !blobs.isEmpty else { return IngestSummary() }
        let jobs = blobs.map { Job(bandID: $0.bandID, hex: $0.fileID, fetchedAt: $0.fetchedAt, data: $0.data) }
        let parsed: [Parsed] = await Task.detached(priority: .utility) {
            jobs.map { job in
                let result = ActivityParser.parse(job.data)
                return Parsed(result: result, output: IngestMapper.map(result, fileHex: job.hex))
            }
        }.value

        var summary = IngestSummary()
        var minuteParts: [UUID: [DayKey: [MinuteDayDraft]]] = [:]
        var minuteHexes: [UUID: Set<String>] = [:]
        var sleepDays: [UUID: Set<DayKey>] = [:]

        for (job, p) in zip(jobs, parsed) {
            // The blob may have been replaced or removed while parsing ran.
            guard let blob = blob(job.bandID, job.hex) else { continue }
            guard blob.fetchedAt == job.fetchedAt else {
                summary.stale = true
                continue
            }
            let out = p.output
            deleteRows(bandID: job.bandID, sourceFileID: job.hex)
            if let s = out.summary { context.insert(DaySummary(bandID: job.bandID, draft: s)) }
            for s in out.sleeps {
                context.insert(SleepRecord(bandID: job.bandID, draft: s))
                if s.rrBeats > 0 { context.insert(SleepRR(bandID: job.bandID, draft: s)) }
            }
            // A file written again can also have lost its night, which then lets another one count.
            if out.kind == .sleepDetails || out.kind == .sleepStages {
                sleepDays[job.bandID, default: []].formUnion(out.sleeps.map(\.day) + [Self.fileDay(job.hex)])
            }
            // A manual samples file keeps its id while its content changes: a Band 10 Pro hands
            // over only the readings taken since the last fetch. So readings are added, never
            // replaced, and one already stored (same time and kind) is not added twice.
            // One that came with an import makes room for the band's own.
            for m in out.manual {
                let same = manualReadings(job.bandID, m)
                guard same.allSatisfy({ ImportSource.isImported($0.sourceFileID) }) else { continue }
                for row in same { context.delete(row) }
                context.insert(ManualReading(bandID: job.bandID, draft: m))
            }
            for w in out.workouts { context.insert(Workout(bandID: job.bandID, draft: w)) }
            if out.kind == .dailyDetails {
                minuteHexes[job.bandID, default: []].insert(job.hex)
                for part in out.minuteParts { minuteParts[job.bandID, default: [:]][part.day, default: []].append(part) }
            }

            blob.parserVersion = Self.parserVersion
            blob.parseStatus = out.status.rawValue
            blob.parsedAt = Date()
            blob.parseNote = out.note

            summary.touchedDays[job.bandID, default: []].formUnion(out.touchedDays)
            summary.files.append(Calibration.fileEntry(p.result, output: out, size: job.data.count, fetchedAt: job.fetchedAt))
            if let id = p.result.fileID, let records = out.minuteRecords {
                summary.minuteFiles.append(Calibration.MinuteFile(bandID: job.bandID, fileID: id, records: records, fetchedAt: job.fetchedAt))
            }
            if let s = out.summary { summary.summaries.append(s) }
            summary.sleeps += out.sleeps
            summary.fetchedAt[job.hex] = job.fetchedAt
        }
        // Settle the per-file deletes and inserts before the cross-file passes fetch again.
        try? context.save()

        for (band, hexes) in minuteHexes {
            let rebuilt = rebuildMinuteDays(bandID: band, newParts: minuteParts[band] ?? [:], batch: hexes)
            summary.minuteDays[band] = rebuilt.drafts
            summary.touchedDays[band, default: []].formUnion(rebuilt.days)
        }
        // rebuildMinuteDays has already put imported minutes under the new ones.
        for (band, days) in summary.touchedDays where settleImports(bandID: band, days: days, withMinutes: false) {
            sleepDays[band, default: []].formUnion(days)
        }
        for (band, days) in sleepDays { reconcileSleeps(bandID: band, days: days) }
        try? context.save()
        return summary
    }

    // MARK: imported history

    /// Bump when what the other rows get from an ImportedDay changes; they are made again at launch.
    static let importVersion = 1

    /// Days handled between two pauses, so the screen keeps up.
    private static let importBatch = 30

    private func importedDays(bandID: UUID? = nil) -> [ImportedDay] {
        let sort = [SortDescriptor(\ImportedDay.dayIndex)]
        guard let id = bandID else { return (try? context.fetch(FetchDescriptor<ImportedDay>(sortBy: sort))) ?? [] }
        return (try? context.fetch(FetchDescriptor<ImportedDay>(predicate: #Predicate { $0.bandID == id }, sortBy: sort))) ?? []
    }

    private func importedDays(bandID: UUID, from lo: Int, to hi: Int) -> [ImportedDay] {
        (try? context.fetch(FetchDescriptor<ImportedDay>(
            predicate: #Predicate { $0.bandID == bandID && $0.dayIndex >= lo && $0.dayIndex <= hi },
            sortBy: [SortDescriptor(\.dayIndex)]))) ?? []
    }

    /// Stores the days of a Mi Fitness copy for a band. Days already stored are added to, and one
    /// that brings nothing new is left alone. Returns how many days are new or changed;
    /// `applyImports` then puts them on the screens. Where both have a minute the copy's is taken,
    /// or with `keepingStored` (a Freeband backup, which may be older) the one already here. Totals
    /// and nights go by ImportedDayDraft.merged: the fuller of the two.
    func store(imported days: [ImportedDayDraft], bandID: UUID, keepingStored: Bool = false,
               progress: (Double) -> Void = { _ in }) async -> Int {
        var changed = 0
        let sorted = days.sorted { $0.day < $1.day }
        for start in stride(from: 0, to: sorted.count, by: Self.importBatch) {
            let batch = sorted[start ..< min(start + Self.importBatch, sorted.count)]
            guard let first = batch.first, let last = batch.last else { continue }
            var known: [Int: ImportedDay] = [:]
            for row in importedDays(bandID: bandID, from: first.day.index, to: last.day.index) { known[row.dayIndex] = row }
            for draft in batch {
                guard let row = known[draft.day.index] else {
                    context.insert(ImportedDay(bandID: bandID, draft: draft))
                    changed += 1
                    continue
                }
                let before = row.draft
                let merged = keepingStored ? draft.merged(with: before) : before.merged(with: draft)
                if merged != before {
                    row.update(from: merged)
                    changed += 1
                }
            }
            try? context.save()
            progress(Double(start + batch.count) / Double(sorted.count))
            await Task.yield()
        }
        return changed
    }

    /// Makes the other rows from every imported day that has none yet: after an import, after
    /// everything was dropped to be parsed again, and at launch when either was cut short.
    /// Returns the earliest day per band.
    @discardableResult
    func applyImports(progress: (Double) -> Void = { _ in }) async -> [UUID: DayKey] {
        let current = Self.importVersion
        let waiting = #Predicate<ImportedDay> { $0.appliedVersion < current }
        let total = (try? context.fetchCount(FetchDescriptor<ImportedDay>(predicate: waiting))) ?? 0
        var earliest: [UUID: DayKey] = [:]
        var done = 0
        while done < total {
            // Fetched anew each time: rows may be deleted during a pause.
            var next = FetchDescriptor<ImportedDay>(predicate: waiting, sortBy: [SortDescriptor(\.dayIndex)])
            next.fetchLimit = Self.importBatch
            let batch = (try? context.fetch(next)) ?? []
            guard !batch.isEmpty else { break }
            for (band, rows) in Dictionary(grouping: batch, by: \.bandID) {
                let days = Set(rows.map { DayKey(index: $0.dayIndex) })
                settleImports(bandID: band, days: days, withMinutes: true)
                reconcileSleeps(bandID: band, days: days)
                for row in rows { row.appliedVersion = current }
                earliest[band] = [earliest[band], days.min()].compactMap { $0 }.min()
            }
            try? context.save()
            done += batch.count
            progress(Double(done) / Double(total))
            await Task.yield()
        }
        return earliest
    }

    /// Brings the rows of these days in line with what the band and the import have for them; the
    /// band's own data wins (docs/MIFITNESS-EXPORT.md section 7). Doing it again changes nothing.
    /// Which sleep of an overlapping pair counts is reconcileSleeps' part: true when it has to run.
    @discardableResult
    private func settleImports(bandID: UUID, days: Set<DayKey>, withMinutes: Bool) -> Bool {
        guard let first = days.min()?.index, let last = days.max()?.index else { return false }
        // A workout of the band can start the day before the imported one it overlaps, or after.
        let lo = first - 1, hi = last + 1
        let imports = importedDays(bandID: bandID, from: lo, to: hi).map(\.draft)
        guard !imports.isEmpty else { return false }

        let minuteRows = (try? context.fetch(FetchDescriptor<MinuteDay>(
            predicate: #Predicate { $0.bandID == bandID && $0.dayIndex >= lo && $0.dayIndex <= hi }))) ?? []
        let minutes = Dictionary(grouping: minuteRows, by: \.dayIndex)
        let summaries = Dictionary(grouping: (try? context.fetch(FetchDescriptor<DaySummary>(
            predicate: #Predicate { $0.bandID == bandID && $0.dayIndex >= lo && $0.dayIndex <= hi }))) ?? [], by: \.dayIndex)
        let sleeps = ((try? context.fetch(FetchDescriptor<SleepRecord>(
            predicate: #Predicate { $0.bandID == bandID && $0.dayIndex >= lo && $0.dayIndex <= hi }))) ?? [])
            .filter { ImportSource.isImported($0.sourceFileID) }
        let workouts = (try? context.fetch(FetchDescriptor<Workout>(
            predicate: #Predicate { $0.bandID == bandID && $0.dayIndex >= lo && $0.dayIndex <= hi }))) ?? []
        let bandWorkouts = workouts.filter { !ImportSource.isImported($0.sourceFileID) }
        let readings = Dictionary(grouping: (try? context.fetch(FetchDescriptor<ManualReading>(
            predicate: #Predicate { $0.bandID == bandID && $0.dayIndex >= lo && $0.dayIndex <= hi }))) ?? [], by: \.dayIndex)

        var mixed = Set<DayKey>()
        var newSleeps = false
        for imported in imports {
            let index = imported.day.index

            if imported.hasMinutes {
                if let row = minutes[index]?.first {
                    if withMinutes {
                        if row.isImported { row.update(imported: imported) } else { mixed.insert(imported.day) }
                    }
                } else {
                    context.insert(MinuteDay(bandID: bandID, imported: imported))
                }
            }

            let rows = summaries[index] ?? []
            let stored = rows.filter { ImportSource.isImported($0.sourceFileID) }
            let wanted = rows.count > stored.count ? nil : imported.records.summary
            if stored.count != (wanted == nil ? 0 : 1) || stored.first?.draft != wanted {
                for row in stored { context.delete(row) }
                if let wanted { context.insert(DaySummary(bandID: bandID, draft: wanted)) }
            }

            var kept = Set<String>()
            for record in sleeps where record.dayIndex == index {
                var draft = record.draft()
                draft.isPrimary = true
                if imported.records.sleeps.contains(draft), kept.insert(record.sourceFileID).inserted { continue }
                context.delete(record)
            }
            for sleep in imported.records.sleeps where !kept.contains(sleep.sourceFileID) {
                context.insert(SleepRecord(bandID: bandID, draft: sleep))
                newSleeps = true
            }

            for row in workouts where row.dayIndex == index && ImportSource.isImported(row.sourceFileID) { context.delete(row) }
            for workout in imported.records.workouts where !bandWorkouts.contains(where: { $0.start < workout.end && workout.start < $0.end }) {
                context.insert(Workout(bandID: bandID, draft: workout))
            }

            let there = readings[index] ?? []
            var missing: [String: ManualReadingDraft] = [:]
            for reading in imported.records.readings ?? []
            where !there.contains(where: { $0.ts == reading.ts && $0.kind == reading.kind && !ImportSource.isImported($0.sourceFileID) }) {
                missing[reading.sourceFileID] = reading
            }
            for row in there where ImportSource.isImported(row.sourceFileID) {
                if missing[row.sourceFileID]?.value == row.value { missing[row.sourceFileID] = nil } else { context.delete(row) }
            }
            for reading in missing.values { context.insert(ManualReading(bandID: bandID, draft: reading)) }
        }
        try? context.save()
        if !mixed.isEmpty { _ = rebuildMinuteDays(bandID: bandID, newParts: [:], batch: [], also: mixed) }
        return newSleeps
    }

    /// Takes a band's imported history away again; what the band itself recorded stays. Returns the
    /// first day it covered.
    func removeImports(bandID: UUID) -> DayKey? {
        let days = Set(importedDays(bandID: bandID).map { DayKey(index: $0.dayIndex) })
        guard let first = days.min() else { return nil }
        try? context.delete(model: ImportedDay.self, where: #Predicate { $0.bandID == bandID })
        try? context.save()
        for row in (try? context.fetch(FetchDescriptor<DaySummary>(predicate: #Predicate { $0.bandID == bandID }))) ?? []
        where ImportSource.isImported(row.sourceFileID) { context.delete(row) }
        for row in (try? context.fetch(FetchDescriptor<SleepRecord>(predicate: #Predicate { $0.bandID == bandID }))) ?? []
        where ImportSource.isImported(row.sourceFileID) { context.delete(row) }
        for row in (try? context.fetch(FetchDescriptor<Workout>(predicate: #Predicate { $0.bandID == bandID }))) ?? []
        where ImportSource.isImported(row.sourceFileID) { context.delete(row) }
        for row in (try? context.fetch(FetchDescriptor<ManualReading>(predicate: #Predicate { $0.bandID == bandID }))) ?? []
        where ImportSource.isImported(row.sourceFileID) { context.delete(row) }
        _ = rebuildMinuteDays(bandID: bandID, newParts: [:], batch: [], also: days)
        reconcileSleeps(bandID: bandID, days: days)
        try? context.save()
        // Gone at once; the rollup that follows would only get to them in time.
        let left = DailyRollup.recordedDays(context: context, bandID: bandID)
        for row in (try? context.fetch(FetchDescriptor<DailyScore>(predicate: #Predicate { $0.bandID == bandID }))) ?? []
        where days.contains(row.dayKey) && !left.contains(row.dayIndex) { context.delete(row) }
        try? context.save()
        return first
    }

    /// Gives one band's imported days to another (the same band added twice). Where both have a day
    /// the receiver's stays. True when there were any; the receiver's rows are then to be made again.
    static func moveImports(context: ModelContext, from: UUID, to: UUID) -> Bool {
        let moved = (try? context.fetch(FetchDescriptor<ImportedDay>(predicate: #Predicate { $0.bandID == from }))) ?? []
        guard !moved.isEmpty else { return false }
        let own = (try? context.fetch(FetchDescriptor<ImportedDay>(predicate: #Predicate { $0.bandID == to }))) ?? []
        let days = Set(own.map(\.dayIndex))
        for row in moved {
            if days.contains(row.dayIndex) { context.delete(row) } else { row.bandID = to }
        }
        for row in own + moved { row.appliedVersion = 0 }
        return true
    }

    // MARK: rows

    private func blob(_ bandID: UUID, _ hex: String) -> ActivityBlob? {
        try? context.fetch(FetchDescriptor<ActivityBlob>(predicate: #Predicate { $0.bandID == bandID && $0.fileID == hex })).first
    }

    private func manualReadings(_ bandID: UUID, _ m: ManualReadingDraft) -> [ManualReading] {
        let ts = m.ts
        let kind = m.kind
        return (try? context.fetch(FetchDescriptor<ManualReading>(predicate: #Predicate { $0.bandID == bandID && $0.ts == ts && $0.kind == kind }))) ?? []
    }

    /// Rows that come from exactly one file. Manual readings are not among them (see ingest).
    private func deleteRows(bandID: UUID, sourceFileID hex: String) {
        try? context.delete(model: DaySummary.self, where: #Predicate { $0.bandID == bandID && $0.sourceFileID == hex })
        try? context.delete(model: SleepRecord.self, where: #Predicate { $0.bandID == bandID && $0.sourceFileID == hex })
        try? context.delete(model: SleepRR.self, where: #Predicate { $0.bandID == bandID && $0.sourceFileID == hex })
        try? context.delete(model: Workout.self, where: #Predicate { $0.bandID == bandID && $0.sourceFileID == hex })
    }

    /// Rebuilds every minute day a file of this batch feeds (now or before), and the days in `also`:
    /// the new parts plus the parts of the day's other source files, parsed again from the store,
    /// and what an import has for the minutes no file covers.
    private func rebuildMinuteDays(bandID: UUID, newParts: [DayKey: [MinuteDayDraft]], batch: Set<String>, also: Set<DayKey> = [])
        -> (drafts: [MinuteDayDraft], days: Set<DayKey>) {
        // The days a file fed before are near its time stamp, so years of other days stay unread.
        let near = batch.map { Self.fileDay($0).index }
        let span = near + newParts.keys.map(\.index) + also.map(\.index)
        guard let first = span.min(), let last = span.max() else { return ([], []) }
        let lo = first - 2, hi = last + 2
        let rows = (try? context.fetch(FetchDescriptor<MinuteDay>(
            predicate: #Predicate { $0.bandID == bandID && $0.dayIndex >= lo && $0.dayIndex <= hi }))) ?? []
        var byDay: [Int: [MinuteDay]] = [:]
        for row in rows { byDay[row.dayIndex, default: []].append(row) }
        var imported: [Int: ImportedDayDraft] = [:]
        for row in importedDays(bandID: bandID, from: lo, to: hi) { imported[row.dayIndex] = row.draft }

        var days = Set(newParts.keys).union(also)
        for row in rows where row.sourceFileIDs.contains(where: batch.contains) { days.insert(row.dayKey) }

        var cache: [String: [MinuteDayDraft]] = [:]
        func parts(of hex: String) -> [MinuteDayDraft] {
            if let hit = cache[hex] { return hit }
            guard let blob = blob(bandID, hex) else {
                cache[hex] = []
                return []
            }
            let found = IngestMapper.map(ActivityParser.parse(blob.data), fileHex: hex).minuteParts
            cache[hex] = found
            return found
        }

        var drafts: [MinuteDayDraft] = []
        for day in days.sorted() {
            let existing = byDay[day.index] ?? []
            var all = newParts[day] ?? []
            let others = Set(existing.flatMap(\.sourceFileIDs)).subtracting(batch).subtracting([ImportSource.miFitness])
            for hex in others.sorted() { all += parts(of: hex).filter { $0.day == day } }
            let part = imported[day.index].flatMap { $0.hasMinutes ? $0.minutePart : nil }
            // What the reports and webhooks get is the band's own part.
            if let own = IngestMapper.mergeMinuteParts(all) { drafts.append(own) }
            let merged = IngestMapper.mergeMinuteParts(all, imported: part)
            for (i, row) in existing.enumerated() {
                if i == 0, let merged {
                    row.update(from: merged)
                } else {
                    context.delete(row)
                }
            }
            if existing.isEmpty, let merged { context.insert(MinuteDay(bandID: bandID, draft: merged)) }
        }
        return (drafts, days)
    }

    /// Marks, for every set of records that describe the same sleep, the one analytics uses.
    /// Only around `days`, so years of other nights stay unread. Sleeps that overlap end at most a
    /// day apart: those a day off may change too, and are judged against one more day on each side
    /// (and one for a change of time zone).
    private func reconcileSleeps(bandID: UUID, days: Set<DayKey>) {
        guard let first = days.min()?.index, let last = days.max()?.index else { return }
        let lo = first - 4, hi = last + 4
        let records = (try? context.fetch(FetchDescriptor<SleepRecord>(
            predicate: #Predicate { $0.bandID == bandID && $0.dayIndex >= lo && $0.dayIndex <= hi },
            sortBy: [SortDescriptor(\.bedTime)]))) ?? []
        let flags = IngestMapper.primaryFlags(records.map { $0.draft() })
        for (record, flag) in zip(records, flags) where record.isPrimary != flag && record.dayIndex >= first - 2 && record.dayIndex <= last + 2 {
            record.isPrimary = flag
        }
    }

    /// The day of a file's time stamp, in UTC: what it feeds is at most a day away.
    private static func fileDay(_ hex: String) -> DayKey {
        DayKey(date: Date(timeIntervalSince1970: TimeInterval(IngestMapper.fileOrder(hex))), offsetMinutes: 0)
    }

    // MARK: wiping

    /// Deletes the derived rows of one band (or all bands), keeping the raw files and what was
    /// imported (ImportedDay), which they are made from.
    /// `keepingManual`: for parsing everything again. The stored manual samples file holds only
    /// the band's newest batch, so earlier readings could not be rebuilt from it.
    static func deleteDerived(context: ModelContext, bandID: UUID?, includingScores: Bool, keepingManual: Bool = false) {
        if let id = bandID {
            try? context.delete(model: MinuteDay.self, where: #Predicate { $0.bandID == id })
            try? context.delete(model: DaySummary.self, where: #Predicate { $0.bandID == id })
            try? context.delete(model: SleepRecord.self, where: #Predicate { $0.bandID == id })
            try? context.delete(model: SleepRR.self, where: #Predicate { $0.bandID == id })
            if !keepingManual { try? context.delete(model: ManualReading.self, where: #Predicate { $0.bandID == id }) }
            try? context.delete(model: Workout.self, where: #Predicate { $0.bandID == id })
            if includingScores { try? context.delete(model: DailyScore.self, where: #Predicate { $0.bandID == id }) }
        } else {
            try? context.delete(model: MinuteDay.self)
            try? context.delete(model: DaySummary.self)
            try? context.delete(model: SleepRecord.self)
            try? context.delete(model: SleepRR.self)
            if !keepingManual { try? context.delete(model: ManualReading.self) }
            try? context.delete(model: Workout.self)
            if includingScores { try? context.delete(model: DailyScore.self) }
        }
    }
}
