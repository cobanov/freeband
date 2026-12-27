import Foundation
import WidgetKit

struct HealthEntry: TimelineEntry {
    let date: Date
    let snapshot: HealthSnapshot?

    static func entries(for snapshot: HealthSnapshot?, at now: Date) -> [Self] {
        guard let snapshot, snapshot.isValid(at: now) else { return [Self(date: now, snapshot: nil)] }
        var entries = [Self(date: now, snapshot: snapshot)]
        if now < snapshot.staleAt, snapshot.staleAt < snapshot.expiresAt {
            entries.append(Self(date: snapshot.staleAt, snapshot: snapshot))
        }
        // Expire the scores even if the app doesn't run and iOS delays the next fetch.
        entries.append(Self(date: snapshot.expiresAt, snapshot: nil))
        return entries
    }
}
