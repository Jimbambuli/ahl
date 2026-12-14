#!/bin/bash
# Smoke test "toast": a text toast of an app (permtest's "Show toast", Toast.makeText with LENGTH_LONG) is shown on the desktop
# as SystemUI's ToastUI would show it, through StatusBarManagerService's bar (ahl.DesktopStatusBar): a transient notification
# of the desktop's notification service (a test one on the session bus, notifyd.py) with the toast's text, named as the app,
# closed when NotificationManagerService hides the toast (its LENGTH_LONG, 3.5 s); on the device world in a desktop session
# of the test's own (world.sh). Text toasts have no window of their own in WindowManager (SystemUI's would be one).
# usage: toast.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.permtest
world_bus; python3 -I $B/notifyd.py $O/notify.log > $O/notifyd.log 2>&1 & NP=$!   # the desktop's notification service
world_start
install_apks $B/permtest.apk
start main $P/.Main; waitfor 'PT check' 30; sleep 1
tap Button#2 "$P/"; waitfor 'PT toast' 10
for i in $(seq 50); do grep -q '^NOTIFY .*Hello from a toast' $O/notify.log 2>/dev/null && break; sleep 0.1; done
T0=$(date +%s%N); TI=$(grep -m1 '^NOTIFY .*Hello from a toast' $O/notify.log | awk '{print $2}')
for i in $(seq 100); do grep -q "^CLOSE ${TI:-x}\$" $O/notify.log && break; sleep 0.1; done
SHOWN_MS=$(( ($(date +%s%N) - T0) / 1000000 ))
world_stop
kill $NP 2>/dev/null
chk "the app's text toast is shown on the desktop: a transient notification with its text, named as the app" "grep '^NOTIFY $TI ' $O/notify.log | grep -E '^NOTIFY [0-9]+ Permtest\\|Hello from a toast\\|' | grep -q 'transient=True'"
chk "... closed when NotificationManagerService hides it (LENGTH_LONG: 3.5 s; closed after ${SHOWN_MS} ms)" "grep -q '^CLOSE $TI\$' $O/notify.log && [ $SHOWN_MS -ge 2500 ]"
chk "StatusBarManagerService has the desktop's bar (registerStatusBar)" "grep -q 'registerStatusBar bar=ahl.DesktopStatusBar' $L"
world_end
