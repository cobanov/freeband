import Foundation
import CryptoKit
import zlib

enum TrialFace: String {
    case tap = "FreebandTap", live = "FreebandLive", scores = "FreebandScores"
    var id: String {
        switch self {
        case .tap: TapTransfer.id
        case .live: "167287613"
        case .scores: "167287614"
        }
    }
    var title: String {
        switch self {
        case .tap: "Freeband Tap"
        case .live: "Freeband Live"
        case .scores: "Freeband Scores"
        }
    }
    var expectedSize: Int {
        switch self {
        case .tap: 735208
        case .live: 725876
        case .scores: 724256
        }
    }
    var digest: String {
        switch self {
        case .tap: TapTransfer.digest
        case .live: "e59e3385a3a60f7d39a9f3b1e17a9cedc76b54709cb5fa2e7f365670ed3cf080"
        case .scores: "435bb8dec87c78f4f7659f1d43a79de9752e473cb69eb796bf42962442cc8bed"
        }
    }
}

/// A local, manually requested snapshot. Never store or log a personalized file.
struct ScoreSnapshot: Equatable {
    let recovery: Int?
    let sleep: Int?
    let timestamp: Date
    private let stamp: String

    init?(recovery: Int?, sleep: Int?, at date: Date, zone: TimeZone = .current) {
        let numbers = [recovery, sleep].compactMap { $0 }
        guard !numbers.isEmpty, numbers.allSatisfy({ (0...100).contains($0) }) else { return nil }
        self.recovery = recovery
        self.sleep = sleep
        timestamp = date
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let values = [Calendar.Component.day, .month, .hour, .minute]
        stamp = values.map { String(format: "%02d", calendar.component($0, from: date)) }.joined()
    }

    fileprivate func fill(_ template: Data) -> Data? {
        let placeholder = Data("FBS1:---:---:00000000".utf8)
        guard let range = template.range(of: placeholder),
              template.range(of: placeholder, in: range.upperBound..<template.endIndex) == nil else { return nil }
        func digits(_ n: Int?) -> String { n.map { String(format: "%03d", $0) } ?? "---" }
        let payload = Data("FBS1:\(digits(recovery)):\(digits(sleep)):\(stamp)".utf8)
        guard payload.count == range.count else { return nil }
        var file = template
        file.replaceSubrange(range, with: payload)
        return file
    }
}

/// One of three pinned faces. See docs/FREEBAND-TAP.md and docs/FREEBAND-SCORES.md.
/// No file picker, firmware upload, automatic face deletion or credential export.
final class TapTransfer {
    enum Step: Equatable {
        case connecting, checking, listing, preparing, negotiating, uploading(Int), confirming
        case installed, present, stopped(String)
        var terminal: Bool {
            switch self { case .installed, .present, .stopped: return true; default: return false }
        }
    }
    static let id = "167287612"
    static let firmware = "3.201.026"
    static let model = "M2552B1"
    static let digest = "71b7653e57dbd408abc9e066297eeba0d08c28246d92c2be2f0a90dc06865e2c"
    private(set) var step = Step.checking
    private(set) var revision = 0
    private var file: Data
    private var md5: Data
    private let lastScoreVersion: UInt64
    private(set) var scoreVersion: UInt64?
    private var hint: UInt64 = 0
    private var bytes = Data()
    private(set) var slice = 0
    private(set) var total = 0
    private(set) var sent = 0
    private(set) var confirmed = 0
    private var awaiting = [UInt8]()
    private var retries = 0
    static let window = 4

    let selected: TrialFace

    init?(_ file: Data, selected: TrialFace = .tap, scores: ScoreSnapshot? = nil,
          lastScoreVersion: UInt64 = 0) {
        self.lastScoreVersion = lastScoreVersion
        self.selected = selected
        guard file.count == selected.expectedSize,
              SHA256.hash(data: file).map({String(format: "%02x", $0)}).joined() == selected.digest,
              file[40..<49].elementsEqual(selected.id.utf8) else { return nil }
        if selected == .scores {
            guard let personalized = scores?.fill(file) else { return nil }
            self.file = personalized
        } else {
            guard scores == nil else { return nil }
            self.file = file
        }
        md5 = Data(Insecure.MD5.hash(data: self.file)) // Xiaomi's file identifier
    }

    private func move(_ state: Step) {
        step = state
        revision += 1
    }
    func stop(_ reason: String) { if !step.terminal { move(.stopped(reason)) } }

    private func command(_ type: UInt64, _ subtype: UInt64, _ field: Int, _ inner: PBWriter) -> Data {
        var request = PBWriter()
        request.varint(1, type)
        request.varint(2, subtype)
        request.message(field, inner)
        return request.data
    }

    /// Returns at most one new command. Only accept messages for the current stage.
    func accept(_ message: PBMessage) -> Data? {
        guard !step.terminal, let type = message.varints[1] else { return nil }
        let sub = message.varints[2] ?? 0
        let face = message.message(6)
        let mass = message.message(24)
        if (type == 4 || type == 22), let status = message.varints[100], status != 0 {
            stop("CMD \(type)/\(sub) · \(status)")
            return nil
        }
        if type == 22, sub == 1, let control = mass?.message(3), control.blobs[3] == md5 {
            stop("22/1 · \(control.varints[1] ?? 0)")
            return nil
        }
        if type == 4, sub == 5, let result = face?.message(7), result.blobs[1] == Data(selected.id.utf8) {
            guard let code = result.varints[2], code == 2 || code == 3 else {
                stop("4/5 · \(result.varints[2] ?? 0)")
                return nil
            }
            if total > 0 && sent == total { move(.installed) }
            return nil
        }
        switch (step,type,sub) {
        case (.checking,2,2):
            guard let info = MiAuth.deviceInfo(message), info.model == Self.model, info.firmware == Self.firmware else {
                stop("M2552B1 · 3.201.026")
                return nil
            }
            move(.listing)
            var list = PBWriter()
            list.varint(1,4)
            list.varint(2,0)
            return list.data
        case (.listing,4,0):
            guard let raw = face?.blobs[1], let items = PBFields(raw) else { stop("4/0"); return nil }
            var installed: UInt64 = 0
            for entry in items.fields where entry.number == 1 {
                guard let item = PBMessage(entry.bytes), let id = item.blobs[1] else { stop("4/0"); return nil }
                if id == Data(selected.id.utf8) {
                    guard item.blobs[2] == Data(selected.title.utf8) else {
                        stop("ID · \(selected.id)")
                        return nil
                    }
                    if selected != .scores { move(.present); return nil }
                    installed = max(installed, item.varints[5] ?? 0)
                }
            }
            // The band compares the prepare request, but remembers the version from the file.
            // Change both before calculating the final transport identifier.
            if selected == .scores {
                let high = max(0x01_00_00, installed, lastScoreVersion)
                guard high < UInt32.max else { stop("Version"); return nil }
                let version = high + 1
                withUnsafeBytes(of: UInt32(version).littleEndian) { file.replaceSubrange(4..<8, with: $0) }
                scoreVersion = version
                md5 = Data(Insecure.MD5.hash(data: file))
            }
            var info = PBWriter()
            info.string(1,selected.id)
            info.varint(2,UInt64(file.count))
            info.varint(3,file[4..<8].reversed().reduce(0) { ($0 << 8) | UInt64($1) })
            var payload = PBWriter()
            payload.message(6,info)
            move(.preparing)
            return command(4,4,6,payload)
        case (.preparing,4,4):
            let reply = face?.message(9)
            if let reply {
                guard reply.blobs[1] == Data(selected.id.utf8), reply.varints[3, default:0] == 0 else {
                    stop("4/4 · ID / compression")
                    return nil
                }
                hint = reply.varints[4] ?? 0
            }
            guard let code = reply?.varints[2] ?? face?.varints[5] else { stop("4/4"); return nil }
            guard code == 0 else { stop("4/4 · \(code)"); return nil }
            var prepare = PBWriter()
            prepare.varint(1,16)
            prepare.bytes(2,md5)
            prepare.varint(3,UInt64(file.count))
            var payload = PBWriter()
            payload.message(1,prepare)
            move(.negotiating)
            return command(22,0,24,payload)
        case (.negotiating,22,0):
            guard let ack = mass?.message(2), let status = ack.varints[2] else { stop("22/0"); return nil }
            guard status == 0 else { stop("22/0 · \(status)"); return nil }
            guard ack.blobs[1] == md5, ack.varints[3,default:0] == 0, ack.varints[4,default:0] == 0 else {
                stop("22/0 · ID / resume")
                return nil
            }
            let limit = [ack.varints[5] ?? 0,hint,4096].first(where: { $0 != 0 })!
            guard limit >= 32 && limit <= 64512 else { stop("22/0 · MTU"); return nil }
            slice = Int(limit) - 6
            bytes = Self.envelope(file)
            total = (bytes.count + slice - 1) / slice
            move(.uploading(0))
        default: break
        }
        return nil
    }

    static func envelope(_ file: Data) -> Data {
        var data = Data([0,16])
        data.append(contentsOf: Insecure.MD5.hash(data: file))
        withUnsafeBytes(of: UInt32(file.count).littleEndian) { data.append(contentsOf: $0) }
        data.append(file)
        let crc = data.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count)) }
        withUnsafeBytes(of: UInt32(truncatingIfNeeded: crc).littleEndian) { data.append(contentsOf: $0) }
        return data
    }

    func next(seq: UInt8) -> Data? {
        guard case .uploading = step, sent < total, awaiting.count < Self.window else { return nil }
        let start = sent * slice
        sent += 1
        var payload = Data([2,1])
        for n in [total,sent] {
            withUnsafeBytes(of: UInt16(n).littleEndian) { payload.append(contentsOf: $0) }
        }
        payload.append(bytes[start..<min(start + slice,bytes.count)])
        awaiting.append(seq)
        return payload
    }

    func acknowledge(_ seq: UInt8) {
        guard case .uploading = step, let i = awaiting.firstIndex(of: seq) else { return }
        confirmed += i + 1
        awaiting.removeFirst(i + 1)
        retries = 0
        move(confirmed == total ? .confirming : .uploading(confirmed * 100 / total))
    }

    func retry(from seq: UInt8? = nil) -> [UInt8] {
        guard case .uploading = step, !awaiting.isEmpty else { return [] }
        let first = seq ?? awaiting[0]
        guard let i = awaiting.firstIndex(of: first) else { return [] }
        guard retries < 3 else { stop("ACK"); return [] }
        retries += 1
        revision += 1
        return Array(awaiting[i...])
    }
}
