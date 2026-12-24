import Foundation

/// The contents of a Freeband backup, and reading one from its file (docs/BACKUP.md). Writing is in
/// BackupStore.swift, next to the store it reads.
struct FreebandBackup: Sendable {
    static let format = "freeband-backup"
    static let version = 1
    static let entry = "freeband.jsonl"

    enum Failure: Error, Equatable {
        case notABackup
        /// Written by a later version of the app, in a way this one would misread.
        case newer
        case damaged
    }

    struct Header: Codable, Equatable, Sendable {
        var format = FreebandBackup.format
        var version = FreebandBackup.version
        var app: String
        var createdAt: Date
    }

    struct BandRow: Codable, Equatable, Sendable {
        var id: UUID
        var name: String
        var model: String
        var mac: String?
        var addedAt: Date
        var lastSyncAt: Date?
        var lastBattery: Int?
        var firmware: String?
        var hardwareModel: String?
    }

    struct FileRow: Codable, Equatable, Sendable {
        var band: UUID
        var id: String
        var fetchedAt: Date
        var data: Data
    }

    struct DayRow: Codable, Equatable, Sendable {
        var band: UUID
        var day: String
        var tzOffsetMinutes: Int
        var steps: Data
        var distance: Data
        var kcal: Data
        var heartRate: Data
        var records: ImportedRecords
    }

    struct ReadingRow: Codable, Equatable, Sendable {
        var band: UUID
        var sourceFileID: String
        var ts: Date
        var day: String
        var kind: String
        var value: Int
        var celsius: Double?
    }

    struct SampleRow: Codable, Equatable, Sendable {
        var band: UUID
        var kind: String
        var ts: Date
        var steps: Int
        var calories: Int
        var heartRate: Int
        var standingHours: Int
        var level: Int
    }

    struct ScoreRow: Codable, Equatable, Sendable {
        var band: UUID
        var day: String
        var sleepScore: Int?
        var sleepConfidence: String
        var sleepEstimated: Bool
        var recoveryScore: Int?
        var recoveryConfidence: String
        var strain: Double?
        var strainConfidence: String
        var rhr: Double?
        var rhrSource: String?
        var hrv: Double?
        var midSleepMinute: Double?
        var contributors: Data
        var algoVersion: Int
        var computedAt: Date
    }

    /// One line of the file: exactly one of these is set.
    struct Line: Codable, Sendable {
        var backup: Header?
        var profile: Profile?
        var band: BandRow?
        var file: FileRow?
        var day: DayRow?
        var readings: [ReadingRow]?
        var samples: [SampleRow]?
        var scores: [ScoreRow]?
        var end: Int?
    }

    var header: Header
    var profile: Profile?
    var bands: [BandRow] = []
    var files: [FileRow] = []
    var days: [DayRow] = []
    var readings: [ReadingRow] = []
    var samples: [SampleRow] = []
    var scores: [ScoreRow] = []

    // MARK: reading

    /// Whether a file is a backup, from the zip's directory alone.
    static func isBackup(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), let zip = try? ZipArchive(data) else { return false }
        return zip.entries.contains { $0.name == entry }
    }

    /// Reads a whole backup, or throws. Can take seconds: call it off the main thread.
    /// `progress`: 0 to 1, called from the thread this runs on.
    static func read(_ url: URL, progress: @escaping (Double) -> Void = { _ in }) throws -> FreebandBackup {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard ZipArchive.looksLikeZip(data.prefix(4)) else { throw Failure.notABackup }
        // A zip's directory is at its end: without one, the file was cut short.
        guard let zip = try? ZipArchive(data) else { throw Failure.damaged }
        guard let entry = zip.entries.first(where: { $0.name == Self.entry }) else { throw Failure.notABackup }

        var backup: FreebandBackup?
        var lines = 0
        var ended = false
        var seen = 0
        var rest = Data()
        let decoder = JSONDecoder()

        func take(_ json: Data) throws {
            guard !ended else { throw Failure.damaged }
            guard backup != nil else {
                // Looked at alone first: a newer file may have lines this app can't decode.
                guard let header = try? decoder.decode(FirstLine.self, from: json).backup, header.format == format else { throw Failure.notABackup }
                guard header.version <= version else { throw Failure.newer }
                guard let first = try decoder.decode(Line.self, from: json).backup else { throw Failure.damaged }
                backup = FreebandBackup(header: first)
                lines = 1
                return
            }
            let line = try decoder.decode(Line.self, from: json)
            if let end = line.end {
                guard end == lines else { throw Failure.damaged }
                ended = true
                return
            }
            if let v = line.profile { backup?.profile = v }
            if let v = line.band { backup?.bands.append(v) }
            if let v = line.file { backup?.files.append(v) }
            if let v = line.day { backup?.days.append(v) }
            if let v = line.readings { backup?.readings += v }
            if let v = line.samples { backup?.samples += v }
            if let v = line.scores { backup?.scores += v }
            lines += 1
        }

        do {
            try zip.read(entry, password: nil) { bytes in
                seen += bytes.count
                rest.append(contentsOf: bytes)
                var from = rest.startIndex
                while let newline = rest[from...].firstIndex(of: 0x0A) {
                    if newline > from { try take(Data(rest[from ..< newline])) }
                    from = newline + 1
                }
                rest = Data(rest[from...])
                progress(Double(seen) / Double(max(entry.size, 1)))
            }
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.damaged
        }
        guard rest.isEmpty, ended, let backup else { throw Failure.damaged }
        return backup
    }

    private struct FirstLine: Decodable {
        struct Header: Decodable {
            var format: String
            var version: Int
        }
        var backup: Header
    }
}
