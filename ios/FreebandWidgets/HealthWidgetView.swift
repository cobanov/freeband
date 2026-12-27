import SwiftUI
import WidgetKit

struct HealthWidgetView: View {
    let snapshot: HealthSnapshot?
    let now: Date
    let family: WidgetFamily

    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.locale) private var locale

    private var kinds: [ScoreKind] {
        family == .systemSmall ? [.recovery] : [.sleep, .recovery, .strain]
    }

    var body: some View {
        VStack(spacing: FBSpace.xxs) {
            if type >= .xxLarge {
                ForEach(kinds) { kind in
                    score(kind, rows: true)
                }
            } else {
                HStack(alignment: .bottom, spacing: FBSpace.xxs) {
                    ForEach(kinds) { kind in
                        score(kind, rows: false)
                    }
                }
            }
            syncStatus
        }
        .foregroundStyle(.textPrimary)
        .lineLimit(1)
        .minimumScaleFactor(0.35)
        .privacySensitive()
    }

    @ViewBuilder private var syncStatus: some View {
        if let snapshot {
            let time = snapshot.syncedAt.formatted(.dateTime.hour().minute().locale(locale))
            let stale = snapshot.isStale(at: now)
            Text(stale ? String(localized: "Outdated · \(time)") : String(localized: "Synced \(time)"))
                .textStyle(.caption)
                .foregroundStyle(.textSecondary)
                .accessibilityLabel(stale ? String(localized: "Outdated. Last sync \(time)") : String(localized: "Synced \(time)"))
        } else {
            Text("Open Freeband")
                .textStyle(.caption)
                .foregroundStyle(.textSecondary)
        }
    }

    private func score(_ kind: ScoreKind, rows: Bool) -> some View {
        let score = switch kind {
        case .sleep: snapshot?.sleep
        case .recovery: snapshot?.recovery
        case .strain: snapshot?.strain
        }
        let number = score.map { kind.format($0.value, locale: locale) } ?? "–"
        let band = score.map { kind.band(for: $0.value).word } ?? String(localized: "No data")
        let caption = score?.confidence == .low ? String(localized: "Low confidence") : band
        let name = Text(kind.name).textStyle(kind == .recovery ? .figureS : .subhead)
        let detail = Text(caption).textStyle(.caption).foregroundStyle(.textSecondary)

        return Group {
            if rows && family == .systemMedium {
                HStack(spacing: FBSpace.xs) {
                    name
                    Spacer(minLength: 0)
                    detail
                    Text(number).textStyle(.figureS).layoutPriority(1)
                }
            } else {
                VStack(spacing: 0) {
                    if rows {
                        Text(number).textStyle(.figureL)
                    } else {
                        arc(kind, score, number: number)
                    }
                    name
                    detail
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind.name)
        .accessibilityValue(spokenValue(kind, score, number: number, band: band))
    }

    // WidgetKit renders a still frame. Use the same 270° sweep and score bands as
    // ScoreArc without the app's onAppear animation or any transient reveal state.
    private func arc(_ kind: ScoreKind, _ score: WidgetScore?, number: String) -> some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height) * (kind == .recovery ? 1 : 0.84)
            let stroke = StrokeStyle(lineWidth: size * 0.085, lineCap: .round)
            let color = score.map { $0.confidence == .low ? Color.textSecondary : kind.color(for: $0.value) }
            ZStack {
                Circle().trim(from: 0, to: 0.75)
                    .stroke(color?.opacity(0.2) ?? .hairlineStrong, style: stroke)
                    .rotationEffect(.degrees(135))
                if let score, let color, score.value > 0 {
                    Circle().trim(from: 0, to: 0.75 * score.value / kind.maximum)
                        .stroke(color, style: stroke)
                        .rotationEffect(.degrees(135))
                }
                Text(number)
                    .textStyle(kind == .recovery ? .figureM : .headline)
                    .frame(width: size * 0.7)
            }
            .frame(width: size - stroke.lineWidth, height: size - stroke.lineWidth)
            .position(x: proxy.size.width / 2, y: proxy.size.height - size / 2)
        }
    }

    private func spokenValue(_ kind: ScoreKind, _ score: WidgetScore?, number: String, band: String) -> String {
        guard let score else { return String(localized: "No data") }
        let confidence = switch score.confidence {
        case .low: String(localized: "Low confidence")
        case .medium: String(localized: "Medium confidence")
        case .high: String(localized: "High confidence")
        case .none: String(localized: "No score")
        }
        let maximum = kind.maximum.formatted(.number.locale(locale))
        return String(localized: "\(number) of \(maximum), \(band)") + ", " + confidence
    }
}
