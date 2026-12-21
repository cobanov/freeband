import Foundation
import CryptoKit

let data = try Data(contentsOf: URL(fileURLWithPath: "../../Freeband/Resources/FreebandTap.face"))
let digest = Data(Insecure.MD5.hash(data: data))
let id = TapTransfer.id
func make(_ fields: (inout PBWriter) -> Void) -> PBWriter {
    var w = PBWriter(); fields(&w); return w
}
func msg(_ type: UInt64, _ sub: UInt64, _ field: Int, _ body: PBWriter) -> PBMessage {
    PBMessage(make { $0.varint(1,type); $0.varint(2,sub); $0.message(field,body) }.data)!
}
func info(_ model: String = "M2552B1", _ fw: String = "3.201.026") -> PBMessage {
    let fields = make { $0.string(2,fw); $0.string(4,model) }
    return msg(2,2,4,make { $0.message(3,fields) })
}
func list(_ names: [(String,String)] = []) -> PBMessage {
    let items = make { p in
        for pair in names { p.message(1,make{ $0.string(1,pair.0); $0.string(2,pair.1) }) }
    }
    return msg(4,0,6,make { $0.message(1,items) })
}
func prepare(_ status: UInt64 = 0, hint: UInt64? = nil) -> PBMessage {
    if let hint {
        let fields = make { $0.string(1,id); $0.varint(2,status); $0.varint(4,hint) }
        return msg(4,4,6,make { $0.message(9,fields) })
    }
    return msg(4,4,6,make { $0.varint(5,status) })
}
func mass(_ size: UInt64, _ resume: UInt64 = 0, _ hash: Data = digest) -> PBMessage {
    let ack = make { $0.bytes(1,hash); $0.varint(2,0); $0.varint(4,resume); $0.varint(5,size) }
    return msg(22,0,24,make { $0.message(2,ack) })
}
func result(_ name: String, _ code: UInt64) -> PBMessage {
    let fields = make { $0.string(1,name); $0.varint(2,code) }
    return msg(4,5,6,make { $0.message(7,fields) })
}
func prepared() -> TapTransfer {
    let t=TapTransfer(data)!
    precondition(t.accept(info()) == Data([8,4,16,0]))
    let fields=PBMessage(t.accept(list())!)!.message(6)!.message(6)!
    precondition(fields.blobs[1]==Data(id.utf8) && fields.varints[2]==735208 && fields.varints[3]==0)
    return t
}
func hex(_ bytes: Data) -> String { bytes.map {String(format: "%02x",$0)}.joined() }
func rejected(_ t: TapTransfer) {
    guard case .stopped = t.step else { fatalError("unexpected \(t.step)") }
}
precondition(TapTransfer(Data(data.dropLast())) == nil)
var changed = data; changed[500] ^= 1; precondition(TapTransfer(changed)==nil)
for bad in [info("M2402B1"),info("M2552B1","3.201.016")] {
    let t=TapTransfer(data)!; _=t.accept(bad); rejected(t)
}
let existing=TapTransfer(data)!
_=existing.accept(info());_=existing.accept(list([("1","Clock"),(id,"Freeband Tap"),("3","Time")]))
precondition(existing.step == .present)
let conflict=TapTransfer(data)!
_=conflict.accept(info());_=conflict.accept(list([(id,"Other")]))
rejected(conflict)
let refused=prepared();_=refused.accept(prepare(3));rejected(refused)
for invalid in [mass(4096,17),mass(0,0,Data()),mass(1),mass(UInt64.max)] {
    let t=prepared();_=t.accept(prepare());_=t.accept(invalid);rejected(t)
}
let retry=prepared();_=retry.accept(prepare(hint:512));_=retry.accept(mass(0))
precondition(retry.slice==506)
for s:UInt8 in [254,255,0,1] {precondition(retry.next(seq:s) != nil)}
precondition(retry.next(seq:2) == nil)
precondition(retry.retry(from:255)==[255,0,1])
retry.acknowledge(0);retry.acknowledge(254);precondition(retry.confirmed==3)
for _ in 0..<3 {precondition(retry.retry()==[1])}
precondition(retry.retry().isEmpty); rejected(retry)
for size: UInt64 in [256,4096,0,64512] {
    let t=prepared()
    let ask=t.accept(prepare())!
    precondition(PBMessage(ask)!.message(24)!.message(1)!.blobs[2]==digest)
    _=t.accept(mass(size))
    var seq:UInt8=250
    var body=Data()
    while t.sent<t.total {
        let part=t.next(seq:seq)!
        let u16 = { (i: Int) in Int(part[i])+256*Int(part[i+1]) }
        precondition(part.prefix(2)==Data([2,1]) && u16(2)==t.total && u16(4)==t.sent)
        body.append(part.dropFirst(6))
        if t.sent%4==0 || t.sent==t.total { t.acknowledge(seq) }
        seq &+= 1
    }
    precondition(t.step == .confirming)
    _=t.accept(result("other",2));precondition(t.step == .confirming)
    _=t.accept(result(id,size==0 ? 1:2))
    if size==0 {rejected(t)} else {precondition(t.step == .installed)}
    print(hex(Data(SHA256.hash(data:body))), t.total, t.slice)
}
