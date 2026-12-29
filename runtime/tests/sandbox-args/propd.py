# propd.py: the property service of stub.sh: says what is set (bionic's PROP_MSG_SETPROP2)
import socket, struct
s = socket.socket(socket.AF_UNIX)
s.bind('/dev/socket/property_service')
s.listen(8)
while True:
    c = s.accept()[0].makefile('rwb')
    text = lambda: c.read(struct.unpack('=I', c.read(4))[0]).decode()
    assert c.read(4) == struct.pack('=I', 0x20001)
    print(text(), text(), sep='=', flush=True)
    c.write(bytes(4))
    c.flush()
