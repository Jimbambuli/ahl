# sourced by pkg.sh in net.sh's network: the WebView with a page of its own, then every job of its provider at once
P=io.github.jimbambuli.ahl.web B=$T/broker; . $B/layout.sh; ahl_layout $AHL_HOME; export AHL_B=$B AHL_LOGS=verbose
$CLI $B/web.apk > $O/install.txt 2>&1
timeout 60 $T/own/bin/ahl sandbox am cmd cmd activity force-stop $P > /dev/null 2>&1   # the installation has started it with its own page
$CLI $P -- --es url file:///android_asset/media.html > $O/start.txt 2>&1
waitlog $APPSLOG/$P.log 'WEB page_finished' 60; r=$?
sleep 15; timeout 60 $T/own/bin/ahl sandbox am cmd dumpsys jobscheduler > $O/jobs.txt 2>&1
for j in $(grep -oE 'JOB #u0a[0-9]+/[0-9]+: [0-9a-f]+ com.android.webview/' $O/jobs.txt | sed -E 's#.*/([0-9]+): .*#\1#' | sort -u); do
  echo "job $j"; timeout 60 $T/own/bin/ahl sandbox am cmd cmd jobscheduler run -f com.android.webview $j; done > $O/jobsrun.txt 2>&1
sleep 25
# the control: with a page of the network the WebView gets there, so silence before it was silence
timeout 60 $T/own/bin/ahl sandbox am cmd cmd activity force-stop $P > /dev/null 2>&1
$CLI $P -- --es url https://example.com/ >> $O/start.txt 2>&1
waitlog $APPSLOG/$P.log 'WEB page_finished https://example.com/ title=Example' 30 || r=1; sleep 5
[ $r = 0 ]
