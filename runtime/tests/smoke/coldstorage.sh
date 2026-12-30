# Smoke test "coldstorage" (sourced by pkg.sh): an app that starts AHL finds the shared storage: `ahl PACKAGE` with no world yet, the app saves a picture and a
# download through MediaStore and lists its folder at once. RUNS times (default 5), each with a new world.
ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
P=io.github.jimbambuli.ahl.files RUNS=${RUNS:-5} good=0 after=0; export AHL_AUTOSTART=
$CLI --install $T/broker/files.apk > $O/install.txt 2>&1
for run in $(seq $RUNS); do
  $CLI stop > /dev/null 2>&1; rm -f $APPSLOG/$P.log
  t0=$(date +%s%N); $CLI $P -- --es url own > $O/start$run.txt 2>&1; t1=$(date +%s%N)
  waitlog $APPSLOG/$P.log 'FILES (own images visible|.*Exception|.*failed)' 30 >> $O/start$run.txt
  grep -ao 'FILES .*' $APPSLOG/$P.log > $O/app$run.txt
  grep -q '^FILES own images visible' $O/app$run.txt && good=$((good + 1))
  last() { cat $AHL_HOME/log/system.log.[21] $AHL_HOME/log/system.log 2> /dev/null | grep -aE "$1" | tail -1 | cut -c7-18; }
  there=$(last 'StorageManagerService: Volume emulated;0 broadcasting mounted') begun=$(last "ActivityTaskManager: START u0 .*cmp=$P/"); shown=$(last "ActivityTaskManager: Displayed $P/")
  [ -n "$there" ] && ! [[ $begun < $there ]] && after=$((after + 1))
  echo "run $run: the storage was there at $there, the app started at $begun, shown at $shown; the start took $(((t1 - t0) / 1000000)) ms; $(grep -aho 'shared storage waited for.*' $APPSLOG/device.log | tail -1); $(tail -1 $O/app$run.txt)" >> $O/runs.txt
done
chk "an app that starts AHL saves through MediaStore at once: $good of $RUNS times" "[ $good = $RUNS ]"
chk "... because it starts when MediaProvider has the volume: $after of $RUNS times" "[ $after = $RUNS ]"
cat $O/runs.txt >> $O/summary.txt
cat $O/summary.txt; [ $ok = 0 ]
