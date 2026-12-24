import SwiftUI

/// A calendar button beside the day arrows, which move one day at a time.
struct DayJumpButton: View {
    let day: DayKey
    let range: ClosedRange<DayKey>
    let pick: (DayKey) -> Void

    @State private var choosing = false
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 17

    var body: some View {
        Button { choosing = true } label: {
            Image(systemName: "calendar")
                .font(.system(size: min(iconSize, 28), weight: .regular))
                .foregroundStyle(.textPrimary)
                .frame(width: FBSize.minTarget, height: FBSize.minTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Go to a date"))
        .sheet(isPresented: $choosing) {
            VStack(alignment: .leading, spacing: 0) {
                SheetHeader(title: String(localized: "Go to a date"))
                ScrollView {
                    DatePicker(String(localized: "Date"), selection: Binding(get: { day.noon }, set: { date in
                        choosing = false
                        pick(min(max(DayKey.current(date), range.lowerBound), range.upperBound))
                    }), in: range.lowerBound.date ... range.upperBound.noon, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                        .labelsHidden()
                        .tint(.action)
                        .padding(.horizontal, FBSpace.gutter)
                }
            }
            .fbSheet(.action)
        }
    }
}
