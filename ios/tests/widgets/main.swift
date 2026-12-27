import Foundation
import SwiftData

// From ios/tests/widgets:
// F=../../Freeband
// swiftc ../ingest/store/stub.swift $F/Band/ActivityFiles.swift $F/Analytics/*.swift $F/Data/*.swift \
//   $F/App/{HealthSnapshot,WidgetPublisher,DemoData}.swift ../../FreebandWidgets/HealthEntry.swift \
//   main.swift -o /tmp/freeband-widget-tests
// /tmp/freeband-widget-tests

struct CheckFailed: Error {
    let line: Int
    let reason: String
}

func check(_ passed: Bool, _ reason: String = "", line: Int = #line) throws {
    if !passed { throw CheckFailed(line: line, reason: reason) }
}

@MainActor
func run() throws {
    let container = try ModelContainer(for: Band.self, DailyScore.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true, groupContainer: .none))
    let context = container.mainContext
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("freeband-widgets-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("scores.json")
    let calendar = Calendar.current
    let now = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: Date())!
    let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
    let first = Band(name: "First", mac: nil)
    let second = Band(name: "Second", mac: nil)
    context.insert(first)
    context.insert(second)

    @MainActor func publish(_ band: Band?, at date: Date = now) -> Bool {
        WidgetPublisher.update(context: context, band: band, to: url, now: date)
    }
    func read(_ date: Date = now) -> HealthSnapshot? { HealthSnapshot.load(from: url, now: date) }

    let result = ScoreEngine.score(DayInputs(day: DayKey.current(now)), history: [], profile: .unknown)
    let row = DailyScore(bandID: first.id, result: result)
    row.sleepScore = 86
    row.sleepConfidence = "medium"
    row.recoveryScore = 66
    row.recoveryConfidence = "low"
    row.strain = 0
    row.strainConfidence = "high"
    context.insert(row)
    try context.save()
    try check(!publish(first) && read() == nil, "no complete sync yet")
    first.lastSyncAt = calendar.date(byAdding: .day, value: -1, to: now)
    try check(!publish(first) && read() == nil, "last complete sync was yesterday")
    first.lastSyncAt = now
    try check(publish(first), "first sync should reload the widget")
    let snapshot = read()
    try check(snapshot?.sleep == WidgetScore(value: 86, confidence: .medium))
    try check(snapshot?.recovery == WidgetScore(value: 66, confidence: .low))
    try check(snapshot?.strain == WidgetScore(value: 0, confidence: .high))
    try check(snapshot?.syncedAt == now && !publish(first), "unchanged snapshot")
    let fields = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    try check(Set(fields.keys) == ["sleep", "recovery", "strain", "syncedAt", "expiresAt"])
    try check(snapshot?.isStale(at: now.addingTimeInterval(21599)) == false)
    try check(snapshot?.isStale(at: now.addingTimeInterval(21600)) == true)
    try check(snapshot?.expiresAt == midnight && read(midnight) == nil)
    try check(read(now.addingTimeInterval(-1)) == nil, "clock moved back")

    let stale = now.addingTimeInterval(21600)
    let entries = HealthEntry.entries(for: snapshot, at: now)
    try check(entries.map(\.date) == [now, stale, midnight], "timeline must age without the app running")
    try check(entries.map(\.snapshot) == [snapshot, snapshot, nil])
    try check(HealthEntry.entries(for: snapshot, at: stale).map(\.date) == [stale, midnight])
    try check(HealthEntry.entries(for: snapshot, at: midnight).first?.snapshot == nil)
    let late = HealthSnapshot(syncedAt: midnight.addingTimeInterval(-60), sleep: snapshot?.sleep, recovery: nil, strain: nil)
    try check(HealthEntry.entries(for: late, at: late.syncedAt).map(\.date) == [late.syncedAt, midnight])

    let later = now.addingTimeInterval(60)
    first.lastSyncAt = later
    try check(publish(first, at: later) && read(later)?.syncedAt == later, "sync without new files")
    first.lastSyncAt = now
    second.lastSyncAt = now
    try check(publish(second, at: later) && read(later) == nil, "switch to band with no scores")
    try check(!FileManager.default.fileExists(atPath: url.path))
    try check(WidgetPublisher.update(context: context, band: second, to: url, now: now, reason: .selectionChanged),
              "iOS may have evicted the file while WidgetKit still displays the old timeline")
    try check(publish(first))
    try check(WidgetPublisher.update(context: context, band: first, to: url, now: now, reason: .clear) && read() == nil,
              "clear even when the previous band still has scores")
    try check(publish(first) && publish(nil) && read() == nil, "no selected band")
    row.recoveryConfidence = "none"
    row.sleepConfidence = "unknown"
    row.strain = 8.3
    try check(publish(first) && read()?.recovery == nil && read()?.sleep == nil && read()?.strain?.value == 8.3)
    try check(read()?.syncedAt == now, "rescoring cannot advance sync time")
    row.strain = nil
    try check(publish(first) && read() == nil, "all scores unavailable")
    row.strain = 10
    try check(publish(first))
    try Data("invalid".utf8).write(to: url)
    try check(read() == nil && publish(first), "repair a corrupt snapshot")
    for score in [WidgetScore(value: 22, confidence: .medium), WidgetScore(value: 1, confidence: .none)] {
        let invalid = HealthSnapshot(syncedAt: now, sleep: nil, recovery: nil, strain: score)
        try JSONEncoder().encode(invalid).write(to: url)
        try check(read() == nil && publish(first), "reject invalid cache values")
    }
    row.strain = .nan
    try check(publish(first) && read() == nil, "invalid replacement must not leave the old value")
    row.strain = 10
    try check(publish(first))
    first.lastSyncAt = midnight
    try check(publish(first, at: midnight) && read(midnight) == nil, "do not reuse yesterday's scores")
    first.lastSyncAt = now
    try check(publish(first))
    context.delete(row)
    try context.save()
    try check(publish(first) && read() == nil, "deleting scores removes the file")

    // Same synthetic seed and daily rollup as the DEBUG launch argument.
    let demo = try ModelContainer(for: Band.self, Sample.self, ActivityBlob.self, MinuteDay.self,
                                  DaySummary.self, SleepRecord.self, SleepRR.self, ManualReading.self,
                                  DailyScore.self, Workout.self,
                                  configurations: ModelConfiguration(isStoredInMemoryOnly: true, groupContainer: .none))
    for mode in [DemoData.Variant.full, .empty] {
        DemoData.seed(demo.mainContext, mode, now: now)
        let band = try demo.mainContext.fetch(FetchDescriptor<Band>()).first
        try check(WidgetPublisher.update(context: demo.mainContext, band: band, to: url, now: now))
        let displayed = HealthEntry.entries(for: read(), at: now).first?.snapshot
        if mode == .full {
            let today = DayKey.current(now).index
            let row = try demo.mainContext.fetch(FetchDescriptor<DailyScore>()).first { $0.dayIndex == today }
            try check(displayed != nil && displayed?.syncedAt == band?.lastSyncAt)
            try check(displayed?.recovery?.value == row?.recoveryScore.map(Double.init))
            try check(displayed?.sleep?.value == row?.sleepScore.map(Double.init))
            try check(displayed?.strain?.value == row?.strain)
        } else {
            try check(displayed == nil, "empty demo must clear the full demo")
        }
    }
    print("Widget snapshot checks passed")
}

try MainActor.assumeIsolated { try run() }
