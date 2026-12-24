import Darwin
import Foundation

// The Mi Fitness import, from the picked files to the days (Data/MiFitnessExport.swift,
// ZipArchive.swift, MiFitnessCopy.swift), on made-up copies. mifitness_ref.py makes them, reads
// them on its own, and compares with the line of JSON this prints. Needs a Mac (Compression).
//
//   mifitness_ref.py make DIR && mifitness DIR | mifitness_ref.py check DIR

var passed = 0
var failed = 0
var group = ""

func section(_ name: String) {
    group = name
    print("-- \(name)")
}

func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    if ok {
        passed += 1
    } else {
        failed += 1
        print("FAIL \(group) :: \(name) \(detail())")
    }
}

func equal<T: Equatable>(_ name: String, _ got: T, _ want: T) {
    check(name, got == want, "got \(String(describing: got).prefix(200)) want \(String(describing: want).prefix(200))")
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let password = "made-up 42"

func files(_ name: String) -> [URL] {
    let dir = folder.appendingPathComponent(name)
    return ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).sorted { $0.path < $1.path }
}

func zip(_ name: String) -> [URL] { [folder.appendingPathComponent(name)] }

func read(_ files: [URL], _ password: String? = nil) -> Result<MiFitnessImport, MiFitnessCopy.Failure> {
    do {
        return .success(try MiFitnessCopy.read(files, password: password, timeZone: TimeZone(secondsFromGMT: 0)!))
    } catch let failure as MiFitnessCopy.Failure {
        return .failure(failure)
    } catch {
        print("FAIL unexpected error \(error)")
        exit(1)
    }
}

/// The copy's own bytes under another name, changed.
func changed(_ url: URL, _ change: (inout Data) -> Void) -> [URL] {
    var data = try! Data(contentsOf: url)
    change(&data)
    let out = folder.appendingPathComponent("changed")
    try! data.write(to: out)
    return [out]
}

/// Days from CSV text.
func parse(_ texts: [String], piece: Int = .max) throws -> MiFitnessImport {
    var export = MiFitnessExport()
    for text in texts {
        export.startFile()
        let bytes = Array(text.utf8)
        var from = 0
        while from < bytes.count {
            let to = piece == .max ? bytes.count : min(from + piece, bytes.count)
            try export.feed(bytes[from ..< to])
            from = to
        }
        try export.endFile()
    }
    return export.finish { _ in 60 }
}

// MARK: - CSV

section("csv")
func rows(_ text: String, piece: Int) throws -> [[String]] {
    var reader = CSVReader()
    var out: [[String]] = []
    let take: (CSVReader.Row) -> Void = { row in out.append((0 ..< row.count).map { String(decoding: row[$0], as: UTF8.self) }) }
    let bytes = Array(text.utf8)
    for from in stride(from: 0, to: bytes.count, by: piece) { try reader.feed(bytes[from ..< min(from + piece, bytes.count)], take) }
    try reader.finish(take)
    return out
}
for piece in [1, 2, 7, 1000] {
    equal("quotes, commas and line breaks, \(piece) at a time",
          try rows("a,b,c\r\n1,\"x,\"\"y\"\"\nz\",3\n\n,,\n\"\",é,\"last\"", piece: piece),
          [["a", "b", "c"], ["1", "x,\"y\"\nz", "3"], ["", "", ""], ["", "é", "last"]])
}
check("a quote that never closes", (try? rows("a,\"b\n1,2\n", piece: 5)) == nil)

section("numbers")
func number(_ key: String, _ json: String) -> Int? { MiFitnessExport.number(Array(key.utf8), in: Array(json.utf8)[...]) }
equal("whole", number("bpm", "{\"time\":1767225600,\"bpm\":71,\"type\":0}"), 71)
equal("last, with spaces", number("bpm", "{ \"bpm\" : 71 }"), 71)
equal("rounded", number("bpm", "{\"bpm\":70.6}"), 71)
equal("a longer key isn't it", number("bpm", "{\"max_bpm\":90,\"bpm\":60}"), 60)
equal("the word as a value isn't it", number("steps", "{\"kind\":\"steps\",\"steps\":5}"), 5)
equal("missing", number("bpm", "{\"time\":3}"), nil)
equal("null", number("bpm", "{\"bpm\":null}"), nil)

// MARK: - small copies written here

section("small copies")
let fitness = "Uid,Sid,Key,Time,Value,UpdateTime\n"
let daily = "Uid,Sid,Tag,Key,Time,Value,UpdateTime\n"
// 2026-01-01 00:00 UTC. No row names an offset, so the phone's (+1:00) is used.
let midnight = 1_767_225_600
func row(_ key: String, _ time: Int, _ json: String) -> String { "1,d,\(key),\(time),\"\(json.replacingOccurrences(of: "\"", with: "\"\""))\",0\n" }
let plain = try parse([fitness + row("steps", midnight + 1380 * 60, "{\"steps\":10,\"distance\":7}") + row("steps", midnight + 1379 * 60, "{\"steps\":4,\"distance\":3}")])
equal("the phone's offset without any other", plain.days.map(\.day.string), ["2026-01-01", "2026-01-02"])
equal("last minute and first minute", [plain.days[0].minutePart.series.steps[1439], plain.days[1].minutePart.series.steps[0]], [4, 10])
equal("totals from the minutes", plain.days.map { $0.records.summary?.steps }, [4, 10])
equal("nothing measured stays missing", [plain.days[0].records.summary?.hrAvg, plain.days[0].records.summary?.hrResting, plain.days[0].records.summary?.activeCalories],
      [nil, nil, nil])
let twice = try parse([fitness + row("steps", midnight, "{\"steps\":10,\"distance\":7}") + row("steps", midnight, "{\"steps\":30,\"distance\":20}")])
equal("two rows of one minute: the larger", twice.days[0].minutePart.series.steps[60], 30)
equal("a header with a byte order mark", try parse(["\u{FEFF}" + fitness + row("steps", midnight, "{\"steps\":10}")]).days.count, 1)
equal("other column order", try parse(["Time,Value,Key,Uid\n\(midnight),\"{\"\"steps\"\":8}\",steps,1\n"]).days.first?.records.summary?.steps, 8)
equal("a day with only a report", try parse([daily + "1,d,daily_report,steps,\(midnight),\"{\"\"steps\"\":900}\",0\n"]).days.map { $0.records.summary?.steps }, [900])
equal("weekly reports are left out", try parse([daily + "1,d,weekly_report,steps,\(midnight),\"{\"\"steps\"\":900}\",0\n"]).days.count, 0)

// MARK: - the sample, every way it can come

section("sample")
let loose = read(files("sample"))
guard case let .success(sample) = loose else {
    print("FAIL sample: \(loose)")
    exit(1)
}
equal("locked zip", read(zip("locked.zip"), password), loose)
equal("spaces around the password", read(zip("locked.zip"), " \(password)\n"), loose)
equal("locked zip without compression", read(zip("locked-stored.zip"), password), loose)
equal("zip without a password", read(zip("open.zip")), loose)
equal("zip without a password, one given", read(zip("open.zip"), "x"), loose)
equal("the other order", read(files("sample").reversed()), loose)
let texts = try files("sample").filter { MiFitnessExport.reads(fileName: $0.lastPathComponent) }.map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) }
equal("three bytes at a time", try parse(texts, piece: 3), sample)

section("what goes wrong")
equal("no password", read(zip("locked.zip")), .failure(.needsPassword))
equal("empty password", read(zip("locked.zip"), " "), .failure(.needsPassword))
// The one-byte check lets 1 in 256 through; the contents then have to give it away.
var others: [MiFitnessCopy.Failure: Int] = [:]
for n in 0 ..< 600 {
    switch read(zip("locked.zip"), "wrong \(n)") {
    case .success: check("wrong password \(n)", false)
    case let .failure(failure): others[failure, default: 0] += 1
    }
}
equal("600 wrong passwords", others, [.wrongPassword: 600])
equal("a region without data", read(zip("empty.zip"), password), .failure(.noData))
equal("another zip", read(zip("other.zip")), .failure(.notACopy))
equal("another csv", read(files("other")), .failure(.notACopy))
equal("no files", read([]), .failure(.notACopy))
equal("not a csv", read(changed(folder.appendingPathComponent("open.zip")) { $0 = Data([0x22, 0x00, 0xFF]) }), .failure(.notACopy))
equal("cut short", read(changed(folder.appendingPathComponent("locked.zip")) { $0 = $0.prefix($0.count / 2) }, password), .failure(.damaged))
equal("a byte changed in an open zip", read(changed(folder.appendingPathComponent("open.zip")) { $0[$0.count / 2] ^= 0x10 }), .failure(.damaged))
equal("asks for a password", [zip("locked.zip"), zip("open.zip"), files("sample"), zip("other.zip")].map(MiFitnessCopy.needsPassword), [true, false, false, false])

// MARK: - Mi Fitness's folder on the phone

section("the folder")
let phone = folder.appendingPathComponent("phone")
func readFolder(_ path: String, after: DayKey? = nil) -> Result<MiFitnessImport, MiFitnessFolder.Failure> {
    do {
        return .success(try MiFitnessFolder.read(phone.appendingPathComponent(path), after: after, timeZone: TimeZone(secondsFromGMT: 0)!))
    } catch let failure as MiFitnessFolder.Failure {
        return .failure(failure)
    } catch {
        print("FAIL unexpected error \(error)")
        exit(1)
    }
}
func content(_ path: String) -> [String: Data] {
    var out: [String: Data] = [:]
    for name in (try? FileManager.default.subpathsOfDirectory(atPath: phone.appendingPathComponent(path).path)) ?? [] {
        out[name] = (try? Data(contentsOf: phone.appendingPathComponent(path).appendingPathComponent(name))) ?? Data()
    }
    return out
}
let temporary = FileManager.default.temporaryDirectory.path
func leftovers() -> Int { ((try? FileManager.default.contentsOfDirectory(atPath: temporary)) ?? []).filter { UUID(uuidString: $0) != nil }.count }
let beforeReading = content("Mi Fitness"), leftBefore = leftovers()
let fromFolder = readFolder("Mi Fitness")
if case let .success(found) = fromFolder {
    equal("the same days as the copy", found.days.map(\.day), sample.days.map(\.day))
    for (a, b) in zip(found.days, sample.days) where a != b { check("day \(b.day) is as in the copy", false) }
    equal("rows and unreadable rows", [found.rows, found.badRows, found.matchingStepDays], [sample.rows, sample.badRows, sample.matchingStepDays])
} else {
    check("Mi Fitness's folder", false, "\(fromFolder)")
}
equal("a folder further in", [readFolder("Mi Fitness/DataBase"), readFolder("Mi Fitness/DataBase/1000000001")], [fromFolder, fromFolder])
check("nothing in the folder is changed", content("Mi Fitness") == beforeReading && beforeReading.count > 5)
equal("no copy stays behind", leftovers(), leftBefore)
for skipped in [3, 7] {
    let after = sample.days[skipped].day
    if case let .success(late) = readFolder("Mi Fitness", after: after) {
        equal("only the days after \(after)", late.days, sample.days.filter { $0.day > after })
    } else {
        check("only the days after \(after)", false)
    }
}
equal("nothing in the last days", (try? readFolder("Mi Fitness", after: DayKey(string: "2030-01-01")!).get())?.days.count, 0)
equal("a new Mi Fitness", readFolder("new"), .failure(.noData))
equal("a damaged database", readFolder("damaged"), .failure(.unreadable))
equal("another folder", readFolder("Mi Fitness/Other"), .failure(.notTheFolder))
equal("no folder", readFolder("nowhere"), .failure(.notTheFolder))
equal("the folder as a zip", try? read(zip("database.zip")).get(), try? fromFolder.get())
equal("which needs no password", MiFitnessCopy.needsPassword(zip("database.zip")), false)
equal("a zip of a new Mi Fitness", read(zip("new.zip")), .failure(.emptyDatabase))
equal("known as the phone's own", [try? fromFolder.get().isFromPhone, try? read(zip("database.zip")).get().isFromPhone, try? loose.get().isFromPhone], [true, true, false])
equal("a zip of a damaged database", read(zip("damaged.zip")), .failure(.damaged))
equal("nothing unpacked stays behind", leftovers(), leftBefore)
let stamp = MiFitnessFolder.database(in: phone.appendingPathComponent("Mi Fitness"))?.stamp
equal("the same database again", MiFitnessFolder.database(in: phone.appendingPathComponent("Mi Fitness/DataBase"))?.stamp, stamp)
let wal = phone.appendingPathComponent("Mi Fitness/DataBase/1000000001/xx/1000000001.db-wal")
try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: wal.path)
check("a new row changes it", stamp != nil && MiFitnessFolder.database(in: phone.appendingPathComponent("Mi Fitness"))?.stamp != stamp)

// MARK: - copies of the app that can't open a folder

section("how the app was signed")
/// A made-up provisioning profile: a property list in the middle of other bytes.
func profile(_ id: String) -> Data {
    let list = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict><key>Name</key><string>Made up</string>
    <key>Entitlements</key><dict><key>application-identifier</key><string>\(id)</string></dict></dict></plist>
    """
    return Data([0x30, 0x82, 0xFF, 0x00]) + Data(list.utf8) + Data([0x00, 0xA0, 0xFE])
}
func opens(_ profile: Data?) -> Bool { SignedCopy.matches(bundleID: "com.example.app", profile: profile) }
equal("from the App Store or TestFlight", opens(nil), true)
equal("signed with its own id", opens(profile("ABCDE12345.com.example.app")), true)
equal("for any app, or any of one maker", [opens(profile("ABCDE12345.*")), opens(profile("ABCDE12345.com.example.*"))], [true, true])
equal("signed with another id", opens(profile("ABCDE12345.com.example.other")), false)
equal("an id that only starts the same", [opens(profile("ABCDE12345.com.example.app2")), opens(profile("ABCDE12345.com.example"))], [false, false])
equal("for another maker's apps", opens(profile("ABCDE12345.org.example.*")), false)
equal("a profile that can't be read", [opens(Data()), opens(Data("<?xml".utf8)), opens(Data("<?xml </plist>".utf8))], [true, true, true])

// MARK: - importing again

section("merging days")
for day in sample.days where day.merged(with: day) != day { check("the same day again \(day.day)", false) }
var older = sample.days[0]
older.records.workouts = []
older.steps = Data(repeating: 0xFF, count: 2880)
equal("a fuller copy fills in", older.merged(with: sample.days[0]), sample.days[0])
var partial = sample.days[0]
partial.heartRate = Data()
partial.records.sleeps = []
partial.records.summary = nil
partial.records.readings = nil
partial.records.moving = nil
equal("a poorer copy takes nothing away", sample.days[0].merged(with: partial), sample.days[0])

// A day whose afternoon one source has lost: that source's own totals are the sum of what is left.
let whole = sample.days[1]
var lost = whole
lost.steps.replaceSubrange(1440 ..< 2880, with: Data(repeating: 0xFF, count: 1440))
lost.heartRate.replaceSubrange(720 ..< 1440, with: Data(repeating: 0xFF, count: 720))
lost.kcal.replaceSubrange(720 ..< 1440, with: Data(repeating: 0xFF, count: 720))
lost.records.summary?.steps = 40
lost.records.summary?.activeCalories = 3
lost.records.summary?.hrMin = (whole.records.summary?.hrMin ?? 0) + 5
lost.records.summary?.hrMax = 80
lost.records.summary?.hrAvg = 55
lost.records.summary?.hrResting = 40
lost.records.summary?.standingMask = 1 << 8
lost.records.summary?.vitalityCurrent = 1
check("the day to lose from has all of it", (whole.records.summary?.steps ?? 0) > 40 && whole.records.summary?.hrResting != nil && whole.records.sleeps.count == 1)
equal("an incomplete day over the whole one", whole.merged(with: lost), whole)
equal("the whole day over an incomplete one", lost.merged(with: whole), whole)
// Two halves: the totals can only be the larger, the pulse range is both days' together.
var early = whole, late = whole
early.heartRate.replaceSubrange(720 ..< 1440, with: Data(repeating: 0xFF, count: 720))
early.records.summary?.hrMin = 41
early.records.summary?.hrMax = 120
late.heartRate.replaceSubrange(0 ..< 700, with: Data(repeating: 0xFF, count: 700))
late.records.summary?.hrMin = 60
late.records.summary?.hrMax = 171
equal("two halves, highs and lows", [early.merged(with: late), late.merged(with: early)].map { [$0.records.summary?.hrMin, $0.records.summary?.hrMax] }, [[41, 171], [41, 171]])
equal("two halves, minutes", early.merged(with: late).heartRate, whole.heartRate)

// Nights read before they were over.
let night = whole.records.sleeps[0]
func with(_ sleeps: [SleepDraft]) -> ImportedDayDraft {
    var day = whole
    day.records.sleeps = sleeps
    return day
}
func sleep(from: TimeInterval, to: TimeInterval) -> SleepDraft {
    var s = night
    s.bedTime = night.bedTime + from
    s.wakeTime = night.wakeTime + to
    s.sourceFileID = ImportSource.sleepID(s.bedTime)
    return s
}
let short = sleep(from: 0, to: -3600), laterBed = sleep(from: 1800, to: 0), nap = sleep(from: 86_400 / 2, to: 86_400 / 2)
var unmeasured = night
unmeasured.hrValues = night.hrValues.map { _ in 0 }
equal("the finished night replaces the first part", with([short]).merged(with: whole).records.sleeps, [night])
equal("the first part doesn't replace the night", whole.merged(with: with([short])).records.sleeps, [night])
equal("a night whose bed time moved is one night", with([laterBed]).merged(with: whole).records.sleeps, [night])
equal("also the other way round", whole.merged(with: with([laterBed])).records.sleeps, [night])
equal("a nap is another sleep", whole.merged(with: with([nap])).records.sleeps, [night, nap])
equal("a night without its pulse", whole.merged(with: with([unmeasured])).records.sleeps, [night])
equal("one copy's own overlapping sleeps stay", with([night, laterBed]).merged(with: with([night, laterBed, nap])).records.sleeps, [night, laterBed, nap])

equal("records survive storing", try JSONDecoder().decode(ImportedRecords.self, from: JSONEncoder().encode(sample.days[0].records)), sample.days[0].records)

let before = #"{"sleeps":[],"workouts":[]}"#
check("records stored before readings were read", (try? JSONDecoder().decode(ImportedRecords.self, from: Data(before.utf8))) == ImportedRecords())
check("the first day has readings to lose", sample.days[0].records.readings?.isEmpty == false && sample.days[0].records.moving?.isEmpty == false)
equal("minutes that count as Moving", sample.days[0].minutePart.series.movingMinutes, 25)

// MARK: - as large as a real copy

section("size")
let started = Date()
if case let .success(big) = read(zip("big.zip"), password) {
    equal("days", big.days.count, 617)
    print(String(format: "   %d rows in %.2f s", big.rows, Date().timeIntervalSince(started)))
} else {
    check("big copy", false)
}
var usage = rusage()
getrusage(RUSAGE_SELF, &usage)
print("   most memory used: \(usage.ru_maxrss >> 20) MB")
check("memory", usage.ru_maxrss >> 20 < 250)

// MARK: - for the reference

func json(_ value: (some Any)?) -> Any { value.map { $0 as Any } ?? NSNull() }
func seconds(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }
let stageNames: [StageKind: String] = [.deep: "deep", .light: "light", .rem: "rem", .awake: "awake"]

var days: [String: Any] = [:]
for d in sample.days {
    let s = d.minutePart.series
    var minutes: [String: Any] = [:]
    for i in 0 ..< MinuteSeries.slots where s.steps[i] != nil || s.kcal[i] != nil || s.heartRate[i] != nil {
        minutes[String(i)] = [json(s.steps[i]), json(s.distance[i]), json(s.kcal[i]), json(s.heartRate[i])]
    }
    let sleeps: [[String: Any]] = d.records.sleeps.map { n in
        ["id": n.sourceFileID, "bed": seconds(n.bedTime), "wake": seconds(n.wakeTime), "tz": n.tzOffsetMinutes, "deep": json(n.deepMinutes),
         "light": json(n.lightMinutes), "rem": json(n.remMinutes), "awake": json(n.awakeMinutes), "wakings": json(n.wakeCount), "nap": n.isNap,
         "segments": n.segments.map { [seconds($0.start), $0.minutes, stageNames[$0.stage] ?? "?"] as [Any] }, "hr": n.hrValues]
    }
    let workouts: [[String: Any]] = d.records.workouts.map { w in
        ["id": w.sourceFileID, "sport": w.sport, "start": seconds(w.start), "end": seconds(w.end), "tz": w.tzOffsetMinutes, "active": w.activeSeconds,
         "distance": json(w.distanceMeters), "steps": json(w.steps), "kcal": json(w.calories), "total": json(w.totalCalories),
         "hr": [json(w.hrAvg), json(w.hrMax), json(w.hrMin)], "pace": [json(w.paceAvg), json(w.paceBest)], "speed": [json(w.speedAvg), json(w.speedMax)],
         "effect": [json(w.aerobicEffect), json(w.anaerobicEffect)], "vo2": json(w.vo2max), "recovery": json(w.recoveryHours), "load": json(w.load)]
    }
    let t = d.records.summary
    let summary: [String: Any] = ["steps": json(t?.steps), "kcal": json(t?.activeCalories), "resting": json(t?.hrResting),
                                  "hr": [json(t?.hrAvg), json(t?.hrMax), json(t?.hrMin)],
                                  "spo2": [json(t?.spo2Avg), json(t?.spo2Min), json(t?.spo2Max)],
                                  "stress": [json(t?.stressAvg), json(t?.stressMin), json(t?.stressMax)], "stood": json(t?.standingMask),
                                  "vitality": [json(t?.vitalityCurrent), json(t?.vitalityLight), json(t?.vitalityModerate), json(t?.vitalityHigh)],
                                  "load": [json(t?.trainingLoadDay), json(t?.trainingLoadWeek), json(t?.trainingLoadLevel)]]
    let readings = (d.records.readings ?? []).map { [seconds($0.ts), $0.kind, $0.value] as [Any] }
    days[String(d.day.index)] = ["tz": d.tzOffsetMinutes, "minutes": minutes, "sleeps": sleeps, "workouts": workouts, "summary": summary,
                                  "readings": readings, "moving": d.records.moving ?? []] as [String: Any]
}
let result: [String: Any] = ["days": days, "bad": sample.badRows, "reported": sample.reportedStepDays, "matching": sample.matchingStepDays]
print("\(passed) passed, \(failed) failed")
print(String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
