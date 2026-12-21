import Foundation

func pb(_ build: (inout PBWriter) -> Void) -> PBWriter { var w = PBWriter(); build(&w); return w }
func reply(_ t: UInt64,_ s: UInt64,_ outer: Int, _ inner: Int, _ data: PBWriter) -> PBMessage {
    PBMessage(pb { $0.varint(1,t); $0.varint(2,s); $0.message(outer,pb { $0.message(inner,data) }) }.data)!
}
let device = reply(2,2,4,3,pb { $0.string(2,"3.201.026"); $0.string(4,"M2552B1") })
let faces = reply(4,0,6,1,pb { $0.message(1,pb { $0.string(1,"167287612"); $0.string(2,"Freeband Tap") }) })
let menu = reply(2,29,4,10,pb { $0.message(1,pb { $0.string(1,"demo"); $0.string(2,"Freeband Tap"); $0.varint(3,1) }) })
let power = reply(2,1,4,2,pb { $0.message(1,pb { $0.varint(1,78) }) })
let empty = reply(20,0,22,1,PBWriter())
let listed = reply(20,0,22,1,pb { $0.message(1,pb {
    $0.string(1,"example.demo"); $0.bytes(2,Data([1,2,3])); $0.varint(3,1); $0.bool(4,true); $0.string(5,"Private")
}) })
let rejected = PBMessage(pb { $0.varint(1,20); $0.varint(2,0); $0.varint(100,1) }.data)!
let malformed = reply(20,0,22,1,pb { $0.message(1, PBWriter()) })
var check = AppSupportCheck()
var frames: [String] = []
func send() {
    let request = check.request!
    frames.append(request.map { String(format:"%02x",$0) }.joined())
    check.sent(UInt8(frames.count))
}
send(); check.receive(device); send(); check.receive(faces); send(); check.receive(menu)
send(); check.receive(power); send()
precondition(check.step == .list && check.matched && check.tapFace && check.tapMenu)
let base = check
for (payload, expected) in [(empty,"list-0"),(listed,"list-1"),(malformed,"reply-without-list"),(rejected,"error-1")] {
    var c = base
    c.receive(menu)
    precondition(c == base)
    c.receive(payload)
    precondition(c.step == .after && c.apps == expected)
    c.receive(power)
    precondition(c.ended && c.controls == 2 && !c.summary.contains("Private") && !c.summary.contains("demo"))
}
var late = base
late.timeout(); late.receive(listed); late.receive(power)
precondition(late.ended && late.apps == "list-1" && late.attempts == 1)
var failed = base
failed.timeout(); failed.timeout()
precondition(failed.error == "timeout-middle" && failed.ended)
var wrong = AppSupportCheck()
wrong.receive(reply(2,2,4,3,pb { $0.string(2,"3.201.016"); $0.string(4,"M2552B1") }))
precondition(wrong.ended && !wrong.matched && wrong.request == nil)
check.receipt(5); check.receipt(5); check.timeout(); send(); check.receive(power); send()
check.receipt(7); check.timeout(); send(); check.receive(power)
precondition(check.ended && check.apps == "silent" && check.controls == 3 && check.attempts == 2 && check.receipts == 2)
precondition(check.request == nil && check.error == nil)
print(frames.joined(separator: " "))
