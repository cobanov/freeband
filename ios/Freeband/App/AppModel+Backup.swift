import Foundation
import SwiftData

/// Everything Freeband keeps, written to one file and read back (docs/BACKUP.md).
@MainActor
extension AppModel {
    /// Where the file waits for the share sheet. It holds unlocked health data, so it goes when the
    /// sheet closes, and at the next launch should that not have happened.
    private static var backupFolder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("backup", isDirectory: true) }

    static func discardBackupFile() { try? FileManager.default.removeItem(at: backupFolder) }

    func startBackup() {
        backupExport.run(explain: Self.backupProblem) { [weak self] progress in
            // Scores are gone for a moment while files are parsed again.
            guard let self, !self.ingestBusy, !self.isDemo else { throw CancellationError() }
            self.ingestBusy = true
            defer { self.ingestBusy = false }
            Self.discardBackupFile()
            try FileManager.default.createDirectory(at: Self.backupFolder, withIntermediateDirectories: true)
            let day = DayKey.current().string
            let url = Self.backupFolder.appendingPathComponent("freeband-backup-\(day).zip")
            let started = Date()
            do {
                try await BackupStore(context: self.context).write(to: url, app: Payload.appVersion, profile: .load(), progress: progress)
            } catch {
                Self.discardBackupFile()
                throw error
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            self.link.note(String(format: "backup: %d KB written in %.1f s", size / 1024, Date().timeIntervalSince(started)))
            return url
        }
    }

    func startRestore(_ file: URL) {
        dataImport.run(explain: Self.backupProblem) { [weak self] progress in
            // iOS made this copy for Freeband alone.
            defer { PickedFiles.discard([file]) }
            guard let self, !self.ingestBusy, !self.isDemo else { throw CancellationError() }
            self.ingestBusy = true
            defer { self.ingestBusy = false }
            let started = Date()
            let backup = try await Task.detached(priority: .userInitiated) {
                var shown = 0.0
                return try FreebandBackup.read(file) { share in
                    guard share - shown >= 0.01 else { return }
                    shown = share
                    Task { @MainActor in progress(share * 0.3) }
                }
            }.value
            let read = Date()
            // Until the scores are there too.
            self.historyJobs += 1
            defer { self.historyJobs -= 1 }
            var outcome = try await self.holdingIngest {
                let outcome = try await BackupStore(context: self.context).restore(backup, ingest: self.ingest) { progress(0.3 + $0 * 0.3) }
                _ = await self.ingest.ingestPendingInBatches { progress(0.6 + $0 * 0.2) }
                _ = await self.ingest.applyImports { progress(0.8 + $0 * 0.1) }
                return outcome
            }
            if let profile = backup.profile, Profile.load() == .unknown {
                profile.save()
                outcome.profile = true
            }
            if outcome.changedAnything {
                self.rescoreAll()
                await self.scoresSettled { progress(0.9 + $0 * 0.1) }
            }
            self.link.note(String(format: "restore: %d new bands, %d files, %d imported days, %d readings, %d scores, read %.1f s, stored %.1f s",
                                  outcome.newBands, outcome.files, outcome.importedDays, outcome.readings + outcome.samples, outcome.scores,
                                  read.timeIntervalSince(started), Date().timeIntervalSince(read)))
            return .backup(outcome)
        }
    }

    private static func backupProblem(_ error: Error) -> String {
        switch error {
        case FreebandBackup.Failure.notABackup: String(localized: "This isn't a Freeband file. Choose the zip another Freeband made, called freeband-backup.")
        case FreebandBackup.Failure.newer: String(localized: "A newer Freeband made this file. Update Freeband on this iPhone first.")
        case FreebandBackup.Failure.damaged: String(localized: "This file is damaged or not complete. Nothing was imported. Make it again and send it once more.")
        case is CancellationError: String(localized: "Freeband is still working on your data. Try again in a moment.")
        default: String(localized: "That didn't work: \(error.localizedDescription)")
        }
    }
}
