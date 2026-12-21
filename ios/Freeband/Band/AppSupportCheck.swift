import Foundation

/// GETs by default. Only a separate developer launch may request Mini readiness. See docs/FREEBAND-APP-CHECK.md. Discard the item details immediately.
struct AppSupportCheck: Equatable {
    enum Step: String {
        case identity, faces, menu, before, list, middle, retry, prepare, after, observing, done
    }

    let prepareMini: Bool
    let menuOnly: Bool
    let observe: Bool
    init(prepareMini: Bool = false, menuOnly: Bool = false, observe: Bool = false) {
        self.observe = observe
        self.menuOnly = menuOnly || observe
        self.prepareMini = prepareMini && !menuOnly && !observe
    }
    private(set) var tapIdentity = "none"
    private(set) var tapPosition = 0
    private(set) var tapHidden: Bool?
    private(set) var tapField4: Bool?
    private(set) var flaggedCount = 0
    private(set) var currentIsTap: Bool?
    private(set) var currentIsScores: Bool?
    private(set) var validMenu = false

    private mutating func inspectMenu(_ entries: [PBMessage]) {
        validMenu = true
        let tag = "dev.cobanov.freeband.tap"
        let title = TrialFace.tap.title.lowercased()
        var best = 0
        for (index, item) in entries.enumerated() {
            if item.varints[4] == 1 { flaggedCount += 1 }
            func key(_ field: Int) -> String {
                guard let data = item.blobs[field], let s = String(data: data, encoding: .utf8) else { return "" }
                return s.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)).lowercased()
            }
            let id = key(1), label = key(2)
            let rank: Int
            if id == tag || label == tag { rank = 3 }
            else if label == title || id == title { rank = 2 }
            else if ["206", "0xce", "0x00ce"].contains(id) { rank = 1 }
            else { continue }
            guard rank > best else { continue }
            best = rank
            tapMenu = rank > 1
            tapIdentity = ["none", "candidate", "title", "package"][rank]
            tapPosition = index + 1
            tapHidden = item.varints[3].map { $0 != 0 }
            tapField4 = item.varints[4].map { $0 != 0 }
        }
    }
    private(set) var step = Step.identity
    private(set) var matched = false
    private(set) var tapFace = false
    private(set) var tapMenu = false
    private(set) var menu = "pending"
    private(set) var faces = "pending"
    private(set) var apps = "pending"
    private(set) var attempts = 0
    private(set) var receipts = 0
    private(set) var controls = 0
    private(set) var error: String?
    private var waiting: Set<UInt8> = []
    var ended: Bool { step == .done }

    var request: Data? {
        switch step {
        case .identity: return MiAuth.systemGet(2)
        case .faces: return Data([8,4,16,0])
        case .menu: return MiAuth.systemGet(29)
        case .before, .middle, .after: return MiAuth.batteryCommand()
        case .list, .retry: return Data([8,20,16,0])
        case .prepare:
            guard prepareMini else { return nil }
            var item = PBWriter()
            item.string(1, "dev.cobanov.freebandmini")
            item.varint(2, 1)
            item.varint(3, 12649)
            var app = PBWriter()
            app.message(2, item)
            var cmd = PBWriter()
            cmd.varint(1, 20)
            cmd.varint(2, 1)
            cmd.message(22, app)
            return cmd.data
        case .observing, .done: return nil
        }
    }

    mutating func sent(_ seq: UInt8) {
        if step == .list || step == .retry || step == .prepare {
            attempts += 1
            waiting.insert(seq)
        }
    }

    mutating func receipt(_ seq: UInt8) {
        if waiting.remove(seq) != nil { receipts += 1 }
    }

    mutating func stop(_ reason: String) {
        guard !ended else { return }
        error = reason
        step = .done
    }

    mutating func timeout() {
        switch step {
        case .faces: faces = "silent"; step = .menu
        case .menu: menu = "silent"; step = menuOnly ? .after : .before
        case .list: apps = "silent"; step = .middle
        case .retry, .prepare: apps = "silent"; step = .after
        case .done: break
        default: stop("timeout-" + step.rawValue)
        }
    }

    static func items(_ command: PBMessage, _ outer: Int, _ inner: Int) -> [PBMessage]? {
        guard let bytes = command.message(outer)?.blobs[inner], let fields = PBFields(bytes) else { return nil }
        var entries = [PBMessage]()
        for field in fields.fields where field.number == 1 {
            guard field.wire == 2, let entry = PBMessage(field.bytes), let key = entry.blobs[1], !key.isEmpty else { return nil }
            entries.append(entry)
        }
        return bytes.isEmpty || !entries.isEmpty ? entries : nil
    }

    /// An asynchronous notification must not advance the expected reply or reset its timeout.
    mutating func receive(_ c: PBMessage) {
        guard !ended, let type = c.varints[1] else { return }
        let sub = c.varints[2] ?? 0
        let status = c.varints[100] ?? 0
        if prepareMini, type == 20, sub == 1, attempts == 1, apps == "pending" || apps == "silent" {
            if status != 0 { apps = "error-\(status)" }
            else if let code = c.message(22)?.message(3)?.varints[1] {
                apps = code == 0 ? "ready" : "refused-\(code)"
            } else { apps = "reply-without-status" }
            if step == .prepare { step = .after }
            return
        }
        if !prepareMini, type == 20, sub == 0, attempts > 0, apps == "pending" || apps == "silent" {
            if status != 0 {
                apps = "error-\(status)"
            } else if let entries = Self.items(c,22,1), entries.allSatisfy({
                $0.blobs[2] != nil && $0.varints[3] != nil && $0.varints[4] != nil && $0.blobs[5] != nil
            }) {
                apps = "list-\(entries.count)"
            } else {
                apps = "reply-without-list"
            }
            if step == .list || step == .retry { step = .after }
            return
        }
        switch (step, type, sub) {
        case (.identity, 2, 2):
            guard status == 0, let device = MiAuth.deviceInfo(c),
                  device.model == TapTransfer.model, device.firmware == TapTransfer.firmware else {
                stop("identity")
                return
            }
            matched = true
            step = .faces
        case (.faces, 4, 0):
            if status == 0, let entries = Self.items(c,6,1) {
                faces = "list-\(entries.count)"
                if let current = entries.first(where: { $0.varints[3] == 1 }) {
                    currentIsTap = current.blobs[1] == Data(TrialFace.tap.id.utf8)
                    currentIsScores = current.blobs[1] == Data(TrialFace.scores.id.utf8)
                }
                tapFace = entries.contains { $0.blobs[1] == Data(TrialFace.tap.id.utf8) &&
                    $0.blobs[2] == Data(TrialFace.tap.title.utf8) }
            } else { faces = status == 0 ? "reply-without-list" : "error-\(status)" }
            step = .menu
        case (.menu, 2, 29):
            if status == 0, let entries = Self.items(c,4,10) {
                menu = "list-\(entries.count)"
                inspectMenu(entries)
            } else { menu = status == 0 ? "reply-without-list" : "error-\(status)" }
            step = menuOnly ? .after : .before
        case (.before, 2, 1), (.middle, 2, 1), (.after, 2, 1):
            guard status == 0, let level = MiAuth.batteryLevel(c), level <= 100 else { stop("control"); return }
            controls += 1
            switch step {
            case .before: step = prepareMini ? .prepare : .list
            case .middle: step = apps == "silent" ? .retry : .done
            case .after where observe && validMenu: step = .observing
            default: step = .done
            }
        default: break
        }
    }

    var summary: String {
        let done = ended ? "yes" : "no"
        if menuOnly {
            func flag(_ value: Bool?) -> String { value.map { $0 ? "1" : "0" } ?? "-" }
            return "mode=\(observe ? "watch" : "tap") done=\(done) step=\(step.rawValue) error=\(error ?? "none") match=\(matched) " +
                "faces=\(faces) tapFace=\(tapFace) activeTap=\(flag(currentIsTap)) activeScores=\(flag(currentIsScores)) " +
                "menu=\(menu) tap=\(tapIdentity) position=\(tapPosition) hidden=\(flag(tapHidden)) " +
                "flag4=\(flag(tapField4)) flagged=\(flaggedCount) controls=\(controls)"
        }
        return "mode=\(prepareMini ? "prepare" : "read") done=\(done) step=\(step.rawValue) error=\(error ?? "none") match=\(matched) " +
            "faces=\(faces) tapFace=\(tapFace) menu=\(menu) tapMenu=\(tapMenu) " +
            "quick=\(apps) attempts=\(attempts) acks=\(receipts) controls=\(controls)"
    }
}
