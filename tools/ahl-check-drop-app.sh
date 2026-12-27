# AHL check of AHL Settings (sourced by the runtime's tests/smoke/pkg.sh, AHL_W=1920 AHL_H=1080): an APK dragged out of an app's window onto AHL Settings' is not
# installed at once, a question names it first; Cancel installs nothing. The app is the runtime's wintest, its file "out-R6d.txt" an APK here.
# env: AHL_STARTER_APK. Results: $O/summary.txt, screenshots $O/shot-*.png
ST=io.github.jimbambuli.ahl.settings WP=io.github.jimbambuli.ahl.win HP=io.github.jimbambuli.ahl.hello
R=$O/summary.txt ok=0; : > $R
chk() { if eval "$2"; then echo "ok   $1" >> $R; else echo "FAIL $1   ($2)" >> $R; ok=1; fi; }
there() { $CLI list | grep -q $HP; }
bash $T/broker/dndportal.sh $O/portal sleep 300 & DP=$!   # the session's own document portal: only with it an app's file leaves its window
$CLI > $O/cli-start.txt 2>&1; waitlog $AHL_HOME/log/broker.log 'desktop tasks: focus' 60; sleep 3
$CLI install $T/broker/win.apk > $O/install.txt 2>&1; $CLI start $WP > $O/win-start.txt 2>&1; waitlog $APPSLOG/$WP.log 'WINT' 60; sleep 4
D=$AHL_HOME/apps/$WP/files; mkdir -p $D && cp $T/broker/hello.apk $D/out-R6d.txt
middle() { python3 -I $T/broker/windowshot.py $O/shot-1-windows.png $1 | awk '$1 == "area" && $4 * $5 > m {m = $4 * $5; x = $2 + $4 / 2; y = $3 + $5 / 2} END {print int(x), int(y)}'; }   # RRGGBB: the middle of its largest area
drive $WP move:0,100 wait:1 shot:1-windows > $O/drive1.txt
X=45 Y=726   # its block "file"
read -r X2 Y2 < <(middle dce2f9); a=(abs $X $Y sleep 100 btn 272 1 sleep 150)
for i in $(seq 40); do a+=(abs $((X + (X2 - X) * i / 40)) $((Y + (Y2 - Y) * i / 40)) sleep 20); done
$(readlink -f $T/own)/bin/fakein "${a[@]}" sleep 400 btn 272 0 sleep 1200; drive $ST shot:2-dropped > /dev/null; for i in $(seq 25); do there && break; sleep 1; done
AHL_B=$T/broker bash $T/broker/box.sh am cmd dumpsys window 2> /dev/null | grep -aE 'mCurrentFocus|Window #' | head -12 > $O/windows.txt
chk "the app's drag left its window with the file, AHL Settings took it" "grep -aq 'drag start true' $APPSLOG/$WP.log && grep -aq 'drag ended .*result true' $APPSLOG/$WP.log"
drive $ST shot:3-question > $O/drive2.txt
chk "nothing is installed without an answer" "! there"
chk "a question of AHL Settings has the focus" "grep -c 'Window #.*$ST/' $O/windows.txt | grep -qx '[3-9]'"
kill $DP; wait $DP
[ $ok = 0 ]
