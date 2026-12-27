#!/bin/bash
# Smoke test "deskentry": the desktop entries of apps through the DynamicLauncher portal and the app id of their windows (ahl.DesktopEntries, ahl.DesktopTasks), on world.sh as in the Flatpak (AHL_DESKTOP_DATA=portal) with portalfake.py on the test's own session bus.
# An installation asks the portal and the window's app id is the entry's; a "no" is kept as the switch "menu" off; a portal hanging on PrepareInstall is not called again until it answers; later starts offer once per installation.
# usage: deskentry.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $0)/world.sh; world_init "$1" "$2"
PRODUCT=io.github.Jimbambuli.AHL ST=io.github.jimbambuli.ahl.st HE=io.github.jimbambuli.ahl.hello
rm -f $O/bus.txt; dbus-daemon --config-file=$T/data/bus.conf --nofork --print-address=1 --address=unix:path=$O/ses > $O/bus.txt & BD=$!
await 30 test -s $O/bus.txt
export DBUS_SESSION_BUS_ADDRESS=$(head -1 $O/bus.txt)
fake() { python3 -I $B/portalfake.py $O/pf >> $O/portal.log 2>&1 & PF=$!; for i in $(seq 50); do dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.portal.Desktop 2>/dev/null | grep -q true && break; sleep 0.1; done; }
fake
n() { grep -c "^$1" $O/portal.log; }
told() { grep -q "told app [0-9]* $1 " $O/broker.log; }
world_start --setenv AHL_DESKTOP_DATA portal
install_apks $B/st.apk
for i in $(seq 100); do [ $(n Install) = 1 ] && break; sleep 0.1; done
start st $ST/.Main; sleep 1
chk "installed: the portal asked and wrote PREFIX + package, StartupWMClass the same" "[ \$(n 'PrepareInstall Start test') = 1 ] && grep '^Install ' $O/portal.log | grep -qF \"'$PRODUCT.$ST.desktop'\" && grep '^Install ' $O/portal.log | grep -qF 'StartupWMClass=$PRODUCT.$ST'"
chk "its window's app id is the entry's id" "told $PRODUCT.$ST"
sh activity start-activity -W -f 0x18000000 -n io.github.jimbambuli.ahl.settings/io.github.jimbambuli.ahl.st.Starter > $O/start-starter.txt 2>&1; sleep 1
chk "the starter app's window has the Flatpak's own id" "told $PRODUCT"
touch $O/pf.menu-no
install_apks $B/hello.apk
for i in $(seq 100); do [ $(n 'PrepareInstall Hello') = 1 ] && break; sleep 0.1; done; sleep 1
timeout 120 bash $B/box.sh am cmd config get $HE > $O/config-hello.txt 2>&1
chk "the dialog cancelled: the user's no is kept (menu off)" "[ \$(n 'PrepareInstall Hello') = 1 ] && grep -q 'menu=off' $O/config-hello.txt"
start hello $HE/.Main; sleep 1
chk "... its window keeps its own id (PREFIX + package), not the starter's" "told '$PRODUCT.$HE Hello'"
rm $O/pf.menu-no
# uninstalled (its data with it) and installed again: a new installation, its entry is offered again
sh package uninstall $HE > $O/uninstall-hello.txt 2>&1; for i in $(seq 100); do grep -q "desktop entry of $HE removed\|desktop entry of $HE not removed" $O/broker.log && break; sleep 0.1; done
install_apks $B/hello.apk
for i in $(seq 100); do [ $(n 'PrepareInstall Hello') = 2 ] && break; sleep 0.1; done; sleep 1
timeout 120 bash $B/box.sh am cmd config get $HE > $O/config-hello2.txt 2>&1
chk "uninstalled and installed again: its entry is offered again, the user's no went with it" "grep -q '^Success' $O/uninstall-hello.txt && [ \$(n 'PrepareInstall Hello') = 2 ] && ! grep -q 'menu=off' $O/config-hello2.txt && grep '^Install ' $O/portal.log | grep -qF \"'$PRODUCT.$HE.desktop'\""
# the portal hangs on Gamepad's PrepareInstall (15 s, the broker gives up after 10 s) while Systest installs
touch $O/pf.menu-hang; install_apks $B/gamepad.apk $B/systest.apk $B/prov.apk
# the hang ends after the broker gave up (10 s) but before the fake's 15 s: the portal's next PrepareInstall is answered whatever the load
for i in $(seq 300); do grep -q 'desktop portal does not answer (PrepareInstall' $O/broker.log && break; sleep 0.1; done; rm $O/pf.menu-hang
for i in $(seq 300); do grep -q 'desktop portal answers again' $O/broker.log && break; sleep 0.1; done
for i in $(seq 200); do grep -q 'desktop entry of io.github.jimbambuli.ahl.systest' $O/broker.log && break; sleep 0.1; done
chk "a portal that hangs on PrepareInstall is not called again until it answers, then the waiting offer is made" "[ \$(n 'PrepareInstall Gamepad') = 1 ] && grep -q 'desktop portal does not answer (PrepareInstall' $O/broker.log && grep -q 'desktop portal answers again' $O/broker.log && [ \$(sed -n '/^PrepareInstall Gamepad/,\$p' $O/portal.log | grep -c '^PrepareInstall Systest') = 1 ] && grep -q 'desktop entry of io.github.jimbambuli.ahl.systest: portal response 0' $O/broker.log"
touch $O/pf.menu-gone; install_apks $B/web.apk
for i in $(seq 200); do grep -q 'desktop entry of io.github.jimbambuli.ahl.web not written' $O/broker.log && break; sleep 0.1; done; rm $O/pf.menu-gone
touch $O/pf.menu-fail; kill $PF; wait $PF 2>/dev/null; fake
cp $O/broker.log $O/broker-1.log; WKEEP=1 world_stop; WH=$H world_start --setenv AHL_DESKTOP_DATA portal
for i in $(seq 100); do [ $(n 'PrepareInstall Web') = 1 ] && break; sleep 0.1; done; sleep 3
chk "the next start offers the entry that did not reach the portal, once" "[ \$(n 'PrepareInstall Web') = 1 ] && grep -q 'io.github.jimbambuli.ahl.web has no desktop entry: offered' $O/broker.log"
chk "... not the ones the desktop lost, the user's no, nor the one the portal hung on (once per installation)" "[ \$(n 'PrepareInstall Start test') = 1 ] && [ \$(n 'PrepareInstall Hello') = 2 ] && [ \$(n 'PrepareInstall Gamepad') = 1 ] && [ \$(n 'PrepareInstall Systest') = 1 ]"
chk "an app without a launcher activity: no entry, no call of the portal for it" "! grep -q 'ahl.prov' $O/portal.log && ! grep -q 'prov.*not removed' $O/broker-1.log $O/broker.log"
rm $O/pf.menu-fail; cp $O/broker.log $O/broker-2.log; WKEEP=1 world_stop; WH=$H world_start --setenv AHL_DESKTOP_DATA portal; sleep 5
chk "the dialog ended another way: not offered again at the next start" "[ \$(n 'PrepareInstall [^ ]') = 6 ] && ! grep -q 'has no desktop entry: offered' $O/broker.log"
chk "the portal's calls come over one connection per world (xdg-desktop-portal 1.22.1 deadlocks on a peer's disconnect during PrepareInstall)" "[ \$(grep -o 'from :[0-9.]*' $O/portal.log | sort -u | wc -l) -le 3 ]"
OP=io.github.jimbambuli.ahl.open; U0=$(n Uninstall)
op() { grep -c "^PrepareInstall Open test" $O/portal.log; }
install_apks $B/open.apk; for i in $(seq 100); do [ $(op) = 1 ] && break; sleep 0.1; done; sleep 1
install_apks $B/open.apk; for i in $(seq 100); do grep -q "desktop entry of $OP: an update without new types" $O/broker.log && break; sleep 0.1; done
chk "an update with the types of its entry: no dialog, the entry stays" "[ \$(op) = 1 ] && grep -q \"desktop entry of $OP: an update without new types\" $O/broker.log && [ \$(n Uninstall) = $U0 ]"
install_apks $B/open2.apk; for i in $(seq 100); do [ $(op) = 2 ] && break; sleep 0.1; done; sleep 1
chk "an update with a new type (epub): the dialog again, the entry has it" "[ \$(op) = 2 ] && grep -q 'desktop entry of $OP: new type application/epub+zip, offered again' $O/broker.log && grep '^Install ' $O/portal.log | tail -1 | grep -q 'application/epub+zip'"
touch $O/pf.menu-no; install_apks $B/open3.apk; for i in $(seq 100); do [ $(op) = 3 ] && break; sleep 0.1; done; sleep 1; rm $O/pf.menu-no
timeout 120 bash $B/box.sh am cmd config get $OP > $O/config-open.txt 2>&1
chk "... the dialog cancelled for the new type (rtf): the entry stays, no switch off" "[ \$(op) = 3 ] && ! grep -q 'menu=off' $O/config-open.txt && [ \$(n Uninstall) = $U0 ] && grep '^Install ' $O/portal.log | tail -1 | grep -q 'application/epub+zip' && ! grep '^Install ' $O/portal.log | tail -1 | grep -q 'application/rtf'"
world_stop
kill $PF $BD 2>/dev/null; wait $PF $BD 2>/dev/null
world_end
