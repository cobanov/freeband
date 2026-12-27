import Foundation

struct WidgetScore: Codable, Equatable, Sendable {
    let value: Double
    let confidence: ConfidenceLevel
}

/// One local day, no band identifiers or underlying readings. The file name versions the format.
struct HealthSnapshot: Codable, Equatable, Sendable {
    static let kind = "FreebandHealth"

    let syncedAt: Date
    let expiresAt: Date
    let sleep: WidgetScore?
    let recovery: WidgetScore?
    let strain: WidgetScore?

    init(syncedAt: Date, sleep: WidgetScore?, recovery: WidgetScore?, strain: WidgetScore?) {
        self.syncedAt = syncedAt
        self.sleep = sleep
        self.recovery = recovery
        self.strain = strain
        // Save the original local day boundary, including daylight saving changes.
        expiresAt = Calendar.current.dateInterval(of: .day, for: syncedAt)?.end ?? syncedAt
    }

    var staleAt: Date { syncedAt.addingTimeInterval(6 * 3600) }
    func isStale(at date: Date) -> Bool { date >= staleAt }

    func isValid(at date: Date) -> Bool {
        func valid(_ score: WidgetScore?, upTo max: Double) -> Bool {
            guard let score else { return true }
            return score.confidence != .none && (0...max).contains(score.value)
        }
        let day = Calendar.current.dateInterval(of: .day, for: date)
        return syncedAt <= date && date < expiresAt && day?.end == expiresAt && day?.contains(syncedAt) == true
            && (sleep != nil || recovery != nil || strain != nil)
            && valid(sleep, upTo: 100) && valid(recovery, upTo: 100) && valid(strain, upTo: 21)
    }

    static var fileURL: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "WidgetAppGroup") as? String,
              !group.isEmpty else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("Library/Caches/FreebandWidget/scores-v1.json")
    }

    static func load() -> HealthSnapshot? {
        fileURL.flatMap { load(from: $0, now: Date()) }
    }

    static func load(from url: URL, now: Date) -> HealthSnapshot? {
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(Self.self, from: data),
              snapshot.isValid(at: now) else { return nil }
        return snapshot
    }
}
