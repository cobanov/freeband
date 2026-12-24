import BackgroundTasks
import Combine
import Foundation
import SwiftData
import SwiftUI
import UIKit
import UserNotifications

/// Syncing without the user: background refresh, the held session's events, finishing a sync
/// after the app left the screen, and what follows a night (the morning summary, the sleep
/// summary for the band). The state lives in AppModel.
@MainActor
extension AppModel {
    // MARK: background sync

    static let backgroundRefreshID = "dev.cobanov.freeband.sync"
    /// A sync nobody asked for runs when the last complete one is older than this,
    static let backgroundSyncAfter: TimeInterval = 60 * 60
    /// and at most this often, so a band that can't be synced isn't asked on every event.
    static let backgroundSyncRetry: TimeInterval = 15 * 60

    /// Once, while the app launches (FreebandApp.init): iOS runs this now and then while the app
    /// is in the background, more often for an app that is opened often.
    static func registerBackgroundRefresh() {
        let now = Date()
        assert(backgroundSyncDue(lastSync: nil, lastAttempt: .distantPast, now: now))
        assert(!backgroundSyncDue(lastSync: now.addingTimeInterval(-backgroundSyncAfter + 1), lastAttempt: .distantPast, now: now))
        assert(!backgroundSyncDue(lastSync: nil, lastAttempt: now.addingTimeInterval(-backgroundSyncRetry + 1), now: now))
        assert(backgroundSyncDue(lastSync: now.addingTimeInterval(-backgroundSyncAfter), lastAttempt: now.addingTimeInterval(-backgroundSyncRetry), now: now))
        BGTaskScheduler.shared.register(forTaskWithIdentifier: backgroundRefreshID, using: .main) { task in
            MainActor.assumeIsolated {
                guard let model = AppModel.shared else { return task.setTaskCompleted(success: false) }
                model.scheduleBackgroundRefresh()
                let work = Task {
                    let ok = await model.backgroundSync("background refresh")
                    task.setTaskCompleted(success: ok && !Task.isCancelled)
                }
                task.expirationHandler = { work.cancel() }
            }
        }
    }

    func scheduleBackgroundRefresh() {
        guard !isDemo else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.backgroundRefreshID)
        request.earliestBeginDate = Date().addingTimeInterval(Self.backgroundSyncAfter)
        do { try BGTaskScheduler.shared.submit(request) }
        catch { link.note("background refresh scheduling unavailable") }
    }

    /// With Stay connected on, Bluetooth events wake the app: the held session opening (the band
    /// came back in range) and the band reporting a change (put on, woke up, on the charger).
    /// Each is a chance to sync before the user opens the app.
    func watchHeldSession() {
        link.$holdState.removeDuplicates().filter { $0 == .connected }
            .sink { [weak self] _ in Task { await self?.backgroundSync("held session opened") } }
            .store(in: &watchers)
        link.$deviceState.dropFirst().removeDuplicates()
            .sink { [weak self] _ in Task { await self?.backgroundSync("band state changed") } }
            .store(in: &watchers)
    }

    /// Syncs the selected band if its last complete sync is old. Returns when the session ended.
    @discardableResult
    func backgroundSync(_ reason: String, now: Date = Date()) async -> Bool {
        guard !Task.isCancelled, !checkingApps, !isDemo, UserDefaults.standard.bool(forKey: "onboarded"),
              let band = selectedBand(), !link.phase.isBusy else { return false }
        guard Self.backgroundSyncDue(lastSync: band.lastSyncAt, lastAttempt: lastBackgroundSync, now: now) else { return true }
        guard start(band, .sync) else { return false }
        lastBackgroundSync = now
        link.note("background sync: \(reason)")
        let token = link.sessionToken
        await finishInBackground(token)
        return link.lastCompletedToken == token && link.lastOutcome == .complete
    }

    /// The morning summary: once a day, the first time a sync that ran in the background brings
    /// today's scores, a notification says how the day starts. Nothing while the app is in front
    /// (the scores are on screen) and nothing unless notifications are allowed (Stay connected
    /// asks for them).
    func notifyMorningSummary(_ bandID: UUID) async {
        guard !isDemo, UIApplication.shared.applicationState != .active else { return }
        let today = DayKey.current(Date()).index
        guard UserDefaults.standard.integer(forKey: "morningSummaryDay") != today else { return }
        let scores = try? context.fetch(FetchDescriptor<DailyScore>(predicate: #Predicate { $0.bandID == bandID && $0.dayIndex == today }))
        guard let score = scores?.first, score.recoveryScore != nil || score.sleepScore != nil else { return }
        guard summaryDelivery.begin(day: today, lastAccepted: UserDefaults.standard.object(forKey: "morningSummaryDay") as? Int) else { return }
        var accepted = false
        defer {
            if let day = summaryDelivery.finish(accepted: accepted) {
                UserDefaults.standard.set(day, forKey: "morningSummaryDay")
            }
        }
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard [.authorized, .provisional, .ephemeral].contains(status),
              UIApplication.shared.applicationState != .active, DayKey.current().index == today else { return }
        let content = UNMutableNotificationContent()
        content.title = score.recoveryScore.map { DayVerdict(recovery: Double($0)).word }
            ?? score.sleepScore.map { ScoreBand.sleep(Double($0)).word } ?? ""
        content.body = [score.recoveryScore.map { "\(ScoreKind.recovery.name) \($0)" }, score.sleepScore.map { "\(ScoreKind.sleep.name) \($0)" }]
            .compactMap { $0 }.joined(separator: " · ")
        do {
            try await center.add(UNNotificationRequest(identifier: "morning-summary", content: content, trigger: nil))
            accepted = true
        } catch {
            link.note("morning summary unavailable, retry on next sync")
        }
    }


    /// Only a night the band recorded itself: an imported one is never written to it.
    func writeBackSleep(_ bandID: UUID) {
        guard !isDemo, UserDefaults.standard.bool(forKey: Self.sleepToBandKey), let band = band(bandID) else { return }
        let today = DayKey.current(Date()).index
        let nights = (try? context.fetch(FetchDescriptor<SleepRecord>(
            predicate: #Predicate { $0.bandID == bandID && $0.dayIndex == today && !$0.isNap && $0.kind != "imported" }))) ?? []
        guard let night = nights.max(by: { $0.wakeTime.timeIntervalSince($0.bedTime) < $1.wakeTime.timeIntervalSince($1.bedTime) }),
              UserDefaults.standard.double(forKey: "sleepToBandWake.\(bandID.uuidString)") != night.wakeTime.timeIntervalSince1970 else { return }
        let scores = try? context.fetch(FetchDescriptor<DailyScore>(predicate: #Predicate { $0.bandID == bandID && $0.dayIndex == today }))
        let metrics = scores?.first?.result?.sleep.metrics
        guard let asleep = metrics.map({ Int($0.totalSleepMinutes.rounded()) }) ?? night.totalSleepMinutes, asleep > 0 else { return }
        let section = SleepResultSection(bedTime: night.bedTime, wakeTime: night.wakeTime, tzQuarterHours: night.tzOffsetMinutes / 15,
                                         minutesAsleep: asleep, averageHeartRate: metrics?.hrAverage.map { Int($0.rounded()) },
                                         averageSpO2: metrics?.spo2Average.map { Int($0.rounded()) }, extra: nil)
        // After the session that just ended has let go of the band.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, !self.link.phase.isBusy else { return }
            self.link.note("sleep summary → band: \(asleep) min asleep")
            self.sleepWriteBack = (bandID, night.wakeTime.timeIntervalSince1970)
            if !self.start(band, .send([MiAuth.sleepResultCommand([section])])) { self.sleepWriteBack = nil }
        }
    }

    static func backgroundSyncDue(lastSync: Date?, lastAttempt: Date, now: Date) -> Bool {
        if let lastSync, now.timeIntervalSince(lastSync) < backgroundSyncAfter { return false }
        return now.timeIntervalSince(lastAttempt) >= backgroundSyncRetry
    }

    func ownsSession(_ token: Int) -> Bool {
        SessionPolicy.owns(token, current: link.sessionToken, busy: link.phase.isBusy)
    }

    func waitForSession(_ token: Int) async {
        guard ownsSession(token), !Task.isCancelled else { return }
        for await phase in link.$phase.values {
            if !phase.isBusy || link.sessionToken != token || Task.isCancelled { return }
        }
    }

    /// A scene transition may join work already protected by the refresh handler.
    /// Only the original owner may expire it. Leave time for ingest and the notification.
    func finishInBackground(_ token: Int) async {
        guard ownsSession(token) else { return }
        if protectedRun == token {
            await waitForSession(token)
            return
        }
        endSyncBackgroundTask()
        protectedRun = token
        syncBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Sync") { [weak self] in
            guard let self, self.protectedRun == token else { return }
            if self.ownsSession(token) { self.stop() }
            self.endSyncBackgroundTask()
        }
        await waitForSession(token)
        if Task.isCancelled, ownsSession(token) { stop() }
        if !Task.isCancelled { try? await Task.sleep(for: .seconds(3)) }
        if protectedRun == token { endSyncBackgroundTask() }
    }

    func endSyncBackgroundTask() {
        protectedRun = nil
        guard syncBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(syncBackgroundTask)
        syncBackgroundTask = .invalid
    }
}
