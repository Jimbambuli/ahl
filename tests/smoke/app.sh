#!/bin/bash
# Smoke test "app": the app hello on the device world in a desktop session (world.sh): install, start (first frame time), window, input, JNI library and its notification in NMS.
# With the argument notify (part notify): the desktop side through notifyd.py (ahl.DesktopNotifications): two notifications, button action, dismissal and cancel both ways, click, refusals (another client's ActionInvoked, an unknown action id, another app's view), and Settings' notification page switching them off.
# usage: app.sh TREE OUTDIR [notify]    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.hello; MODE=$3
[ "$MODE" = notify ] && { world_bus; python3 -I $B/notifyd.py $O/notify.log > $O/notifyd.log 2>&1 & NP=$!; }   # the desktop's notification service
world_start
install_apks $B/hello.apk; [ "$MODE" = notify ] && install_apks $B/prov.apk; sh package grant $P android.permission.POST_NOTIFICATIONS > $O/grant.txt 2>&1   # the user's decision
start main $P/.Main
waitfor 'HELLO onResume' 30
TK=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $L | head -1 | awk '{print $3}' | tr -d :)
waitfor "hwc3-wayland: -> broker: shown $TK( |\$)" 20
tap EditText "$P/" && text abc; waitfor 'HELLO text "abc"' 10
tap Button#1 "$P/"; waitfor 'HELLO click 1' 10
tap Button#2 "$P/"; waitfor 'HELLO notified' 10; sleep 1
views "$P/" > $O/views.txt 2>&1
dumpsys notification --noredact > $O/notification.txt 2>&1   # (before the desktop's side clicks and cancels them)
if [ "$MODE" = notify ]; then   # the desktop's side
  td() { gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications --method io.github.jimbambuli.ahl.TestNotify."$@" >> $O/drive.txt 2>&1; }
  nid() { grep "^NOTIFY .*|$1|" $O/notify.log | sed -n "${2:-1}p" | awk '{print $2}'; }
  blog() { cat $O/broker.log $L 2>/dev/null | grep -c "$1"; }
  for i in $(seq 100); do [ -n "$(nid 'Hello action')" ] && [ -n "$(nid 'Hello note')" ] && break; sleep 0.1; done
  NI=$(nid 'Hello note'); NA=$(nid 'Hello action')
  # refused: the signal of another client of the bus (gdbus emit uses its own name, not the notification service's)
  gdbus emit --session --object-path /org/freedesktop/Notifications --signal org.freedesktop.Notifications.ActionInvoked "${NI:-0}" default >> $O/drive.txt 2>&1
  sleep 2; SPOOF=$(cat $WL/*.log 2>/dev/null | grep -c 'HELLO Hidden onCreate')
  td Action 4242 default; for i in $(seq 50); do [ $(blog 'notification 4242: action default of none shown here') -ge 1 ] && break; sleep 0.1; done
  td Action ${NA:-0} action0; waitfor 'HELLO notification action ping' 10
  sh activity broadcast -n io.github.jimbambuli.ahl.prov/io.github.jimbambuli.ahl.hello.Rcv -a io.github.jimbambuli.ahl.ACTIVE >> $O/drive.txt 2>&1
  waitfor 'RCV io.github.jimbambuli.ahl.prov active notifications' 10
  td Dismiss ${NA:-0}; for i in $(seq 50); do [ $(blog "notification $NA dismissed by the user") -ge 1 ] && break; sleep 0.1; done
  dumpsys notification --noredact > $O/notification-dismissed.txt 2>&1
  tap Button#2 "$P/"; waitfor 'HELLO notified' 10 2   # again: the app cancels its second one
  for i in $(seq 100); do [ -n "$(nid 'Hello action' 2)" ] && break; sleep 0.1; done; NA2=$(nid 'Hello action' 2)
  sh activity broadcast -a $P.CANCEL_ACTION >> $O/drive.txt 2>&1; waitfor 'HELLO cancelled 2' 10
  for i in $(seq 50); do grep -q "^CLOSE ${NA2:-x}\$" $O/notify.log && break; sleep 0.1; done
  td Click ${NI:-0}; waitfor 'HELLO Hidden onCreate' 10
  for i in $(seq 50); do grep -q "^CLOSE ${NI:-x}\$" $O/notify.log && break; sleep 0.1; done
  # the app's notifications switched off on Settings' page (APP_NOTIFICATION_SETTINGS): the next one reaches neither NMS's shown ones nor the desktop
  sh activity start-activity -W -a android.settings.APP_NOTIFICATION_SETTINGS --es android.provider.extra.APP_PACKAGE $P > $O/start-notifypage.txt 2>&1
  TS=; for i in $(seq 100); do TS=$(grep -oE "hwc3-wayland: task [0-9]+: app com.android.settings " $L | tail -1 | awk '{print $3}' | tr -d :); [ -n "$TS" ] && break; sleep 0.1; done
  for i in $(seq 100); do grep -qE "hwc3-wayland: -> broker: shown ${TS:-x}( |\$)" $L && break; sleep 0.1; done
  tap id/switch_widget com.android.settings/ && sleep 2; dumpsys notification --noredact > $O/notification-off.txt 2>&1; key 4; sleep 2
  NN=$(grep -c '^NOTIFY ' $O/notify.log); tap Button#2 "$P/"; waitfor 'HELLO notified' 10 3; sleep 2; NN2=$(grep -c '^NOTIFY ' $O/notify.log)
fi
F=$(frames $P)
world_stop
{ applog $P; grep -a "HELLO " $L; } > $O/app.log
chk "hello is installed through PackageManagerService, started through ActivityManagerService: its first frame (am start -W)" "grep -q '^Success' $O/install.txt && grep -q '^Status: ok' $O/start-main.txt && grep -q '^TotalTime: [0-9]' $O/start-main.txt"
chk "... a window of the desktop: an xdg_toplevel named as the app, shown" "[ -n '$TK' ] && grep -q 'hwc3-wayland: task $TK: xdg_toplevel \"Hello\" app id $P ' $L && grep -q 'hwc3-wayland: -> broker: shown $TK' $L"
chk "... its renderer draws its frames ($F, dumpsys gfxinfo)" "[ '${F:-0}' -gt 0 ]"
chk "WindowManager's view dump has its views (EditText, two Buttons)" "grep -q ' android.widget.EditText ' $O/views.txt && [ \$(grep -c ' android.widget.Button ' $O/views.txt) -ge 2 ]"
chk "a tap into its text field and typed text arrive" "grep -q 'HELLO text \"abc\"' $O/app.log"
chk "a tap on its button arrives (its click listener)" "grep -q 'HELLO click 1' $O/app.log"
I=$(uname -m); I=${I/aarch64/arm64}
chk "its JNI library ($I) from its native library directory" "grep -qE 'HELLO native $I .*add 42 dir /data/app/.*/lib/$I' $O/app.log"
chk "Parcel.marshall of its Parcel: read back; one with a binder refused, as on a device" "grep -q 'HELLO marshall read back 42 forty-two, with a binder refused yes' $O/app.log"
chk "its notification reaches NotificationManagerService" "grep -q 'HELLO notified' $O/app.log && grep -qE 'NotificationRecord.*pkg=$P' $O/notification.txt"
if [ "$MODE" = notify ]; then
  kill $NP 2>/dev/null
  chk "... and the desktop's notification service: named as the app, its icon, normal urgency, a click (default), removed when clicked" "grep '^NOTIFY $NI ' $O/notify.log | head -1 | grep -E '^NOTIFY [0-9]+ Hello\\|Hello note\\|Click to open\\|\\|default,Hello\\|' | grep 'image-data=128x128' | grep 'urgency=1' | grep -vq resident"
  chk "... the second (channel of low importance): low urgency, its button, kept after an action (resident)" "grep '^NOTIFY $NA ' $O/notify.log | head -1 | grep -E '\\|With a button\\|\\|action0,Ping\\|' | grep 'urgency=0' | grep -q 'resident=True'"
  chk "the button on the desktop sends the action's PendingIntent (the app's broadcast)" "grep -q 'HELLO notification action ping' $O/app.log"
  chk "refused: ActionInvoked from another client of the bus than the notification service" "[ '$SPOOF' = 0 ]"
  chk "refused: an action of a notification the world did not show" "[ \$(blog 'notification 4242: action default of none shown here') -ge 1 ] && ! grep -q 'notification 4242.*clicked' $O/broker.log"
  chk "another app does not see hello's notifications (NotificationManager.getActiveNotifications)" "applog io.github.jimbambuli.ahl.prov | grep -q 'RCV io.github.jimbambuli.ahl.prov active notifications none'"
  chk "the user's dismissal on the desktop clears it in NotificationManagerService" "[ \$(blog 'notification $NA dismissed by the user') -ge 1 ] && ! grep -qE 'NotificationRecord.*pkg=$P.* id=2 ' $O/notification-dismissed.txt && grep -qE 'NotificationRecord.*pkg=$P.* id=1 ' $O/notification-dismissed.txt"
  chk "the desktop's keyboard asks for no layout: no notification of Android's to select one (its keymap is the desktop's)" "! grep -qE '^NOTIFY [0-9]+ android\\|(Configure|Select keyboard layout)|Tap to select language and layout' $O/notify.log"
  chk "the app's cancel closes it on the desktop" "[ -n '$NA2' ] && grep -q '^CLOSE $NA2\$' $O/notify.log"
  chk "a click on it there opens the activity it names, NMS's auto-cancel closes it there" "grep -q 'HELLO Hidden onCreate' $O/app.log && grep -q '^CLOSE $NI\$' $O/notify.log"
  chk "Settings' page of the app's notifications (as the starter opens it): a window of the desktop" "grep -q '^Status: ok' $O/start-notifypage.txt && [ -n '$TS' ] && grep -qE 'hwc3-wayland: -> broker: shown $TS( |\$)' $L"
  chk "... its switch off: NMS blocks the app (importance NONE), its next notification is not on the desktop" "grep -qE 'AppSettings: $P \\([0-9]+\\) importance=NONE' $O/notification-off.txt && [ \$(grep -c 'HELLO notified' $O/app.log) -ge 3 ] && [ '$NN' = '$NN2' ]"
fi
world_end
