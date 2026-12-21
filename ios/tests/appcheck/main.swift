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
var preparation = AppSupportCheck(prepareMini: true)
for answer in [device, faces, menu, power] { preparation.receive(answer) }
precondition(preparation.step == .prepare)
let request = preparation.request!
preparation.sent(17)
preparation.receipt(17)
preparation.receive(empty)
precondition(preparation.step == .prepare)
print(request.map { String(format:"%02x",$0) }.joined())
for status in [0,1,3,6,255] {
    var test = preparation
    test.receive(reply(20,1,22,3,pb { $0.varint(1,UInt64(status)) }))
    precondition(test.apps == (status == 0 ? "ready" : "refused-\(status)"))
    precondition(test.request == MiAuth.batteryCommand())
    test.receive(power)
    precondition(test.ended && test.request == nil)
}
preparation.timeout()
precondition(preparation.step == .after)
preparation.receive(power)
precondition(preparation.ended && preparation.apps == "silent" && preparation.attempts == 1 && preparation.controls == 2)

// A candidate ID is weaker than an exact name. The presence flag is not a boot guarantee.
func tapMenuItem(_ id: String, _ name: String, hidden: Bool = false, flag: Bool = false) -> PBWriter {
    pb { $0.string(1,id); $0.string(2,name); $0.bool(3,hidden); $0.bool(4,flag) }
}
let syntheticMenu = reply(2,29,4,10,pb {
    $0.message(1,tapMenuItem("206","Unrelated",flag:true))
    $0.message(1,tapMenuItem("different","Freeband Tap",flag:false))
    $0.message(1,tapMenuItem("dev.cobanov.freeband.tap","Translated",hidden:true,flag:false))
})
let activeFace = reply(4,0,6,1,pb {
    $0.message(1,pb { $0.string(1,"167287612"); $0.string(2,"Freeband Tap"); $0.varint(3,0) })
    $0.message(1,pb { $0.string(1,"167287614"); $0.string(2,"Freeband Scores"); $0.varint(3,1) })
})
var tapOnly = AppSupportCheck(prepareMini: true, menuOnly: true)
var tapFrames = [String]()
for answer in [device,activeFace,syntheticMenu,power] {
    tapFrames.append(tapOnly.request!.map { String(format:"%02x",$0) }.joined())
    tapOnly.receive(answer)
}
print(tapFrames.joined(separator: " "))
precondition(tapOnly.ended && tapOnly.attempts == 0 && tapOnly.tapPosition == 3 && tapOnly.controls == 1)
precondition(tapOnly.currentIsScores == true && tapOnly.currentIsTap == false && tapOnly.tapFace)
precondition(tapOnly.tapMenu && tapOnly.tapIdentity == "package" && tapOnly.tapHidden == true)
precondition(tapOnly.flaggedCount == 1 && tapOnly.tapField4 == false && !tapOnly.summary.contains("Translated"))
var justID = AppSupportCheck(menuOnly: true)
justID.receive(device); justID.receive(faces)
justID.receive(reply(2,29,4,10,pb { $0.message(1,tapMenuItem("0xce","Different")) }))
precondition(justID.tapIdentity == "candidate" && !justID.tapMenu)
var quiet = AppSupportCheck(menuOnly: true)
quiet.receive(device); quiet.timeout(); quiet.timeout()
precondition(quiet.request == MiAuth.batteryCommand() && !quiet.validMenu)
quiet.receive(power)
precondition(quiet.ended && quiet.attempts == 0)
var observe = AppSupportCheck(prepareMini: true, observe: true)
for answer in [device,activeFace,syntheticMenu,power] { observe.receive(answer) }
precondition(observe.step == .observing && observe.request == nil && observe.attempts == 0)
observe.receive(power)
precondition(observe.step == .observing && !observe.ended)
var expired = observe
expired.timeout()
precondition(expired.error == "timeout-observing" && expired.ended)
observe.stop("disconnected")
precondition(observe.ended && observe.error == "disconnected" && observe.tapMenu && observe.currentIsScores == true)
