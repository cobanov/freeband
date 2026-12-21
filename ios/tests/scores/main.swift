import Foundation
import CryptoKit

// Synthetic data only. The Python harness recomputes the complete transfer bytes.
let template = try Data(contentsOf: URL(fileURLWithPath: "../../Freeband/Resources/FreebandScores.face"))
let id = Data("167287614".utf8)
func pb(_ f: (inout PBWriter) -> Void) -> PBWriter { var w = PBWriter(); f(&w); return w }
func reply(_ type: UInt64, _ sub: UInt64, _ field: Int, _ payload: PBWriter) -> PBMessage {
    PBMessage(pb{ $0.varint(1,type); $0.varint(2,sub); $0.message(field,payload) }.data)!
}
let identity = pb { $0.string(2,"3.201.026"); $0.string(4,"M2552B1") }
let probe = reply(2,2,4,pb { $0.message(3,identity) })
func listed(_ name: String?, version: UInt64? = nil) -> PBMessage {
    var listing = PBWriter()
    listing.message(1, pb { $0.string(1,"167287612"); $0.string(2,"Freeband Tap") })
    if let name { listing.message(1,pb { $0.bytes(1,id); $0.string(2,name); $0.varint(3,1); if let version { $0.varint(5,version) } }) }
    return reply(4,0,6,pb { $0.message(1,listing) })
}
func snapshot(_ r: Int?, _ s: Int?) -> ScoreSnapshot? {
    ScoreSnapshot(recovery: r, sleep: s, at: Date(timeIntervalSince1970: 0), zone: TimeZone(secondsFromGMT: 3*3600)!)
}
precondition(snapshot(nil,nil) == nil && snapshot(101,0) == nil && snapshot(-1,50) == nil)
precondition(TapTransfer(template, selected: .scores) == nil)
let test = snapshot(4,91)!
var bad = template
bad[500] ^= 1
precondition(TapTransfer(bad, selected: .scores, scores: test) == nil)
let collision = TapTransfer(template, selected: .scores, scores: test)!
_ = collision.accept(probe)
precondition(collision.accept(listed("Unrelated")) == nil)
guard case .stopped = collision.step else { fatalError("must stop on collision") }
let overflow = TapTransfer(template, selected: .scores, scores: test)!
_ = overflow.accept(probe)
precondition(overflow.accept(listed("Freeband Scores", version: UInt64(UInt32.max))) == nil)
precondition(overflow.step == .stopped("Version"))
let listedRevisions: [UInt64?] = [nil, 0x02030F, nil, 0]
let expected: [UInt64] = [0x010001, 0x020310, 0x020311, 0x020312]
var last: UInt64 = 0
for (i, data) in [test, snapshot(100,0)!, snapshot(nil,100)!, snapshot(7,nil)!].enumerated() {
    let t = TapTransfer(template, selected: .scores, scores: data, lastScoreVersion: last)!
    precondition(t.accept(probe) != nil)
    let offer = t.accept(listed(i == 0 ? nil : "Freeband Scores", version: listedRevisions[i]))!
    let version = PBMessage(offer)!.message(6)!.message(6)!.varints[3]!
    precondition(version == expected[i] && version == t.scoreVersion)
    precondition(version > last && version > (listedRevisions[i] ?? 0))
    last = version
    precondition(PBMessage(offer)?.message(6)?.message(6)?.blobs[1] == id)
    let prep = t.accept(reply(4,4,6,pb { $0.varint(5,0) }))!
    let md5 = PBMessage(prep)!.message(24)!.message(1)!.blobs[2]!
    let ack = pb { $0.bytes(1,md5); $0.varint(2,0); $0.varint(5,2048) }
    _ = t.accept(reply(22,0,24,pb { $0.message(2,ack) }))
    var seq: UInt8 = 243
    var payload = Data()
    while let chunk = t.next(seq:seq) {
        payload.append(chunk.dropFirst(6))
        t.acknowledge(seq)
        seq &+= 1
    }
    precondition(t.step == .confirming)
    let result = pb { $0.bytes(1,id); $0.varint(2,2) }
    _ = t.accept(reply(4,5,6,pb { $0.message(7,result) }))
    precondition(t.step == .installed && payload[2..<18] == md5)
    FileHandle.standardOutput.write(payload)
}
