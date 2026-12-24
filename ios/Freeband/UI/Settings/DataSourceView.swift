import SwiftData
import SwiftUI

/// Where data can come from. Only the words differ: any page reads any file.
enum DataSource: Hashable {
    case miFitness, freeband, xiaomi
}

/// Settings › Import and backup › Bring data in › one of the sources.
struct DataSourceView: View {
    let source: DataSource

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        DataSourcePage(source: source, job: model.dataImport,
                       finish: { router.bandPath = [.settings, .data] }, addKey: { router.addingBand = true })
    }
}

/// The same from the first screen, on a new iPhone: history first, the band's key next.
struct RestoreSheet: View {
    /// The band's key comes next.
    let next: () -> Void
    /// Look at the history now, without a key.
    let later: () -> Void

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            DataSourcePage(source: .freeband, job: model.dataImport, finish: { dismiss() }, addKey: next, addKeyLater: later)
        }
    }
}

/// Short steps, the file or folder, the progress and what came in (docs/MIFITNESS-EXPORT.md,
/// docs/BACKUP.md). It asks something in between only when it has to.
private struct DataSourcePage: View {
    let source: DataSource
    @ObservedObject var job: FileJob<DataImported>
    let finish: () -> Void
    let addKey: () -> Void
    /// Only before setup, where the key is asked for next.
    var addKeyLater: (() -> Void)?

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var router: AppRouter
    @Environment(\.modelContext) private var context
    @Query(sort: \Band.addedAt) private var bands: [Band]
    @AppStorage("selectedBand") private var selectedBand = ""
    @State private var files: [URL] = []
    /// A question about the files is on the screen.
    @State private var isAsking = false
    @State private var isBackup = false
    @State private var isLocked = false
    @State private var password = ""
    @State private var picking = false
    @State private var pickingFolder = false
    @State private var target: UUID?
    @State private var importedDays = 0

    private var isFirstRun: Bool { addKeyLater != nil }

    private var band: Band? {
        bands.first { $0.id == target } ?? bands.first { $0.id.uuidString == selectedBand } ?? bands.first
    }

    /// Mi Fitness's folder, while iOS still opens it.
    private var folder: ChosenFolder? { model.miFitnessFolder.flatMap { $0.isLost ? nil : $0 } }

    private var outcome: DataImported? { if case .done(let outcome) = job.state { outcome } else { nil } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FBSpace.s) {
                if case .running(let done) = job.state {
                    WorkingView(title: String(localized: "Importing…"), done: done)
                } else if let outcome {
                    result(outcome)
                } else if isAsking {
                    question
                } else if source != .freeband, band == nil {
                    PageTitle(title, detail: String(localized: "Add your band first. The history is stored with it."))
                } else if source == .miFitness, SignedCopy.opensFolders, let folder {
                    connected(folder)
                } else {
                    start
                }
            }
            .padding(.horizontal, FBSpace.gutter)
            .padding(.bottom, FBSpace.m)
        }
        .scrollDismissesKeyboard(.interactively)
        .dataPage()
        // The result has its own way on.
        .navigationBarBackButtonHidden(job.isRunning || outcome != nil)
        .modifier(Pinned(title: action?.title, isEnabled: action?.enabled ?? false) { action?.run() })
        .toolbar {
            if isFirstRun {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Close"), action: finish).disabled(job.isRunning)
                }
            }
        }
        .interactiveDismissDisabled(job.isRunning)
        .sheet(isPresented: $picking) {
            FilePicker(allowsMultiple: true) { urls in
                picking = false
                take(urls, asking: false)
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
        .onDisappear { if isFirstRun, !job.isRunning { job.state = .idle } }
        .onChange(of: router.openedFiles) { takeOpened() }
        .onChange(of: job.isRunning) { _, running in if !running { finished() } }
    }

    private var title: String {
        switch source {
        case .miFitness: String(localized: "Mi Fitness on this iPhone")
        case .freeband: String(localized: "Another Freeband")
        case .xiaomi: String(localized: "A copy from Xiaomi")
        }
    }

    // MARK: the one button at the bottom

    private var action: (title: String, enabled: Bool, run: () -> Void)? {
        if job.isRunning { return nil }
        if let outcome {
            if isFirstRun, case .backup(let restored) = outcome, !restored.bands.isEmpty {
                return (String(localized: "Add the band's key"), true, addKey)
            }
            return (String(localized: "Done"), true, leave)
        }
        if isAsking { return (String(localized: "Import"), !model.isDemo && !(isLocked && password.isEmpty), read) }
        if source != .freeband, band == nil { return (String(localized: "Add band"), !model.isDemo, addKey) }
        if source == .miFitness, SignedCopy.opensFolders {
            if folder == nil { return (String(localized: "Choose folder"), !model.isDemo, { pickingFolder = true }) }
            return (String(localized: "Look for new days"), !model.isDemo, { model.startFolderUpdate() })
        }
        return (String(localized: "Choose file"), !model.isDemo, { picking = true })
    }

    // MARK: before

    @ViewBuilder private var start: some View {
        switch source {
        case .miFitness where SignedCopy.opensFolders:
            PageTitle(title, detail: String(localized: "Choose its folder once. After that, new days come in by themselves."))
            problem
            StepsCard(steps: [String(localized: "Tap Choose folder."), String(localized: "Go to Browse › On My iPhone › Mi Fitness."), String(localized: "Tap Open.")])
        case .miFitness:
            PageTitle(title, detail: String(localized: "This copy of Freeband was signed with another app's ID, so iOS doesn't let it open the Mi Fitness folder. A zip of it works."))
            problem
            StepsCard(steps: [String(localized: "In the Files app, open On My iPhone › Mi Fitness."),
                              String(localized: "Hold the DataBase folder and tap Compress."),
                              String(localized: "Come back, tap Choose file and choose DataBase.zip.")])
        case .freeband:
            PageTitle(title, detail: String(localized: "Bring everything over from a backup."))
            problem
            StepsCard(steps: [String(localized: "On the other iPhone, open Freeband settings › Import and backup › Save my data, and make a full backup."),
                              String(localized: "Send it here with AirDrop, or save it in Files."),
                              String(localized: "Tap Choose file.")])
        case .xiaomi:
            PageTitle(title, detail: String(localized: "Your whole history, as far back as your account goes."))
            problem
            StepsCard(steps: [String(localized: "Ask Xiaomi for a copy of your Mi Fitness data."),
                              String(localized: "Save the zip in Files and keep its password."),
                              String(localized: "Tap Choose file.")])
        }
        if source != .freeband { bandChoice }
        demoNote
    }

    /// Mi Fitness's folder was chosen earlier: it is read again by itself.
    @ViewBuilder private func connected(_ folder: ChosenFolder) -> some View {
        PageTitle(title)
        problem
        if importedDays > 0 { BigFigure(value: importedDays, unit: importedDays == 1 ? String(localized: "imported day") : String(localized: "imported days")) }
        ListCard {
            ListRow(title: String(localized: "Connected"), value: String(localized: "Updates by itself"), accessory: .none)
            ListRow(title: String(localized: "Last read"), value: RelativeDay.withTime(folder.readAt), accessory: .none, showsDivider: false)
        }
        demoNote
    }

    /// Before reading: a password, or a yes to a file another app shared.
    @ViewBuilder private var question: some View {
        if isLocked {
            PageTitle(String(localized: "This file is locked"), detail: String(localized: "Enter the password Xiaomi gave you with it."))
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
        } else {
            PageTitle(String(localized: "Bring this file in?"))
            ListCard {
                ListRow(title: files.count == 1 ? files[0].lastPathComponent : String(localized: "\(files.count) files"),
                        systemImage: "doc.zipper", accessory: .none, showsDivider: false)
            }
        }
        problem
        if !isBackup { bandChoice }
        Button(String(localized: "Choose another file")) { picking = true }
            .buttonStyle(.fbTertiary)
        demoNote
    }

    @ViewBuilder private var problem: some View {
        if case .failed(let text) = job.state {
            ProblemLabel(text: text)
        } else if source == .miFitness, SignedCopy.opensFolders, model.miFitnessFolder?.isLost == true {
            ProblemLabel(text: MiFitnessFolder.Failure.lost.text)
        }
    }

    @ViewBuilder private var demoNote: some View {
        if model.isDemo { Footnote(String(localized: "Turn off demo data first.")) }
    }

    @ViewBuilder private var bandChoice: some View {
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
            .padding(.top, FBSpace.xs)
        }
    }

    // MARK: after

    @ViewBuilder private func result(_ outcome: DataImported) -> some View {
        if outcome.changedAnything {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 36, weight: .regular))
                .foregroundStyle(.good)
                .padding(.top, FBSpace.xs)
                .accessibilityHidden(true)
            PageTitle(String(localized: "Imported"))
        } else {
            PageTitle(String(localized: "Nothing new"), detail: String(localized: "Freeband already has everything in it."))
        }
        switch outcome {
        case .miFitness(let found): days(found)
        case .backup(let restored): everything(restored)
        }
    }

    @ViewBuilder private func days(_ found: ImportOutcome) -> some View {
        if found.changedDays > 0 {
            let updated = found.changedDays - found.newDays
            if found.newDays > 0 {
                BigFigure(value: found.newDays, unit: found.newDays == 1 ? String(localized: "new day") : String(localized: "new days"))
            } else {
                BigFigure(value: updated, unit: updated == 1 ? String(localized: "updated day") : String(localized: "updated days"))
            }
            // Sleeps and workouts are those of the whole file: only true for days that are all new.
            facts(found.newDays == found.days
                ? [(String(localized: "Sleeps"), found.sleeps), (String(localized: "Workouts"), found.workouts)]
                : [(String(localized: "Updated days"), found.newDays > 0 ? updated : 0), (String(localized: "Days looked at"), found.days)])
        }
        if found.isFromPhone {
            Footnote(folder != nil ? String(localized: "New days now come in when you open Freeband.")
                                   : String(localized: "A zip is read once. For newer days, delete it, make a new one and import that."))
        }
    }

    @ViewBuilder private func everything(_ restored: RestoreOutcome) -> some View {
        if restored.scores > 0 { BigFigure(value: restored.scores, unit: restored.scores == 1 ? String(localized: "day with scores") : String(localized: "days with scores")) }
        facts([(String(localized: "New bands"), restored.newBands), (String(localized: "Imported days"), restored.importedDays),
               (String(localized: "Files from the band"), restored.files), (String(localized: "Readings"), restored.readings + restored.samples)])
        if isFirstRun, !restored.bands.isEmpty {
            Footnote(String(localized: "To sync, Freeband still needs the band's key."))
            if let addKeyLater {
                Button(String(localized: "Add the key later"), action: addKeyLater)
                    .buttonStyle(.fbTertiary)
            }
        } else if restored.bands.contains(where: { Vault.bandKeys($0).isEmpty }) {
            Footnote(String(localized: "To sync, Freeband still needs the band's key."))
            Button(String(localized: "Add the band's key"), action: addKey)
                .buttonStyle(.fbTertiary)
        }
    }

    @ViewBuilder private func facts(_ all: [(title: String, value: Int)]) -> some View {
        let shown = all.filter { $0.value > 0 }
        if !shown.isEmpty {
            ListCard {
                ForEach(Array(shown.enumerated()), id: \.offset) { i, fact in
                    ListRow(title: fact.title, value: FBFormat.number(fact.value), accessory: .none, showsDivider: i < shown.count - 1)
                }
            }
        }
    }

    /// Another file may have been shared to Freeband meanwhile.
    private func leave() {
        job.state = .idle
        if router.openedFiles.isEmpty { finish() } else { takeOpened() }
    }

    // MARK: files

    /// A file shared to Freeband from another app: read when asked to.
    private func takeOpened() {
        guard !router.openedFiles.isEmpty, !job.isRunning else { return }
        let opened = router.openedFiles
        router.openedFiles = []
        take(opened, asking: true)
    }

    private func take(_ urls: [URL], asking: Bool) {
        guard !urls.isEmpty else { return }
        PickedFiles.discard(files.filter { !urls.contains($0) })
        files = urls
        password = ""
        isLocked = false
        isAsking = false
        job.state = .idle
        isBackup = urls.contains(where: FreebandBackup.isBackup)
        if isBackup, urls.count > 1 { return refuse(String(localized: "Choose one Freeband backup, without other files.")) }
        if !isBackup {
            guard band != nil else {
                return refuse(String(localized: "This isn't a Freeband backup. Days from Mi Fitness can come in once your band is added."))
            }
            isLocked = MiFitnessCopy.needsPassword(urls)
        }
        // The page for another Freeband doesn't ask which band the days are for.
        let needsBand = !isBackup && source == .freeband && bands.count > 1
        if isLocked || asking || needsBand { isAsking = true } else { read() }
    }

    private func refuse(_ text: String) {
        drop()
        job.state = .failed(text)
    }

    private func read() {
        guard let first = files.first else { return }
        if isBackup {
            model.startRestore(first)
        } else if let band {
            model.startHistoryImport(files, password: isLocked ? password : nil, for: band.id)
        }
    }

    private func finished() {
        // A locked file stays: the password may have been wrong.
        if outcome != nil || !isLocked { drop() }
        refresh()
    }

    private func drop() {
        PickedFiles.discard(files)
        files = []
        password = ""
        isLocked = false
        isAsking = false
    }

    private func refresh() {
        importedDays = folder.flatMap { ImportedRange(bandID: $0.bandID, in: context)?.days } ?? 0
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
        case .notACopy: String(localized: "Freeband doesn't know this file. Choose a Freeband backup, the zip Xiaomi sent you, or a zip of Mi Fitness's DataBase folder.")
        case .noData: String(localized: "There is no health data in this copy. Xiaomi makes one copy per region: choose the one for your account's region.")
        case .emptyDatabase: MiFitnessFolder.Failure.noData.text
        case .needsPassword: String(localized: "This file is locked. Enter the password Xiaomi gave you with it.")
        case .wrongPassword: String(localized: "That password doesn't open this file.")
        case .damaged: String(localized: "This file is damaged or not complete. Download it again, or make a new zip.")
        case .unsupported: String(localized: "Freeband can't open this kind of zip. Unzip it on a computer and choose the CSV files.")
        }
    }
}
