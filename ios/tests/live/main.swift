import Foundation
import CryptoKit

let live = try Data(contentsOf: URL(fileURLWithPath: "../../Freeband/Resources/FreebandLive.face"))
let tap = try Data(contentsOf: URL(fileURLWithPath: "../../Freeband/Resources/FreebandTap.face"))
precondition(TapTransfer(tap, selected: .live) == nil)
precondition(TapTransfer(live, selected: .tap) == nil)
let transfer = TapTransfer(live, selected: .live)!
func pb(_ f: (inout PBWriter)->Void) -> PBWriter { var w = PBWriter(); f(&w); return w }
func reply(_ type: UInt64, _ sub: UInt64, _ field: Int, _ payload: PBWriter) -> PBMessage {
    PBMessage(pb{ $0.varint(1,type);$0.varint(2,sub);$0.message(field,payload) }.data)!
}
let identity = pb { $0.string(2,"3.201.026"); $0.string(4,"M2552B1") }
let probe = reply(2,2,4,pb { $0.message(3,identity) })
let id = Data("167287613".utf8)
precondition(transfer.accept(probe) != nil)
let existing = pb { $0.string(1,"167287612"); $0.string(2,"Freeband Tap") }
let listing = pb { $0.message(1,existing) }
let offer = transfer.accept(reply(4,0,6,pb { $0.message(1,listing) }))!
precondition(PBMessage(offer)?.message(6)?.message(6)?.blobs[1] == id)
let ack = pb { $0.bytes(1,Data(Insecure.MD5.hash(data: live))); $0.varint(2,0); $0.varint(5,2048) }
_=transfer.accept(reply(4,4,6,pb{$0.varint(5,0)}))
_=transfer.accept(reply(22,0,24,pb{$0.message(2,ack)}))
var n: UInt8 = 5
var payload = Data()
while let chunk = transfer.next(seq:n) { payload.append(chunk.dropFirst(6)); transfer.acknowledge(n); n &+= 1 }
precondition(transfer.step == .confirming && payload.dropFirst(22).dropLast(4) == live)
let result = pb { $0.bytes(1,id); $0.varint(2,2) }
_=transfer.accept(reply(4,5,6,pb{$0.message(7,result)}))
precondition(transfer.step == .installed)
let city = LiveCity(key: "accu:926193", name: "Freeband Test")
let alternative = LiveCity(key: "accu:123", name: "Test B")
let entry = pb { $0.string(1,alternative.key); $0.string(2,alternative.name) }
let testEntry = pb { $0.string(1,city.key); $0.string(2,city.name) }
func lookup(_ data: PBWriter) -> LiveCity.Lookup {
    LiveCity.lookup(reply(10,5,12,pb { $0.message(4,data) }))
}
precondition(LiveCity.query == Data([8,10,16,5]))
precondition(lookup(pb { $0.message(1,entry); $0.message(1,testEntry) }) == .found(alternative))
precondition(lookup(PBWriter()) == .empty)
precondition(lookup(pb { $0.message(1,PBWriter()) }) == .invalid)
precondition(LiveCity.lookup(reply(10,5,12,PBWriter())) == .invalid)
precondition(LiveCity.lookup(PBMessage(pb { $0.varint(1,10); $0.varint(2,5); $0.varint(100,1) }.data)!) == .error(1))
precondition(LiveCity.lookup(probe) == .invalid)
let sent = PBMessage(LiveSample.first.command(at: Date(), city: alternative))!
let meta = sent.message(12)!.message(1)!.message(1)!
precondition(meta.blobs[3] == Data(alternative.name.utf8) && meta.blobs[4] == Data(alternative.key.utf8))
for s in LiveSample.allCases {
    let cmd = s.command(at: Date(timeIntervalSince1970:0), zone:TimeZone(secondsFromGMT:10800)!, city: city)
    print(cmd.map { String(format:"%02x",$0) }.joined())
}
