import Foundation

var checks = 0
func check(_ answer: Bool, _ name: String) {
    if !answer { print("FAIL", name); exit(1) }
    checks += 1
}
var summary = SummaryDelivery()
check(summary.begin(day: 10, lastAccepted: nil), "first submission")
check(!summary.begin(day: 10, lastAccepted: nil), "concurrent duplicate")
check(summary.finish(accepted: false) == nil, "denied or scheduling error")
check(summary.begin(day: 10, lastAccepted: 9), "same-day retry")
check(summary.finish(accepted: true) == 10, "persist accepted day")
check(!summary.begin(day: 10, lastAccepted: 10), "already accepted")
check(summary.begin(day: 11, lastAccepted: 10), "next day")
check(!SessionPolicy.owns(1, current: 2, busy: true), "stale expiration")
check(!SessionPolicy.owns(1, current: 1, busy: false), "already finished")
check(SessionPolicy.owns(1, current: 1, busy: true), "same task")
let band = UUID()
for flags in 0..<16 {
    let result = SessionPolicy.canShare(current: band, requested: flags & 1 > 0 ? band : UUID(),
        ready: flags & 2 > 0, v2: flags & 4 > 0, normal: flags & 8 > 0)
    check(result == (flags == 15), "reuse \(flags)")
}
check(!SessionPolicy.canShare(current: nil, requested: nil, ready: true, v2: true, normal: true), "no target")
for flags in 0..<8 {
    check(SessionPolicy.shortcutReady(busy: flags & 1 > 0, checking: flags & 2 > 0, cancelled: flags & 4 > 0)
          == (flags == 0), "shortcut \(flags)")
}
var receipt = MessageReceipt()
check(!receipt.receive(0), "nothing sent")
receipt.expect(255)
check(!receipt.receive(254), "other packet")
check(receipt.receive(255), "ack")
check(!receipt.receive(255), "duplicate")
receipt.expect(0)
check(!receipt.confirmed && !receipt.receive(255) && receipt.receive(0), "sequence wrap")
check(SharingState(bluetooth: false, authorized: true) == .offline, "stale permission while offline")
check(SharingState(bluetooth: true, authorized: nil) == .unknown, "not connected")
check(SharingState(bluetooth: true, authorized: false) == .unconfirmed, "no confirmation")
check(SharingState(bluetooth: true, authorized: true) == .authorized, "permission only")
print("PASS", checks)
