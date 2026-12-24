import Foundation

/// Opens what the user picked, the zip as Xiaomi gives it, the CSV files from it, or a zip of the
/// DataBase folder in Mi Fitness's folder, and reads it with MiFitnessExport. Takes seconds on a
/// real copy: call it off the main thread.
enum MiFitnessCopy {
    enum Failure: Error, Equatable {
        /// Neither a zip with Mi Fitness's files in it nor one of those files.
        case notACopy
        /// The right files with nothing in them: the copy of a region the account isn't in.
        case noData
        /// The DataBase folder of a Mi Fitness that has nothing yet.
        case emptyDatabase
        case needsPassword
        case wrongPassword
        case damaged
        case unsupported
    }

    /// `progress`: 0 to 1, called from the thread this runs on.
    static func read(_ files: [URL], password: String?, timeZone: TimeZone = .current,
                     progress: @escaping (Double) -> Void = { _ in }) throws -> MiFitnessImport {
        // Mapped, not loaded: the largest CSV is over 50 MB.
        let contents = try files.map { try Data(contentsOf: $0, options: .mappedIfSafe) }
        let password = password?.trimmingCharacters(in: .whitespacesAndNewlines)
        var export = MiFitnessExport()
        var recognised = false
        do {
            var parts: [(zip: ZipArchive, entry: ZipArchive.Entry)] = []
            var loose: [Data] = []
            var zips: [ZipArchive] = []
            for data in contents {
                if ZipArchive.looksLikeZip(data.prefix(4)) {
                    let zip = try ZipArchive(data)
                    zips.append(zip)
                    parts += zip.entries.filter { MiFitnessExport.reads(fileName: $0.name) }.map { (zip, $0) }
                } else {
                    loose.append(data)
                }
            }
            if parts.isEmpty, let found = try database(in: zips, timeZone: timeZone, progress: progress) { return found }
            let total = Double(max(parts.reduce(0) { $0 + $1.entry.size } + loose.reduce(0) { $0 + $1.count }, 1))
            var done = 0

            for part in parts {
                export.startFile()
                recognised = true
                var wanted = true
                try part.zip.read(part.entry, password: password) { bytes in
                    if wanted { wanted = try export.feed(bytes) }
                    done += bytes.count
                    progress(Double(done) / total)
                }
                try export.endFile()
            }
            for data in loose {
                export.startFile()
                do {
                    var wanted = !data.isEmpty
                    for from in stride(from: 0, to: data.count, by: ZipArchive.chunk) where wanted {
                        let bytes = [UInt8](data[data.startIndex + from ..< data.startIndex + min(from + ZipArchive.chunk, data.count)])
                        wanted = try export.feed(bytes)
                        progress(Double(done + from + bytes.count) / total)
                    }
                    if wanted, try export.endFile() { recognised = true }
                } catch MiFitnessExport.Failure.damaged where !export.knowsFile {
                    // Not a CSV at all: some other file that was picked too.
                }
                done += data.count
            }
        } catch let failure as ZipArchive.Failure {
            switch failure {
            case .notAZip, .damaged: throw Failure.damaged
            case .unsupported: throw Failure.unsupported
            case .needsPassword: throw Failure.needsPassword
            case .wrongPassword: throw Failure.wrongPassword
            }
        } catch let failure as MiFitnessFolder.Failure {
            throw failure == .noData ? Failure.emptyDatabase : .damaged
        } catch MiFitnessExport.Failure.damaged {
            throw Failure.damaged
        }
        guard recognised else { throw Failure.notACopy }
        let found = export.finish { timeZone.secondsFromGMT(for: $0) / 60 }
        guard !found.days.isEmpty else { throw Failure.noData }
        return found
    }

    /// The days in a zipped DataBase folder; nil when none of the zips is one. Of several accounts
    /// the one with the most data. It is unpacked under names of our own, and deleted again.
    private static func database(in zips: [ZipArchive], timeZone: TimeZone, progress: @escaping (Double) -> Void) throws -> MiFitnessImport? {
        func isDatabase(_ entry: ZipArchive.Entry) -> Bool { MiFitnessFolder.isDatabase(entry.name.split(separator: "/").map(String.init)) }
        let all = zips.flatMap { zip in zip.entries.filter(isDatabase).map { (zip: zip, entry: $0) } }
        guard let main = all.max(by: { $0.entry.size < $1.entry.size }) else { return nil }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: work) }
        let folder = work.appendingPathComponent("1/region")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for suffix in ["", "-wal"] {
            guard let entry = main.zip.entries.first(where: { $0.name == main.entry.name + suffix }) else { continue }
            let file = folder.appendingPathComponent("1.db" + suffix)
            guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw Failure.unsupported }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try main.zip.read(entry, password: nil) { try handle.write(contentsOf: $0) }
        }
        return try MiFitnessFolder.read(work, timeZone: timeZone) { progress(0.2 + $0 * 0.8) }
    }

    /// Whether any of the files is a zip that asks for a password.
    static func needsPassword(_ files: [URL]) -> Bool {
        files.contains { url in
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), ZipArchive.looksLikeZip(data.prefix(4)),
                  let zip = try? ZipArchive(data) else { return false }
            return zip.entries.contains { $0.isEncrypted && MiFitnessExport.reads(fileName: $0.name) }
        }
    }
}
