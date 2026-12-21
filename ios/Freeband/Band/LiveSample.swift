import Foundation

/// Two synthetic, explicitly requested readings. No position or forecast updates.
/// Wire format and limitations: docs/FREEBAND-LIVE.md
enum LiveSample: Int, CaseIterable {
    case first = 17, second = 32
    var humidity: Int { self == .first ? 43 : 68 }
    var caption: String { "\(rawValue) °C  ·  \(humidity)%" }

    func command(at date: Date, zone: TimeZone = .current) -> Data {
        func quantity(_ unit: String, _ reading: Int) -> PBWriter {
            var item = PBWriter()
            item.string(1, unit)
            item.sint(2, Int64(reading))
            return item
        }
        let format = ISO8601DateFormatter()
        format.timeZone = zone
        format.formatOptions = [.withInternetDateTime]
        var meta = PBWriter()
        meta.string(1, format.string(from: date))
        meta.string(2, "")
        meta.string(3, "Freeband Test")
        meta.string(4, "accu:926193")
        meta.bool(5, true)
        var current = PBWriter()
        current.message(1, meta)
        current.varint(2, 0)
        current.message(3, quantity("℃", rawValue))
        current.message(4, quantity("%", humidity))
        current.message(5, quantity("0", 0))
        current.message(6, quantity("", 0))
        current.message(7, quantity("Unknown", 0))
        current.message(8, PBWriter())
        var weather = PBWriter()
        weather.message(1, current)
        var command = PBWriter()
        command.varint(1, 10)
        command.varint(2, 0)
        command.message(12, weather)
        return command.data
    }
}
