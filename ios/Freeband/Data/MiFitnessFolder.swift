import Foundation
import SQLite3

/// Reads the database Mi Fitness keeps in its folder on the iPhone (docs/MIFITNESS-EXPORT.md,
/// section 8) with MiFitnessExport. Takes seconds: call it off the main thread. Nothing is written
/// to the folder, and its path, which has the Xiaomi account in it, stays in here.
enum MiFitnessFolder {
    enum Failure: Error, Equatable {
        /// No Mi Fitness database in it.
        case notTheFolder
        case noData
        /// Damaged, or Mi Fitness kept writing to it.
        case unreadable
        /// iOS no longer opens a folder chosen earlier.
        case lost
    }

    struct Database: Equatable, Sendable {
        var file: URL
        /// Changes when Mi Fitness writes to it.
        var stamp: String
        var written: Date
    }

    private static let tables: [(name: String, kind: MiFitnessExport.RowKind)] = [
        ("steps", .measured), ("calories", .measured), ("heart_rate", .measured), ("sleep", .measured), ("spo2", .measured),
        ("stress", .measured), ("intensity", .measured), ("valid_stand", .measured), ("vitality", .measured), ("training_load", .measured),
        ("steps_day", .dailyReport), ("calories_day", .dailyReport), ("heart_rate_day", .dailyReport), ("spo2_day", .dailyReport),
        ("stress_day", .dailyReport), ("MIWDBSportTable", .workout),
    ]

    /// The database of the account used last, in Mi Fitness's folder or one inside it.
    static func database(in folder: URL) -> Database? {
        let inner = folder.appendingPathComponent("DataBase")
        let start = FileManager.default.fileExists(atPath: inner.path) ? inner : folder
        let walker = FileManager.default.enumerator(at: start, includingPropertiesForKeys: nil)
        var newest: Database?
        while let file = walker?.nextObject() as? URL {
            guard isDatabase(file.pathComponents), let found = look(at: file) else { continue }
            if newest.map({ $0.written < found.written }) ?? true { newest = found }
        }
        return newest
    }

    /// <account>/<region>/<account>.db; the one for use without an account has a word there.
    static func isDatabase(_ path: [String]) -> Bool {
        guard path.count >= 3, let account = path.last?.dropLast(3), path.last?.hasSuffix(".db") == true else { return false }
        return !account.isEmpty && account.allSatisfy { $0.isASCII && $0.isNumber } && path[path.count - 3] == account
    }

    private static func look(at file: URL) -> Database? {
        var stamp: [String] = []
        var written = Date.distantPast
        for suffix in ["", "-wal"] {
            guard let facts = try? FileManager.default.attributesOfItem(atPath: file.path + suffix),
                  let size = facts[.size] as? Int, let date = facts[.modificationDate] as? Date else {
                if suffix.isEmpty { return nil }
                continue
            }
            stamp.append("\(size) \(date.timeIntervalSince1970)")
            written = max(written, date)
        }
        return Database(file: file, stamp: stamp.joined(separator: " "), written: written)
    }

    /// The days in it; with `after`, only the later ones. `progress`: 0 to 1, called from the
    /// thread this runs on. Throws only Failure.
    static func read(_ folder: URL, after: DayKey? = nil, timeZone: TimeZone = .current,
                     progress: @escaping (Double) -> Void = { _ in }) throws -> MiFitnessImport {
        guard let database = database(in: folder) else { throw Failure.notTheFolder }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: work) }
        let copy = try copied(database, to: work)

        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { throw Failure.unreadable }

        /// Calls `row` for each row of a query without parameters.
        func each(_ sql: String, _ row: (OpaquePointer) -> Void) throws {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw Failure.unreadable }
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW: row(statement)
                case SQLITE_DONE: return
                default: throw Failure.unreadable
                }
            }
        }
        func bytes(_ statement: OpaquePointer, _ column: Int32) -> ArraySlice<UInt8> {
            // The text first: that makes the count the one of its UTF-8.
            guard let text = sqlite3_column_text(statement, column) else { return [] }
            return ArraySlice(UnsafeBufferPointer(start: text, count: Int(sqlite3_column_bytes(statement, column))))
        }

        var queries: [(from: String, kind: MiFitnessExport.RowKind)] = []
        for (name, kind) in tables {
            var columns: Set<String> = []
            try each("pragma table_info(\"\(name)\")") { columns.insert(String(decoding: bytes($0, 1), as: UTF8.self)) }
            guard columns.isSuperset(of: ["key", "time", "value"]) else { continue }
            var filter: [String] = []
            if columns.contains("deleted") { filter.append("ifnull(deleted, 0) = 0") }
            if kind == .dailyReport, columns.contains("tag") { filter.append("tag = 'daily_report'") }
            // A local day starts at most 14 hours before its UTC day, and the night before it some
            // hours earlier: all of that is in the UTC day of `after`.
            if let after { filter.append("time >= \(after.index * 86_400)") }
            queries.append(("from \"\(name)\"" + (filter.isEmpty ? "" : " where " + filter.joined(separator: " and ")), kind))
        }
        guard !queries.isEmpty else { throw Failure.notTheFolder }

        var total = 0
        for query in queries { try each("select count(*) \(query.from)") { total += Int(sqlite3_column_int64($0, 0)) } }
        var export = MiFitnessExport()
        var done = 0
        for query in queries {
            try each("select key, time, value \(query.from)") { row in
                export.take(query.kind, key: bytes(row, 0), time: Int(sqlite3_column_int64(row, 1)), json: bytes(row, 2))
                done += 1
                if done % 2000 == 0 { progress(Double(done) / Double(total)) }
            }
        }
        var found = export.finish { timeZone.secondsFromGMT(for: $0) / 60 }
        found.isFromPhone = true
        if let after { found.days.removeAll { $0.day <= after } }
        // Nothing in the last days is no failure: the band may have been off.
        guard !found.days.isEmpty || after != nil else { throw Failure.noData }
        return found
    }

    /// Both files as they were at one moment. SQLite makes the third (`-shm`) itself.
    private static func copied(_ database: Database, to work: URL) throws -> URL {
        let fm = FileManager.default
        let copy = work.appendingPathComponent("copy.db")
        for attempt in 0 ..< 5 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.3) }
            try? fm.removeItem(at: work)
            guard let before = look(at: database.file) else { continue }
            do {
                try fm.createDirectory(at: work, withIntermediateDirectories: true)
                for suffix in ["", "-wal"] where fm.fileExists(atPath: database.file.path + suffix) {
                    try fm.copyItem(atPath: database.file.path + suffix, toPath: copy.path + suffix)
                }
            } catch { continue }
            if look(at: database.file)?.stamp == before.stamp { return copy }
        }
        throw Failure.unreadable
    }
}
