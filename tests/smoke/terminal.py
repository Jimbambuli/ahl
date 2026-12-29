# terminal.py: (outside.sh, in the sandbox of a command at the terminal) which of its input and output are a terminal, and whether something is typed into it
import errno, fcntl, os
tty = [os.isatty(n) for n in (0, 1)]
def error(f):
    try: f()
    except OSError as e: return errno.errorcode[e.errno]
    return "done"
both = "".join(str(int(t)) for t in tty)
if any(tty):
    fd = tty.index(True)
    print("terminal", both, "typed", error(lambda: fcntl.ioctl(fd, 0x5412, b"x")), "pasted", error(lambda: fcntl.ioctl(fd, 0x541c, b"\3")))
else: print("terminal", both, "none" if error(lambda: os.open("/dev/tty", os.O_RDWR)) != "done" else "but /dev/tty")
