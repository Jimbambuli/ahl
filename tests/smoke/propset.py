#!/usr/bin/python3 -I
"""Sets a system property as bionic's __system_property_set does (PROP_MSG_SETPROP2 on /dev/socket/property_service:
the command, the name's and the value's lengths and bytes; the answer is the property service's result, 0 = set) and
prints that result. For a test's process in the world's sandbox, which has no setprop (tests/smoke/zygend.sh).
usage: propset.py NAME VALUE"""
import socket, struct, sys

PROP_MSG_SETPROP2 = 0x00020001
name, value = (a.encode() for a in sys.argv[1:3])
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect('/dev/socket/property_service')
s.sendall(struct.pack('<II', PROP_MSG_SETPROP2, len(name)) + name + struct.pack('<I', len(value)) + value)
print(struct.unpack('<I', s.recv(4))[0])
