# rpcrace.py SOCKET ROUNDS [WAY]: test helper, a client of the broker's RPC server that breaks its session setup or the reference-count protocol (libbinder's RPC wire format spoken by hand). Each round must end with a fresh session getting its id ("... served"); exit 0 if every round did.
# WAYs: gone, killed, heldgone, heldclosed, heldjoined (client vanishes mid-setup); zero, pending (a release of nothing, a release while a oneway call waits), unheld (a call on a binder it released); hoard, hoardfds (oneway calls that wait for one never sent); other, full (session id misuse, connection limit 16 + 4); late, window, unread (the releases of binders the server let go of are not read), orphans (obituaries of binders that never come) (against ahl_rpcbinder serve, part devhal); callerpid NAME PID (the caller a forwarded oneway call names); replace NAME... (adds a service of each name, at the socket of a native service's uid); dial K (timing measurement only).
import array, errno, os, select, signal, socket, struct, sys, threading, time

VERSION, UNIX_FDS, INCOMING = 2, 1, 1   # RPC_WIRE_PROTOCOL_VERSION, FileDescriptorTransportMode::UNIX, RPC_CONNECTION_OPTION_INCOMING
TRANSACT, REPLY, DEC_STRONG, OBITUARY = 0, 1, 2, 3   # RPC_COMMAND_*
GET_ROOT, GET_MAX_THREADS, GET_SESSION_ID = 0, 1, 2   # RPC_SPECIAL_TRANSACT_*
PING, ONEWAY = 0x5f504e47, 1   # IBinder::PING_TRANSACTION, FLAG_ONEWAY
path, rounds = sys.argv[1], int(sys.argv[2]); ways = sys.argv[3:] or ["gone", "killed", "zero", "pending", "unheld", "other", "full", "heldgone", "heldclosed", "heldjoined", "hoard", "hoardfds"]
S_WAIT, S_LET, S_WAITING, S_OTHER, S_TAKE = 1, 2, 3, 4, 6   # ahl_rpcbinder serve: its root object's calls (IBinder::FIRST_CALL_TRANSACTION on)
CHECK_SERVICE, ADD_SERVICE = 3, 5   # IServiceManager.aidl: the third and the fifth method

def connect():
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.settimeout(60); s.connect(path); return s
def header(sid, options):   # RpcConnectionHeader and the session's id
    return struct.pack("<IBB8xH", VERSION, options, UNIX_FDS, len(sid)) + sid
def read(s, n):
    b = b""
    while len(b) < n:
        d = s.recv(n - len(b))
        if not d: raise EOFError("connection closed")
        b += d
    return b
def transact(s, address, code, flags=0, number=0, data=b""):   # RpcWireHeader, RpcWireTransaction and its parcel
    s.sendall(struct.pack("<II8x", TRANSACT, 40 + len(data)) + struct.pack("<QIIQI12x", address, code, flags, number, len(data)) + data)
def string16(t):   # Parcel::writeString16
    b = t.encode("utf-16-le") + b"\0\0"; return struct.pack("<i", len(t)) + b + bytes(-len(b) % 4)
def reply(s):   # the reply's status and parcel; the server's own commands before it (its dec strong) are passed over
    while True:
        command, size = struct.unpack("<II8x", read(s, 16)); body = read(s, size)
        if command == REPLY: return struct.unpack_from("<i", body)[0], body[20:]   # behind RpcWireReply
def release(s, address, amount):   # RpcDecStrong
    s.sendall(struct.pack("<II8x", DEC_STRONG, 16) + struct.pack("<QI4x", address, amount))
def session():   # a new session: its first connection and its id
    s = connect(); s.sendall(header(b"", 0)); read(s, 8)   # RpcNewSessionResponse
    s.sendall(b"cci\0" + bytes(4))   # RpcOutgoingConnectionInit
    transact(s, 0, GET_SESSION_ID); status, parcel = reply(s)
    n = struct.unpack_from("<i", parcel)[0] if len(parcel) >= 4 else -1   # a byte vector
    if status != 0 or n != 32: raise ValueError(f"session id: status {status} length {n}")
    return s, parcel[4:36]
def root(s):   # the address of the session's root object, which the server then counts as sent once
    transact(s, 0, GET_ROOT); status, parcel = reply(s)
    kind, address = struct.unpack_from("<iQ", parcel) if len(parcel) >= 12 else (0, 0)   # RpcFields::TYPE_BINDER, its address
    if status != 0 or kind != 1: raise ValueError(f"root object: status {status} type {kind}")
    return address
def ended(s):   # behind the releases the server still sends
    try:
        while True:
            command, size = struct.unpack("<II8x", read(s, 16)); read(s, size)
            if command != DEC_STRONG: return "data on the session"
    except (EOFError, ConnectionError): return "session ended"
    except OSError as e: return f"session not ended ({e})"

def gone():
    first, sid = session()
    c = connect(); c.shutdown(socket.SHUT_RD); c.sendall(header(sid, INCOMING))
    return ended(first)
def service(s, a, name):   # the address of a service, which the session then holds once
    # the interface token as the product's libbinder writes it over RPC: StrictMode policy, no work source, header 'SYST', descriptor
    token = struct.pack("<iii", 0, -1, 0x53595354) + string16("android.os.IServiceManager")
    transact(s, a, CHECK_SERVICE, data=token + string16(name)); status, parcel = reply(s)
    exception, kind = struct.unpack_from("<ii", parcel) if len(parcel) >= 8 else (-1, 0)
    if status != 0 or exception != 0 or kind != 1: raise ValueError(f"checkService: status {status} exception {exception} type {kind}")
    return struct.unpack_from("<Q", parcel, 8)[0]
def held(way):
    s, sid = session(); service(s, root(s), "device_config")
    keep = [joined(sid) for i in range(8)] if way == "heldjoined" else []
    c = connect()
    if way != "heldclosed": c.shutdown(socket.SHUT_RD); c.sendall(header(sid, INCOMING))
    else: c.sendall(header(sid, 0)); c.close()
    return ended(s)
def ping(s, a):
    transact(s, a, PING); return "answered" if reply(s)[0] == 0 else "refused"
def refcount(way):   # libbinder ignores a release of nothing, and a call that waits keeps its binder: the session ends with its last binder, not before
    s, _ = session(); a = root(s)
    if way == "zero":
        release(s, a, 0); r = ping(s, a)
        release(s, a, 1); return f"{r}, then {ended(s)}"
    transact(s, a, PING, ONEWAY, 5)   # waits at the server for the numbers before it
    ping(s, a); release(s, a, 1); r = ping(s, a)
    for i in range(5): transact(s, a, PING, ONEWAY, i)
    return f"{r}, then {ended(s)}"
def unheld():
    s, _ = session(); a = root(s); b = service(s, a, "device_config")
    held = ping(s, b); release(s, b, 1); rest = ping(s, a)
    transact(s, b, PING); return f"held {held}, released, the root {rest}, then {ended(s)}"
def hoard(fds):   # oneway calls behind a number that never comes: 1 MB each, or 250 descriptors each; the server holds them for their turn
    s, _ = session(); a = root(s); s.settimeout(5); null = os.open("/dev/null", os.O_RDWR); data = bytes(64 if fds else 1000000); k = 0
    try:
        while k < 16:
            body = struct.pack("<QIIQI12x", a, PING, ONEWAY, k + 1, len(data)) + data; head = struct.pack("<II8x", TRANSACT, len(body))
            if fds:
                try: s.sendmsg([head], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", [null] * 250))])
                except OSError as e:
                    if e.errno != errno.ETOOMANYREFS: raise
                    time.sleep(0.01); continue   # as many are on their way as this process may have open
                s.sendall(body)
            else: s.sendall(head + body)
            k += 1
        return ended(s)
    except ConnectionError: return "session ended"
    finally: os.close(null)
def further(sid, keep):   # a further connection of the session each way: "taken" when the server serves it, "refused" when it ends it
    r = []   # keep: the connections (one of a session that ends, ends the session)
    for options in (0, INCOMING):
        try:
            c = connect(); keep.append(c); c.sendall(header(sid, options))
            if options == 0: c.sendall(b"cci\0" + bytes(4)); transact(c, 0, GET_MAX_THREADS); reply(c)
            else: read(c, 8)   # the server's RpcOutgoingConnectionInit
            r.append("taken")
        except (EOFError, ConnectionError): r.append("refused")
    return " ".join(r)
def other():
    keep = []; first, sid = session(); own = further(sid, keep)
    rd, wr = os.pipe(); p = os.fork()
    if p == 0:
        try: os.write(wr, further(sid, keep).encode())
        finally: os._exit(0)
    os.close(wr); os.waitpid(p, 0); theirs = os.read(rd, 100).decode(); os.close(rd)
    transact(first, 0, GET_SESSION_ID); status, _ = reply(first)
    return f"own process: {own}, another process: {theirs}, session {'alive' if status == 0 else 'broken'}"
def full():
    keep = []; first, sid = session(); taken = refused = 0
    for i in range(25):
        try: c = connect(); keep.append(c); c.sendall(header(sid, INCOMING)); read(c, 8); taken += 1
        except (EOFError, ConnectionError): refused += 1
    transact(first, 0, GET_SESSION_ID); status, _ = reply(first)
    return f"taken {taken} refused {refused}, session {'alive' if status == 0 else 'broken'}"
def call(s, address, code, number=None):   # a call of the test server with a reply, its number as the parcel
    transact(s, address, code, data=b"" if number is None else struct.pack("<i", number)); status, parcel = reply(s)
    if status != 0: raise ValueError(f"call {code}: status {status}")
    return parcel
def binder(parcel):   # the address of the binder a reply holds
    kind, address = struct.unpack_from("<iQ", parcel) if len(parcel) >= 12 else (0, 0)
    if kind != 1: raise ValueError(f"binder: type {kind}")
    return address
def joined(sid):   # a further connection of the session for the client's calls, its thread at the server up
    c = connect(); c.sendall(header(sid, 0) + b"cci\0" + bytes(4)); transact(c, 0, GET_MAX_THREADS); reply(c); return c
def late(k):   # k: this round's first number (what the server lets go on stays so)
    s, sid = session(); a = root(s); second = joined(sid); third = joined(sid)
    x = binder(call(s, a, S_OTHER))
    transact(s, x, S_WAIT, data=struct.pack("<i", k)); transact(second, x, S_WAIT, data=struct.pack("<i", k + 1))
    if struct.unpack_from("<i", call(third, a, S_WAITING, 2))[0] != 2: raise ValueError("the two calls are not both in their handlers")
    call(third, a, S_LET, k); first, _ = reply(s)
    release(third, x, 1); call(third, a, PING)   # released; the call after it on this connection: the release is done
    call(third, a, S_LET, k + 1); last, _ = reply(second)   # the call that still runs kept the binder; with its end the binder is gone
    r = f"answered {first} {last}, the root {ping(third, a)}"
    transact(third, x, PING); return f"{r}, then {ended(third)}"
def window():   # the session's last binder is released on two connections at once, with more commands behind: they meet the state just ended, a moment before the shutdown
    s, sid = session(); a = root(s); second = joined(sid); n = 100
    for i in range(2 * n): x = binder(call(s, a, S_OTHER))
    release(s, a, 1); many = struct.pack("<II8xQI4x", DEC_STRONG, 16, x, 1) * (n + 20); go = threading.Barrier(2)
    def send(c):
        go.wait()
        try: c.sendall(many)
        except ConnectionError: pass   # the session ended
    t = threading.Thread(target=send, args=(second,)); t.start(); send(s); t.join()
    r = ended(second)
    return r if r != "session ended" else ended(s)
def give(s, a, stability, first, n, number=None):   # n binders of this side's, from number first on; number: as a oneway call, that one of the session's
    data = b"".join(struct.pack("<iQ", 1, 1 | (first + i) << 32) + stability for i in range(n))
    body = struct.pack("<QIIQI12x", a, S_TAKE, 0 if number is None else ONEWAY, number or 0, len(data)) + data + struct.pack(f"<{n}I", *range(0, len(data), len(data) // n))
    s.sendall(struct.pack("<II8x", TRANSACT, len(body)) + body)
def unread():
    s, sid = session(); transact(s, 0, GET_ROOT); status, parcel = reply(s); a = binder(parcel); stability = parcel[12:16]
    inc = connect(); inc.sendall(header(sid, INCOMING)); read(inc, 8); some, each = 20, 1000
    for i in range(some): give(s, a, stability, i * each, each, i)
    transact(s, a, PING); own = set(1 | i << 32 for i in range(some * each)); inc.settimeout(10); s.settimeout(10)
    for c in (s, inc):   # late, but it reads: every release is there, those before the answer on the call's own connection
        while own:
            command, size = struct.unpack("<II8x", read(c, 16)); body = read(c, size)
            if command == REPLY and c is s: break
            if command != DEC_STRONG: raise ValueError(f"command {command} of {size} bytes")
            own.discard(struct.unpack_from("<Q", body)[0])
    try:
        for i in range(some, 10 * some): give(s, a, stability, i * each, each, i)
    except ConnectionError: pass   # the session ended
    return f"{some * each} releases read late, then not: {ended(s)}"
def orphans():
    s, _ = session(); transact(s, 0, GET_ROOT); status, parcel = reply(s); a = binder(parcel); stability = parcel[12:16]; n = 1024
    for i in range(n + 1): s.sendall(struct.pack("<II8xQI4x", OBITUARY, 16, 1 | i << 32, 0))   # as many as are kept, and the one of a binder that comes
    give(s, a, stability, n, 1); status, parcel = reply(s); dead = struct.unpack_from("<i", parcel)[0]
    give(s, a, stability, n + 1, 1); status, parcel = reply(s)
    return f"dead {dead}, another one {struct.unpack_from('<i', parcel)[0]}"
def callerpid(name, own):
    uid, gid = os.getuid(), os.getgid(); os.unshare(os.CLONE_NEWUSER | os.CLONE_NEWPID)
    for f, v in (("setgroups", "deny"), ("uid_map", f"{uid} {uid} 1"), ("gid_map", f"{gid} {gid} 1")):
        with open("/proc/self/" + f, "w") as m: m.write(v)
    if os.fork() != 0: sys.exit(os.waitstatus_to_exitcode(os.wait()[1]))
    while True:   # the namespace's first process: its children get the pids in turn, the one with PID is the client
        p = os.fork()
        if p == 0:
            if os.getpid() == own: break
            os._exit(0)
        status = os.waitpid(p, 0)[1]
        if p >= own: os._exit(os.waitstatus_to_exitcode(status) if p == own else 1)
    s, sid = session(); transact(s, 0, GET_ROOT); status, parcel = reply(s); a = binder(parcel); stability = parcel[12:16]
    incoming = []
    for i in range(5): c = connect(); c.sendall(header(sid, INCOMING)); read(c, 8); incoming.append(c)
    token = struct.pack("<iii", 0, -1, 0x53595354) + string16("android.os.IServiceManager")
    transact(s, a, CHECK_SERVICE, data=token + string16(name)); status, parcel = reply(s)
    if status != 0 or struct.unpack_from("<i", parcel)[0] != 0: raise ValueError(f"checkService {name}: status {status}")
    service = binder(parcel[4:]); mine = 1 | 7 << 32   # RpcWireAddress: created by this side (options), its number
    # BBinder's SHELL_COMMAND_TRANSACTION: three descriptors, no arguments, no shell callback, the result's receiver
    data = b"".join(struct.pack("<ii", 2, i) for i in range(3)) + struct.pack("<i", 0) + struct.pack("<ii", 0, 0) + struct.pack("<iQ", 1, mine) + stability
    table = struct.pack("<4I", 0, 8, 16, 36); null = os.open("/dev/null", os.O_RDWR)
    body = struct.pack("<QIIQI12x", service, 0x5f434d44, 0, 0, len(data)) + data + table
    s.sendmsg([struct.pack("<II8x", TRANSACT, len(body)) + body], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", [null] * 3))])
    end = time.monotonic() + 20
    while time.monotonic() < end:
        for c in select.select(incoming, [], [], 1)[0]:
            command, size = struct.unpack("<II8x", read(c, 16)); b = read(c, size)
            if command != TRANSACT: continue
            address, code, flags, number, length, magic, cuid, cpid = struct.unpack_from("<QIIQI3I", b)
            if address == mine:
                print(f"callerpid: own {own} caller {cpid} uid {cuid} oneway {flags & ONEWAY}{'' if magic >> 16 == 0x6367 else ' not forwarded'}", flush=True); os._exit(0)
    print("callerpid: no call came", flush=True); os._exit(1)
def replace(names):
    s, sid = session(); transact(s, 0, GET_ROOT); status, parcel = reply(s); a = binder(parcel); stability = parcel[12:16]
    incoming = connect(); incoming.sendall(header(sid, INCOMING)); read(incoming, 8)
    for i, name in enumerate(names):
        head = struct.pack("<iii", 0, -1, 0x53595354) + string16("android.os.IServiceManager") + string16(name)
        data = head + struct.pack("<iQ", 1, 1 | (7 + i) << 32) + stability + struct.pack("<ii", 0, 8)   # its binder, not for isolated processes, DUMP_FLAG_PRIORITY_DEFAULT
        body = struct.pack("<QIIQI12x", a, ADD_SERVICE, 0, i, len(data)) + data + struct.pack("<I", len(head))
        s.sendall(struct.pack("<II8x", TRANSACT, len(body)) + body); status, parcel = reply(s)
        print(f"replace {name}: status {status} exception {struct.unpack_from('<i', parcel)[0] if status == 0 else '-'}", flush=True)
def dial(k):
    first, sid = session(); keep = [first]; out = []; inc = []
    for i in range(k):
        t = time.monotonic(); c = connect(); c.sendall(header(sid, 0) + b"cci\0" + bytes(4)); transact(c, 0, GET_MAX_THREADS); reply(c)
        out.append((time.monotonic() - t) * 1000); keep.append(c)
    for i in range(k):
        t = time.monotonic(); c = connect(); c.sendall(header(sid, INCOMING)); read(c, 8)
        inc.append((time.monotonic() - t) * 1000); keep.append(c)
    for name, v in (("out", out), ("in", inc)): print(f"dial {name}: " + " ".join(f"{x:.2f}" for x in v), flush=True)
def killed():
    p = os.fork()
    if p == 0:
        try:
            first, sid = session(); keep = [first]
            for options in [0] * 8 + [INCOMING] * 20:   # 8 without their init: the server waits for it on each
                c = connect(); c.sendall(header(sid, options)); keep.append(c)
            os.kill(os.getpid(), signal.SIGKILL)
        finally: os._exit(1)
    st = os.waitpid(p, 0)[1]
    return f"signal {os.WTERMSIG(st)}" if os.WIFSIGNALED(st) else f"exit {os.WEXITSTATUS(st)}"

if ways[0] == "callerpid": callerpid(ways[1], int(ways[2]))
if ways[0] == "replace": replace(ways[1:]); sys.exit(0)
if ways[0] == "dial":
    for i in range(rounds): dial(int(ways[1]))
    sys.exit(0)
bad = 0
for i in range(1, rounds + 1):
    for way in ways:
        try:
            r = gone() if way == "gone" else killed() if way == "killed" else other() if way == "other" else full() if way == "full" else unheld() if way == "unheld" else late(2 * i) if way == "late" else window() if way == "window" else unread() if way == "unread" else orphans() if way == "orphans" else hoard(way == "hoardfds") if way.startswith("hoard") else held(way) if way.startswith("held") else refcount(way)
            session()[0].close(); r += " served"
        except (OSError, EOFError, ValueError) as e: r = f"FAILED {type(e).__name__} {e}"; bad = 1
        print(f"{way} {i}: {r}", flush=True)
        if bad: sys.exit(1)
