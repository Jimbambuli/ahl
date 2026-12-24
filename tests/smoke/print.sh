#!/bin/bash
# Smoke test "print": Android's printing on the desktop's printers (AOSP's PrintManagerService and spooler with the desktop's print
# dialog: AhlPrintSpooler, ahl.DesktopPrint) in a test desktop session with tests/smoke/printfake.py as the Print portal. The test
# app (printtest) prints text, a picture and a WebView's page; the documents the portal gets are checked with poppler.
# usage: print.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
A=io.github.jimbambuli.ahl.print SP=com.android.printspooler
# a bus of its own whose socket the world sees, without activation: never the machine's portal
bus() { rm -f $O/bus.txt; dbus-daemon --config-file=$T/data/bus.conf --nofork --print-address=1 --address=unix:path=$O/bus > $O/bus.txt 2>&1 & WBD=$!; await 30 test -s $O/bus.txt; export DBUS_SESSION_BUS_ADDRESS=$(head -1 $O/bus.txt); }
bus
rm -rf $O/pdf; mkdir -p $O/pdf
python3 -I $B/printfake.py $O/pdf > $O/portal.log 2>&1 & PF=$!
await 10 grep -q ready $O/portal.log
world_start
await 20 grep -q 'ssm.onUnlockedUser-0_com.android.server.print' $L; sleep 1; dumpsys activity processes > $O/processes-before.txt   # (an installation wakes the spooler, as on a device)
install_apks $B/printtest.apk
job() { start $2 $A/.Main --es go $1 --es title $2 "${@:4}"; waitfor "PR $2 $3" 40 || echo "$2: no $3" >> $O/drive.txt; }
E1='state 5 completed' C1='state 7 cancelled'
# the app hears of the job's end; if not (seen once in some hundred jobs), what PrintManagerService knows then: bound to the spooler, the app's jobs
cancelled() { waitfor "PR $1 $C1" 15 || dumpsys print > $O/lost-$1.txt; }
job text a4 "$E1" --ez want true
job text a5 "$E1"; job all every "$E1"; job text even "$E1"; job text cups "$E1"; job text kde "$E1"; job text custom "$E1"
job image a4image "$E1"; job web a4web "$E1"
job text no "$C1"
job text beyond 'onFinish|onLayout'; await 15 eval 'views $SP | grep -q Button'; views $SP > $O/views-beyond.txt; tap Button $SP; cancelled beyond
job fail fail 'onLayout'; await 15 eval 'views $SP | grep -q Button'; views $SP > $O/views-fail.txt; tap Button $SP; cancelled fail
job slow slow 'onLayout'; await 10 eval 'views $SP | grep -q ProgressBar' && : > $O/progress; tap Button $SP; cancelled slow
job text error 'state 6 failed'; dumpsys notification --noredact > $O/notification.txt
start cancel $A/.Main --es go cancel --es title cancel; cancelled error
job text open1 onStart; await 15 grep -q 'PreparePrint open1' $O/portal.log; key BACK; cancelled open1; await 10 grep -q 'Close open1' $O/portal.log
job gone open2 "onStart"; await 20 grep -q 'Close open2' $O/portal.log
dumpsys print > $O/print.txt
job text open3 onStart; await 15 grep -q 'PreparePrint open3' $O/portal.log; kill $PF; wait $PF 2>/dev/null; await 15 eval 'views $SP | grep -q Button' && : > $O/portalgone; tap Button $SP; cancelled open3
world_stop
applog $A > $O/app.log; X=$O/app.log P=$O/portal.log
pdf() { pdfinfo -f 1 -l 99 $O/pdf/$1.pdf 2>/dev/null; }
# TITLE PAGES WxH (points)
sheet() { pdf $1 | awk -v n="$2" -v s="$3" '/^Pages:/ {p = $2} /^Page .* size:/ {k++; split(s, w, "x"); if (($4 - w[1]) ^ 2 > 4 || ($6 - w[2]) ^ 2 > 4) bad = 1} END {exit !(p == n && k == n && !bad)}'; }
words() { pdftotext $O/pdf/$1.pdf - 2>/dev/null | grep -o 'Page number [0-9]*' | grep -o '[0-9]*$' | tr '\n' ' '; }
st() { grep -oE "PR $1 state [0-9]" $X | grep -oE '[0-9]$' | tr -d '\n'; }
chk "an app has Android's print manager (FEATURE_PRINTING)" "grep -q 'PR a4 feature true manager true' $X"
chk "no process of the spooler from the world's start" "[ -s $O/processes-before.txt ] && ! grep -q '$SP' $O/processes-before.txt"
chk "the desktop's dialog opens with what the app wants: Letter, across, no color, both sides" "grep -qE '^PreparePrint a4 .*\"duplex\": \"vertical\".*\"orientation\": \"landscape\".*\"use-color\": \"false\".*\"Height\": 279.4.*\"PPDName\": \"Letter\".*\"Width\": 215.9' $P"
chk "... with the app's window as its parent" "grep -qE '^PreparePrint a4 parent=wayland:[^ ]+ ' $P"
chk "... without wishes: upright, paper and color left to the desktop" "grep -E '^PreparePrint a5 ' $P | grep '\"Orientation\": \"portrait\"' | grep -vqE 'use-color|PPDName|Width'"
chk "one dialog a job, no window of Android's print dialog" "[ \$(grep -c '^PreparePrint a5 ' $P) = 1 ] && ! grep -q 'Displayed $SP/.ui' $L"
chk "a document as the dialog answered: A4, six pages" "sheet a4 6 595x842 && [ '$(words a4)' = '1 2 3 4 5 6 ' ]"
chk "A5 across, pages 2, 3 and 5" "sheet a5 3 595x420 && [ '$(words a5)' = '2 3 5 ' ]"
chk "... the app is asked for those pages alone, once, on that paper, without color, 600 dpi" "grep -q 'PR a5 onWrite \[PageRange\[1 - 2\], PageRange\[4 - 4\]\]' $X && grep -qE 'PR a5 onLayout ISO_A5 8270x5830 color 1 duplex 2 dpi 600 margins 197,197,197,197 preview false' $X && [ \$(grep -c 'PR a5 onWrite' $X) = 1 ]"
chk "an app that writes every page: those chosen alone are printed" "sheet every 2 595x842 && [ '$(words every)' = '3 4 ' ]"
chk "the even pages to a file; to a printer all of them, where CUPS chooses" "[ '$(words even)' = '2 4 6 ' ] && [ '$(words cups)' = '1 2 3 4 5 6 ' ]"
chk "KDE's words: color, Letter, its screen's 96 dpi not taken" "sheet kde 6 612x792 && grep -qE 'PR kde onLayout NA_LETTER 8500x11000 color 2 .* dpi 300' $X"
chk "a paper of no standard" "sheet custom 6 283x425"
chk "a picture on one page" "sheet a4image 1 595x842 && [ \$(pdfimages -list $O/pdf/a4image.pdf | grep -c image) -ge 1 ]"
chk "a WebView's page over several sheets" "[ \$(pdf a4web | sed -n 's/^Pages: *//p') -ge 3 ] && pdftotext $O/pdf/a4web.pdf - | grep -q 'Web heading' && pdftotext $O/pdf/a4web.pdf - | grep -q 'Paragraph 120'"
chk "each document with the token of its dialog" "[ \$(grep -c '^Print ' $P) = 10 ] && ! grep '^Print ' $P | grep -v error | awk '{sub(\"token=\", \"\", \$3); if (\$2 != \$3) bad = 1} END {exit !bad}'"
chk "the job's states as AOSP's: created, queued (a poll may miss it), started until the desktop has the document, completed" "[[ '$(st a4)' =~ ^12?35$ ]]"
chk "... completed also where KDE's backend answers 2" "[[ '$(st kde)' =~ 5$ ]]"
chk "the adapter's contract: onStart once, onFinish at the end" "[ \$(grep -c 'PR a5 onStart' $X) = 1 ] && [ \$(grep -c 'PR a5 onFinish' $X) = 1 ]"
chk "cancelled in the desktop's dialog: the job cancelled, no layout" "[ '$(st no)' = 17 ] && ! grep -q 'PR no onLayout' $X && grep -q 'PR no onFinish' $X"
chk "pages the document has not: told, the job cancelled, nothing printed" "[ '$(st beyond)' = 17 ] && grep -q Button $O/views-beyond.txt && ! grep -q '^Print beyond' $P"
chk "a layout that fails: told, the job cancelled" "[ '$(st fail)' = 17 ] && grep -q Button $O/views-fail.txt && ! grep -q '^Print fail' $P"
chk "a slow app: a dialog with Cancel, which cancels its layout" "[ -e $O/progress ] && grep -q 'PR slow layout cancelled' $X && [ '$(st slow)' = 17 ]"
chk "the portal refuses the document: the job failed, Android's notification tells" "[[ '$(st error)' =~ 67$ ]] && grep -q 'channel=PRINT_FAILURES' $O/notification.txt"
chk "... no notification of the progress" "! grep -q 'channel=PRINT_PROGRESS' $O/notification.txt"
chk "Back while the desktop's dialog is open: it closes, the job cancelled" "grep -q '^Close open1' $P && [ '$(st open1)' = 17 ]"
chk "the app's activity ends: the desktop's dialog closes" "grep -q '^Close open2' $P"
chk "the portal goes while its dialog is open: told, the job cancelled" "[ -e $O/portalgone ] && [ '$(st open3)' = 17 ]"
chk "no crash of the spooler" "! grep -A3 'FATAL EXCEPTION' $L | grep -q $SP"
# a world without the portal
bus
world_start; install_apks $B/printtest.apk; start none $A/.Main --es go text --es title none; waitfor 'PR none' 20; world_stop
chk "without the portal: no feature, print() gives no job, as on a device without printing" "applog $A | grep -q 'PR none feature false' && applog $A | grep -q 'PR none no job'"
world_end
