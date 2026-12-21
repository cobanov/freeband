import SwiftData
import SwiftUI

/// Today's band and day filters mirror the Today screen. Recheck when the button is tapped.
struct ScoreFaceSheet: View {
    let band: Band
    @Query private var scores: [DailyScore]

    init(band: Band) {
        self.band = band
        let id = band.id
        let today = DayKey.current().index
        _scores = Query(filter: #Predicate<DailyScore> { $0.bandID == id && $0.dayIndex == today },
                        sort: \DailyScore.computedAt, order: .reverse)
    }

    var body: some View {
        TapSheet(band: band, face: .scores, daily: scores.first)
    }
}

struct ScoreDialPreview: View {
    let snapshot: ScoreSnapshot?
    private let mint = Color(red: 0.34, green: 0.92, blue: 0.76)
    private let iris = Color(red: 0.66, green: 0.63, blue: 1)

    var body: some View {
        TimelineView(.everyMinute) { tick in
            VStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "line.3.horizontal.decrease").foregroundStyle(mint)
                    Text(verbatim: "Freeband")
                }.font(.system(size: 15, weight: .semibold))
                Text(tick.date, format: .verbatimHour)
                    .font(.system(size: 54, weight: .semibold, design: .rounded)).monospacedDigit()
                HStack(spacing: 8) {
                    dial("Recovery", symbol: "waveform.path.ecg", value: snapshot?.recovery, color: mint)
                    dial("Sleep Score", symbol: "moon.stars.fill", value: snapshot?.sleep, color: iris)
                }
                HStack(spacing: 5) {
                    Image(systemName: "arrow.clockwise")
                    Text(snapshot?.timestamp ?? tick.date, format: .scoreStamp)
                }.font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
            }
            .foregroundStyle(.white)
            .frame(width: 205, height: 279)
            .background(.black, in: RoundedRectangle(cornerRadius: 44, style: .continuous))
        }.privacySensitive()
    }

    private func dial(_ label: String, symbol: String, value: Int?, color: Color) -> some View {
        VStack(spacing: 1) {
            ZStack {
                ForEach(0..<32, id: \.self) { i in
                    Circle()
                        .fill(i < Int((Double(value ?? 0) * 0.32).rounded()) ? color : Color(white: 0.20))
                        .frame(width: 5.5, height: 5.5)
                        .offset(x: 39)
                        .rotationEffect(.degrees(125 + Double(i) * 290 / 31))
                }
                VStack(spacing: 0) {
                    Image(systemName: symbol).font(.system(size: 14, weight: .bold)).foregroundStyle(color)
                    Text(verbatim: value.map(String.init) ?? "–")
                        .font(.system(size: 27, weight: .semibold, design: .rounded)).monospacedDigit()
                }
            }.frame(width: 86, height: 79)
            Text(verbatim: label).font(.system(size: 13, weight: .semibold)).foregroundStyle(color)
        }
    }
}

private extension FormatStyle where Self == Date.VerbatimFormatStyle {
    static var verbatimHour: Self {
        Date.VerbatimFormatStyle(format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                                 timeZone: .current, calendar: Calendar(identifier: .gregorian))
    }
    static var scoreStamp: Self {
        Date.VerbatimFormatStyle(format: "\(day: .twoDigits).\(month: .twoDigits) · \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                                 timeZone: .current, calendar: Calendar(identifier: .gregorian))
    }
}
