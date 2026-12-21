# settingsdrive.sh: driving AHL Settings in a world of world.sh (sourced by settingsui.sh and settingsvals.sh after world_init;
# P: AHL Settings' package). Its views from WindowManager's view dump (no texts), its texts from its own dump (texts, text).
# a session bus of the test's own in OUTDIR, which the world sees, without service activation (data/bus.conf: no desktop
# portal is started on it, saveportal.py is the only one); it ends in world_stop
testbus() {
  rm -f $O/bus.txt; dbus-daemon --config-file=$T/data/bus.conf --nofork --print-address=1 --address=unix:path=$O/bus > $O/bus.txt 2>&1 & WBD=$!
  await 30 test -s $O/bus.txt
  export DBUS_SESSION_BUS_ADDRESS=$(head -1 $O/bus.txt)
}
seen() { views "$P/" | grep -q " id/$1 "; }   # VIEW: shown in AHL Settings' window now
waitany() { local i; for i in $(seq $(( ${2:-10} * 5 ))); do views . | grep -qE " (android:)?id/$1 " && return 0; sleep 0.2; done; return 1; }   # VIEW [S]: in any window (a dialog's)
waitview() { local i; for i in $(seq $(( ${2:-10} * 5 ))); do seen $1 && return 0; sleep 0.2; done; return 1; }   # VIEW [S]
frame() { dumpsys window windows | awk -v p="$P/" 'index($0, "Window #") {f = index($0, p) > 0} f && match($0, / frame=\[-?[0-9]+,-?[0-9]+\]\[-?[0-9]+,-?[0-9]+\]/) {s = substr($0, RSTART + 8, RLENGTH - 9); gsub(/[^-0-9]+/, " ", s); print s; exit}'; }
focused() { dumpsys window 2> /dev/null | grep -m1 'mCurrentFocus='; }   # the window with Android's focus
top() { dumpsys activity activities 2> /dev/null | grep -m1 -E 'topResumedActivity|ResumedActivity' | grep -oE 'u0 [^ /]+' | cut -c4-; }   # the resumed activity's package
shot() {   # NAME: the screen cut to the window (KWin's place differs from Android's frame)
  spectacle -b -n -f -o $O/full-$1.png > /dev/null 2>&1
  python3 -I -c "import sys; from PIL import Image; im = Image.open(sys.argv[1]).convert('RGB'); im.crop(im.getbbox()).save(sys.argv[2])" \
    $O/full-$1.png $O/shot-$1.png 2>> $O/drive.txt && rm -f $O/full-$1.png
}
# tap a row, scrolling the page first if it lies below or above the window
taprow() {   # VIEW (an id, or CLASS#N: the N-th view of that class)
  local v f s=id/$1; [[ $1 == *#* ]] && s=$1
  v=$(views "$P/" | python3 -I $B/viewdump.py --pick $s) || { echo "tap $1: no such view" >> $O/drive.txt; views "$P/" > $O/views-missing-$1.txt 2>&1; cp $O/views.zip $O/views-missing-$1.zip; return 1; }
  f=($(frame)); set -- $1 $v
  for i in 1 2 3 4 5 6; do [ $3 -lt $(( ${f[3]} - 40 )) ] && [ $3 -gt $(( ${f[1]} + 120 )) ] && break
    if [ $3 -le $(( ${f[1]} + 120 )) ]; then local x=$(( $(xof page_pane) + 10 ))   # above: up, on the page's margin (not in a box that scrolls)
      sh input swipe $x $(( ${f[1]} + 200 )) $x $(( ${f[3]} - 60 )) 300 >> $O/drive.txt 2>&1
    else local x=$(( $(xof page_pane) + 10 )); sh input swipe $x $(( ${f[3]} - 60 )) $x $(( ${f[1]} + 200 )) 400 >> $O/drive.txt 2>&1; fi; sleep 0.8
    v=$(views "$P/" | python3 -I $B/viewdump.py --pick $s) || return 1; set -- $1 $v; done
  # the row at rest (a page still loading or sliding in moves it; a busy app lays out late): the same place twice
  local w; for i in $(seq 20); do sleep 0.3; w=$(views "$P/" | python3 -I $B/viewdump.py --pick $s) || return 1; [ "$w" = "$2 $3" ] && break; set -- $1 $w; done
  echo "tap $1 at $2 $3" >> $O/drive.txt; sh input tap $2 $3 >> $O/drive.txt 2>&1
}
xof() { views "$P/" | awk -v id="id/$1" '$3 == id {print $4; exit}'; }   # VIEW: its left edge on the display (px)
# narrow: the page lies over the list (covered views stay in the dump, so compare places)
covered() { local p=$(xof page_pane) l=$(xof list_pane); [ -n "$p" ] && [ -n "$l" ] && [ $p -le $(( l + 8 )) ]; }
open_page() {   # PAGE: its row in the list (narrow: Back first while a page lies over the list), then its view
  covered && { key 4; sleep 1; }
  taprow page_$1 && waitview shown_$1 10
}
window() {   # NAME WxH: AHL Settings anew in a window of that size (the app's AppConfig size, as ahl --size)
  # wait for the home screen's restart after the force stop, else it starts after us and hides our window
  local n=$(grep -ac 'ahl.settings.HomeActivity,RESUME_ACTIVITY' $L)
  sh activity force-stop $P >> $O/drive.txt 2>&1
  timeout 60 bash $B/box.sh am config put $P size $2 >> $O/drive.txt 2>&1
  for i in $(seq 100); do [ $(grep -ac 'ahl.settings.HomeActivity,RESUME_ACTIVITY' $L) -gt $n ] && break; sleep 0.1; done; sleep 1
  start $1 $P/.MainActivity; waitview page_apps 30 || waitview shown_apps 5
  echo "$1 window $(frame)" >> $O/steps.txt
}

# texts: the texts of AHL Settings' window now (its Activity.dump in `dumpsys activity top`: "ID CLASS [x] TEXT" ([o]: off, [x-] [o-]: disabled), ID the view's
# or its nearest parent's with one), OUTDIR/texts.txt; txt ID: the texts under that id, one per line
texts() { dumpsys activity top 2> /dev/null | awk '/AHL Settings texts:/ {f = 1; next} f && !/^      / {exit} f {sub(/^ +/, ""); print}' > $O/texts.txt; }
txt() { texts; awk -v id="$1" '$1 == id {sub(/^[^ ]+ [^ ]+ (\[[^]]*\] )?/, ""); print}' $O/texts.txt; }
checked() { texts; awk -v id="$1" '$1 == id && $2 ~ /(Switch|CheckBox|RadioButton)$/ {print ($3 ~ /^\[x/) ? "on" : "off"; exit}' $O/texts.txt; }   # ID: its switch
# switch TITLE: the state (on, off) of the switch of the row with that title; tapswitch TITLE: a tap on its row (the N-th switch of
# the window: the texts and the view dump list the shown views in the same order)
switch() { texts; awk -v t="$1" 'f && $2 ~ /Switch$/ {print ($3 ~ /^\[x/) ? "on" : "off"; exit} {x = $0; sub(/^[^ ]+ [^ ]+ (\[[^]]*\] )?/, "", x)} x == t {f = 1}' $O/texts.txt; }
tapswitch() { texts; local n=$(awk -v t="$1" '$2 ~ /Switch$/ {n++; if (f) {print n; exit}} {x = $0; sub(/^[^ ]+ [^ ]+ (\[[^]]*\] )?/, "", x)} x == t {f = 1}' $O/texts.txt)
  [ -n "$n" ] && taprow MaterialSwitch#$n; }
# radio LABEL: a tap on the radio button with that text (the N-th of the window); radioon LABEL: on if it is chosen
radio() { texts; local n=$(awk -v t="$1" '$2 ~ /RadioButton$/ {n++; x = $0; sub(/^[^ ]+ [^ ]+ \[[^]]*\] /, "", x); if (x == t) {print n; exit}}' $O/texts.txt)
  [ -n "$n" ] && taprow MaterialRadioButton#$n; }
radioon() { texts; awk -v t="$1" '$2 ~ /RadioButton$/ {x = $0; sub(/^[^ ]+ [^ ]+ \[[^]]*\] /, "", x); if (x == t) {print ($3 ~ /^\[x/) ? "on" : "off"; exit}}' $O/texts.txt; }
