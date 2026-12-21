from pathlib import Path
import hashlib, struct, sys, zlib

template = Path("../../Freeband/Resources/FreebandScores.face").read_bytes()
tag = b"FBS1:---:---:00000000"
assert template.count(tag) == 1
for pair, version in zip((b"004:091", b"100:000", b"---:100", b"007:---"), (0x010001, 0x020310, 0x020311, 0x020312)):
    output = template.replace(tag, b"FBS1:" + pair + b":01010300")
    output = output[:4] + struct.pack("<I", version) + output[8:]
    frame = bytes([0, 16]) + hashlib.md5(output).digest() + struct.pack("<I", len(output)) + output
    frame += struct.pack("<I", zlib.crc32(frame))
    assert sys.stdin.buffer.read(len(frame)) == frame
assert not sys.stdin.buffer.read()
print("PASS: score template, one install, three replacements, missing values, boundaries, collision, full frame bytes.")
