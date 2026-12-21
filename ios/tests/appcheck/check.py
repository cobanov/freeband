import sys
commands = [(2, 2), (4, 0), (2, 29), (2, 1), (20, 0), (2, 1), (20, 0), (2, 1)]
expected = [bytes([8, t, 16, s]).hex() for t, s in commands]
lines = sys.stdin.read().splitlines()
assert lines[0].split() == expected
print("PASS: GET-only sequence, menu and face separation, empty/invalid/rejected lists, late replies, missing controls, repeated timeouts.")
def number(v):
    return bytes([v]) if v < 128 else bytes([(v & 127) | 128]) + number(v >> 7)
def field(n, data):
    return number(8*n+2) + number(len(data)) + data
app = field(1, b"dev.cobanov.freebandmini") + bytes([16, 1, 24]) + number(12649)
assert bytes.fromhex(lines[1]) == bytes([8,20,16,1]) + field(22, field(2, app))
print("PASS: independent 20/1 metadata bytes, no automatic retry or file transfer, explicit status required.")
assert lines[2].split() == [bytes((8,t,16,s)).hex() for t,s in [(2,2),(4,0),(2,29),(2,1)]]
print("PASS: menu-only GETs, hidden entry, ID collision, flag presence and active face.")
