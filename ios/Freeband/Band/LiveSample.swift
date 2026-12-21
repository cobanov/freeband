import Foundation

/// Two synthetic, explicitly requested readings. No position or forecast updates.
/// Wire format and limitations: docs/FREEBAND-LIVE.md
enum LiveSample: Int, CaseIterable {
    case first = 17, second = 32
    var humidity: Int { self == .first ? 43 : 68 }
    var caption: String { "\(rawValue) °C  ·  \(humidity)%" }

    func command(at date: Date, zone: TimeZone = .current, city: LiveCity) -> Data {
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
        meta.string(3, city.name)
        meta.string(4, city.key)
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

/// Only the current connection holds the first weather entry. Do not log its contents.
struct LiveCity: Equatable {
    let key: String
    let name: String

    enum Lookup: Equatable {
        case found(LiveCity), empty, invalid, error(UInt64)
    }

    static var query: Data {
        var request = PBWriter()
        request.varint(1, 10)
        request.varint(2, 5)
        return request.data
    }

    static func lookup(_ command: PBMessage) -> Lookup {
        guard command.varints[1] == 10, command.varints[2] == 5 else { return .invalid }
        if let status = command.varints[100], status != 0 { return .error(status) }
        guard let body = command.message(12)?.blobs[4], let list = PBFields(body) else { return .invalid }
        if body.isEmpty { return .empty }
        guard let data = list.bytes(1), let entry = PBMessage(data),
              let key = entry.blobs[1].flatMap({ String(data: $0, encoding: .utf8) }),
              let name = entry.blobs[2].flatMap({ String(data: $0, encoding: .utf8) }),
              !key.isEmpty, !name.isEmpty, key.utf8.count <= 128, name.utf8.count <= 128 else {
            return .invalid
        }
        return .found(LiveCity(key: key, name: name))
    }
}
