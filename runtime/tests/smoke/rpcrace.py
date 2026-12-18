# rpcrace.py SOCKET ROUNDS [gone|killed]: (test helper, beside the broker) a client of the broker's RPC server that goes
# away while it sets up its session, ROUNDS times each way (or only the one named). It speaks libbinder's RPC wire format
# (RpcWireFormat.h) itself, as far as a session's setup goes: a session (its first connection, the session's id from the
# server), then further connections of that session, among them the ones the server is to call back on
# (RPC_CONNECTION_OPTION_INCOMING), to which the server sends its init.
#   gone    such a connection whose client reads nothing any more (shutdown(SHUT_RD) before the header): the server's
#           init fails for certain. "gone N: session ended" when the server ended the session (the first connection's end)
#   killed  a process with a session whose connections are half set up (some without their init, some for the
#           server's calls) killed: "killed N: signal 9"
# and a client that breaks the protocol of the reference counts on a binder of the server (the session's root object), on its
# session's first connection (frameworks-native-0037):
#   zero     a oneway call on the binder that waits for its turn (a number ahead: the server keeps it), the binder released
#            (RPC_COMMAND_DEC_STRONG), then a release of nothing (amount 0)
#   unsent   the same, then a call on the released binder
#   pending  a oneway call that waits for its turn, a call with a reply (after it the server holds no count of the client's
#            use any more), then the binder released with that oneway call still waiting
#            each "WAY N: session ended": the server ended the session
# and a process that knows a session's id without being its client (a session adds connections while it runs,
# frameworks-native-0038: only its own process may):
#   other    a session, a further connection for the client's calls and one for the server's calls from its own process
#            ("own process: taken taken"), then the same from a child process ("another process: refused refused": the
#            server ends each without serving it), and the session still answers ("session alive")
# and a session that holds a binder of a Java service of the server (IServiceManager.checkService on the root object: the
# node of the session is then the binder's only native reference), ended by the server on the thread of a connection that
# is being set up, which is no thread of the Java VM by itself (frameworks-native-0039: attached while it releases them):
#   heldgone    then a connection for the server's calls that takes no data (as gone)
#   heldclosed  then a connection for the client's calls closed before its init
#   heldjoined  as heldgone, the session with 8 further connections for its calls whose threads at the server are up: each
#            of them ends the session too, at the same time (one may release the binder while that thread still holds it to
#            tell its death recipients: RpcState::sendObituaries)
#            each "WAY N: session ended"
# and a session whose own process adds connections for the server's calls beyond those of a direction (16 + 4,
# frameworks-native-0041):
#   full     25 such connections: "taken 20 refused 5", and the session still answers ("session alive")
# and, at the socket of a test server whose handlers wait until the client lets them go on (ahl_rpcbinder serve, part
# devhal; only when named), a client that releases a binder of the server while its calls on it are being handled, at
# moments that are a matter of timing otherwise (frameworks-native-0037, the cases without a test until now):
#   late     two calls on the binder at once on two connections; the first returns, the binder released, then the second
#            returns: the server finds the binder's node gone when it settles that call's reference
#   window   the session's state ended by a release that breaks the protocol (as pending), and the thread that ended it
#            kept from shutting the session down (it releases a binder whose destructor waits); a command on another
#            connection meanwhile
#            each "WAY N: session ended": the server ended the session, and it answers on another session
# After each round a new session must get its id: "... served". Exit 0 if every round went so.
#   callerpid NAME PID   (only when named, not in a Flatpak: it makes a pid namespace of its own) a client whose pid in a pid
#            namespace of its own is PID sends the native service NAME a shell command with its own binder as the result's
#            receiver; the service calls that binder through the server's forwarder: "callerpid: own PID caller N uid U",
#            the caller's pid the forwarder sent with that call (AHL 8.3 §5; RpcLoader.cpp forwardedPid: never the
#            receiver's own pid in its namespace for another process, 0 then)
#   dial K   no check, a measurement: K further connections of one session for the client's calls, each timed from
#            connect() to the reply to its first call (the server's thread for it is up), and K for the server's calls,
#            each to the server's init: "dial out|in: MS ..." (only when named)
import array, os, select, signal, socket, struct, sys, time

VERSION, UNIX_FDS, INCOMING = 2, 1, 1   # RPC_WIRE_PROTOCOL_VERSION, FileDescriptorTransportMode::UNIX, RPC_CONNECTION_OPTION_INCOMING
TRANSACT, REPLY, DEC_STRONG = 0, 1, 2   # RPC_COMMAND_*
GET_ROOT, GET_MAX_THREADS, GET_SESSION_ID = 0, 1, 2   # RPC_SPECIAL_TRANSACT_*
PING, ONEWAY = 0x5f504e47, 1   # IBinder::PING_TRANSACTION, FLAG_ONEWAY
path, rounds = sys.argv[1], int(sys.argv[2]); ways = sys.argv[3:] or ["gone", "killed", "zero", "unsent", "pending", "other", "full", "heldgone", "heldclosed", "heldjoined"]
S_WAIT, S_LET, S_WAITING, S_OTHER, S_MAKE = 1, 2, 3, 4, 5   # ahl_rpcbinder serve: its root object's calls (IBinder::FIRST_CALL_TRANSACTION on)
CHECK_SERVICE = 3   # IServiceManager.aidl: the third method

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
def ended(s):
    try: return "session ended" if s.recv(1) == b"" else "data on the session"
    except ConnectionResetError: return "session ended"
    except OSError as e: return f"session not ended ({e})"

def gone():
    first, sid = session()
    c = connect(); c.shutdown(socket.SHUT_RD); c.sendall(header(sid, INCOMING))
    return ended(first)
def held(way):
    s, sid = session(); a = root(s)
    # the interface token as the product's libbinder writes it over RPC too (frameworks-native-0001: the StrictMode policy,
    # no work source, the system's header 'SYST', the descriptor)
    token = struct.pack("<iii", 0, -1, 0x53595354) + string16("android.os.IServiceManager")
    transact(s, a, CHECK_SERVICE, data=token + string16("device_config")); status, parcel = reply(s)
    exception, kind = struct.unpack_from("<ii", parcel) if len(parcel) >= 8 else (-1, 0)
    if status != 0 or exception != 0 or kind != 1: raise ValueError(f"checkService: status {status} exception {exception} type {kind}")
    keep = [joined(sid) for i in range(8)] if way == "heldjoined" else []
    c = connect()
    if way != "heldclosed": c.shutdown(socket.SHUT_RD); c.sendall(header(sid, INCOMING))
    else: c.sendall(header(sid, 0)); c.close()
    return ended(s)
def refcount(way):
    s, _ = session(); a = root(s)
    transact(s, a, PING, ONEWAY, 5)   # waits at the server for the numbers before it
    if way == "pending":
        transact(s, a, PING); status, _ = reply(s)
        if status != 0: raise ValueError(f"ping: status {status}")
    release(s, a, 1)
    if way == "zero": release(s, a, 0)
    if way == "unsent": transact(s, a, PING)
    return ended(s)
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
    call(third, a, S_LET, k); status, _ = reply(s)   # the first returns: the server tells that it holds no count of the client's use
    if status != 0: raise ValueError(f"first call: status {status}")
    release(third, x, 1); call(third, a, PING)   # released; the call after it on this connection: the release is done
    # the second returns, let go on from another session: the server ends this one when it settles that call, at any
    # moment after the let, so a reply on a connection of this session may never come
    b, _ = session(); call(b, root(b), S_LET, k + 1)
    return ended(s)
def window(k):
    s, sid = session(); a = root(s); second = joined(sid)
    b, _ = session(); other = root(b)
    binder(call(s, a, S_MAKE, k))   # a binder only this session holds: its destructor waits for k
    transact(s, a, PING, ONEWAY, 5); call(s, a, PING); release(s, a, 1)   # as pending: the session's state ends, its binders go
    if struct.unpack_from("<i", call(b, other, S_WAITING, 1))[0] != 1: raise ValueError("the destructor is not waiting")
    release(second, a, 1)   # a command while the state is ended and the session not shut down yet
    r = ended(second)
    call(b, other, S_LET, k)   # the server is the same process: it answers on the other session
    if r != "session ended": return r
    return ended(s)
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
                print(f"callerpid: own {own} caller {cpid} uid {cuid}{'' if magic == 0x63676577 else ' not forwarded'}", flush=True); os._exit(0)
    print("callerpid: no call came", flush=True); os._exit(1)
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
if ways[0] == "dial":
    for i in range(rounds): dial(int(ways[1]))
    sys.exit(0)
bad = 0
for i in range(1, rounds + 1):
    for way in ways:
        try:
            r = gone() if way == "gone" else killed() if way == "killed" else other() if way == "other" else full() if way == "full" else late(4 * i) if way == "late" else window(4 * i + 2) if way == "window" else held(way) if way.startswith("held") else refcount(way)
            session()[0].close(); r += " served"
        except (OSError, EOFError, ValueError) as e: r = f"FAILED {type(e).__name__} {e}"; bad = 1
        print(f"{way} {i}: {r}", flush=True)
        if bad: sys.exit(1)
