import Foundation
import SwiftData

/// Only the app queries SwiftData and writes the shared cache. Use the same daily scores as Today.
@MainActor
enum WidgetPublisher {
    enum Reason { case refresh, selectionChanged, clear }

    /// Returns true when WidgetKit needs a new timeline, including after clearing the file.
    static func update(context: ModelContext, band: Band?, to url: URL, now: Date = Date(),
                       reason: Reason = .refresh) -> Bool {
        let files = FileManager.default
        // WidgetKit may retain an old timeline even after iOS purges Library/Caches.
        let forceReload = reason != .refresh
        if reason != .clear, let snapshot = snapshot(context: context, band: band, now: now), snapshot.isValid(at: now) {
            guard HealthSnapshot.load(from: url, now: now) != snapshot else { return forceReload }
            do {
                try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                // Caches stays out of backups. Background sync also runs with the phone locked.
                try JSONEncoder().encode(snapshot).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                return true
            } catch {
                // Never leave another band's scores in place if replacing them failed.
            }
        }
        guard files.fileExists(atPath: url.path) else { return forceReload }
        do {
            try files.removeItem(at: url)
        } catch {
            // If unlinking failed but the file is writable, invalidate its contents.
            try? Data().write(to: url)
        }
        return true
    }

    private static func snapshot(context: ModelContext, band: Band?, now: Date) -> HealthSnapshot? {
        guard let band, let syncedAt = band.lastSyncAt else { return nil }
        let id = band.id, today = DayKey.current(now).index
        var query = FetchDescriptor<DailyScore>(
            predicate: #Predicate { $0.bandID == id && $0.dayIndex == today },
            sortBy: [SortDescriptor(\.computedAt, order: .reverse)])
        query.fetchLimit = 1
        guard let row = try? context.fetch(query).first else { return nil }

        func score(_ value: Double?, _ level: String) -> WidgetScore? {
            guard let value, let confidence = ConfidenceLevel(rawValue: level), confidence != .none else { return nil }
            return WidgetScore(value: value, confidence: confidence)
        }
        let sleep = score(row.sleepScore.map(Double.init), row.sleepConfidence)
        let recovery = score(row.recoveryScore.map(Double.init), row.recoveryConfidence)
        let strain = score(row.strain, row.strainConfidence)
        return HealthSnapshot(syncedAt: syncedAt, sleep: sleep, recovery: recovery, strain: strain)
    }
}
