# Smoke test "webmedia" (sourced by pkg.sh): what the WebView plays and draws (tests/apps/web/assets/media.html): H.264, VP9 and AV1 by the colour of a frame,
# a MediaSource whose picture size changes, AAC, MP3 and Opus by the periods of a tone (decoded, not played), WebGL by a pixel; and that nothing of its own waits to ask Google's servers.
ok=0
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
rm -f $O/summary.txt
P=io.github.jimbambuli.ahl.web B=$T/broker L=$APPSLOG/io.github.jimbambuli.ahl.web.log; . $B/layout.sh; ahl_layout $AHL_HOME; export AHL_B=$B
$CLI $B/web.apk > $O/install.txt 2>&1
timeout 60 $T/own/bin/ahl sandbox am cmd cmd activity force-stop $P > /dev/null 2>&1   # the installation has started it with its own page
$CLI $P -- --es url file:///android_asset/media.html > $O/start.txt 2>&1
waitlog $L 'MEDIA end' 120
sleep 5; timeout 60 $T/own/bin/ahl sandbox am cmd dumpsys jobscheduler > $O/jobs.txt 2>&1   # after VariationsSeedLoader's request (2.5 s after the start)
grep -ao 'MEDIA .*' $L | sort -u > $O/media.txt
for n in h264 vp9 av1 sizes-h264 sizes-vp9 sizes-av1 aac mp3 opus webgl webgl2; do chk "$n: $(sed -n "s/^MEDIA $n //p" $O/media.txt | cut -c1-120)" "grep -q '^MEDIA $n ok ' $O/media.txt"; done
chk "no job of the WebView's provider is there: no list of field trials, no components are fetched" "[ -s $O/jobs.txt ] && ! grep -q 'JOB .* com.android.webview/' $O/jobs.txt"
cat $O/summary.txt
[ $ok = 0 ]
