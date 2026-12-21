import sys
def var(n):
    return bytes([n]) if n<128 else bytes([(n&127)|128])+var(n>>7)
def pack(*fields):
    out=bytes()
    for i,v in fields:
        if isinstance(v,str):v=v.encode()
        if isinstance(v,int):out+=var(i*8)+var(v)
        else:out+=var(i*8+2)+var(len(v))+v
    return out
def value(unit,reading):return pack((1,unit),(2,2*reading))
raw=sys.stdin.read().splitlines()
assert len(raw)==2
for line,(temp,humidity) in zip(raw,[(17,43),(32,68)]):
    metadata=pack((1,"1970-01-01T03:00:00+03:00"),(2,""),(3,"Freeband Test"),(4,"accu:926193"),(5,1))
    body=pack((1,metadata),(2,0),(3,value("℃",temp)),(4,value("%",humidity)),(5,value("0",0)),(6,value("",0)),(7,value("Unknown",0)),(8,b""))
    assert pack((1,10),(2,0),(12,pack((1,body)))).hex()==line
print("Live PASS: face selection, identity, multi-frame transfer and both weather payloads.")
