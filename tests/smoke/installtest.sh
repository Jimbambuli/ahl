# Smoke test "install", part one (sourced by pkg.sh, AHL_TEST_CLI: the AppImage): the installation and the removal as a user has them: no AHL_HOME, started without a terminal
unset AHL_HOME; export AHL_SPLASH=1; ID=io.github.Jimbambuli.AHL ST=io.github.jimbambuli.ahl.settings P=io.github.jimbambuli.ahl.hello; ok=0; : > $O/summary.txt
D=$XDG_DATA_HOME K=$XDG_DATA_HOME/ahl E=$XDG_DATA_HOME/applications/$ID.desktop
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
shot() { spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; }
mkdir -p $O/bin; for x in pkexec sudo; do printf '#!/bin/bash\necho "%s $*" >> %s/root.txt; exit 1\n' $x $O > $O/bin/$x; chmod 755 $O/bin/$x; done; export PATH=$O/bin:$PATH   # never the machine's
until_() { local i; for i in $(seq $(($1 * 5))); do eval "$2" && return 0; sleep 0.2; done; return 1; }
cp $CLI $O/AHL.AppImage; A=$O/AHL.AppImage
# the windows for what a system lacks: shown, the button's answer
for n in allow vulkan "glibc 2.39" "programs unzip"; do f=$O/need.txt; echo "need $n" > $f; $T/own/bin/ahl_splash $f 1.0 < $f > /dev/null 2>&1 & W=$!; sleep 2; shot "need-${n%% *}"
  if [ "$n" = allow ]; then echo "windows $(python3 -I $T/broker/appdrive.py $O /dev/null $O $(readlink -f $T/own)/bin/fakein $ID geo: 2>&1 | tail -3 | tr '\n' ' ')" >> $O/steps.txt; fi
  kill $W; wait $W 2> /dev/null; done
$A > $O/start.txt 2>&1 < /dev/null & S=$!
until_ 20 "grep -q '^services' $K/run/splash 2> /dev/null"; sleep 0.3; shot first; head -3 $K/run/splash > $O/splash.txt; wait $S; r=$?; sleep 3; shot settings
chk "a double click starts AHL ($r), the splash screen says it is the first time" "[ $r = 0 ] && grep -qx first $O/splash.txt"
chk "AHL's own menu entry, icon and link" "grep -qx 'Exec=$K.AppImage --uri %u $ST' $E && [ -s $D/icons/hicolor/scalable/apps/$ID.svg ] && [ \$(readlink $K.AppImage) = $A ]"
command -v desktop-file-validate > /dev/null && chk "the entry is valid" "desktop-file-validate $E"
x=$(sed -n 's/^Exec=//p' $E); x=${x/\%u /}; eval "$x" > $O/entry.txt 2>&1 < /dev/null; r=$?; chk "the menu entry opens AHL Settings ($r)" "[ $r = 0 ]"
$K.AppImage --install $T/broker/hello.apk > $O/install.txt 2>&1; chk "an app installed: its entry" "until_ 10 '[ -f $D/applications/$ID.$P.desktop ]'"
mv $A $O/moved.AppImage; A=$O/moved.AppImage; $A list > /dev/null 2>&1; chk "moved, started once: link and entry follow" "[ \$(readlink $K.AppImage) = $A ] && grep -qF '$K.AppImage' $E"
# AHL Settings' removal: what ahl.AppConfig leaves for the command that started the world
echo keep > $K/run/uninstall; timeout 60 $A stop > $O/stop.txt 2>&1; until_ 20 "[ ! -e $E ]"; sleep 2; shot removed; pgrep -f ahl_splash > $O/removed.txt; pkill -f ahl_splash
chk "removed, the data kept: entries, link gone; a window names the file" "[ -s $O/removed.txt ] && [ ! -e $E ] && [ ! -e $D/applications/$ID.$P.desktop ] && [ ! -L $K.AppImage ] && [ -d $K/reg ] && [ -f $A ]"
$A list > $O/list.txt 2>&1; chk "started again: the app is still there" "grep -q $P $O/list.txt"
$A --uninstall --purge > $O/purge.txt 2>&1 < /dev/null; r=$?
chk "--uninstall --purge: nothing left but the file ($r; $(ls -A $D | tr '\n' ' '))" "[ $r = 0 ] && [ ! -e $K ] && [ ! -e $E ] && [ -f $A ]"
chk "no process of AHL is left" "! pgrep -f 'ahl.D broker $K' > /dev/null"
CLI=true; cat $O/summary.txt; [ $ok = 0 ]
