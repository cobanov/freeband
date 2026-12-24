// Checks KeyLoader against synthetic Mi Fitness caches, KeyEntry against keys entered by hand, and KeyBackup.
// Build: swiftc ../../Freeband/Band/KeyStore.swift main.swift -o /tmp/kstest
import Foundation
import SQLite3

@objc(MHWFakeDevice) final class FakeDevice: NSObject, NSCoding {
    let name: String, key: String, mac: String
    init(_ name: String, _ key: String, _ mac: String) { self.name = name; self.key = key; self.mac = mac }
    func encode(with c: NSCoder) { c.encode(name, forKey: "name"); c.encode(key, forKey: "encryptKey"); c.encode(mac, forKey: "mac"); c.encode(42, forKey: "did") }
    init?(coder: NSCoder) { nil }
}

let hex = "00112233445566778899aabbccddeeff"
func check(_ label: String, _ keys: [BandKey], name: String) {
    precondition(keys.count == 1 && keys[0].hex == hex && keys[0].name == name && keys[0].data.count == 16, "\(label): \(keys)")
    print("OK", label, keys[0].masked)
}

// 1. custom class objects
let custom = try! NSKeyedArchiver.archivedData(withRootObject: [FakeDevice("Xiaomi Smart Band 10 Pro D9B9", "0x" + hex.uppercased(), "20:25:CC:78:D9:B9"), FakeDevice("Other", "nope", "")], requiringSecureCoding: false)
check("custom-class archive", KeyLoader.parseRegisterList(custom), name: "Xiaomi Smart Band 10 Pro D9B9")

// 2. NSDictionary with the key as 16 bytes of NSData
let keyData = Data((0..<16).map { UInt8($0 * 0x11) })
let dictArchive = try! NSKeyedArchiver.archivedData(withRootObject: [["name": "Band Dict", "encryptKey": keyData] as NSDictionary], requiringSecureCoding: false)
check("NSDictionary archive", KeyLoader.parseRegisterList(dictArchive), name: "Band Dict")

// 3. whole folder: region-specific entry stored in data/<filename>, not inline
let root = FileManager.default.temporaryDirectory.appendingPathComponent("mifit-\(UUID().uuidString)")
let cache = root.appendingPathComponent("MHWCahe/123/VirtualDevice_registerList")
try! FileManager.default.createDirectory(at: cache.appendingPathComponent("data"), withIntermediateDirectories: true)
try! custom.write(to: cache.appendingPathComponent("data/f1"))
var db: OpaquePointer?
sqlite3_open(cache.appendingPathComponent("manifest.sqlite").path, &db)
sqlite3_exec(db, "CREATE TABLE manifest (key text, filename text, size integer, inline_data blob, modification_time integer, last_access_time integer, extended_data blob, primary key(key)); INSERT INTO manifest(key, filename, size) VALUES ('registerList_sg', 'f1', \(custom.count)); INSERT INTO manifest(key, inline_data) VALUES ('other', x'00');", nil, nil, nil)
sqlite3_close(db)
check("folder, registerList_sg in data/ file", try! KeyLoader.load(from: root), name: "Xiaomi Smart Band 10 Pro D9B9")

// 4. diagnostics when nothing matches never include key material
sqlite3_open(cache.appendingPathComponent("manifest.sqlite").path, &db)
sqlite3_exec(db, "DELETE FROM manifest WHERE key LIKE 'registerList%';", nil, nil, nil)
sqlite3_close(db)
do { _ = try KeyLoader.load(from: root); preconditionFailure("expected failure") } catch {
    let message = error.localizedDescription
    precondition(!message.contains(hex) && message.contains("other"), message)
    print("OK diagnostics:", message)
}
try? FileManager.default.removeItem(at: root)

// 5. one band per MAC, a Pro name wins
let dupes = [BandKey(name: "Xiaomi Smart Band 10", mac: "20:25:CC:78:D9:B9", hex: String(repeating: "a", count: 32)),
             BandKey(name: "Xiaomi Smart Band 10 Pro   ", mac: "20:25:cc:78:d9:b9", hex: String(repeating: "b", count: 32)),
             BandKey(name: "Xiaomi Smart Band 10", mac: "AA:BB:CC:DD:8F:89", hex: String(repeating: "c", count: 32)),
             BandKey(name: "Xiaomi Smart Band 10", mac: "AA:BB:CC:DD:8F:89", hex: String(repeating: "d", count: 32))]
let groups = BandKey.groupedByBand(dupes)
precondition(groups.count == 2 && groups[0].count == 2 && groups[1].count == 2, "\(groups)")
precondition(BandKey.bestName(groups[0]) == "Xiaomi Smart Band 10 Pro", BandKey.bestName(groups[0]))
print("OK grouping by MAC:", groups.map { "\(BandKey.bestName($0)) ×\($0.count)" })

// 6. a key entered by hand: every way it can be written gives the same 32 digits
for text in [hex, hex.uppercased(), "0x" + hex, "0X" + hex.uppercased(), "  \(hex)\r\n",
             "0011 2233 4455 6677\n8899 aabb ccdd eeff", "\u{00A0}\(hex)\t"] {
    precondition((try? KeyEntry.key(from: text)) == hex, "refused a good key")
}
precondition(BandKey(hex: try! KeyEntry.key(from: "0x" + hex.uppercased())).data == keyData)
print("OK entered keys")

// 7. bad input is refused with its reason, and the message doesn't repeat it
let refusals: [(String, KeyEntry.Problem)] = [
    ("", .empty), (" \n", .empty), ("0x", .empty),
    (String(hex.dropLast()), .length(31)), (hex + "0", .length(33)), (hex + hex, .length(64)),
    ("g" + hex.dropFirst(), .notHex), ("\u{FF10}" + hex.dropFirst(), .notHex), (hex + ",", .notHex),
    ("00:11:22:33", .notHex), ("https://example.com", .notHex),
]
for (text, expected) in refusals {
    do { _ = try KeyEntry.key(from: text); preconditionFailure("accepted bad input, expected \(expected)") } catch {
        precondition(error as? KeyEntry.Problem == expected, "expected \(expected), got \(error)")
        let message = error.localizedDescription
        precondition(!message.isEmpty && (text.count < 5 || !message.contains(text)), message)
    }
}
print("OK refused keys:", KeyEntry.Problem.length(31).localizedDescription)

// 8. the end of the band's Bluetooth name, from the whole name or alone
let names: [(String, String?)] = [
    ("Xiaomi Smart Band 10 5E6F", "5E6F"), ("XiaomiWatchS1Active 5e6f ", "5E6F"), ("5e6f", "5E6F"),
    ("Xiaomi Smart Band 10", nil), ("Xiaomi Smart Band", nil), ("5E6", nil), ("AA5E6F", nil), ("5E6G", nil), ("", nil),
]
for (name, expected) in names {
    precondition(KeyEntry.suffix(from: name) == expected, "suffix of \(name)")
}
for name in ["Xiaomi Smart Band 10 5E6F", "XiaomiWatchS1Active 5E6F", "Redmi Watch 5 Active 5E6F"] {
    precondition(KeyEntry.name(from: " \(name)\n") == name, "name of \(name)")
}
for text in ["5E6F", "", hex, "0011 2233 4455 6677 8899 aabb ccdd eeff"] {
    precondition(KeyEntry.name(from: text).isEmpty, "a key or an ending became a band's name")
}
print("OK band names and their endings")

// 9. a key printed or dumped by mistake stays masked
let secret = BandKey(name: "Xiaomi Smart Band 10 5E6F", mac: "5E6F", hex: hex)
var dumped = ""
dump([secret], to: &dumped)
for text in ["\(secret)", "\([secret])", String(reflecting: secret), dumped] {
    precondition(!text.contains(hex) && text.contains(hex.suffix(4)), "a printed key isn't masked")
}
precondition(secret.macSuffix == "5E6F")
print("OK printed keys are masked")

// 10. a key the band refused gives way to the next one added; a stored or working key never does
let (typo, good, old) = (String(repeating: "a", count: 32), String(repeating: "b", count: 32), String(repeating: "d", count: 32))
let (bandA, bandB) = (UUID(), UUID())
var unproven = UnprovenKeys()
precondition(unproven.adding([typo], to: [], for: bandA) == [typo])
precondition(unproven.adding([good], to: [typo], for: bandA) == [typo, good], "dropped a key the band hadn't refused")
unproven = UnprovenKeys()
_ = unproven.adding([typo], to: [], for: bandA)
unproven.refuse([typo], for: bandA)
precondition(unproven.adding([good], to: [typo], for: bandB) == [typo, good], "a refusal by one band changed another")
precondition(unproven.adding([good.uppercased()], to: [typo], for: bandA) == [good], "kept a refused key")
unproven.accept(good, for: bandA)
unproven.refuse([good], for: bandA)
precondition(unproven.adding([typo], to: [good], for: bandA) == [good, typo], "dropped a key that had worked")
unproven = UnprovenKeys()
_ = unproven.adding([typo], to: [old], for: bandA)
unproven.refuse([old, typo], for: bandA)
precondition(unproven.adding([good], to: [old, typo], for: bandA) == [old, good], "dropped a key from before, or kept the refused one")
_ = unproven.adding([typo], to: [], for: bandB)
unproven.refuse([typo], for: bandB)
precondition(unproven.adding([typo], to: [typo], for: bandB) == [typo], "lost a key entered twice")
unproven.refuse([typo], for: bandB)
precondition(unproven.adding([good], to: [typo], for: bandB) == [good], "kept a key refused twice")
print("OK refused keys give way")

// 11. a backup is one readable line that names the band
let hex2 = String(repeating: "c", count: 32)
let line = "Freeband key for Xiaomi Smart Band 10 5E6F: \(hex)"
let written: [(String, String?, [String], String)] = [
    ("Xiaomi Smart Band 10 5E6F", "5E6F", [hex], line),
    ("Xiaomi Smart Band 10", "5E6F", [hex], line),
    ("Xiaomi Smart Band 10  5e6f", "5E6F", [hex, hex2], "Freeband key for Xiaomi Smart Band 10 5e6f: \(hex) \(hex2)"),
    ("Band: mine", "5E6F", [hex], "Freeband key for Band mine 5E6F: \(hex)"),
    ("", "5E6F", [hex], "Freeband key for 5E6F: \(hex)"),
    ("Xiaomi Smart Band 10", nil, [hex], "Freeband key for Xiaomi Smart Band 10: \(hex)"),
    ("", nil, [hex], "Freeband key: \(hex)"),
]
for (name, suffix, keys, expected) in written {
    let text = KeyBackup.text(name: name, suffix: suffix, keys: keys)
    precondition(text == expected, "backup of \(name): \(text)")
    let back = try! KeyBackup.keys(from: text)!
    precondition(back.map(\.hex) == keys && back.allSatisfy { $0.macSuffix == suffix }, "reading back \(name)")
}
precondition(try! KeyBackup.keys(from: line)! == [BandKey(name: "Xiaomi Smart Band 10 5E6F", mac: "5E6F", hex: hex)])
print("OK backups:", KeyBackup.text(name: "Xiaomi Smart Band 10", suffix: "5E6F", keys: [String(repeating: "0", count: 32)]))

// 12. what a notes app or a mail does to the line doesn't matter
for text in [line.uppercased(), line.lowercased(), "  \(line)\r\n", "Band key, Dec\n\n\(line)\n",
             line.replacingOccurrences(of: " ", with: "\u{00A0}"),
             line.replacingOccurrences(of: " ", with: "\n"),
             "Freeband key for Xiaomi Smart\nBand 10 5E6F:\n0011223344556677\n8899aabbccddeeff"] {
    let back = try! KeyBackup.keys(from: text)
    precondition(back?.count == 1 && back?[0].hex == hex && back?[0].macSuffix == "5E6F", "refused a good backup")
}
print("OK backups after a notes app")

// 13. a cut or extended backup is refused without repeating it, and a bare key isn't a backup
for text in [String(line.dropLast()), line + "0", line + " " + String(hex2.dropLast()), "Freeband key for Xiaomi Smart Band 10 5E6F:",
             line + "\nsaved in December", String(line.dropLast()) + "g", line + "," + hex2] {
    do { _ = try KeyBackup.keys(from: text); preconditionFailure("accepted a damaged backup") } catch {
        precondition(error as? KeyBackup.Problem == .damaged, "\(error)")
        precondition(!error.localizedDescription.contains(hex.prefix(8)), "a refusal repeats the key")
    }
}
for text in ["", hex, "0x" + hex, "Xiaomi Smart Band 10 5E6F", "Freeband key"] {
    precondition(try! KeyBackup.keys(from: text) == nil, "not a backup")
}
print("OK damaged backups:", KeyBackup.Problem.damaged.localizedDescription)
