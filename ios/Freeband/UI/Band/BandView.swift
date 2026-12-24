import SwiftData
import SwiftUI

/// The band as Tesla shows the car: the render with its live screen, one status line, context
/// while it is true, quick actions and the band's rows. Freeband settings live here too.
struct BandView: View {
    @EnvironmentObject private var router: AppRouter
    @Query(sort: \Band.addedAt) private var bands: [Band]
    @AppStorage("selectedBand") private var selectedBand = ""

    private var band: Band? { bands.first { $0.id.uuidString == selectedBand } ?? bands.first }

    var body: some View {
        NavigationStack(path: $router.bandPath) {
            Group {
                if let band {
                    BandPage(band: band, bands: bands, selectedBand: $selectedBand)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: FBSpace.l) {
                            EmptyState(systemImage: "rectangle.portrait", title: String(localized: "No band yet"),
                                       message: String(localized: "Add your band with the key Mi Fitness keeps on this phone."),
                                       actionTitle: String(localized: "Add band")) { router.addingBand = true }
                            settingsCard
                        }
                        .padding(.horizontal, FBSpace.gutter)
                    }
                    .fbScreen()
                    .navigationTitle(String(localized: "Band"))
                }
            }
            .routeDestinations()
        }
    }

    private var settingsCard: some View {
        ListCard {
            NavigationLink(value: Route.settings) {
                ListRow(title: String(localized: "Freeband settings"), systemImage: "gearshape", showsDivider: false)
            }
            .buttonStyle(.fbRow)
        }
    }
}

private struct BandPage: View {
    let band: Band
    let bands: [Band]
    @Binding var selectedBand: String

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var link: BandLink
    @EnvironmentObject private var router: AppRouter
    @State private var notifying = false
    @State private var showingTap = false
    @State private var showingScores = false
    @State private var showingLiveFace = false
    @State private var presentedLiveTest = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(AppModel.stayConnectedKey) private var stayConnected = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FBSpace.l) {
                if bands.count > 1 {
                    switcher
                }
                Card(padding: FBSpace.m) {
                    HStack(alignment: .center, spacing: FBSpace.m) {
                        TimelineView(.everyMinute) { timeline in
                            BandRender(model: BandPresentation.model(band), state: liveState(timeline.date),
                                       height: dynamicTypeSize.isAccessibilitySize ? 120 : 168)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(Text(band.shortName))
                                .accessibilityValue(Text(renderDescription))
                        }
                        VStack(alignment: .leading, spacing: FBSpace.xs) {
                            Text(band.shortName)
                                .textStyle(.headline)
                                .foregroundStyle(.textPrimary)
                                .accessibilityAddTraits(.isHeader)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(BandPresentation.battery(link, band).map { FBFormat.percent(Double($0) / 100) } ?? "–")
                                    .textStyle(.figureL)
                                    .foregroundStyle(.textPrimary)
                                BatteryLabel(bandID: band.id, charging: BandPresentation.isCharging(link, band))
                            }
                            .accessibilityElement(children: .combine)
                            StatusLine(name: band.macSuffix.map { String(localized: "ID \($0)") } ?? band.shortName,
                                       battery: nil, state: BandPresentation.statusState(link, band), lastSync: band.lastSyncAt)
                            if BandPresentation.isSyncing(link, band), let progress = link.fileProgress, progress.total > 0 {
                                ProgressView(value: Double(progress.done), total: Double(progress.total))
                                    .tint(.textPrimary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                BandContextCard(band: band)

                QuickActionRow {
                    QuickActionButton(title: String(localized: "Sync"), systemImage: "arrow.triangle.2.circlepath",
                                      isBusy: BandPresentation.isSyncing(link, band)) { model.start(band, .sync) }
                        .disabled(link.phase.isBusy)
                    if band.supportsFind {
                        QuickActionButton(title: String(localized: "Find"), systemImage: "dot.radiowaves.left.and.right",
                                          isOn: router.isFinding) {
                            if router.isFinding { router.stopFinding(band, model: model) } else { router.find(band, model: model) }
                        }
                    }
                    QuickActionButton(title: String(localized: "Notify"), systemImage: "text.bubble") { notifying = true }
                    QuickActionButton(title: String(localized: "Live HR"), systemImage: "heart",
                                      isOn: BandPresentation.isLive(link, band)) { router.startLive(band, model: model) }
                }

                ListCard {
                    NavigationLink(value: Route.monitoring(band.id)) {
                        ListRow(title: String(localized: "Health monitoring"), systemImage: "heart.text.square")
                    }
                    .buttonStyle(.fbRow)
                    NavigationLink(value: Route.bandOptions(band.id)) {
                        ListRow(title: String(localized: "Connection and data"),
                                subtitle: String(localized: "Notification permissions"),
                                value: stayConnected ? String(localized: "Stays connected") : nil, systemImage: "link")
                    }
                    .buttonStyle(.fbRow)
                    if band.hardwareModel == TapTransfer.model || band.model == "band10pro" {
                        Button { showingScores = true } label: {
                            ListRow(title: "Freeband Scores", subtitle: String(localized: "Today's scores"),
                                    systemImage: "circle.dotted.circle")
                        }
                        .buttonStyle(.fbRow)
                        Button { showingLiveFace = true } label: {
                            ListRow(title: "Freeband Live", value: String(localized: "Live test"),
                                    systemImage: "wave.3.right")
                        }
                        .buttonStyle(.fbRow)
                        Button { showingTap = true } label: {
                            ListRow(title: "Freeband Tap", value: String(localized: "Watch face"),
                                    systemImage: "hand.tap")
                        }
                        .buttonStyle(.fbRow)
                    }
                    NavigationLink(value: Route.aboutBand(band.id)) {
                        ListRow(title: String(localized: "About this band"), value: band.firmware,
                                systemImage: "info.circle", showsDivider: false)
                    }
                    .buttonStyle(.fbRow)
                }

                ListCard {
                    NavigationLink(value: Route.settings) {
                        ListRow(title: String(localized: "Freeband settings"), systemImage: "gearshape", showsDivider: false)
                    }
                    .buttonStyle(.fbRow)
                }
            }
            .padding(.horizontal, FBSpace.gutter)
            .padding(.bottom, FBSpace.xl)
            .fbStateAnimation(router.isFinding)
        }
        .fbScreen()
        .refreshable { await model.syncAndWait(band) }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            if !presentedLiveTest && ProcessInfo.processInfo.arguments.contains("-show-freeband-scores"),
               band.hardwareModel == TapTransfer.model || band.model == "band10pro" {
                presentedLiveTest = true
                showingScores = true
            }
            if !presentedLiveTest && ProcessInfo.processInfo.arguments.contains("-show-freeband-live"),
               band.hardwareModel == TapTransfer.model || band.model == "band10pro" {
                presentedLiveTest = true
                showingLiveFace = true
            }
        }
        .sheet(isPresented: $showingScores) { ScoreFaceSheet(band: band) }
        .sheet(isPresented: $showingLiveFace) { TapSheet(band: band, face: .live) }
        .sheet(isPresented: $showingTap) { TapSheet(band: band) }
        .sheet(isPresented: $notifying) { NotifySheet(band: band) }
    }

    /// "Band 10 Pro ⌄" in the top corner when there is more than one band.
    private var switcher: some View {
        HStack {
            Spacer()
            Menu {
                Picker(String(localized: "Band"), selection: $selectedBand) {
                    ForEach(bands) { b in Text(b.displayName).tag(b.id.uuidString) }
                }
            } label: {
                HStack(spacing: FBSpace.xxs) {
                    Text(band.displayName)
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .medium))
                }
                .textStyle(.subhead)
                .foregroundStyle(.textPrimary)
                .frame(minHeight: FBSize.minTarget)
            }
            .accessibilityLabel(Text("Switch band"))
        }
    }

    private func liveState(_ now: Date) -> BandRender.LiveState {
        let live = BandPresentation.isLive(link, band)
        let worn = BandPresentation.isMine(link, band) ? (link.deviceState?.worn ?? true) : true
        return BandRender.LiveState(time: now, battery: BandPresentation.battery(link, band),
                                    charging: BandPresentation.isCharging(link, band),
                                    heartRate: live ? link.stats?.validPulse : nil,
                                    worn: worn)
    }

    private var renderDescription: String {
        var parts: [String] = []
        if let battery = BandPresentation.battery(link, band) { parts.append(String(localized: "Battery \(FBFormat.percent(Double(battery) / 100))")) }
        if BandPresentation.isCharging(link, band) { parts.append(String(localized: "Charging")) }
        return parts.joined(separator: ", ")
    }
}

/// Shows a notification on the band (ported from the Tools sheet).
struct NotifySheet: View {
    let band: Band

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var link: BandLink
    @Environment(\.dismiss) private var dismiss
    @State private var title = "Freeband"
    @State private var message = String(localized: "Hello wrist, it's your phone.")
    @State private var attempted = false
    @State private var sent = false
    @State private var sendToken: Int?

    private var busy: Bool { link.phase.isBusy }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(title: String(localized: "Send a notification"))
            ScrollView {
                VStack(alignment: .leading, spacing: FBSpace.m) {
                    VStack(spacing: 0) {
                        TextField(String(localized: "Title"), text: $title)
                            .padding(FBSpace.s)
                        Rectangle().fill(.hairline).frame(height: FBStroke.hairline).padding(.leading, FBSpace.s)
                        TextField(String(localized: "Message"), text: $message, axis: .vertical)
                            .lineLimit(2...4)
                            .padding(FBSpace.s)
                    }
                    .textStyle(.body)
                    .foregroundStyle(.textPrimary)
                    .fbCardBackground()

                    if attempted && !sent {
                        Footnote(String(localized: "Could not start. Check the band connection and try again."))
                    } else if sent, link.bandID == band.id, link.phase.isBusy ? link.sessionToken == sendToken : link.lastCompletedToken == sendToken {
                        Text(status)
                            .textStyle(.subhead)
                            .foregroundStyle(isFailure ? Color.textPrimary : Color.textSecondary)
                    }
                    Footnote(String(localized: "This tests a Freeband message. Other apps use iPhone notification sharing."))
                }
                .padding(.horizontal, FBSpace.gutter)
                .padding(.top, FBSpace.xs)
            }
        }
        .fbPinnedPrimary(String(localized: "Send to band"),
                         isEnabled: !busy && !message.trimmingCharacters(in: .whitespaces).isEmpty) {
            attempted = true
            sent = model.notify(band, title: title, body: message)
            sendToken = link.sessionToken
        }
        .fbSheet(.action)
    }

    private var isFailure: Bool {
        if case .failed = link.phase { return true }
        return false
    }

    private var status: String {
        switch link.phase {
        case .done: String(localized: "The band confirmed receipt of the packet.")
        case .failed(let message): message
        default: link.phase.label
        }
    }
}

/// Model, identity, key, firmware, battery and last sync; read the key again, back it up or remove the band.
struct AboutBandView: View {
    let bandID: UUID

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Query private var matches: [Band]
    @State private var rereading = false
    @State private var backingUp = false

    init(bandID: UUID) {
        self.bandID = bandID
        _matches = Query(filter: #Predicate<Band> { $0.id == bandID })
    }

    var body: some View {
        ScrollView {
            if let band = matches.first {
                VStack(alignment: .leading, spacing: FBSpace.l) {
                    ListCard {
                        let rows = facts(band)
                        ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                            ListRow(title: row.0, value: row.1, accessory: .none, showsDivider: i < rows.count - 1)
                        }
                    }
                    ListCard {
                        let hasKey = Vault.bandKey(band.id) != nil
                        Button { rereading = true } label: {
                            ListRow(title: String(localized: "Read the key again"), systemImage: "key", showsDivider: hasKey)
                        }
                        .buttonStyle(.fbRow)
                        if hasKey {
                            Button { backingUp = true } label: {
                                ListRow(title: String(localized: "Back up the key"), systemImage: "lock", showsDivider: false)
                            }
                            .buttonStyle(.fbRow)
                        }
                    }
                    VStack(alignment: .leading, spacing: FBSpace.xs) {
                        FBDestructiveButton(title: String(localized: "Remove band"),
                                            message: String(localized: "This band's records, raw files, scores and key are deleted from this phone.")) {
                            model.remove(band)
                            dismiss()
                        }
                        Footnote(String(localized: "Removing only deletes the band from Freeband. Its pairing in Mi Fitness stays."))
                    }
                }
                .padding(.horizontal, FBSpace.gutter)
                .padding(.bottom, FBSpace.xl)
            }
        }
        .fbScreen()
        .navigationTitle(matches.first?.displayName ?? String(localized: "About this band"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $rereading) {
            KeyImportSheet(title: String(localized: "Read the key again")) { _ in rereading = false }
        }
        .sheet(isPresented: $backingUp) {
            if let band = matches.first { KeyBackupSheet(band: band) }
        }
    }

    private func facts(_ band: Band) -> [(String, String)] {
        [
            (String(localized: "Model"), band.shortName),
            band.macSuffix.map { (String(localized: "ID"), $0) },
            (String(localized: "Key"), Vault.bandKey(band.id).map { BandKey(hex: $0).masked } ?? String(localized: "None")),
            band.firmware.map { (String(localized: "Firmware"), $0) },
            band.hardwareModel.map { (String(localized: "Hardware"), $0) },
            band.lastBattery.map { (String(localized: "Battery"), FBFormat.percent(Double($0) / 100)) },
            (String(localized: "Last sync"), band.lastSyncAt.map { $0.formatted(date: .abbreviated, time: .shortened) }
                ?? String(localized: "Not synced yet")),
        ].compactMap { $0 }
    }
}

/// "Battery", and how long it will last at the rate it has been going down since the last charge.
private struct BatteryLabel: View {
    @Query private var readings: [Sample]
    private let charging: Bool

    init(bandID: UUID, charging: Bool) {
        self.charging = charging
        let start = Date().addingTimeInterval(-30 * 86400)
        _readings = Query(filter: #Predicate<Sample> { $0.bandID == bandID && $0.kind == "battery" && $0.ts >= start },
                          sort: \.ts)
    }

    private var left: String? {
        guard !charging, let days = BatteryEstimate.daysLeft(readings.map { ($0.ts, $0.level) }) else { return nil }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = days >= 1 ? [.day] : [.hour]
        return formatter.string(from: days * 86400)
    }

    var body: some View {
        Group {
            if let left {
                Text("Battery, about \(left) left", comment: "Under the battery percentage; the value is a duration such as '4 days'")
            } else {
                Text("Battery")
            }
        }
        .textStyle(.subhead)
        .foregroundStyle(.textSecondary)
    }
}
