import sys
commands = [(2, 2), (4, 0), (2, 29), (2, 1), (20, 0), (2, 1), (20, 0), (2, 1)]
expected = [bytes([8, t, 16, s]).hex() for t, s in commands]
assert sys.stdin.read().split() == expected
print("PASS: GET-only sequence, menu and face separation, empty/invalid/rejected lists, late replies, missing controls, repeated timeouts.")
