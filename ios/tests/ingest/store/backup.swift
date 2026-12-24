import Foundation
import SwiftData

// A Freeband backup (docs/BACKUP.md): written, read into an empty store and into one that has data,
// read twice, broken. The first file is written by hand from the docs and packed by the system's zip;
// what the app writes is unpacked by the system's unzip. All of it is made up.

private let first = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

private func tool(_ path: String, _ arguments: [String], in folder: URL) -> (status: Int32, output: Data) {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.currentDirectoryURL = folder
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return (-1, Data()) }
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, output)
}

private func little(_ v: UInt32) -> [UInt8] { (0 ..< 4).map { UInt8(v >> (8 * $0) & 0xFF) } }

private func problem(_ url: URL) -> String {
    do {
        _ = try FreebandBackup.read(url)
        return "none"
    } catch { return "\(error)" }
}

/// Every row a backup carries, as text.
@MainActor
private func carried(_ c: ModelContext) -> [String] {
    func all<T: PersistentModel>(_ type: T.Type) -> [T] { (try? c.fetch(FetchDescriptor<T>())) ?? [] }
    var out: [String] = []
    for b in all(Band.self) {
        out.append("band \(b.id) \(b.name) \(b.model) \(b.mac ?? "-") \(b.addedAt.timeIntervalSinceReferenceDate) \(String(describing: b.lastSyncAt)) \(b.lastBattery ?? -1) \(b.firmware ?? "-") \(b.hardwareModel ?? "-")")
    }
    for f in all(ActivityBlob.self) {
        out.append("file \(f.bandID) \(f.fileID) \(f.ts) \(f.type) \(f.subtype) \(f.detailType) \(f.version) \(f.fetchedAt.timeIntervalSinceReferenceDate) \(f.data.base64EncodedString()) \(f.parseStatus)")
    }
    for d in all(ImportedDay.self) {
        out.append("day \(d.bandID) \(d.draft) \(d.steps.base64EncodedString()) \(d.heartRate.base64EncodedString())")
    }
    for r in all(ManualReading.self) {
        out.append("reading \(r.bandID) \(r.sourceFileID) \(r.ts.timeIntervalSinceReferenceDate) \(r.day) \(r.dayIndex) \(r.kind) \(r.value) \(r.celsius ?? -1)")
    }
    for s in all(Sample.self) {
        out.append("sample \(s.bandID) \(s.kind) \(s.ts.timeIntervalSinceReferenceDate) \(s.steps) \(s.calories) \(s.heartRate) \(s.standingHours) \(s.level)")
    }
    for s in all(DailyScore.self) {
        out.append("score \(s.bandID) \(s.day) \(s.dayIndex) \(s.sleepScore ?? -1) \(s.sleepConfidence) \(s.sleepEstimated) \(s.recoveryScore ?? -1) \(s.recoveryConfidence) \(s.strain ?? -1) \(s.strainConfidence) \(s.rhr ?? -1) \(s.rhrSource ?? "-") \(s.hrv ?? -1) \(s.midSleepMinute ?? -1) \(s.contributors.base64EncodedString()) \(s.algoVersion) \(s.computedAt.timeIntervalSinceReferenceDate)")
    }
    return out.sorted()
}

@MainActor
private func bring(_ url: URL, into context: ModelContext) async -> RestoreOutcome? {
    do {
        let backup = try FreebandBackup.read(url)
        let ingest = ActivityIngest(context: context)
        let outcome = try await BackupStore(context: context).restore(backup, ingest: ingest)
        _ = await ingest.ingestPendingInBatches(of: 3)
        await ingest.applyImports()
        return outcome
    } catch {
        check("restored", false, "\(error)")
        return nil
    }
}

@MainActor
func runBackups(files: [Data]) async {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("freeband-backup-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    /// Packs lines the way docs/BACKUP.md section 2 says, with the system's zip.
    func byHand(_ name: String, _ lines: [String]) -> URL {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("freeband.jsonl"))
        try? Data((lines.joined(separator: "\n") + "\n").utf8).write(to: folder.appendingPathComponent("freeband.jsonl"))
        equal("zip made \(name)", tool("/usr/bin/zip", ["-q", name, "freeband.jsonl"], in: folder).status, 0)
        return folder.appendingPathComponent(name)
    }

    section("a backup written by hand")
    // 757382400 s after 2001-01-01 is 2025-01-01 00:00 UTC (8766 days: 24 years, 6 of them leap).
    let band = #"{"band":{"id":"11111111-2222-3333-4444-555555555555","name":"Xiaomi Smart Band 9 5E6F","model":"band10","mac":"AA:BB:CC:DD:5E:6F","addedAt":757382400,"lastSyncAt":757382400.25,"lastBattery":61,"firmware":"1.2.3"}}"#
    let start = #"{"backup":{"format":"freeband-backup","version":1,"app":"made up","createdAt":757386000}}"#
    let rows = [
        start,
        #"{"profile":{"age":40,"sex":"female","heightCm":170.5}}"#,
        band,
        // 2025-01-01 00:00 UTC is 0x67748580; daily summary, version 5: flags 0x01.
        #"{"file":{"band":"11111111-2222-3333-4444-555555555555","id":"80857467000501","fetchedAt":757386000.5,"data":"gIV0ZwAFAQA="}}"#,
        #"{"somethingLater":{"a":[1,2,3]}}"#,
        #"{"day":{"band":"11111111-2222-3333-4444-555555555555","day":"2024-12-30","tzOffsetMinutes":330,"steps":"","distance":"","kcal":"","heartRate":"","records":{"sleeps":[],"workouts":[]}}}"#,
        #"{"readings":[{"band":"11111111-2222-3333-4444-555555555555","sourceFileID":"80857467000219","ts":757382460,"day":"2025-01-01","kind":"temperature","value":0,"celsius":36.6}]}"#,
        #"{"samples":[{"band":"11111111-2222-3333-4444-555555555555","kind":"live","ts":757382401.125,"steps":950,"calories":40,"heartRate":79,"standingHours":3,"level":0},{"band":"11111111-2222-3333-4444-555555555555","kind":"battery","ts":757382401.125,"steps":0,"calories":0,"heartRate":0,"standingHours":0,"level":61}]}"#,
        #"{"scores":[{"band":"11111111-2222-3333-4444-555555555555","day":"2024-12-31","sleepScore":81,"sleepConfidence":"high","sleepEstimated":false,"recoveryConfidence":"none","strain":9.5,"strainConfidence":"low","contributors":"e30=","algoVersion":1,"computedAt":757386000}]}"#,
    ]
    let hand = byHand("hand.zip", rows + [#"{"end":9}"#])
    check("known by its contents", FreebandBackup.isBackup(hand))
    if let backup = try? FreebandBackup.read(hand) {
        equal("profile", backup.profile, Profile(age: 40, sex: .female, heightCm: 170.5))
        equal("app", backup.header.app, "made up")
    } else { check("read", false, problem(hand)) }
    let h = container()
    let brought = await bring(hand, into: h.mainContext)
    equal("one of each, two samples", brought.map { [$0.newBands, $0.files, $0.importedDays, $0.readings, $0.samples, $0.scores] }, [1, 1, 1, 1, 2, 1])
    let newYear = Date(timeIntervalSince1970: 1_735_689_600)
    let one = ((try? h.mainContext.fetch(FetchDescriptor<Band>())) ?? []).first
    equal("band", [one?.id.uuidString, one?.name, one?.mac, one?.firmware, one?.hardwareModel],
          [first.uuidString, "Xiaomi Smart Band 9 5E6F", "AA:BB:CC:DD:5E:6F", "1.2.3", nil])
    equal("its dates", [one?.addedAt, one?.lastSyncAt], [newYear, newYear.addingTimeInterval(0.25)])
    let blob = ((try? h.mainContext.fetch(FetchDescriptor<ActivityBlob>())) ?? []).first
    equal("file", [blob?.type, blob?.subtype, blob?.detailType, blob?.version, blob?.data.count], [0, 0, 1, 5, 8])
    equal("its time and when it was fetched", [blob?.ts, blob?.fetchedAt], [newYear, newYear.addingTimeInterval(3600.5)])
    let reading = ((try? h.mainContext.fetch(FetchDescriptor<ManualReading>())) ?? []).first { $0.kind == "temperature" }
    equal("reading", [reading?.celsius, reading?.ts.timeIntervalSince(newYear)], [36.6, 60])
    let live = ((try? h.mainContext.fetch(FetchDescriptor<Sample>())) ?? []).first { $0.kind == "live" }
    equal("sample", [live?.steps, live?.calories, live?.heartRate, live?.standingHours], [950, 40, 79, 3])
    let score = ((try? h.mainContext.fetch(FetchDescriptor<DailyScore>())) ?? []).first
    equal("score", [score?.sleepScore.map { Double($0) }, score?.strain, score?.rhr], [81, 9.5, nil])
    equal("its day", score?.dayIndex, DayKey(date: newYear, offsetMinutes: 0).index - 1)

    section("a full backup")
    let source = container()
    let ctx = source.mainContext
    let mine = Band(name: "Xiaomi Smart Band 10 Pro 5E6F", mac: "AA:BB:CC:DD:5E:6F")
    mine.lastSyncAt = Date(timeIntervalSinceNow: -100.123)
    mine.lastBattery = 44
    let other = Band(name: "Redmi Watch 5 Active 1A2B", mac: "1A2B")
    ctx.insert(mine)
    ctx.insert(other)
    for f in files { store(ctx, band: mine.id, f) }
    store(ctx, band: other.id, files[0])
    let ingest = ActivityIngest(context: ctx)
    _ = await ingest.ingestPending()
    let today = DayKey(string: "2025-10-20")!
    let night = today.start(offsetMinutes: 180)
    let old = DayKey(string: "2025-09-01")!.start(offsetMinutes: 180)
    _ = await ingest.store(imported: [
        importedDay("2025-09-01", minutes: [600: (50, 90)], steps: 4321, sleep: (old.addingTimeInterval(-3600), old.addingTimeInterval(20_000)),
                    readings: [(old.addingTimeInterval(36_007), "spo2", 97)], moving: [600]),
        importedDay("2025-10-14", minutes: [1: (7, 60), 1439: (8, 61)], steps: 100),
    ], bandID: mine.id)
    await ingest.applyImports()
    // More than one batch, at uneven times.
    for i in 0 ..< 1203 {
        let ts = Date(timeIntervalSinceReferenceDate: 780_000_000 + Double(i) * 61.7)
        ctx.insert(Sample(bandID: i % 7 == 0 ? other.id : mine.id, draft: SampleDraft(kind: "live", ts: ts, steps: i, calories: i / 9, heartRate: 60 + i % 50)))
        if i % 100 == 0 { ctx.insert(Sample(bandID: mine.id, draft: .battery(i % 90, at: ts))) }
    }
    try? ctx.save()
    DailyRollup.recompute(context: ctx, bandID: mine.id, from: today.adding(days: -60), now: night.addingTimeInterval(70_000), profile: .unknown)
    check("there are scores to carry", count(DailyScore.self, ctx) > 0)
    let before = carried(ctx)
    let screens = snapshot(ctx, mine.id)
    check("a reading of the import among them", screens.contains { $0.contains(" spo2 97 ") })

    let url = folder.appendingPathComponent("full.zip")
    do {
        try await BackupStore(context: ctx).write(to: url, app: "test", profile: Profile(age: 33))
    } catch { check("written", false, "\(error)") }
    equal("the system's unzip finds no fault", tool("/usr/bin/unzip", ["-tq", url.path], in: folder).status, 0)
    let text = String(decoding: tool("/usr/bin/unzip", ["-p", url.path, "freeband.jsonl"], in: folder).output, as: UTF8.self)
    let lines = text.split(separator: "\n")
    equal("the last line counts the others", lines.last.map(String.init), "{\"end\":\(lines.count - 1)}")
    check("no key and no webhook secret", !text.contains("\"secret\"") && !text.contains("\"key\""))
    same("writing changed nothing", carried(ctx), before)

    let empty = container()
    let outcome = await bring(url, into: empty.mainContext)
    same("everything is back", carried(empty.mainContext), before)
    same("and the screens show the same", snapshot(empty.mainContext, mine.id), screens)
    equal("two bands", outcome?.newBands, 2)
    equal("both named", outcome.map { Set($0.bands) }, [mine.id, other.id])

    let again = await bring(url, into: empty.mainContext)
    equal("again: nothing", again?.changedAnything, false)
    same("and nothing changed", carried(empty.mainContext), before)
    let atSource = await bring(url, into: ctx)
    equal("into where it came from: nothing", atSource?.changedAnything, false)
    same("nothing changed there", carried(ctx), before)

    section("into a phone that has data")
    let busy = container()
    let bctx = busy.mainContext
    // The same band, entered by hand: another id and only the end of the address.
    let own = Band(name: "Xiaomi Smart Band 10 Pro", mac: "5E6F")
    bctx.insert(own)
    let kept = files[0], outdated = files[1]
    store(bctx, band: own.id, kept)
    store(bctx, band: own.id, outdated.prefix(7) + Data([0]))
    let blobs = (try? bctx.fetch(FetchDescriptor<ActivityBlob>())) ?? []
    let keptID = ActivityFileID(kept.prefix(7))!.hex, outdatedID = ActivityFileID(outdated.prefix(7))!.hex
    // One copy fetched after the backup's, with other bytes; one long before.
    let newer = kept + Data([1, 2, 3])
    blobs.first { $0.fileID == keptID }?.data = newer
    blobs.first { $0.fileID == keptID }?.fetchedAt = Date(timeIntervalSinceNow: 3600)
    blobs.first { $0.fileID == outdatedID }?.fetchedAt = Date(timeIntervalSince1970: 1)
    let phone = ActivityIngest(context: bctx)
    _ = await phone.store(imported: [importedDay("2025-09-01", minutes: [600: (99, 99)], steps: 4000)], bandID: own.id)
    let sampleTime = Date(timeIntervalSinceReferenceDate: 780_000_000 + 61.7)
    bctx.insert(Sample(bandID: own.id, draft: SampleDraft(kind: "live", ts: sampleTime, steps: 12_345)))
    let scoreDay = ((try? ctx.fetch(FetchDescriptor<DailyScore>())) ?? []).first!.dayKey
    let ownScore = DailyScore(bandID: own.id, day: scoreDay)
    ownScore.sleepScore = 12
    bctx.insert(ownScore)
    try? bctx.save()
    let merged = await bring(url, into: bctx)
    equal("only the other band is new", merged?.newBands, 1)
    equal("the band by the end of its address", merged?.bands.contains(own.id), true)
    func ours<T: PersistentModel>(_ type: T.Type) -> [T] { (try? bctx.fetch(FetchDescriptor<T>())) ?? [] }
    equal("nothing hangs on the backup's id", ours(Sample.self).filter { $0.bandID == mine.id }.count + ours(ActivityBlob.self).filter { $0.bandID == mine.id }.count, 0)
    equal("the later copy of a file stays", ours(ActivityBlob.self).first { $0.fileID == keptID && $0.bandID == own.id }?.data, newer)
    equal("the earlier one is replaced", ours(ActivityBlob.self).first { $0.fileID == outdatedID }?.data, outdated)
    equal("every file is there once", ours(ActivityBlob.self).filter { $0.bandID == own.id }.count, files.count)
    let day = ours(ImportedDay.self).first { $0.day == "2025-09-01" }?.draft
    equal("the phone's imported minute stays", day?.minutePart.series.steps[600], 99)
    equal("the larger total of the day, here the backup's", day?.records.summary?.steps, 4321)
    equal("the phone's reading stays", ours(Sample.self).filter { $0.ts == sampleTime && $0.kind == "live" }.map(\.steps), [12_345])
    equal("the others are added", ours(Sample.self).count, count(Sample.self, ctx))
    equal("the phone's score stays", ours(DailyScore.self).filter { $0.bandID == own.id && $0.dayIndex == scoreDay.index }.map(\.sleepScore), [12])

    section("backups that can't be read")
    let bytes = (try? Data(contentsOf: url)) ?? Data()
    let cut = folder.appendingPathComponent("cut.zip")
    try? bytes.prefix(bytes.count / 2).write(to: cut)
    equal("half a file", problem(cut), "damaged")
    var flipped = bytes
    flipped[bytes.count / 2] ^= 0x10
    let bad = folder.appendingPathComponent("bad.zip")
    try? flipped.write(to: bad)
    equal("a flipped bit", problem(bad), "damaged")
    equal("no last line", problem(byHand("noend.zip", rows)), "damaged")
    equal("a line lost", problem(byHand("lost.zip", Array(rows.dropLast()) + [#"{"end":9}"#])), "damaged")
    equal("more after the last line", problem(byHand("more.zip", rows + [#"{"end":9}"#, band])), "damaged")
    equal("a later version", problem(byHand("later.zip", [#"{"backup":{"format":"freeband-backup","version":2,"made":"differently"}}"#, #"{"end":1}"#])), "newer")
    equal("another format", problem(byHand("format.zip", [#"{"backup":{"format":"something","version":1}}"#])), "notABackup")
    try? Data("a,b\n1,2\n".utf8).write(to: folder.appendingPathComponent("other.csv"))
    _ = tool("/usr/bin/zip", ["-q", "other.zip", "other.csv"], in: folder)
    equal("another zip", problem(folder.appendingPathComponent("other.zip")), "notABackup")
    equal("not a zip", problem(folder.appendingPathComponent("other.csv")), "notABackup")
    check("neither is taken for one", !FreebandBackup.isBackup(folder.appendingPathComponent("other.zip")) && !FreebandBackup.isBackup(cut))

    section("a large backup")
    let large = folder.appendingPathComponent("large.store")
    let target = folder.appendingPathComponent("target.store")
    func disk(_ url: URL) -> ModelContainer? {
        try? ModelContainer(for: Band.self, Sample.self, Webhook.self, ActivityBlob.self, MinuteDay.self, DaySummary.self,
                            SleepRecord.self, SleepRR.self, ManualReading.self, DailyScore.self, Workout.self, ImportedDay.self,
                            configurations: ModelConfiguration(url: url))
    }
    guard let from = disk(large), let to = disk(target) else { return check("large stores", false) }
    let big = Band(name: "Xiaomi Smart Band 9 5E6F", mac: "5E6F")
    from.mainContext.insert(big)
    let full = Dictionary(uniqueKeysWithValues: (0 ..< 1440).filter { $0 % 3 != 0 }.map { ($0, (steps: $0 % 90, hr: 60 + $0 % 60)) })
    _ = await ActivityIngest(context: from.mainContext).store(imported: (0 ..< 620).map {
        importedDay(DayKey(string: "2024-01-01")!.adding(days: $0).string, minutes: full, steps: 8000 + $0)
    }, bandID: big.id)
    for i in 0 ..< 40_000 {
        from.mainContext.insert(Sample(bandID: big.id, draft: SampleDraft(kind: "live", ts: Date(timeIntervalSinceReferenceDate: 7e8 + Double(i) * 97), steps: i)))
    }
    // 600 different files with the bytes of one minute file: the time stamp makes the id.
    for i in 0 ..< 600 {
        var bytes = [UInt8](files[0].dropLast(4))
        bytes.replaceSubrange(0 ..< 4, with: little(UInt32(1_700_000_000 + i * 43_200)))
        let data = Data(bytes + little(ActivityCRC32.checksum(bytes)))
        from.mainContext.insert(ActivityBlob(bandID: big.id, id: ActivityFileID(data.prefix(7))!, data: data))
    }
    try? from.mainContext.save()
    let largeURL = folder.appendingPathComponent("large.zip")
    var longest = 0.0, last = Date()
    let pause: (Double) -> Void = { _ in
        longest = max(longest, Date().timeIntervalSince(last))
        last = Date()
    }
    do {
        var t = Date()
        try await BackupStore(context: from.mainContext).write(to: largeURL, app: "test", profile: .unknown, progress: pause)
        print(String(format: "   620 days, 600 files, 40,000 readings: written in %.2f s (%d KB), longest stretch %.3f s", Date().timeIntervalSince(t),
                     ((try? Data(contentsOf: largeURL))?.count ?? 0) / 1024, longest))
        t = Date()
        let backup = try FreebandBackup.read(largeURL)
        print(String(format: "   read in %.2f s, off the main thread in the app", Date().timeIntervalSince(t)))
        let reader = ActivityIngest(context: to.mainContext)
        t = Date()
        (longest, last) = (0, Date())
        _ = try await BackupStore(context: to.mainContext).restore(backup, ingest: reader, progress: pause)
        print(String(format: "   stored in %.2f s, longest stretch %.3f s", Date().timeIntervalSince(t), longest))
        t = Date()
        (longest, last) = (0, Date())
        _ = await reader.ingestPendingInBatches(progress: pause)
        print(String(format: "   files parsed in %.2f s, longest stretch %.3f s", Date().timeIntervalSince(t), longest))
        equal("all of it", [count(ImportedDay.self, to.mainContext), count(ActivityBlob.self, to.mainContext), count(Sample.self, to.mainContext)], [620, 600, 40_000])
        equal("nothing left to parse", reader.pendingBlobs().count, 0)
    } catch { check("large", false, "\(error)") }
}
