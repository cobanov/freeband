import SwiftData
import SwiftUI
import UserNotifications

/// How Freeband and the band deal with each other: the held connection, what happens to
/// records once Freeband has them, and what the phone tells the band. Each switch is off until
/// the user turns it on.
struct BandOptionsView: View {
    let bandID: UUID

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var link: BandLink
    @Query private var matches: [Band]
    @Environment(\.scenePhase) private var scenePhase
    @State private var state = NotificationReadiness()
    @StateObject private var consent = SharingRequest()
    @AppStorage(AppModel.stayConnectedKey) private var stayConnected = false
    @AppStorage(AppModel.clearBandKey) private var clearBand = false
    @AppStorage(AppModel.shareLocationKey) private var shareLocation = false
    @AppStorage(AppModel.sleepToBandKey) private var sleepToBand = false

    init(bandID: UUID) {
        self.bandID = bandID
        _matches = Query(filter: #Predicate<Band> { $0.id == bandID })
    }

    private var name: String { matches.first?.shortName ?? String(localized: "the band") }

    /// What Stay connected does, and while it's on, whether the session is open right now.
    private var stayConnectedSubtitle: String {
        guard stayConnected else {
            return String(localized: "Lets \(name) find this phone and sync on its own. Mi Fitness can't connect while it's on.")
        }
        switch link.holdState {
        case .connected where link.bandID == bandID: return String(localized: "Connected. \(name) can find this phone.")
        default: return String(localized: "Waiting for \(name)…")
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FBSpace.l) {
                group(String(localized: "Connection")) {
                    ListRow(title: String(localized: "Stay connected"), subtitle: stayConnectedSubtitle, systemImage: "link",
                            accessory: .toggle(Binding(get: { stayConnected }, set: { model.setStayConnected($0) })),
                            showsDivider: false)
                }
                if !model.isDemo || DebugScreen.current == .connection {
                    notificationStatus
                }
                group(String(localized: "Records")) {
                    ListRow(title: String(localized: "Clear the band after sync"),
                            subtitle: String(localized: "The band deletes records Freeband has stored. Mi Fitness won't get them."),
                            systemImage: "tray.and.arrow.down", accessory: .toggle($clearBand))
                    ListRow(title: String(localized: "Show sleep on the band"),
                            subtitle: String(localized: "Experimental. After a night is synced, Freeband sends its summary to the band, as Mi Fitness does to fill the band's own sleep screen. Not tried on a band yet."),
                            systemImage: "moon", accessory: .toggle($sleepToBand), showsDivider: false)
                }
                group(String(localized: "Phone")) {
                    ListRow(title: String(localized: "Share location with the band"),
                            subtitle: String(localized: "The band asks where this phone is at every sync. Freeband answers only while this is on."),
                            systemImage: "location",
                            accessory: .toggle(Binding(get: { shareLocation }, set: { model.setShareLocation($0) })),
                            showsDivider: false)
                }
            }
            .padding(.horizontal, FBSpace.gutter)
            .padding(.bottom, FBSpace.xl)
        }
        .task(id: scenePhase) {
            if scenePhase == .background { consent.finish() }
            await refresh()
        }
        .onDisappear { consent.finish() }
        .onChange(of: consent.state) { _, value in
            if value == .authorized { state.sharing = .authorized }
        }
        .onChange(of: link.holdState) { Task { await refresh() } }
        .onChange(of: link.bluetooth) { Task { await refresh() } }
        .onChange(of: link.phase) { _, phase in
            if !phase.isBusy { Task { await refresh() } }
        }
        .fbScreen()
        .navigationTitle(String(localized: "Connection and data"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func refresh() async {
        guard scenePhase == .active else { return }
        if model.isDemo || DebugScreen.current == .connection {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-freeband-demo") {
                let share: SharingState = ProcessInfo.processInfo.arguments.contains("-simulate-unconfirmed") ? .unconfirmed : .authorized
                state = NotificationReadiness(sharing: share, alerts: .authorized, refresh: true)
                return
            }
            #endif
            if model.isDemo { return }
        }
        state = await model.readiness(bandID)
        if consent.state == .authorized, state.sharing == .unconfirmed {
            state.sharing = .authorized
        }
    }

    private var accessoryForSharing: UUID? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-freeband-demo"), args.contains("-simulate-unconfirmed") { return bandID }
        #endif
        return link.verifiedAccessory(bandID)
    }

    private var notificationStatus: some View {
        VStack(alignment: .leading, spacing: FBSpace.xs) {
            group(String(localized: "Notification permissions")) {
                ListRow(title: String(localized: "iPhone notifications"),
                        subtitle: state.sharing.detail, systemImage: state.sharing == .authorized ? "checkmark.circle" : "iphone", accessory: .none)
                if state.sharing == .unconfirmed && !model.isDemo {
                    if let accessory = accessoryForSharing {
                        Button {
                            guard let selected = link.verifiedAccessory(bandID),
                                  SharingConsent(selected: selected).mayRequest(connected: accessory, sharing: state.sharing,
                                      foreground: scenePhase == .active, busy: link.phase.isBusy) else { return }
                            consent.ask(selected)
                        } label: {
                            ListRow(title: consent.state == .checking ? String(localized: "Checking…") : String(localized: "Request sharing"),
                                    subtitle: consent.state == .checkSettings
                                        ? String(localized: "If no prompt appears, use the Bluetooth setting above.")
                                        : String(localized: "Allow the band to display notifications from other apps."),
                                    systemImage: "bell.badge")
                        }
                        .buttonStyle(.fbRow)
                        .disabled(consent.state == .checking || link.phase.isBusy)
                    } else {
                        ListRow(title: String(localized: "Sync once to verify this band."), systemImage: "arrow.triangle.2.circlepath", accessory: .none)
                    }
                }
                Button {
                    if state.alerts == .notDetermined {
                        Task {
                            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                            await refresh()
                        }
                    } else {
                        BandPresentation.openSystemSettings()
                    }
                } label: {
                    ListRow(title: String(localized: "Freeband alerts"), subtitle: state.alertDetail, systemImage: "bell")
                }
                .buttonStyle(.fbRow)
                ListRow(title: String(localized: "Background refresh"),
                        subtitle: state.refreshDetail, systemImage: "arrow.clockwise", accessory: .none, showsDivider: false)
            }
            Footnote(String(localized: "If some messages are missing, check Focus, the source app’s Notification Center setting and Do Not Disturb on the band."))
        }
    }

    private func group(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: FBSpace.xs) {
            SectionHeader(title: title)
            ListCard { rows() }
        }
    }
}
