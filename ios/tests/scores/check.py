from pathlib import Path
import hashlib, struct, sys, zlib

template = Path("../../Freeband/Resources/FreebandScores.face").read_bytes()
tag = b"FBS1:---:---:00000000"
assert template.count(tag) == 1
for pair in (b"004:091", b"100:000", b"---:100", b"007:---"):
    output = template.replace(tag, b"FBS1:" + pair + b":01010300")
    frame = bytes([0, 16]) + hashlib.md5(output).digest() + struct.pack("<I", len(output)) + output
    frame += struct.pack("<I", zlib.crc32(frame))
    assert sys.stdin.buffer.read(len(frame)) == frame
assert not sys.stdin.buffer.read()
print("PASS: score template, one install, three replacements, missing values, boundaries, collision, full frame bytes.")
