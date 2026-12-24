import Foundation

/// Opens what the user picked, the zip as Xiaomi gives it or the CSV files from it, and reads it
/// with MiFitnessExport. Takes seconds on a real copy: call it off the main thread.
enum MiFitnessCopy {
    enum Failure: Error, Equatable {
        /// Neither a zip with Mi Fitness's files in it nor one of those files.
        case notACopy
        /// The right files with nothing in them: the copy of a region the account isn't in.
        case noData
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
            for data in contents {
                if ZipArchive.looksLikeZip(data.prefix(4)) {
                    let zip = try ZipArchive(data)
                    parts += zip.entries.filter { MiFitnessExport.reads(fileName: $0.name) }.map { (zip, $0) }
                } else {
                    loose.append(data)
                }
            }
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
        } catch MiFitnessExport.Failure.damaged {
            throw Failure.damaged
        }
        guard recognised else { throw Failure.notACopy }
        let found = export.finish { timeZone.secondsFromGMT(for: $0) / 60 }
        guard !found.days.isEmpty else { throw Failure.noData }
        return found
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
