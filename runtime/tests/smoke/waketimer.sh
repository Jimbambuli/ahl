# Smoke test "wake", part two (sourced by pkg.sh): from an app's alarm clock to the timer of the user's systemd (systemdfake.py: nothing sleeps, nothing is started), with the data at their usual place, no AHL_HOME, as a user has them
ls /sys/class/rtc/*/wakealarm > /dev/null 2>&1 || { echo "FAIL no clock of this computer can wake it: not tested here" | tee $O/summary.txt; exit 2; }
unset AHL_HOME; P=io.github.jimbambuli.ahl.clock K=$XDG_DATA_HOME/ahl L=$O/systemd.txt ok=0; : > $O/summary.txt; : > $L
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
until_() { local i; for i in $(seq $(($1 * 5))); do eval "$2" && return 0; sleep 0.2; done; return 1; }
unshare --user --map-current-user --keep-caps python3 -I $T/broker/systemdfake.py $L 2> $O/systemdfake.txt & SF=$!
until_ 10 "grep -q READY $L"
do_() { $CLI shell cmd activity start-activity -W -n $P/.Main --es do "$1" >> $O/do.txt 2>&1; }
$CLI install $T/broker/clocktest.apk > $O/install.txt 2>&1
$CLI sandbox am config put io.github.jimbambuli.ahl.settings wake on > $O/config.txt 2>&1   # (off at first: no word on a lid here)
AT=$(( ($(date +%s) / 3600 + 2) * 3600 ))
do_ "SET_ALARM,android.intent.extra.alarm.HOUR=$(date -d @$AT +%-H),android.intent.extra.alarm.MINUTES=0,android.intent.extra.alarm.SKIP_UI=true"
until_ 15 "grep -q '^START' $L"
chk "an app's alarm clock: a timer that wakes the computer a minute before and at it, and starts AHL ($(grep -m1 ^START $L))" "[ \$(grep -c ^START $L) = 1 ] && grep -qE '^START app-io.github.Jimbambuli.AHL-alarm-[0-9]+.timer @$((AT - 60)) @$AT wake=True exec=$CLI boot\$' $L"
chk "... the broker is told that it holds" "until_ 5 '[ \"\$(cat $K/run/alarm/set)\" = $AT ]'"
do_ "DISMISS_ALARM,android.intent.extra.alarm.SEARCH_MODE=android.all"
chk "the alarm is dismissed: no timer" "until_ 15 'grep -q ^STOP $L' && [ \"\$(sed -n 's/^STOP //p' $L)\" = \"\$(sed -n 's/^START \\([^ ]*\\).*/\\1/p' $L)\" ]"
$CLI stop > /dev/null 2>&1; kill $SF; cat $O/summary.txt; [ $ok = 0 ]
