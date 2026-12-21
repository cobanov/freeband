import SwiftUI

extension HealthHistory {
    func movement(_ kind: ScoreKind, on day: DayKey) -> ScoreChange? {
        guard let now = result(day), let before = result(day.adding(days: -1)) else { return nil }
        switch kind {
        case .recovery:
            func inputs(_ r: DayScoreResult) -> [ScoreChange.Input] {
                r.recovery.contributors.map { .init($0.name.rawValue, $0.weight, $0.subscore) }
            }
            return ScoreChange(before: inputs(before), now: inputs(now))
        case .sleep:
            func inputs(_ r: DayScoreResult) -> [ScoreChange.Input] {
                r.sleep.contributors.map { .init($0.name.rawValue, $0.weight, $0.subscore) }
            }
            return ScoreChange(before: inputs(before), now: inputs(now), durationLead: SleepScore.durationLead)
        case .strain: return nil
        }
    }
}

private extension ScoreChange.Effect {
    var title: String {
        id == "durationLimit" ? String(localized: "Sleep duration limit") : ContributorName.name(id)
    }
    var amount: String {
        points.formatted(.number.sign(strategy: .always()).precision(.fractionLength(1)))
    }
}

/// One visual group with separate navigation and accessible numbers for each score.
struct DailyScores: View {
    let history: HealthHistory
    let day: DayKey
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Card {
            VStack(spacing: FBSpace.s) {
                if type >= .xLarge {
                    stacked
                } else {
                    ViewThatFits(in: .horizontal) {
                        rings(main: 118, side: 84)
                        rings(main: 92, side: 70)
                        stacked
                    }
                }
                Divider()
                readings
                if let now = history.score(.recovery, day), let then = history.score(.recovery, day.adding(days: -1)),
                   let lead = history.movement(.recovery, on: day)?.effects.first, now != then {
                    NavigationLink(value: Route.score(.recovery, day: day.index)) {
                        HStack(spacing: FBSpace.xs) {
                            Image(systemName: now > then ? "arrow.up.right" : "arrow.down.right")
                                .foregroundStyle(.textPrimary).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                let delta = Int(now - then)
                                Text(delta > 0 ? String(localized: "Recovery rose by \(delta) points")
                                               : String(localized: "Recovery fell by \(abs(delta)) points"))
                                    .textStyle(.subhead).foregroundStyle(.textPrimary)
                                Text("Largest effect · \(lead.title) \(lead.amount) pts")
                                    .textStyle(.caption).foregroundStyle(.textSecondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.textSecondary)
                        }
                        .padding(FBSpace.xs)
                        .background(Color.textPrimary.opacity(0.046), in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityElement(children: .combine)
                    }.buttonStyle(.plain)
                }
            }
        }
        .animation(reduceMotion ? nil : FBMotion.standard, value: day)
    }

    private func rings(main: CGFloat, side: CGFloat) -> some View {
        HStack(alignment: .bottom, spacing: FBSpace.xs) {
            ForEach([ScoreKind.sleep, .recovery, .strain]) { kind in
                let value = history.score(kind, day)
                let primary = kind == .recovery
                NavigationLink(value: Route.score(kind, day: day.index)) {
                    VStack(spacing: FBSpace.xxs) {
                        ScoreArc(kind: kind, value: value, style: primary ? .hero : .home,
                                 dashboardSize: primary ? main : side)
                        Text(kind.name).textStyle(primary ? .headline : .subhead).foregroundStyle(.textPrimary)
                            .fixedSize().frame(minHeight: 22)
                        Text(value.map { kind.band(for: $0).word } ?? String(localized: "No data"))
                            .textStyle(.caption).foregroundStyle(.textSecondary).fixedSize()
                        if value != nil, history.confidence(kind, day)?.level.isLow == true {
                            Text("Low confidence").textStyle(.caption).foregroundStyle(.textSecondary).fixedSize()
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .combine)
                }.buttonStyle(.plain)
            }
        }
    }

    private var stacked: some View {
        VStack(spacing: FBSpace.s) {
            ForEach([ScoreKind.recovery, .sleep, .strain]) { kind in
                NavigationLink(value: Route.score(kind, day: day.index)) {
                    VStack(alignment: .leading) {
                        ScoreTile(kind: kind, value: history.score(kind, day), layout: .row)
                        if history.score(kind, day) != nil, history.confidence(kind, day)?.level.isLow == true {
                            Text("Low confidence").textStyle(.caption).foregroundStyle(.textSecondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain)
            }
        }
    }

    private var readings: some View {
        let layout = type >= .xLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: FBSpace.s))
            : AnyLayout(HStackLayout(alignment: .top, spacing: FBSpace.xs))
        return layout {
            reading(String(localized: "Resting HR"), history.settledRestingHR(day).map(FBFormat.bpm), .restingHeartRate)
            reading("HRV", history.score(day)?.hrv.map { "\(FBFormat.number($0)) ms" }, .hrv)
            reading(String(localized: "Sleep"), history.sleepMinutes(day).map { FBFormat.duration(minutes: $0) }, .sleepHours)
        }
    }

    private func reading(_ title: String, _ text: String?, _ metric: TrendMetric) -> some View {
        NavigationLink(value: Route.trend(metric, day: day.index)) {
            VStack(alignment: .leading, spacing: FBSpace.xxs) {
                Text(title).textStyle(.caption).foregroundStyle(.textSecondary)
                Text(text ?? "–").textStyle(.figureS).foregroundStyle(.textPrimary)
                    .lineLimit(type.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }.buttonStyle(.plain)
    }
}

struct ScoreMovement: View {
    let history: HealthHistory
    let day: DayKey
    let kind: ScoreKind

    var body: some View {
        let previous = day.adding(days: -1)
        if let now = history.score(kind, day), let before = history.score(kind, previous),
           kind != .strain || day < DayKey.current() {
            Card {
                VStack(alignment: .leading, spacing: FBSpace.s) {
                    SectionHeader(title: String(localized: "Change since the previous day"),
                                  trailing: "\(kind.format(before)) → \(kind.format(now))")
                    if kind == .strain, let current = history.activeMinutes(day), let prior = history.activeMinutes(previous) {
                        Text("Active minutes · \(prior) → \(current)").textStyle(.subhead).foregroundStyle(.textBody)
                    } else if kind != .strain, let change = history.movement(kind, on: day) {
                        let maximum = max(1, change.effects.map { abs($0.points) }.max() ?? 0)
                        ForEach(change.effects) { effect in
                            VStack(alignment: .leading, spacing: FBSpace.xxs) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(effect.title).textStyle(.subhead).foregroundStyle(.textBody)
                                    Spacer()
                                    Text(effect.amount).textStyle(.figureS).foregroundStyle(.textPrimary).fixedSize()
                                }
                                GeometryReader { geo in
                                    let width = geo.size.width / 2
                                    let length = width * CGFloat(abs(effect.points) / maximum)
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.textPrimary.opacity(0.07)).frame(height: 5)
                                        Capsule().fill(effect.points < 0 ? Color.fair : Color.good)
                                            .frame(width: length, height: 5)
                                            .offset(x: effect.points < 0 ? width - length : width)
                                        Rectangle().fill(.textSecondary).frame(width: 1).offset(x: width)
                                    }
                                }.frame(height: 10).accessibilityHidden(true)
                            }.accessibilityElement(children: .combine)
                        }
                        Footnote(change.effects.isEmpty ? String(localized: "No meaningful change in the recorded inputs.")
                                 : String(localized: "Contributions in score points. Totals can differ slightly due to rounding."))
                    } else if kind != .strain {
                        Footnote(String(localized: "The available inputs changed. Their individual contributions can’t be compared."))
                    }
                }
            }
        }
    }
}
