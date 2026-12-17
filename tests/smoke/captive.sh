#!/bin/bash
# Smoke test "captive": a network behind a captive portal on the device world (world.sh), headless, with fakes on buses of the
# test's own, never the desktop's: NetworkManager (nmfake.py) has ethernet, then its connectivity check finds a portal
# (state ethernet+portal: Connectivity PORTAL), later the portal is gone (ethernet: FULL). The network's monitor
# (ahl.NetworkStack) does what NetworkMonitor does behind a portal: ConnectivityService marks the network CAPTIVE_PORTAL and
# shows its sign-in notification, here on the desktop's notification service (notifyd.py); the user's click on it (the
# desktop's ActionInvoked) starts the sign-in app as NetworkMonitor starts it (ConnectivityService's startCaptivePortalApp:
# ACTION_CAPTIVE_PORTAL_SIGN_IN with the page). The world has no CaptivePortalLogin: AhlDesktopFiles' "Desktop
# application" opens the page in the desktop's browser (OpenURI of portalfake.py; owner 17.12.2026). The portal gone, the
# network is validated again and the notification goes.
# usage: captive.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $0)/world.sh; world_init "$1" "$2"
WORLD_MAX_S=200 PAGE=http://nmcheck.example.test/check_network_status.txt
world_bus
python3 -I $B/portalfake.py $O/pf > $O/portal.log 2>&1 & PF=$!
python3 -I $B/notifyd.py $O/notify.log > $O/notifyd.txt 2>&1 & ND=$!
has() { dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:$1 2>/dev/null | grep -q true; }
for i in $(seq 50); do has org.freedesktop.portal.Desktop && has org.freedesktop.Notifications && break; sleep 0.1; done
python3 -I $B/nmfake.py $O/nm.ctl host > $O/nmfake.log 2>&1 & NM=$!
for i in $(seq 50); do grep -q '^bus ' $O/nmfake.log && break; sleep 0.1; done
export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^bus //p' $O/nmfake.log)
world_start
sh package query-activities --brief -a android.net.conn.CAPTIVE_PORTAL > $O/signin-apps.txt 2>&1
echo ethernet+portal > $O/nm.ctl
for i in $(seq 300); do grep -q '^NOTIFY .*Sign in' $O/notify.log && break; sleep 0.1; done
N=$(sed -n 's/^NOTIFY \([0-9]*\) .*Sign in.*/\1/p' $O/notify.log | head -1)
[ -n "$N" ] && dbus-send --session --print-reply --dest=org.freedesktop.Notifications /org/freedesktop/Notifications io.github.jimbambuli.ahl.TestNotify.Click uint32:$N > /dev/null
for i in $(seq 600); do grep -q '^OpenURI ' $O/portal.log && break; sleep 0.1; done
echo ethernet > $O/nm.ctl
for i in $(seq 200); do grep -q 'sign-in notification hidden' $O/broker.log && break; sleep 0.1; done   # (the click closed it already: auto-cancel)
world_stop
kill $NM $PF $ND 2>/dev/null; wait $NM $PF $ND 2>/dev/null
P=$O/portal.log BL=$O/broker.log
chk "the world has no CaptivePortalLogin: the sign-in app is AhlDesktopFiles' \"Desktop application\"" \
  "grep -qx '1 activities found:' $O/signin-apps.txt && grep -qx ' *io.github.jimbambuli.ahl.desktopfiles/.DesktopOpen' $O/signin-apps.txt"
chk "NetworkManager's portal is the monitor's result: CAPTIVE_PORTAL with the page" "grep -q 'NetworkManager connectivity 2 -> validation result 0 portal $PAGE' $BL"
chk "ConnectivityService's sign-in notification on the desktop" "[ -n '$N' ] && grep -q 'sign-in notification shown' $BL"
chk "its click starts the sign-in app as NetworkMonitor starts it (startCaptivePortalApp)" "grep -q '^CLICK $N\$' $O/notify.log && grep -q 'sign-in app started for $PAGE' $BL"
chk "the page in the desktop's browser (OpenURI)" "grep -q '^OpenURI $PAGE {}' $P && grep -q 'desktop open: sign-in page of a captive portal' $L"
chk "the portal gone: validated again, the notification hidden (the click closed it: auto-cancel)" "grep -q 'NetworkManager connectivity 4 -> validation result 1' $BL && grep -q 'sign-in notification hidden' $BL && grep -q '^CLOSE $N\$' $O/notify.log \
  && sed -n '/connectivity 2 -> validation result 0 portal/,\$p' $BL | grep -q 'connectivity 4 -> validation result 1'"
world_end
