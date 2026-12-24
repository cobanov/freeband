import SwiftData
import SwiftUI

// Settings › Import and backup. Every page is built the same way: a question or a name at the top,
// cards to choose from or short steps below it, and at most one button at the bottom.

/// The start: bring data in, or save it.
struct DataView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.modelContext) private var context
    @Query(sort: \Band.addedAt) private var bands: [Band]
    @AppStorage(LastBackup.key) private var lastBackup = 0.0
    @State private var importedDays = 0

    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(alignment: .leading, spacing: FBSpace.s) {
                    PageTitle(String(localized: "What do you want to do?"))
                    NavigationLink(value: Route.dataIn) {
                        ChoiceCard(title: String(localized: "Bring data in"),
                                   detail: String(localized: "From Mi Fitness, another iPhone or Xiaomi"),
                                   systemImage: "arrow.down.circle", isLarge: true)
                    }
                    .buttonStyle(.plain)
                    NavigationLink(value: Route.dataOut) {
                        ChoiceCard(title: String(localized: "Save my data"),
                                   detail: String(localized: "A full backup, or a CSV or JSON file"),
                                   systemImage: "arrow.up.circle", isLarge: true)
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: FBSpace.m)
                    facts
                }
                .padding(.horizontal, FBSpace.gutter)
                .padding(.bottom, FBSpace.m)
                .frame(minHeight: space.size.height, alignment: .top)
            }
        }
        .dataPage()
        .onAppear {
            model.forgetImportProblem()
            refresh()
        }
        .onChange(of: model.ingestBusy) { refresh() }
    }

    @ViewBuilder private var facts: some View {
        if importedDays > 0 || lastBackup > 0 {
            ListCard {
                if importedDays > 0 {
                    NavigationLink(value: Route.importedDays) {
                        ListRow(title: String(localized: "Imported days"), value: FBFormat.number(importedDays), showsDivider: lastBackup > 0)
                    }
                    .buttonStyle(.fbRow)
                }
                if lastBackup > 0 {
                    ListRow(title: String(localized: "Last backup"), value: LastBackup.text(lastBackup), accessory: .none, showsDivider: false)
                }
            }
        }
    }

    private func refresh() {
        importedDays = bands.reduce(0) { $0 + (ImportedRange(bandID: $1.id, in: context)?.days ?? 0) }
    }
}

/// Where the data comes from.
struct DataInView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FBSpace.s) {
                PageTitle(String(localized: "Where is your data?"))
                link(.miFitness, String(localized: "Mi Fitness on this iPhone"),
                     SignedCopy.opensFolders ? String(localized: "About a year. New days come in by themselves.") : String(localized: "About a year."),
                     icon: "waveform.path.ecg")
                link(.freeband, String(localized: "Another Freeband"), String(localized: "A backup from another iPhone, or one you saved."), icon: "iphone")
                link(.xiaomi, String(localized: "A copy from Xiaomi"), String(localized: "For days older than Mi Fitness keeps here."), icon: "envelope")
                Footnote(String(localized: "What your band recorded is never replaced."))
            }
            .padding(.horizontal, FBSpace.gutter)
            .padding(.bottom, FBSpace.xl)
        }
        .dataPage()
        .onAppear { model.forgetImportProblem() }
    }

    private func link(_ source: DataSource, _ title: String, _ detail: String, icon: String) -> some View {
        NavigationLink(value: Route.dataFrom(source)) { ChoiceCard(title: title, detail: detail, systemImage: icon) }
            .buttonStyle(.plain)
    }
}

/// What to save: everything for Freeband, or every day for another program.
struct DataOutView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View { DataOutPage(job: model.dataExport) }
}

private struct DataOutPage: View {
    @ObservedObject var job: FileJob<URL>

    @EnvironmentObject private var model: AppModel
    @State private var share: ShareItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FBSpace.s) {
                if case .running(let done) = job.state {
                    WorkingView(title: String(localized: "Making the file…"), done: done)
                } else {
                    PageTitle(String(localized: "What do you need?"))
                    if case .failed(let text) = job.state { ProblemLabel(text: text) }
                    NavigationLink(value: Route.fullBackup) {
                        ChoiceCard(title: String(localized: "Full backup"), detail: String(localized: "Everything, to bring back into Freeband."), systemImage: "externaldrive")
                    }
                    .buttonStyle(.plain)
                    file(.csv, String(localized: "All days as CSV"), String(localized: "Days, minutes, sleep, scores and workouts. For a spreadsheet."), icon: "tablecells")
                    file(.json, String(localized: "All days as JSON"), String(localized: "The same in one file, for other apps."), icon: "curlybraces")
                    Footnote(String(localized: "CSV and JSON come in a zip file. Imported days are marked."))
                    Footnote(String(localized: "These files aren't locked. Keep them somewhere only you can open."))
                }
            }
            .padding(.horizontal, FBSpace.gutter)
            .padding(.bottom, FBSpace.xl)
        }
        .dataPage()
        .onAppear(perform: offer)
        .onChange(of: job.isRunning) { offer() }
        .sheet(item: $share, onDismiss: AppModel.discardExportFile) { ActivitySheet(items: $0.urls) }
    }

    private func file(_ format: DataExport.Format, _ title: String, _ detail: String, icon: String) -> some View {
        Button { model.startExport(format) } label: { ChoiceCard(title: title, detail: detail, systemImage: icon) }
            .buttonStyle(.plain)
            .disabled(model.ingestBusy)
    }

    /// The finished file goes straight to the share sheet, once.
    private func offer() {
        guard case .done(let url) = job.state else { return }
        job.state = .idle
        share = ShareItem(urls: [url])
    }
}

/// One file with everything Freeband keeps (docs/BACKUP.md).
struct FullBackupView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View { FullBackupPage(job: model.backupExport) }
}

private struct FullBackupPage: View {
    @ObservedObject var job: FileJob<URL>

    @EnvironmentObject private var model: AppModel
    @AppStorage(LastBackup.key) private var lastBackup = 0.0
    @State private var share: ShareItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FBSpace.s) {
                if case .running(let done) = job.state {
                    WorkingView(title: String(localized: "Making the backup…"), done: done)
                } else {
                    PageTitle(String(localized: "Full backup"),
                              detail: String(localized: "One file with everything Freeband keeps, for a new iPhone or to be on the safe side."))
                    if case .failed(let text) = job.state { ProblemLabel(text: text) }
                    if lastBackup > 0 {
                        ListCard {
                            ListRow(title: String(localized: "Last backup"), value: LastBackup.text(lastBackup), accessory: .none, showsDivider: false)
                        }
                    }
                    Footnote(String(localized: "The band's key is not in the file."))
                    if model.isDemo { Footnote(String(localized: "Turn off demo data first.")) }
                }
            }
            .padding(.horizontal, FBSpace.gutter)
            .padding(.bottom, FBSpace.m)
        }
        .dataPage()
        .modifier(Pinned(title: job.isRunning ? nil : String(localized: "Make the backup"),
                         isEnabled: !model.isDemo && !model.ingestBusy) { model.startBackup() })
        .onAppear(perform: offer)
        .onChange(of: job.isRunning) { offer() }
        .sheet(item: $share, onDismiss: AppModel.discardBackupFile) { item in
            ActivitySheet(items: item.urls) { lastBackup = Date().timeIntervalSince1970 }
        }
    }

    /// The finished file goes straight to the share sheet, once.
    private func offer() {
        guard case .done(let url) = job.state else { return }
        job.state = .idle
        share = ShareItem(urls: [url])
    }
}

/// What came from Mi Fitness, and taking it out again.
struct ImportedDaysView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Band.addedAt) private var bands: [Band]
    @State private var ranges: [ImportedRange] = []
    @State private var removing: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FBSpace.s) {
                PageTitle(String(localized: "Imported days"))
                ForEach(ranges, id: \.bandID) { range in
                    VStack(alignment: .leading, spacing: FBSpace.s) {
                        if bands.count > 1, let band = bands.first(where: { $0.id == range.bandID }) { SectionHeader(title: band.displayName) }
                        VStack(alignment: .leading, spacing: FBSpace.xxs) {
                            BigFigure(value: range.days, unit: range.days == 1 ? String(localized: "day") : String(localized: "days"))
                            Footnote("\(date(range.first)) – \(date(range.last))")
                        }
                        ListCard {
                            if model.miFitnessFolder?.bandID == range.bandID {
                                Button { model.forgetFolder() } label: {
                                    ListRow(title: String(localized: "Stop reading Mi Fitness"), accessory: .none)
                                }
                                .buttonStyle(.fbRow)
                            }
                            Button { removing = range.bandID } label: {
                                Text("Remove imported days")
                                    .textStyle(.body)
                                    .foregroundStyle(.destructive)
                                    .frame(maxWidth: .infinity, minHeight: FBSize.row, alignment: .leading)
                                    .padding(.horizontal, FBSpace.s)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.fbRow)
                            .disabled(model.ingestBusy)
                        }
                    }
                }
                Footnote(String(localized: "Removing asks first. What your band recorded stays."))
            }
            .padding(.horizontal, FBSpace.gutter)
            .padding(.bottom, FBSpace.xl)
        }
        .dataPage()
        .onAppear(perform: refresh)
        .onChange(of: model.ingestBusy) { refresh() }
        .confirmationDialog(String(localized: "Remove imported days"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { id in
            Button(String(localized: "Remove imported days"), role: .destructive) {
                model.removeImportedHistory(id)
                refresh()
                if ranges.isEmpty { dismiss() }
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: { id in
            Text(model.miFitnessFolder?.bandID == id
                ? String(localized: "The imported days are deleted from this phone, and Freeband stops reading the Mi Fitness folder. What the band recorded itself stays.")
                : String(localized: "The imported days are deleted from this phone. What the band recorded itself stays."))
        }
    }

    private func refresh() { ranges = bands.compactMap { ImportedRange(bandID: $0.id, in: context) } }

    private func date(_ day: DayKey) -> String { day.noon.formatted(date: .abbreviated, time: .omitted) }
}

// MARK: - what the pages know

/// The imported days a band has now; nil without any.
struct ImportedRange: Equatable {
    let bandID: UUID
    let first: DayKey
    let last: DayKey
    let days: Int

    @MainActor
    init?(bandID: UUID, in context: ModelContext) {
        let mine = #Predicate<ImportedDay> { $0.bandID == bandID }
        func edge(_ order: SortOrder) -> DayKey? {
            var one = FetchDescriptor<ImportedDay>(predicate: mine, sortBy: [SortDescriptor(\.dayIndex, order: order)])
            one.fetchLimit = 1
            return (try? context.fetch(one))?.first.map { DayKey(index: $0.dayIndex) }
        }
        guard let first = edge(.forward), let last = edge(.reverse) else { return nil }
        self.bandID = bandID
        self.first = first
        self.last = last
        days = (try? context.fetchCount(FetchDescriptor<ImportedDay>(predicate: mine))) ?? 0
    }
}

/// When a backup was last handed to another app or saved, in seconds since 1970.
enum LastBackup {
    static let key = "lastBackup"

    static func text(_ seconds: Double) -> String { RelativeDay.ago(Date(timeIntervalSince1970: seconds)) }
}

/// A day as people say it, in the app's language.
enum RelativeDay {
    private static var locale: Locale { Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en") }

    /// "Today", "Yesterday", "3 days ago", and the date after a month.
    static func ago(_ date: Date) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: Date())).day ?? 0
        guard (0...30).contains(days) else { return date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale)) }
        let format = RelativeDateTimeFormatter()
        format.locale = locale
        format.dateTimeStyle = .named
        format.formattingContext = .standalone
        return format.localizedString(from: DateComponents(day: -days))
    }

    /// "Today at 09:12".
    static func withTime(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = locale
        format.dateStyle = .medium
        format.timeStyle = .short
        format.doesRelativeDateFormatting = true
        return format.string(from: date)
    }
}

// MARK: - the pieces

/// The page's question or name, and what it is about in a sentence.
struct PageTitle: View {
    let text: String
    var detail: String?

    init(_ text: String, detail: String? = nil) {
        self.text = text
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FBSpace.xs) {
            Text(text)
                .textStyle(.title)
                .foregroundStyle(.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail)
                    .textStyle(.body)
                    .foregroundStyle(.textBody)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, FBSpace.xs)
    }
}

/// One thing to choose. The whole card is the button.
struct ChoiceCard: View {
    let title: String
    let detail: String
    let systemImage: String
    var isLarge = false

    @ScaledMetric(relativeTo: .title2) private var icon: CGFloat = 24

    var body: some View {
        Card(padding: isLarge ? FBSpace.m : FBSpace.cardPadding) {
            VStack(alignment: .leading, spacing: isLarge ? FBSpace.m : FBSpace.s) {
                HStack {
                    Image(systemName: systemImage)
                        .font(.system(size: min(isLarge ? icon + 4 : icon, 44), weight: .regular))
                        .foregroundStyle(.textPrimary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.textTertiary)
                }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .textStyle(.headline)
                        .foregroundStyle(.textPrimary)
                    Text(detail)
                        .textStyle(.subhead)
                        .foregroundStyle(.textSecondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// What to do, in order.
struct StepsCard: View {
    let steps: [String]

    @ScaledMetric(relativeTo: .body) private var circle: CGFloat = 28

    var body: some View {
        ListCard {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                HStack(spacing: FBSpace.s) {
                    Text(verbatim: "\(i + 1)")
                        .textStyle(.button)
                        .foregroundStyle(.textPrimary)
                        .frame(width: circle, height: circle)
                        .background(.canvas, in: Circle())
                    Text(step)
                        .textStyle(.body)
                        .foregroundStyle(.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, FBSpace.s)
                .padding(.vertical, FBSpace.xs)
                .frame(minHeight: FBSize.row)
                .overlay(alignment: .bottom) {
                    if i < steps.count - 1 {
                        Rectangle().fill(.hairline).frame(height: FBStroke.hairline).padding(.horizontal, FBSpace.s)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// The one number a page is about.
struct BigFigure: View {
    let value: Int
    let unit: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: FBSpace.xs) { parts }
            VStack(alignment: .leading, spacing: 0) { parts }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var parts: some View {
        Text(FBFormat.number(value)).textStyle(.figureXL).foregroundStyle(.textPrimary)
        Text(unit).textStyle(.headline).foregroundStyle(.textPrimary)
    }
}

/// While a file is read or written.
struct WorkingView: View {
    let title: String
    /// 0 to 1.
    let done: Double

    var body: some View {
        PageTitle(title)
        ProgressView(value: min(max(done, 0), 1))
            .progressViewStyle(.linear)
            .tint(.textPrimary)
            .accessibilityLabel(Text(title))
        Footnote(String(localized: "Keep Freeband open until this is done."))
    }
}

/// The pinned button, on the pages where there is something to press.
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

extension View {
    /// The title is on the page itself, so the bar has only the way back.
    func dataPage() -> some View {
        fbScreen()
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
    }
}
