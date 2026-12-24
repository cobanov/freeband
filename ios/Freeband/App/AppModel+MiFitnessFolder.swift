import Foundation

/// Mi Fitness's folder on this iPhone, chosen once in the file browser (docs/MIFITNESS-EXPORT.md,
/// section 8). The bookmark is iOS's lasting permission to open it.
struct ChosenFolder: Codable, Equatable {
    var bookmark: Data
    var bandID: UUID
    /// Mi Fitness's database as it was when last read.
    var stamp: String?
    var readAt: Date
    /// iOS no longer opens it: the user has to choose it again.
    var isLost = false

    private static let key = "miFitnessFolder"

    static var saved: ChosenFolder? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(ChosenFolder.self, from: $0) }
    }

    static func save(_ folder: ChosenFolder?) {
        UserDefaults.standard.set(folder.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }
}

extension AppModel {
    /// How far back an update by itself reads, and how often it looks.
    private static let updateDays = 30
    private static let updateAfter: TimeInterval = 15 * 60

    /// Imports everything in a folder the user just chose, and keeps the way to it.
    func startFolderImport(_ folder: URL, for bandID: UUID) {
        dataImport.run(explain: Self.folderProblem) { [weak self] progress in
            guard let self else { throw CancellationError() }
            return .miFitness(try await self.importFolder(folder, for: bandID, progress: progress))
        }
    }

    /// The same with the folder chosen earlier.
    func startFolderUpdate() {
        dataImport.run(explain: Self.folderProblem) { [weak self] progress in
            guard let self else { throw CancellationError() }
            guard let chosen = self.miFitnessFolder else { throw MiFitnessFolder.Failure.lost }
            guard let folder = Self.opened(chosen) else {
                self.miFitnessFolder?.isLost = true
                throw MiFitnessFolder.Failure.lost
            }
            return .miFitness(try await self.importFolder(folder, for: chosen.bandID, progress: progress))
        }
    }

    /// When the app comes to the front: the last days again, if Mi Fitness wrote something since.
    func updateFromFolder() {
        guard !isDemo, folderUpdate == nil, let chosen = miFitnessFolder, !chosen.isLost,
              abs(Date().timeIntervalSince(chosen.readAt)) > Self.updateAfter else { return }
        folderUpdate = Task {
            defer { folderUpdate = nil }
            // At launch stored files may still be parsed.
            for _ in 0 ..< 60 where ingestBusy { try? await Task.sleep(for: .seconds(1)) }
            guard !ingestBusy, miFitnessFolder == chosen else { return }
            guard band(chosen.bandID) != nil else { return miFitnessFolder = nil }
            guard let folder = Self.opened(chosen) else {
                miFitnessFolder?.isLost = true
                return link.note("Mi Fitness folder: iOS no longer opens it")
            }
            let days = Int(Date().timeIntervalSince(chosen.readAt) / 86_400)
            let after = days < Self.updateDays - 7 ? DayKey.current().adding(days: -Self.updateDays) : nil
            do {
                _ = try await importFolder(folder, for: chosen.bandID, after: after, unlessStill: chosen.stamp, quietly: true) { _ in }
            } catch is CancellationError {
                // Nothing new, or busy again.
            } catch {
                link.note("Mi Fitness folder: \((error as? MiFitnessFolder.Failure).map { "\($0)" } ?? "not read")")
            }
        }
    }

    func forgetFolder() { miFitnessFolder = nil }

    /// Throws CancellationError when the database is still as in `unlessStill`.
    private func importFolder(_ folder: URL, for bandID: UUID, after: DayKey? = nil, unlessStill known: String? = nil, quietly: Bool = false,
                              progress: @escaping @MainActor (Double) -> Void) async throws -> ImportOutcome {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        // Before reading: what Mi Fitness writes meanwhile counts as new next time.
        let stamp = await Task.detached { MiFitnessFolder.database(in: folder)?.stamp }.value
        if let known, stamp == known { throw CancellationError() }
        let bookmark = try? folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)

        let outcome = try await importHistory(for: bandID, quietly: quietly, progress: progress) {
            try MiFitnessFolder.read(folder, after: after, progress: $0)
        }
        if let bookmark = bookmark ?? miFitnessFolder?.bookmark {
            miFitnessFolder = ChosenFolder(bookmark: bookmark, bandID: bandID, stamp: stamp, readAt: Date())
        } else {
            link.note("Mi Fitness folder: no lasting permission")
        }
        return outcome
    }

    private static func opened(_ chosen: ChosenFolder) -> URL? {
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: chosen.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale) else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return FileManager.default.isReadableFile(atPath: url.path) ? url : nil
    }

    /// Never with the system's own words: they have the path in them.
    private static func folderProblem(_ error: Error) -> String {
        if error is CancellationError { return String(localized: "Freeband is still working on your data. Try again in a moment.") }
        return ((error as? MiFitnessFolder.Failure) ?? .unreadable).text
    }
}
