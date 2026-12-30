#!/bin/bash
# Smoke test "composer": the desktop's windows whatever an app shows and whatever the desktop's compositor does, in a KWin test session behind wlfault.py.
# Covers slow GPU work of one app, another app's task named on a layer, buffers the desktop or the GPU driver cannot read or of one memory described twice, many layers, buffers let go of
# after resizes and turns, a layer closed by the desktop, a modifier held while the focus comes, a compositor that hangs and one that is started again,
# one that leaves the windows behind activated (phoc), a first frame that comes to it late.
# usage: composer.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt); env COMPOSER_STEPS: only these steps (default: all, in this order)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.hello; N=io.github.jimbambuli.ahl.ndktest; F=$T/own/bin/fakein; X=$XDG_RUNTIME_DIR
STEPS=" ${COMPOSER_STEPS:-slow task refused odd same many buffers layer pip held hang restart focus} "; STEPS=${STEPS//,/ }
step() { [[ $STEPS = *" $1 "* ]]; }
rm -f $O/fault.in; mkfifo $O/fault.in
python3 -I $B/wlfault.py $X/ahlfault $X/ahlworld $O/fault.in > $O/fault.txt 2>&1 & FP=$!
await 10 grep -q '^ready' $O/fault.txt
command -v wayland-info > /dev/null && WAYLAND_DISPLAY=ahlworld wayland-info > $O/globals.txt 2>&1 || echo "time   the desktop's protocols: no wayland-info" >> $O/times.txt
world_start --setenv WAYLAND_DISPLAY ahlfault
drive() { local p=$1; shift; python3 -I $B/appdrive.py $O $L $O $F $p "$@" >> $O/drive.txt 2>&1; }   # KWin script steps on PACKAGE's windows
seen() { spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; python3 -I $B/windowshot.py $O/shot-$1.png $2 > $O/areas-$1.txt 2>&1; grep -q '^area ' $O/areas-$1.txt; }   # NAME RRGGBB: that colour is on the screen
lines() { grep -cE "$1" $L; }
layers() { sh activity force-stop $N > /dev/null 2>&1; NL=$(wc -l < $L)   # WHAT [am's extras]: the test app shows these layers; its line in R, the log since from line NL
  local n=$(cat $L $WL/*.log 2> /dev/null | grep -c 'NDKT layers '); sh activity start-activity -W -n $N/.Main --es url layers --es what "$@" > $O/start-$1.txt 2>&1
  waitfor 'NDKT layers ' 30 $((n + 1)); R=$(cat $L $WL/*.log 2> /dev/null | grep -a 'NDKT layers ' | tail -1 | sed 's/.*NDKT layers //'); sleep 1; }
since() { tail -n +$((NL + 1)) $L; }
native() { local p q; for p in $(pgrep -f $1); do [ "$(cat /proc/$p/comm)" != bash ] && [ "$(cat /proc/$p/comm)" != bwrap ] || continue; q=$p   # PROGRAM: the native service's process of this world
  while [ "${q:-0}" -gt 1 ]; do [ "$q" = "$BW" ] && { echo $p; return; }; q=$(sed -n 's/^PPid:[[:space:]]*//p' /proc/$q/status 2> /dev/null); done; done; }
composer() { native composer3-service.ranchu; }
flinger() { native /system/bin/surfaceflinger; }
held() { ls -l /proc/$(composer)/fd 2> /dev/null | grep -c dmabuf; }   # the graphic buffers the composer holds
whole() { chk "... $1: hello's window is still there, on the same connection" "seen $2 2a7f62 && [ \$(lines 'compositor.s connection broke') = 0 ]"; }
install_apks $B/hello.apk; sh package install --abi x86_64 -S $(stat -c %s $B/ndktest.apk) < $B/ndktest.apk >> $O/install.txt 2>&1
sh settings put global hidden_api_policy 1 > /dev/null 2>&1   # (the test app's SurfaceControl calls)
echo late 1500 > $O/fault.in; await 5 grep -q '^late in' $O/fault.txt   # KWin gets hello's first frame 1.5 s after AHL sent it
start hello $P/.Main; waitfor "hwc3-wayland: -> broker: shown" 30; T1=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $L | head -1 | awk '{print $3}' | tr -d :)
drive $P move:20,20; chk "a window the compositor has late is moved once it is there, and stays" "grep -qx late $O/fault.txt && grep -qx 'PASS move:20,20' $O/drive.txt"; HP=$(world_pids "^$P\$" | head -1)
chk "the buffers go to the desktop with explicit synchronization where it has that" "! grep -qs wp_linux_drm_syncobj_manager_v1 $O/globals.txt || grep -q 'buffers with explicit synchronization' $L"
if step slow; then layers slow
  chk "a layer whose GPU work takes 200 ms a frame does not hold another one up ($R)" "sed -n 's/.* took ms //p' <<< '$R' | awk '{for (i = 1; i <= NF; i++) late += \$i > 60} END {exit !(NF > 40 && late <= 2)}'"
  layers quick; echo "time   a frame whose GPU work took 10 ms: $R" >> $O/times.txt; fi
if step task; then layers task --ei task $T1
  chk "a layer an app names another app's task on stays in its own window ($R; $(since | grep -E "hwc3-wayland: layer [0-9]+ of task $T1:" | head -2 | grep -oE 'layer .*' | tr '\n' ' '))" \
    "grep -q '^task $T1;' <<< '$R' && ! since | grep -qE 'hwc3-wayland: layer [0-9]+ of task $T1:'"; fi
if step refused; then echo refuse 100 30 > $O/fault.in; await 5 grep -q '^refuse 100' $O/fault.txt; layers small; sleep 1
  chk "a buffer the desktop cannot read is shown all the same ($R; $(since | grep -oE 'the compositor refused a buffer.*' | head -1))" "grep -q '^refused' $O/fault.txt && seen refused-colour ee5500"
  whole "after it" refused; echo refuse 0 0 > $O/fault.in; await 5 grep -q '^refuse 0' $O/fault.txt; fi
if step odd; then S0=$(flinger); layers odd; sleep 2
  # AMD's driver wants rows aligned, Intel's takes these: refused with the reason told, or shown
  G=$(cat $L $WL/*.log | grep -oE 'AB24 100x30 with rows of 404 bytes: no layout of.*' | head -1); [ -n "$G" ] || { seen odd ee5500 && G="taken by the GPU driver and shown"; }
  chk "a buffer whose rows not every GPU driver takes is refused or shown, SurfaceFlinger goes on ($R; ${G:-neither})" "grep -q '^odd 1' <<< '$R' && [ -n '$G' ] && [ -n '$S0' ] && [ \"\$(flinger)\" = '$S0' ]"
  whole "after it" odd
  layers short; sleep 2; G=$(cat $L $WL/*.log | grep -oE 'AB24 100x30(: not a buffer of that size| with rows of 396 bytes: no layout of.*)' | head -1)
  chk "a buffer whose rows are shorter than its pixels is refused everywhere, SurfaceFlinger goes on ($R; ${G:-not refused})" "grep -qE '^(short |not taken by gralloc)' <<< '$R' && [ -n '$G' ] && ! seen short ee5500 && [ \"\$(flinger)\" = '$S0' ]"
  whole "after it" short; layers small; chk "... and the next app's layer is shown" "seen odd-next ee5500"; fi
if step same; then layers same; chk "one memory described as a small, then as a large buffer ($R)" "grep -q '^same 2;' <<< '$R'"; whole "after it" same
  chk "... the large one is shown, not the small one stretched" "seen same-colour aa8822"; fi
if step many; then layers many; S=$(since | grep -oE 'task [0-9]+: [0-9]+ subsurfaces' | awk '{if ($3 > m) m = $3} END {print m + 0}')
  chk "of a window's 42 layers the desktop composes 16 at most, SurfaceFlinger the others ($S)" "[ $S -gt 1 ] && [ $S -le 16 ]"; whole "with them" many; fi
if step buffers; then
  layers small; sleep 2; H0=$(held)
  drive $N "resize:640,700"; sleep 4; H1=$(held)
  layers round; sleep 2; H2=$(held)   # (the client target is in use)
  for i in 1 2 3; do for r in left normal; do kscreen-doctor output.1.rotation.$r >> $O/drive.txt 2>&1; sleep 3; done; done; sleep 3; H3=$(held)
  chk "no buffers of former sizes stay after a resize and six turns of the display (held: $H0, $H1; $H2, $H3)" "[ $H0 -gt 0 ] && [ $H1 -le $((H0 + 1)) ] && [ $H3 -le $((H2 + 2)) ] && since | grep -q 'client target buffer'"
fi
if step hang; then   # the test app's view draws all the time
  layers small; kill -STOP $KP; sleep 60; kill -CONT $KP; sleep 5
  chk "a compositor that hangs for a minute: the windows stay, the last frames come" "seen hang 5e35b1"; whole "after it" hang2; fi
sh activity force-stop $N > /dev/null 2>&1
if step layer; then
  sh activity start-activity -W -n $N/.Main --es url layers --es what pip > $O/start-pip.txt 2>&1
  waitfor 'a layer surface \(top' 20; sleep 2; seen pip d81b60; PIP=$?
  echo closelayer > $O/fault.in; await 5 grep -q '^closed' $O/fault.txt; sleep 3
  chk "picture-in-picture whose layer the desktop closed comes back" "[ $PIP = 0 ] && grep -q '^closed' $O/fault.txt && seen pip-back d81b60"
  sh activity force-stop $N > /dev/null 2>&1
fi
if step pip; then   # its window was maximized: the next one waits for the task at that size. Into picture-in-picture just then, some ms after its first frame
  C0=$(composer); HIT=0; BACK=0; TRIED=0
  for ms in 20 14 26 17 23 32 40 8; do
    layers small; drive $N maximize:1; sleep 2; sh activity force-stop $N > /dev/null 2>&1; sleep 1.5; NL=$(wc -l < $L); TRIED=$((TRIED + 1))
    sh activity start-activity -W -n $N/.Main --es url layers --es what pipsoon --ei after $ms > $O/start-pipsoon.txt 2>&1; sleep 3
    since | grep -oE 'waits for its restored size|picture-in-picture on|toplevel configured|layer surface configured' > $O/pipsoon-$ms.txt; seen pipsoon d81b60 && BACK=$((BACK + 1))
    [ "$(composer)" = "$C0" ] || break
    grep -A1 waits $O/pipsoon-$ms.txt | grep -q picture && HIT=$((HIT + 1)) && [ $HIT -ge 2 ] && break
  done
  echo "time   picture-in-picture while the window waited for its size: $HIT of $TRIED starts" >> $O/times.txt
  chk "picture-in-picture while the window waits for its restored size: a layer each time ($BACK of $TRIED), the composer goes on" "[ -n '$C0' ] && [ \"\$(composer)\" = '$C0' ] && [ $BACK = $TRIED ]"
  sh activity force-stop $N > /dev/null 2>&1
fi
if step held; then
  $T/own/bin/testlaunch $P > $O/launch.txt 2>&1 & LP=$!   # a window of the desktop's own takes the focus
  sleep 2; seen held 2a7f62; read -r _ x y w h < <(grep -m1 '^area' $O/areas-held.txt)
  $F key 29 1 sleep 200 abs $((x + 30)) $((y + h - 30)) sleep 80 btn 272 1 sleep 50 btn 272 0 sleep 500 key 46 1 sleep 40 key 46 0 sleep 100 key 29 0 sleep 200 >> $O/drive.txt 2>&1
  waitfor 'HELLO key up KEYCODE_C' 5; kill $LP 2> /dev/null
  chk "Ctrl held while the focus comes is down in the app before the next key" "cat $L $WL/*.log | grep -oE 'HELLO key (down|up) KEYCODE_[A-Z_]+' | awk '/down KEYCODE_CTRL_LEFT/ {c = 1} /down KEYCODE_C\$/ {exit !c} END {if (!c) exit 1}'"
fi
if step restart; then
  C0=$(composer); kill -KILL $KP; wait $KP 2> /dev/null; sleep 3
  KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 "${WP[@]}" kwin_wayland --virtual --no-lockscreen --socket ahlworld --width 1600 --height 1400 > $O/kwin2.log 2>&1 & KP=$!
  waitfor 'hwc3-wayland: connected again' 20; await 20 seen back 2a7f62
  chk "the compositor killed and started again: hello's window comes back, its process and the composer's the same" \
    "seen back 2a7f62 && [ -n '$HP' ] && [ \"\$(world_pids '^$P\$' | head -1)\" = '$HP' ] && [ -n '$C0' ] && [ \"\$(composer)\" = '$C0' ]"
  read -r _ x y w h < <(grep -m1 '^area' $O/areas-back.txt); k=$(cat $L $WL/*.log | grep -c 'HELLO key up KEYCODE_X')
  [ -z "$h" ] || $F abs $((x + 30)) $((y + h - 30)) sleep 80 btn 272 1 sleep 50 btn 272 0 sleep 500 key 45 1 sleep 40 key 45 0 sleep 300 >> $O/drive.txt 2>&1
  chk "... and takes a click and a key" "waitfor 'HELLO key up KEYCODE_X' 5 $((k + 1))"
fi
if step focus; then   # KWin tells wlfault.py's client nothing when it takes "activated" from a window: only the keyboard's focus tells which is in front
  front() { drive $1 minimize:0; sleep 1.5; dumpsys window | grep -m1 'mCurrentFocus=' | tee -a $O/focus.txt | grep -q " $1/"; }
  layers small; front $P; echo keepactive > $O/fault.in; await 5 grep -q '^keepactive' $O/fault.txt; front $N; front $P; A=$?; front $N; B1=$?; front $P; A2=$?
  chk "windows behind stay activated: Android's focus follows the one in front, there and back ($(tail -3 $O/focus.txt | grep -oE '[^ ]*/[^ }]*|null' | tr '\n' ' '))" "[ $A$B1$A2 = 000 ]"
  front $N; sh activity force-stop $N > /dev/null 2>&1; sleep 2; dumpsys window | grep -m1 'mCurrentFocus=' >> $O/focus.txt
  chk "... the front one closed: Android's focus is the next one's ($(tail -1 $O/focus.txt))" "tail -1 $O/focus.txt | grep -q ' $P/'"
fi
world_stop
kill $FP 2> /dev/null; wait $FP 2> /dev/null
chk "no crash of a native service" "! grep -aqE 'Fatal signal.*(composer|surfaceflinger)' $L"
world_end
