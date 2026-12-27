import SwiftUI
import WidgetKit

private extension HealthEntry {
    static func sample(at date: Date) -> Self {
        HealthEntry(date: date, snapshot: HealthSnapshot(
            syncedAt: date,
            sleep: WidgetScore(value: 82, confidence: .high),
            recovery: WidgetScore(value: 74, confidence: .medium),
            strain: WidgetScore(value: 11.2, confidence: .high)
        ))
    }
}

private struct HealthProvider: TimelineProvider {
    func placeholder(in context: Context) -> HealthEntry { .sample(at: .now) }

    func getSnapshot(in context: Context, completion: @escaping (HealthEntry) -> Void) {
        completion(context.isPreview ? .sample(at: .now) : HealthEntry(date: .now, snapshot: HealthSnapshot.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HealthEntry>) -> Void) {
        let now = Date()
        let entries = HealthEntry.entries(for: HealthSnapshot.load(), at: now)
        // Also retry a protected file that was unavailable while the phone was locked.
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(3600))))
    }
}

private struct HealthEntryView: View {
    let entry: HealthEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        HealthWidgetView(snapshot: entry.snapshot, now: entry.date, family: family)
            .containerBackground(.surface, for: .widget)
    }
}

@main
struct HealthWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: HealthSnapshot.kind, provider: HealthProvider()) { entry in
            HealthEntryView(entry: entry)
        }
        .configurationDisplayName("Daily scores")
        .description("See Recovery or all three scores and your last sync.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

#Preview("Recovery", as: .systemSmall) {
    HealthWidget()
} timeline: {
    let now = Date()
    HealthEntry.sample(at: now)
    HealthEntry(date: now.addingTimeInterval(3600), snapshot: nil)
}

#Preview("Daily scores", as: .systemMedium) {
    HealthWidget()
} timeline: {
    let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: .now)!
    HealthEntry.sample(at: noon)
    HealthEntry(date: noon.addingTimeInterval(7 * 3600), snapshot: HealthSnapshot(
        syncedAt: noon, sleep: nil, recovery: WidgetScore(value: 48, confidence: .low),
        strain: WidgetScore(value: 6.8, confidence: .medium)
    ))
    HealthEntry(date: noon.addingTimeInterval(12 * 3600), snapshot: nil)
}
