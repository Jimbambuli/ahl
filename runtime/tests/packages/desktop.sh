# desktop.sh: (sourced, in a D-Bus session of its own) a headless Weston (W), and what a user does there: run, front, left
weston --backend=headless-backend.so --socket=ahl --width=1280 --height=800 --renderer=pixman > $O/weston 2>&1 & W=$!
for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/ahl ] && break; sleep 0.1; done; export WAYLAND_DISPLAY=ahl
H=io.github.jimbambuli.ahl.hello
run() { local t=$(date +%s%3N) r; timeout 170 ahl "$@" > $O/out 2>&1 < /dev/null; r=$?; echo "  ahl $*: rc $r, $(( $(date +%s%3N) - t )) ms $(grep -vE '^$|^(TotalTime|Complete)' $O/out | tail -3 | tr '\n' ' ' | cut -c1-600)"; return $r; }
front() { local f i w=$1; for i in $(seq 15); do sleep 1; f=$(timeout 30 ahl shell dumpsys activity activities < /dev/null 2> /dev/null | grep -m1 topResumed | grep -oE 'u0 [^ ]+'); [[ $f != *$w* ]] || break; done; chk "in front: $f" '[[ $f = *$w* ]]'; }
left() { sleep 1; n=$(pgrep -f 'ahl.D broker|app_process64' | wc -l); chk "ended, processes left: $n" '[ $n = 0 ]'; }
