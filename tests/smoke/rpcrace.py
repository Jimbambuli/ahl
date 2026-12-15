# rpcrace.py SOCKET ROUNDS [gone|killed]: (test helper, beside the broker) a client of the broker's RPC server that goes
# away while it sets up its session, ROUNDS times each way (or only the one named). It speaks libbinder's RPC wire format
# (RpcWireFormat.h) itself, as far as a session's setup goes: a session (its first connection, the session's id from the
# server), then further connections of that session, among them the ones the server is to call back on
# (RPC_CONNECTION_OPTION_INCOMING), to which the server sends its init.
#   gone    such a connection whose client reads nothing any more (shutdown(SHUT_RD) before the header): the server's
#           init fails for certain. "gone N: session ended" when the server ended the session (the first connection's end)
#   killed  a process with a session whose connections are half set up (some without their init, some for the
#           server's calls) killed: "killed N: signal 9"
# After each round a new session must get its id: "... served". Exit 0 if every round went so.
import os, signal, socket, struct, sys

VERSION, UNIX_FDS, INCOMING = 2, 1, 1   # RPC_WIRE_PROTOCOL_VERSION, FileDescriptorTransportMode::UNIX, RPC_CONNECTION_OPTION_INCOMING
TRANSACT, REPLY, GET_SESSION_ID = 0, 1, 2   # RPC_COMMAND_*, RPC_SPECIAL_TRANSACT_GET_SESSION_ID
path, rounds = sys.argv[1], int(sys.argv[2]); ways = sys.argv[3:] or ["gone", "killed"]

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
def session():   # a new session: its first connection and its id
    s = connect(); s.sendall(header(b"", 0)); read(s, 8)   # RpcNewSessionResponse
    s.sendall(b"cci\0" + bytes(4))   # RpcOutgoingConnectionInit
    s.sendall(struct.pack("<II8x", TRANSACT, 40) + struct.pack("<QIIQI12x", 0, GET_SESSION_ID, 0, 0, 0))   # RpcWireHeader, RpcWireTransaction
    command, size = struct.unpack("<II8x", read(s, 16)); body = read(s, size)
    status, n = struct.unpack_from("<i16xi", body)   # RpcWireReply, the parcel: a byte vector
    if command != REPLY or status != 0 or n != 32: raise ValueError(f"session id: command {command} status {status} length {n}")
    return s, body[24:56]

def gone():
    first, sid = session()
    c = connect(); c.shutdown(socket.SHUT_RD); c.sendall(header(sid, INCOMING))
    try: return "session ended" if first.recv(1) == b"" else "data on the session"
    except OSError as e: return f"session not ended ({e})"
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

bad = 0
for i in range(1, rounds + 1):
    for way in ways:
        try:
            r = gone() if way == "gone" else killed()
            session()[0].close(); r += " served"
        except (OSError, EOFError, ValueError) as e: r = f"FAILED {type(e).__name__} {e}"; bad = 1
        print(f"{way} {i}: {r}", flush=True)
        if bad: sys.exit(1)
