#!/bin/bash
# Smoke test "share": the desktop's programs as targets of Android's choosers (AhlDesktopFiles' activities "Desktop
# application" and "E-mail (desktop)", ahl.DesktopOpen) on the device world (world.sh) with tests/smoke/portalfake.py as the
# OpenURI and Email portals on a session bus of the test's own, never the desktop's. io.github.jimbambuli.ahl.share (sharetest):
#   targets  what Android's choosers list for its intents (queryIntentActivities): the desktop's targets beside the app's own
#   link     a https link: OpenURI.OpenURI
#   file     its file (a content Uri of its provider, with a read grant): OpenFile of a copy with the file's name, the
#            desktop asks for the program (ask), the copy's bytes are the file's
#   nogrant  the same file without a grant: the target may not read it, nothing goes to the desktop
#   foreign  a picture of the shell's in MediaStore, by its Uri and by its path, and a document of the desktop files' provider, neither of which the
#            app may read, though the target may: nothing goes to the desktop, nor into an e-mail
#   mail     a mailto: link with a text: ComposeEmail with address, subject, body
#   sharetext, sharelink, sharefile, mailfile  shared text as an e-mail; the link in a shared text; a shared file to a desktop program; a shared file as an
#            attachment of an e-mail
#   chooser  shared text with Intent.createChooser: it resolves and its window (AOSP's IntentResolver) is there
# The choosers' own windows (ResolverActivity, IntentResolver) are AOSP's and not driven here (CtsSharesheetTestCases does) (world.sh's views carry no text).
# usage: share.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $0)/world.sh; world_init "$1" "$2"
A=io.github.jimbambuli.ahl.share D=io.github.jimbambuli.ahl.desktopfiles
rm -f $O/bus.txt; dbus-daemon --config-file=$T/data/bus.conf --nofork --print-address=1 --address=unix:path=$O/ses > $O/bus.txt & BD=$!
await 30 test -s $O/bus.txt
export DBUS_SESSION_BUS_ADDRESS=$(head -1 $O/bus.txt)
python3 -I $B/portalfake.py $O/pf > $O/portal.log 2>&1 & PF=$!
for i in $(seq 50); do dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.portal.Desktop 2>/dev/null | grep -q true && break; sleep 0.1; done
world_start
install_apks $B/sharetest.apk
# (the picture: made by the shell, a test's executeShellCommand with uid 2000, so another app's to MediaStore)
install_apks $B/shell.apk; F=/storage/emulated/0/Pictures/foreign.png
shrun() { echo "$1: $(timeout 60 $T/own/bin/ahl sandbox am cmd instrument -w --no-hidden-api-checks -e run "$1" io.github.jimbambuli.ahl.shell/.Shell 2>&1 | sed -n 's/^INSTRUMENTATION_RESULT: //p')"; }
await 60 storage_mounted
{ shrun "mkdir -p ${F%/*}"; shrun "cp /system/etc/hosts $F"; shrun "ls -l $F"; shrun "content query --uri content://media/external/file --projection _id --where _data='$F'"; } > $O/foreign.txt 2>&1
FU=$(sed -n 's/.*Row: 0 _id=\([0-9]*\).*/content:\/\/media\/external\/file\/\1/p' $O/foreign.txt)
start share $A/.Main --es foreign "$FU,content://$D.documents/document/f%3A1,file://$F" --es go link,file,nogrant,foreign,mail,sharetext,sharelink,sharefile,mailfile,chooser
waitfor 'SH done' 90
for i in $(seq 100); do [ $(grep -cE '^(OpenURI|OpenFile|ComposeEmail) ' $O/portal.log) -ge 7 ] && break; sleep 0.1; done; sleep 1
waitfor 'Displayed com.android.intentresolver/.ChooserActivity' 30
world_stop
kill $PF $BD 2>/dev/null; wait $PF $BD 2>/dev/null
applog $A > $O/app.log
P=$O/portal.log X=$O/app.log
c() { if grep -qE -- "$2" $3 2>/dev/null; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
# (a link: the desktop's browser is the device's browser, which hides apps that handle links of no verified domain, the
# app's viewer among them, as on a device with a browser: DomainVerificationService)
c "choosers list the desktop: a link (its browser)" "SH targets view-https $D/$D.DesktopOpen=Desktop application" $X
c "... a file" "SH targets view-file .*$D/$D.DesktopOpen=Desktop application" $X
c "... shared text (beside the app's receiver): as an e-mail" "SH targets send-text .*$D/$D.DesktopMail=E-mail \\(desktop\\).*$A/$A.Main\\\$Receiver=Share receiver" $X
c "... a shared file: a desktop program, an e-mail" "SH targets send-file .*$D/$D.DesktopOpen=Desktop application.*$D/$D.DesktopMail=E-mail \\(desktop\\)|SH targets send-file .*$D/$D.DesktopMail=E-mail \\(desktop\\).*$D/$D.DesktopOpen=Desktop application" $X
c "... a mailto: link" "SH targets sendto-mailto .*$D/$D.DesktopMail=E-mail \\(desktop\\)" $X
no=$(grep -c 'SH FAILED' $X); c "every intent started" "SH done" $X; [ "$no" = 0 ] || { echo "FAIL ... $no failed" >> $O/summary.txt; ok=1; }
c "a link to the desktop (OpenURI)" "^OpenURI https://example.org/a\\?b=c \\{\\}" $P
c "a file to the desktop: a copy with its name, its bytes, the desktop asks for the program" "^OpenFile /.*/desktop-open/[a-z0-9]+/picture.png same=True bytes=b'.x89PNG' \\{'ask': True\\}" $P
c "... read with the target's grant" "broker: desktop open: OpenFile picture.png from uid" $O/broker.log
c "no file without a grant: the target may not read it" "desktop open: no access to content://$A.files/picture.png" $L
c "a picture of another app is there" "^content://media/external/file/[0-9]+$" <(echo "$FU")
c "what the app itself may not read: the picture, by its Uri" "SH may not read $FU" $X
c "... a program of the desktop does not get it" "desktop open: the sender may not read $FU" $L
c "... nor by its path" "desktop open: the sender may not read file://$F" $L
c "... nor an e-mail" "desktop mail: the sender may not read $FU" $L
[ $(grep -cE "desktop (open|mail): (the sender may not read|no access to) content://$D.documents/document/f%3A1" $L) = 2 ] && echo "ok   ... nor a document of the desktop files' provider" >> $O/summary.txt || { echo "FAIL a document of the desktop files' provider" >> $O/summary.txt; ok=1; }
grep -q foreign $P && { echo "FAIL the picture of another app is at the desktop" >> $O/summary.txt; ok=1; } || echo "ok   nothing of it is at the desktop" >> $O/summary.txt
c "a mailto: link as an e-mail" "^ComposeEmail  \\{'addresses': \\['a@example.org'\\], 'body': 'Text', 'subject': 'Greetings'\\}" $P
c "the link in a shared text to the desktop, without the sentence's full stop" "^OpenURI https://example.org/article \\{\\}" $P
c "shared text as an e-mail" "^ComposeEmail  \\{'body': 'Hello world', 'subject': 'Subject'\\}" $P
c "a shared file to a desktop program" "^OpenFile /.*/desktop-open/[a-z0-9]+/picture.png same=True .*\\{'ask': True\\}" $P
c "a shared file as an attachment of an e-mail" "^ComposeEmail  \\{'attachment_fds': \\[.*/desktop-open/[a-z0-9]+/picture.png same=True bytes=b'.*x89PNG'.*\\], 'body': 'Picture'\\}" $P
c "the share sheet: a chooser resolves before its start" "SH chooser resolves ComponentInfo\{com.android.intentresolver/" $X
c "... its window is drawn" "Displayed com.android.intentresolver/.ChooserActivity" $L
n=$(grep -c '^OpenFile ' $P); [ "$n" = 2 ] && echo "ok   two files opened (not the one without a grant)" >> $O/summary.txt || { echo "FAIL files opened: $n, not 2" >> $O/summary.txt; ok=1; }
world_end
