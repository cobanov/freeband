import Foundation

/// All callers run on the main actor. Settle only the day whose request was accepted.
struct SummaryDelivery {
    private(set) var pending: Int?

    mutating func begin(day: Int, lastAccepted: Int?) -> Bool {
        guard pending == nil, lastAccepted != day else { return false }
        pending = day
        return true
    }

    mutating func finish(accepted: Bool) -> Int? {
        defer { pending = nil }
        return accepted ? pending : nil
    }
}

/// Keeps a background expiration handler from stopping a later, unrelated session.
struct SessionPolicy {
    static func owns(_ token: Int, current: Int, busy: Bool) -> Bool {
        busy && token == current
    }

    static func canShare(current: UUID?, requested: UUID?, ready: Bool, v2: Bool, normal: Bool) -> Bool {
        normal && v2 && ready && current != nil && current == requested
    }

    static func shortcutReady(busy: Bool, checking: Bool, cancelled: Bool) -> Bool {
        !busy && !checking && !cancelled
    }
}

struct MessageReceipt {
    private var sequence: UInt8?
    private(set) var confirmed = false

    mutating func expect(_ value: UInt8) {
        sequence = value
        confirmed = false
    }

    mutating func receive(_ value: UInt8) -> Bool {
        guard sequence == value, !confirmed else { return false }
        confirmed = true
        return true
    }
}

enum SharingState: String {
    case offline, unknown, unconfirmed, authorized

    init(bluetooth: Bool, authorized: Bool?) {
        guard bluetooth else { self = .offline; return }
        switch authorized {
        case nil: self = .unknown
        case false?: self = .unconfirmed
        case true?: self = .authorized
        }
    }
}

/// The file-transfer deadline is independent of the sync's short pulse sample.
struct SyncPulse {
    static let budget: TimeInterval = 12
    static let grace: TimeInterval = 8
    enum Action { case wait, stopStream, finish, armGrace }
    private var ended = false
    private var waiting = false

    mutating func update(filesDone: Bool, valid: Bool = false, timedOut: Bool = false) -> Action {
        let wasEnded = ended
        if valid || timedOut { ended = true }
        if filesDone && ended { return .finish }
        if ended && !wasEnded { return .stopStream }
        if filesDone && !waiting {
            waiting = true
            return .armGrace
        }
        return .wait
    }
}

struct SharingConsent {
    let selected: UUID

    func mayRequest(connected: UUID, sharing: SharingState, foreground: Bool, busy: Bool) -> Bool {
        selected == connected && sharing == .unconfirmed && foreground && !busy
    }
}
