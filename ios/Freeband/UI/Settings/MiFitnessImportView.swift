import SwiftData
import SwiftUI

/// Settings › Import Mi Fitness history: choose Mi Fitness's folder on this iPhone (a zip of it
/// where iOS doesn't hand over folders), or pick the copy Xiaomi sent and type its password, and
/// see what came in (docs/MIFITNESS-EXPORT.md).
struct MiFitnessImportView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        MiFitnessImportContent(job: model.historyImport)
    }
}

private struct MiFitnessImportContent: View {
    @ObservedObject var job: FileJob<ImportOutcome>

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var router: AppRouter
    @Environment(\.modelContext) private var context
    @Query(sort: \Band.addedAt) private var bands: [Band]
    @AppStorage("selectedBand") private var selectedBand = ""
    @State private var files: [URL] = []
    @State private var isLocked = false
    @State private var password = ""
    @State private var picking = false
    @State private var pickingFolder = false
    @State private var target: UUID?
    @State private var stored: Stored?

    /// The imported days a band has now.
    private struct Stored: Equatable {
        var first: DayKey
        var last: DayKey
        var days: Int
    }

    private var band: Band? {
        bands.first { $0.id == target } ?? bands.first { $0.id.uuidString == selectedBand } ?? bands.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FBSpace.l) {
                if let band {
                    switch job.state {
                    case .running(let share): running(share)
                    case .done(let outcome): result(outcome)
                    case .idle: form(problem: nil)
                    case .failed(let text): form(problem: text)
                    }
                    if !job.isRunning, let stored { inFreeband(stored, band) }
                } else {
                    EmptyState(systemImage: "rectangle.portrait", title: String(localized: "No band yet"),
                               message: String(localized: "Add your band first. The history is stored with it."))
                }
            }
            .padding(.horizontal, FBSpace.gutter)
            .padding(.bottom, FBSpace.xl)
        }
        .scrollDismissesKeyboard(.interactively)
        .fbScreen()
        .navigationTitle(String(localized: "Mi Fitness history"))
        .navigationBarTitleDisplayMode(.inline)
        .modifier(Pinned(title: action?.title, isEnabled: action?.enabled ?? false) { action?.run() })
        .sheet(isPresented: $picking) {
            FilePicker(allowsMultiple: true) { urls in
                picking = false
                take(urls)
            }
            .ignoresSafeArea()
        }
        // On its own view: two sheets on one don't both open.
        .background {
            Color.clear.sheet(isPresented: $pickingFolder) {
                FilePicker(types: [.folder], asCopy: false) { urls in
                    pickingFolder = false
                    if let folder = urls.first, let band { model.startFolderImport(folder, for: band.id) }
                }
                .ignoresSafeArea()
            }
        }
        .onAppear {
            takeOpened()
            refresh()
        }
        .onChange(of: router.openedFiles) { takeOpened() }
        .onChange(of: job.isRunning) { _, running in if !running { finished() } }
        .onChange(of: band?.id) { refresh() }
    }

    // MARK: the one action at the bottom

    private var action: (title: String, enabled: Bool, run: () -> Void)? {
        guard let band, !job.isRunning else { return nil }
        if case .done = job.state { return nil }
        if files.isEmpty { return (String(localized: "Choose file"), true, { picking = true }) }
        return (String(localized: "Import"), !model.isDemo && !(isLocked && password.isEmpty), {
            model.startHistoryImport(files, password: isLocked ? password : nil, for: band.id)
        })
    }

    // MARK: before

    @ViewBuilder private func form(problem: String?) -> some View {
        if files.isEmpty {
            if let problem { ProblemLabel(text: problem) }
            if SignedCopy.opensFolders { folder } else { zippedFolder }
            VStack(alignment: .leading, spacing: FBSpace.s) {
                SectionHeader(title: String(localized: "Copy from Xiaomi"))
                Text("Choose the zip Xiaomi sent you when you asked for a copy of your Mi Fitness data. It is read on this iPhone and never uploaded.")
                    .textStyle(.body)
                    .foregroundStyle(.textBody)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        Footnote(String(localized: "Nothing the band recorded itself is replaced. You can take the imported days out again."))
        if model.isDemo {
            Footnote(String(localized: "Turn off demo data to import."))
        }
        if !files.isEmpty {
            VStack(alignment: .leading, spacing: FBSpace.xs) {
                ListCard {
                    Button { picking = true } label: {
                        ListRow(title: files.count == 1 ? files[0].lastPathComponent : String(localized: "\(files.count) files"),
                                value: String(localized: "Change"), systemImage: "doc.zipper", accessory: .none, showsDivider: false)
                    }
                    .buttonStyle(.fbRow)
                }
                if isLocked {
                    SecureField(String(localized: "Password from Xiaomi"), text: $password)
                        .textStyle(.body)
                        .foregroundStyle(.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        // Not a sign-in: keeps iOS from offering to save it.
                        .textContentType(.oneTimeCode)
                        .submitLabel(.done)
                        .padding(FBSpace.s)
                        .frame(minHeight: FBSize.row)
                        .fbCardBackground()
                }
            }
        }
        if !files.isEmpty, let problem { ProblemLabel(text: problem) }
        if bands.count > 1, let band {
            VStack(alignment: .leading, spacing: FBSpace.xs) {
                SectionHeader(title: String(localized: "Add the history to"))
                ListCard {
                    ForEach(Array(bands.enumerated()), id: \.element.id) { i, one in
                        Button { target = one.id } label: {
                            ListRow(title: one.displayName, value: one.id == band.id ? String(localized: "Chosen") : nil,
                                    systemImage: one.id == band.id ? "checkmark.circle.fill" : "circle",
                                    accessory: .none, showsDivider: i < bands.count - 1)
                        }
                        .buttonStyle(.fbRow)
                        .accessibilityAddTraits(one.id == band.id ? .isSelected : [])
                    }
                }
            }
        }
    }

    /// Mi Fitness's folder: chosen once, then read again by itself.
    private var folder: some View {
        VStack(alignment: .leading, spacing: FBSpace.xs) {
            SectionHeader(title: String(localized: "Mi Fitness on this iPhone"))
            ListCard {
                if let chosen = model.miFitnessFolder, !chosen.isLost {
                    Button { model.startFolderUpdate() } label: {
                        ListRow(title: String(localized: "Look for new days"),
                                subtitle: String(localized: "Last read \(chosen.readAt.formatted(date: .abbreviated, time: .shortened))"),
                                systemImage: "arrow.clockwise", accessory: .none)
                    }
                    .buttonStyle(.fbRow)
                    Button { model.forgetFolder() } label: {
                        ListRow(title: String(localized: "Stop reading this folder"), systemImage: "folder.badge.minus", accessory: .none, showsDivider: false)
                    }
                    .buttonStyle(.fbRow)
                } else {
                    Button { pickingFolder = true } label: {
                        ListRow(title: String(localized: "Choose the Mi Fitness folder"), systemImage: "folder", showsDivider: false)
                    }
                    .buttonStyle(.fbRow)
                }
            }
            .disabled(model.isDemo)
            if let chosen = model.miFitnessFolder, !chosen.isLost {
                Footnote(String(localized: "Freeband also looks for new days by itself when you open it. Stopping keeps the days it has."))
            } else {
                if model.miFitnessFolder != nil { ProblemLabel(text: MiFitnessFolder.Failure.lost.text) }
                Footnote(String(localized: "Go to Browse › On My iPhone › Mi Fitness and tap Open. The folder has what Mi Fitness keeps on this iPhone, often about a year. For older days, use the copy from Xiaomi. You can use both."))
            }
        }
    }

    /// Instead of the folder where the file browser's Open button would do nothing.
    private var zippedFolder: some View {
        VStack(alignment: .leading, spacing: FBSpace.xs) {
            SectionHeader(title: String(localized: "Mi Fitness on this iPhone"))
            ListCard {
                Button { picking = true } label: {
                    ListRow(title: String(localized: "Choose DataBase.zip"), systemImage: "doc.zipper", showsDivider: false)
                }
                .buttonStyle(.fbRow)
            }
            .disabled(model.isDemo)
            Footnote(String(localized: "Make it first: in the Files app, open On My iPhone › Mi Fitness, hold the DataBase folder and tap Compress. It has what Mi Fitness keeps on this iPhone, often about a year. For older days, use the copy from Xiaomi. You can use both."))
            Footnote(String(localized: "This copy of Freeband was signed with another app's ID, so iOS doesn't let it open the folder itself."))
        }
    }

    // MARK: during

    private func running(_ share: Double) -> some View {
        VStack(alignment: .leading, spacing: FBSpace.s) {
            Text("Importing…").textStyle(.headline).foregroundStyle(.textPrimary)
            ProgressView(value: min(max(share, 0), 1))
                .progressViewStyle(.linear)
                .tint(.textPrimary)
                .accessibilityLabel(Text("Import progress"))
            Footnote(String(localized: "Keep Freeband open until this is done."))
        }
    }

    // MARK: after

    @ViewBuilder private func result(_ outcome: ImportOutcome) -> some View {
        VStack(alignment: .leading, spacing: FBSpace.xs) {
            Text(outcome.changedDays > 0 ? String(localized: "Imported")
                : outcome.isFromPhone ? String(localized: "Nothing new in Mi Fitness") : String(localized: "Nothing new in this copy"))
                .textStyle(.headline)
                .foregroundStyle(.textPrimary)
                .accessibilityAddTraits(.isHeader)
            ListCard {
                fact(String(localized: "Days"), outcome.days)
                fact(String(localized: "New or changed days"), outcome.changedDays)
                fact(String(localized: "Sleeps"), outcome.sleeps)
                fact(String(localized: "Workouts"), outcome.workouts, last: true)
            }
            if outcome.reportedStepDays > 0 {
                Footnote(String(localized: "The minutes add up to Xiaomi's own daily steps on \(outcome.matchingStepDays) of \(outcome.reportedStepDays) days. Every day shows Xiaomi's total."))
            }
            Footnote(String(localized: "Imported days are marked on Today and Sleep. Mi Fitness's data has no HRV, and blood oxygen and stress only for days they were measured."))
            if outcome.isFromPhone {
                Footnote(model.miFitnessFolder != nil
                    ? String(localized: "From now on Freeband looks for new days in Mi Fitness by itself when you open it.")
                    : String(localized: "This zip was read once. For newer days, delete it, make a new one and import that."))
            }
        }
        Button(outcome.isFromPhone ? String(localized: "Back to the import") : String(localized: "Import another file")) { job.state = .idle }
            .buttonStyle(.fbTertiary)
    }

    private func fact(_ title: String, _ value: Int, last: Bool = false) -> some View {
        ListRow(title: title, value: FBFormat.number(value), accessory: .none, showsDivider: !last)
    }

    private func inFreeband(_ stored: Stored, _ band: Band) -> some View {
        VStack(alignment: .leading, spacing: FBSpace.xs) {
            SectionHeader(title: String(localized: "In Freeband now"))
            ListCard {
                ListRow(title: "\(date(stored.first)) – \(date(stored.last))",
                        subtitle: String(localized: "\(stored.days) imported days"), accessory: .none, showsDivider: false)
            }
            FBDestructiveButton(title: String(localized: "Remove imported history"),
                                message: model.miFitnessFolder?.bandID == band.id
                                    ? String(localized: "The imported days are deleted from this phone, and Freeband stops reading the Mi Fitness folder. What the band recorded itself stays.")
                                    : String(localized: "The imported days are deleted from this phone. What the band recorded itself stays.")) {
                model.removeImportedHistory(band.id)
                job.state = .idle
                refresh()
            }
            .disabled(model.ingestBusy)
        }
    }

    private func date(_ day: DayKey) -> String { day.noon.formatted(date: .abbreviated, time: .omitted) }

    // MARK: files

    /// A file shared to Freeband from another app.
    private func takeOpened() {
        guard !router.openedFiles.isEmpty, !job.isRunning else { return }
        take(router.openedFiles)
        router.openedFiles = []
    }

    private func take(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        PickedFiles.discard(files.filter { !urls.contains($0) })
        files = urls
        password = ""
        isLocked = MiFitnessCopy.needsPassword(urls)
        job.state = .idle
    }

    private func finished() {
        if case .done = job.state {
            PickedFiles.discard(files)
            files = []
            password = ""
        }
        refresh()
    }

    private func refresh() {
        guard let id = band?.id else { return stored = nil }
        let mine = #Predicate<ImportedDay> { $0.bandID == id }
        func edge(_ order: SortOrder) -> DayKey? {
            var one = FetchDescriptor<ImportedDay>(predicate: mine, sortBy: [SortDescriptor(\.dayIndex, order: order)])
            one.fetchLimit = 1
            return (try? context.fetch(one))?.first.map { DayKey(index: $0.dayIndex) }
        }
        guard let first = edge(.forward), let last = edge(.reverse) else { return stored = nil }
        stored = Stored(first: first, last: last, days: (try? context.fetchCount(FetchDescriptor<ImportedDay>(predicate: mine))) ?? 0)
    }
}

/// The pinned button, on the screens where there is something to press.
struct Pinned: ViewModifier {
    let title: String?
    let isEnabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if let title {
            content.fbPinnedPrimary(title, isEnabled: isEnabled, background: .canvas, action: action)
        } else {
            content
        }
    }
}

extension MiFitnessFolder.Failure {
    var text: String {
        switch self {
        case .notTheFolder: String(localized: "There is no Mi Fitness data in this folder. Choose the folder named Mi Fitness under On My iPhone.")
        case .noData: String(localized: "Mi Fitness has no health data on this iPhone yet. Open Mi Fitness, wait until it shows your days, then try again.")
        case .unreadable: String(localized: "Couldn't read Mi Fitness's data. Close Mi Fitness and try again.")
        case .lost: String(localized: "iOS no longer lets Freeband open the Mi Fitness folder. Choose it again.")
        }
    }
}

extension MiFitnessCopy.Failure {
    var text: String {
        switch self {
        case .notACopy: String(localized: "This isn't Mi Fitness data. Choose the zip Xiaomi sent you, the CSV files from it, or a zip of Mi Fitness's DataBase folder.")
        case .noData: String(localized: "There is no health data in this copy. Xiaomi makes one copy per region: choose the one for your account's region.")
        case .emptyDatabase: MiFitnessFolder.Failure.noData.text
        case .needsPassword: String(localized: "This file is locked. Enter the password Xiaomi gave you with it.")
        case .wrongPassword: String(localized: "That password doesn't open this file.")
        case .damaged: String(localized: "This file is damaged or not complete. Download it again, or make a new zip.")
        case .unsupported: String(localized: "Freeband can't open this kind of zip. Unzip it on a computer and choose the CSV files.")
        }
    }
}
