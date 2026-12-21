#!/bin/bash
# appscope.sh CMD...: CMD in a systemd user scope of its own, as the desktop starts an app (and Flatpak its app): its CPU share
# is an app's beside the others, not a part of the caller's session with all that runs there (a smoke part's world under
# load: 16-19 s to serve in the build's session, 8 s in a scope of its own, R53). Without a user manager: CMD as it is.
# CMD keeps its environment; systemd-run execs it in place (same pid and process group, for wd.sh).
u=/run/user/$(id -u); e=(env)
for v in XDG_RUNTIME_DIR DBUS_SESSION_BUS_ADDRESS; do [ -n "${!v+x}" ] && e+=("$v=${!v}") || e=(env -u $v "${e[@]:1}"); done
env XDG_RUNTIME_DIR=$u DBUS_SESSION_BUS_ADDRESS=unix:path=$u/bus systemd-run --user --scope -q true > /dev/null 2>&1 || exec "$@"
exec env XDG_RUNTIME_DIR=$u DBUS_SESSION_BUS_ADDRESS=unix:path=$u/bus systemd-run --user --scope -q -p CollectMode=inactive-or-failed "${e[@]}" "$@"
