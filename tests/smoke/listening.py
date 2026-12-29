#!/usr/bin/python3 -I
"""listening.py SOCKET FD PROGRAM ARG...: goes on as PROGRAM with SOCKET listening at the descriptor FD, as systemd's socket units keep it for a service that is
started anew: AHL has the socket itself in its sandbox, not its directory. A service takes it by LISTEN_FDS (at descriptor 3)."""
import os, socket, sys
at, fd = sys.argv[1], int(sys.argv[2])
os.makedirs(os.path.dirname(at), exist_ok=True)
if os.path.exists(at): os.unlink(at)
s = socket.socket(socket.AF_UNIX); s.bind(at); s.listen(64)
os.dup2(s.fileno(), fd, inheritable=True)
os.execvp(sys.argv[3], sys.argv[3:])
