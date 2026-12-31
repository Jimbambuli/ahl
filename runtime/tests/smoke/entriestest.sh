# Smoke test "install", part two (sourced by pkg.sh, AHL_TEST_CLI: the AppImage): menu entries and icons as the desktop finds them, entries of apps never offered, a start that fails, a data directory that was moved
[ -n "$AHL_TEST_CLI" ] || { echo "FAIL AHL_TEST_CLI names no AppImage: a tree alone has no menu entries of AHL and no AHL Settings" | tee $O/summary.txt; exit 2; }
unset AHL_HOME LANGUAGE LC_ALL LC_MESSAGES; export AHL_SPLASH=1 LANG=C.UTF-8; P=io.github.jimbambuli.ahl.hello K=$XDG_DATA_HOME/ahl D=$XDG_DATA_HOME ID=io.github.Jimbambuli.AHL ok=0; : > $O/summary.txt
mkdir -p $O/bin; for x in pkexec sudo; do printf '#!/bin/bash\nexit 1\n' > $O/bin/$x; chmod 755 $O/bin/$x; done; export PATH=$O/bin:$PATH
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
until_() { local i; for i in $(seq $(($1 * 5))); do eval "$2" && return 0; sleep 0.2; done; return 1; }
E=$D/applications/$ID.$P.desktop I=$D/icons/hicolor
mkdir -p $I/256x256/apps; echo old > $I/icon-theme.cache; touch -d '2020-01-01' $I/icon-theme.cache $I
dbus-monitor --session "type='signal',interface='org.kde.KIconLoader'" > $O/iconsignal.txt 2>&1 & DM=$!
$CLI --install $T/broker/hello.apk > $O/install.txt 2>&1; until_ 10 "[ -f $E ]"; sleep 1
chk "an icon written: hicolor is touched, its old cache renewed ($(stat -c %y $I | cut -c1-10), $(stat -c '%y %s' $I/icon-theme.cache | cut -c1-40))" "[ \$(stat -c %Y $I) -gt 1700000000 ] && [ \$(stat -c %Y $I/icon-theme.cache) -ge \$(stat -c %Y $I/256x256/apps) ] && grep -qa '$ID.$P' $I/icon-theme.cache"
chk "... and KDE told, from the world and from the command ($(grep -c iconChanged $O/iconsignal.txt))" "[ \$(grep -c iconChanged $O/iconsignal.txt) -ge 2 ]"; kill $DM
chk "AHL's icons, coloured and symbolic, are the desktop's" "[ -s $I/scalable/apps/$ID.svg ] && [ -s $I/symbolic/apps/$ID-symbolic.svg ]"
$CLI stop > /dev/null 2>&1; sed -i "/^$P offered/d" $K/broker/system/app-config; rm -f $E
$CLI > $O/again.txt 2>&1 < /dev/null; chk "an installed app that was never offered: its entry at the start ($(grep -a 'desktop entr' $K.outside/log/broker.log | cut -c1-120 | tr '\n' ';'))" "until_ 15 '[ -f $E ]'"
# another AppImage that is asked for its version or its help starts nothing: the entries call the one before
cp --reflink=auto $CLI $O/other.AppImage; N=$(readlink $K.AppImage) S=$(sha256sum $D/applications/$ID.desktop)
$O/other.AppImage --version > $O/other.txt 2>&1; $O/other.AppImage --help >> $O/other.txt 2>&1
chk "another AppImage says its version ($(head -1 $O/other.txt)): AHL's link and menu entry stay ($N)" "grep -q '^ahl [0-9]' $O/other.txt && [ -n '$N' ] && [ \"\$(readlink $K.AppImage)\" = '$N' ] && [ \"\$(sha256sum $D/applications/$ID.desktop)\" = '$S' ]"
E1=$O/none; (export HOME=$E1 XDG_DATA_HOME=$E1; unset XDG_CACHE_HOME; mkdir $E1; $CLI --version; $CLI --size 500x500 --help; $CLI --wrong; $CLI check) > $O/asked.txt 2>&1
chk "version, help, a wrong option and check make nothing ($(find $E1 -mindepth 1 | head -3 | tr '\n' ' '))" "[ -z \"\$(ls -A $E1)\" ] && grep -q '^usage: ahl' $O/asked.txt && grep -q 'unknown option --wrong' $O/asked.txt"
$O/other.AppImage list > $O/other-list.txt 2>&1; chk "... it is started: they call it" "[ \"\$(readlink $K.AppImage)\" = $O/other.AppImage ]"
$CLI list > /dev/null 2>&1; rm $O/other.AppImage
# from the AppImage to a package (the tree as one, by AHL_COMMAND) and back, what was before is gone: AHL started once, the app starts by its entry, which is else as the user made it
sed -i 's/^Name=.*/Name=Mine/' $E; mkdir $O/pkg; ln -s $T/own/bin/ahl $O/pkg/ahl
opened() {   # WHO COMMAND
  local x r; x=$(sed -n 's/^Exec=//p' $E); (eval "${x/\%u /}") > $O/opened-$1.txt 2>&1 < /dev/null; r=$?
  chk "$1: the app's entry starts it (${x%% *}, $r)" "[ $r = 0 ] && [ '${x%% *}' = $2 ] && grep -q '^Status: ok' $O/opened-$1.txt && grep -qx Name=Mine $E"
}
opened AppImage $K.AppImage
$CLI stop > /dev/null 2>&1; ln -sfn $O/gone.AppImage $K.AppImage; export AHL_COMMAND=$O/pkg/ahl; $AHL_COMMAND list > $O/package.txt 2>&1; opened package $AHL_COMMAND
$AHL_COMMAND stop > /dev/null 2>&1; unset AHL_COMMAND; rm -r $O/pkg; $CLI list > /dev/null 2>&1; opened AppImage-again $K.AppImage
# the user locked by a PIN, as before the desktop's keyring opened it
$CLI shell cmd lock_settings set-pin 1234 > $O/pin.txt 2>&1; $CLI stop > /dev/null 2>&1; sed -i "/^$P offered/d" $K/broker/system/app-config; rm -f $E
timeout 100 $CLI > $O/locked.txt 2>&1 < /dev/null & LP=$!
until_ 60 "[ -S $K/run/sock/shell.sock ]"; chk "... also while the user is locked ($(timeout 30 $CLI shell dumpsys user 2> /dev/null | grep -m1 -o 'State: .*'))" "until_ 15 '[ -f $E ]'"
$CLI shell cmd lock_settings clear --old 1234 >> $O/pin.txt 2>&1; sleep 2; kill $LP 2> /dev/null; wait $LP
$CLI --uninstall < /dev/null > $O/keep.txt 2>&1; chk "removed, the data kept: no entry, no icon of AHL" "[ ! -e $E ] && [ -z \"\$(find $I -name '$ID*')\" ]"
$CLI > $O/back.txt 2>&1 < /dev/null; chk "started again: the entries are back" "until_ 15 '[ -f $E ]' && [ -f $D/applications/$ID.desktop ]"
# a start that fails
$CLI stop > /dev/null 2>&1; mv $K/dalvik-cache $K/dc; echo x > $K/dalvik-cache
Q=$(sed -n 's/^Exec=//p' $D/applications/$ID.desktop); (eval "${Q/\%u /}" > $O/fail.txt 2>&1 < /dev/null; echo "rc $?" >> $O/fail.txt) & F=$!
told() { grep -c '^NOTIFY .*|the Android services did not start.*urgency=2' $O/notify.log; }
wait $F; chk "the services do not start: a notification says it and stays" "[ \$(told) = 1 ] && grep -qx 'rc 1' $O/fail.txt"
tail -5 $K.outside/log/broker.log > $O/fail-broker.txt; rm $K/dalvik-cache; mv $K/dc $K/dalvik-cache
# without the splash screen (switched off): all the same
echo "io.github.jimbambuli.ahl.settings splash off" >> $K/broker/system/app-config; mv $K/dalvik-cache $K/dc; echo x > $K/dalvik-cache
(export LANG=de_DE.UTF-8; eval "${Q/\%u /}" > $O/fail2.txt 2>&1 < /dev/null) & F=$!
wait $F; chk "... also with the splash screen switched off, in the desktop's language" "[ \$(told) = 1 ] && [ \$(grep -c '^NOTIFY .*|Die Android-Dienste sind nicht gestartet.*urgency=2' $O/notify.log) = 1 ]"; rm $K/dalvik-cache; mv $K/dc $K/dalvik-cache
# the data directory moved: the links in it named the old place
sed -i '/splash off/d' $K/broker/system/app-config; ln -sfn /nonexistent/reg $K/broker/app; ln -sfn /nonexistent/storage $K/broker/media
$CLI list > $O/moved.txt 2>&1; chk "links of a data directory that was moved are set anew" "grep -q $P $O/moved.txt && [ -d $K/broker/app ] && [ -d $K/broker/media ]"
cat $O/summary.txt; [ $ok = 0 ]
