# Smoke test "backupui" (sourced by pkg.sh, AHL_STARTER_APK: AHL Settings): the check of the computer from the page Troubleshooting, and from the page Storage the backup of everything
# and its restore as a user has them: the desktop's file dialog and document portal (portalimpl.sh), AHL ends, a window shows how far it is, AHL is back and tells the outcome
P=io.github.jimbambuli.ahl.settings H=io.github.jimbambuli.ahl.hello B=$T/broker K=$AHL_HOME ok=0; : > $O/summary.txt; : > $O/steps.txt; : > $O/drive.txt
sh() { timeout 120 $CLI shell cmd "$@"; }; dumpsys() { timeout 60 $CLI shell dumpsys "$@"; }
views() { sh window dump-visible-window-views > $O/views.zip 2>/dev/null; python3 -I $B/viewdump.py $O/views.zip "${1:-.}"; }
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
. $B/settingsdrive.sh
ended() { sed -n "s/^$1 //p" $K.outside/backup 2> /dev/null; }
tap_() { local v; v=$(views . | python3 -I $B/viewdump.py --pick $1) && sh input tap $v; }   # in any window (a dialog's)
yes_() { waitany button1 15; sleep 1; shot $1; tap_ android:id/button1 || tap_ id/button1; }   # NAME: the dialog's picture, then its first button
mkdir -p $O/saved $O/bin; rm -f $O/saved/*; F=$O/saved/AHL.tar   # (the file the user picks in every dialog)
AHL_IMPL_CHOOSE=file://$F bash $B/portalimpl.sh $O/impl documents > $O/impl.txt 2>&1 & PI=$!
until_() { local i; for i in $(seq $(($1 * 5))); do eval "$2" && return 0; sleep 0.2; done; return 1; }
until_ 10 'findmnt -rn $XDG_RUNTIME_DIR/doc > /dev/null'; sleep 1
export AHL_SPLASH=1 LANG=${BACKUPUI_LANG:-C.UTF-8}
$CLI --install $B/hello.apk > $O/install.txt 2>&1
$CLI --size 1200x900 $P > $O/start.txt 2>&1 < /dev/null; waitview shown_first_steps 30 && { sleep 1; taprow first_done; sleep 1; }

open_page troubleshooting && taprow check_computer && waitview check_copy 40; sleep 1; shot check; texts; cp $O/texts.txt $O/texts-check.txt; $CLI check > $O/check.txt 2>&1
shown_() { views "$P/" | grep -c " id/$1 "; }
n=$(grep -cE '^(limited|missing) ' $O/check.txt); m=$(shown_ check_row)
chk "the check of the computer: ahl check says $(grep -c . $O/check.txt) lines, the page has a row for what is missing ($n, $m), or that nothing is" "seen shown_check && [ \$(grep -E '^(good|limited|missing) ' $O/check.txt | grep -vc ' Vulkan driver ') = 14 ] && { [ $n = 0 ] && [ $m = 0 ] && seen check_no_limits || [ $n -gt 0 ] && [ $m -gt 0 ] && ! seen check_no_limits; }"
if [ $m -gt 0 ]; then
  taprow check_row; sleep 1; n=$(shown_ check_details); shot check-open; taprow check_row; sleep 1; m=$(shown_ check_details)
  chk "... a tap on it opens what there is to say, another one closes it ($n, $m)" "[ $n = 1 ] && [ $m = 0 ]"
fi
chk "... without the user's name, home or the computer's name" "! grep -qwE '$(id -un)|$(uname -n)' $O/check.txt && ! grep -q '/home/' $O/check.txt"

open_page storage && waitview storage_total 20; sleep 1; shot storage
taprow backup_all; yes_ backup-dialog; until_ 60 '[ -e $K.outside/work ]'; spectacle -b -n -f -o $O/shot-backup-window.png > /dev/null 2>&1
until_ 60 '[ "$(ended state)" = done ]'
chk "Back up everything: the file is where the user picked it, whole ($F)" "[ '$(ended what) $(ended state)' = 'backup done' ] && tar -tf '$F' | grep -q '^apps/$H/' && [ \$(stat -c %a '$F') = 600 ] && [ \"\$(ls -A $O/saved)\" = AHL.tar ]"
waitany button1 60; yes_ backup-done; seen page_storage; back=$?
chk "... the notification to cancel it went with the work" "grep -qx \"CLOSE \$(sed -n 's/^NOTIFY \([0-9]*\) .*|do,[^|]*|.*/\1/p' $O/notify.log | head -1)\" $O/notify.log"
chk "... AHL is back and says so" "[ $back = 0 ]"
sleep 1; $CLI uninstall $H > $O/uninstall.txt 2>&1
open_page storage && waitview storage_total 20; taprow restore_all; yes_ restore-dialog; until_ 60 '[ "$(ended what)" = restore ]'
waitany button1 60; yes_ restore-done; $CLI shell cmd package list packages > $O/packages.txt 2>&1
chk "Restore a backup: the app that was gone is back, what was there is kept ($(ended state), $(ended earlier))" "[ '$(ended what) $(ended state)' = 'restore done' ] && grep -q $H $O/packages.txt && [ -d $K/earlier-1 ]"
open_page storage && waitview restore_kept 20; sleep 1; shot kept; taprow restore_kept; yes_ kept-dialog; until_ 30 '[ ! -e $K/earlier-1 ]'
chk "... and deleted when the user says so" "[ ! -e $K/earlier-1 ]"
# a file that is none
echo x > $F; sleep 1; taprow restore_all; yes_ foreign
chk "a file that is no backup is told before anything ends" "[ '$(ended what)' = restore ] && [ ! -e $K/earlier-1 ] && seen shown_storage"
# cancelled: the button of the notification that is there meanwhile
head -c 3000000000 /dev/zero > $K/storage/0/big; n=$(grep -c '|do,' $O/notify.log)   # (it takes long enough for that)
taprow backup_all; yes_ cancel-dialog; until_ 60 "[ \$(grep -c '|do,' $O/notify.log) -gt $n ]"
id=$(sed -n 's/^NOTIFY \([0-9]*\) .*|do,[^|]*|.*/\1/p' $O/notify.log | tail -1); gdbus call --session -d org.freedesktop.Notifications -o /org/freedesktop/Notifications -m io.github.jimbambuli.ahl.TestNotify.Action ${id:-0} do > $O/cancel.txt 2>&1; until_ 60 '[ "$(ended state)" = cancelled ]'
waitany button1 60; yes_ cancelled
chk "cancelled by the notification: the file is as it was" "[ '$(ended what) $(ended state)' = 'backup cancelled' ] && [ \"\$(cat $F)\" = x ] && [ \"\$(ls -A $O/saved)\" = AHL.tar ]"
$CLI stop > /dev/null 2>&1; kill $PI; wait $PI; cat $O/summary.txt; [ $ok = 0 ]
