# tunhold.py IFACE: holds the TUN device IFACE open as a VPN program does (carrier up while attached), dropping what the kernel routes into it; for vpn.sh.
import fcntl, os, struct, sys
fd = os.open("/dev/net/tun", os.O_RDWR)
fcntl.ioctl(fd, 0x400454ca, struct.pack("16sH", sys.argv[1].encode(), 0x0001 | 0x1000))   # TUNSETIFF, IFF_TUN | IFF_NO_PI
print("holding " + sys.argv[1], flush=True)
while True:
    os.read(fd, 65536)
