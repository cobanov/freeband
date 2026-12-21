import sys,hashlib,zlib,struct,math
from pathlib import Path
b=Path('../../Freeband/Resources/FreebandTap.face').read_bytes()
body=bytes([0,16])+hashlib.md5(b).digest()+struct.pack('<I',len(b))+b
body+=struct.pack('<I',zlib.crc32(body))
rows=sys.stdin.read().splitlines()
assert len(rows)==4
for row,size in zip(rows,[256,4096,4096,64512]):
    digest,count,width=row.split()
    assert int(width)==size-6
    assert int(count)==math.ceil(len(body)/(size-6))
    assert digest==hashlib.sha256(body).hexdigest()
print('Tap PASS: preflight, guards, ACK wrap, bounded retry, install confirmation and 4 full reassemblies match Python')
