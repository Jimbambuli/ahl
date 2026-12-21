#!/bin/bash
# Smoke test "locale" (R67): the system's language and region formats are the desktop's (AHL 8.3 §4): the desktop's LANG and
# LC_TIME, LC_MEASUREMENT (LC_ALL, LANGUAGE) reach Android as one locale with the Unicode extensions of Settings' regional
# preferences (ahl.DesktopFormats), and a change of the desktop's is taken at the next start of the world. The app
# localetest prints what an app sees of the locale, the clock, the number format, the first day of the week and the
# temperature unit; AHL Settings' page Display shows the language and region of the desktop.
#  - world 1, de_CH: 24 hours, Monday, apostrophe thousands, Celsius;
#  - world 2 (the data of world 1), en_US: 12 hours, Sunday, comma thousands, Fahrenheit, the change logged at the start;
#  - world 3 (again): the messages' en_US, the formats' de_CH (LC_TIME, LC_MEASUREMENT): English with 24 hours, Monday, Celsius;
#  - world 4 (again): C: the world stays as it was (the device build's language is not overwritten).
# Needs AHL_SETTINGS_APK (the page Display's screenshot).
# usage: locale.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.localetest; SP=io.github.jimbambuli.ahl.settings; S=${AHL_SETTINGS_APK:-}
rm -f $O/summary-w*.txt $O/w[1-4]-* $O/shot-*.png
if [ ! -f "$S" ]; then echo "FAIL AHL Settings' APK (AHL_SETTINGS_APK) missing" >> $O/summary.txt; ok=1; world_end; fi
export WKEEP=1 WH=$(mktemp -d /tmp/ahl-world.XXXXXX)   # one data directory for all worlds
shot() {   # NAME: the screen cut to the window
  spectacle -b -n -f -o $O/full-$1.png > /dev/null 2>&1
  python3 -I -c "import sys; from PIL import Image; im = Image.open(sys.argv[1]).convert('RGB'); im.crop(im.getbbox()).save(sys.argv[2])" \
    $O/full-$1.png $O/shot-$1.png 2>> $O/drive.txt && rm -f $O/full-$1.png
}
desktop() {   # VAR=VALUE...: the desktop's locale of the next world (what a login of the user sets)
  unset LANGUAGE LC_ALL LC_MESSAGES LC_TIME LC_NUMERIC LC_MEASUREMENT LC_PAPER; export LANG=C.UTF-8
  local v; for v; do export "$v"; done
}
world() {   # NAME: the world with the desktop's locale set, the app's lines, AHL Settings' page Display
  local n=$1
  world_start --ro-bind $(readlink -f $S) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk
  [ -e $WH/installed ] || { install_apks $B/localetest.apk; touch $WH/installed; }
  sh activity force-stop $P >> $O/drive.txt 2>&1
  start $n $P/.Main; waitfor 'LOCALE done' 30
  grep -a 'LOCALE ' $WL/$P.log | sed 's/^.*LOCALE //' | awk '/^tag /{n = 0} {a[n++] = $0} END {for (i = 0; i < n; i++) print a[i]}' > $O/$n-app.txt   # the last report
  cp $O/broker.log $O/$n-broker.log
  start $n-settings $SP/.MainActivity --es page DISPLAY; sleep 4
  views "$SP/" | grep -q ' id/language_region ' && echo "$n language_region" >> $O/steps.txt
  shot $n-display
  world_stop
  cp $O/logcat.txt $O/$n-logcat.txt
}
val() { sed -n "s/^$2 //p" $O/$1-app.txt | head -1; }   # WORLD NAME: the app's value
pgrep_() { LC_ALL=C.UTF-8 grep -qP "$1"; }   # PCRE on the value in stdin (UTF-8)
swiss() { val w1 number | pgrep_ '^1[\x{2019}\x{27}]234[\x{2019}\x{27}]567\.891$'; }
pm() { val w2 time | pgrep_ '^1:05[\x{202f}\x{a0} ]?PM$'; }

desktop LANG=de_CH.UTF-8;                                                        world w1
desktop LANG=en_US.UTF-8;                                                        world w2
desktop LANG=en_US.UTF-8 LC_TIME=de_CH.UTF-8 LC_MEASUREMENT=de_CH.UTF-8;         world w3
desktop LANG=C;                                                                  world w4
rm -rf $WH

chk "de_CH: the locale has the desktop's language, region and the regional preferences" "[ \"\$(val w1 tag)\" = de-CH-u-fw-mon-hc-h23-mu-celsius ]"
chk "de_CH: the clock is 24 hours, the week begins on Monday" "[ \"\$(val w1 hour24)\" = true ] && [ \"\$(val w1 firstday)\" = 2 ] && val w1 time | grep -qx '13:05'"
chk "de_CH: the number has the apostrophe as thousands separator (Swiss format)" "swiss"
chk "de_CH: the temperature is in Celsius, the measuring system metric" "val w1 temperature | grep -q '°C' && [ \"\$(val w1 system)\" = SI ]"
chk "en_US: the locale has the desktop's language and region and the regional preferences" "[ \"\$(val w2 tag)\" = en-US-u-fw-sun-hc-h12-mu-fahrenhe ]"
chk "en_US: the clock is 12 hours, the week begins on Sunday, comma thousands" "[ \"\$(val w2 hour24)\" = false ] && [ \"\$(val w2 firstday)\" = 1 ] && pm && [ \"\$(val w2 number)\" = '1,234,567.891' ]"
chk "en_US: the temperature is in Fahrenheit, the measuring system US" "val w2 temperature | grep -q '°F' && [ \"\$(val w2 system)\" = US ]"
chk "the change of the desktop's locale is taken at the start of the world (the broker's log, the language changed)" \
  "grep -q 'desktop state: language de-CH-u-fw-mon-hc-h23-mu-celsius -> en-US-u-fw-sun-hc-h12-mu-fahrenhe' $O/w2-broker.log"
chk "English with the formats of de_CH (LC_TIME, LC_MEASUREMENT): the region and the regional preferences of the formats" "[ \"\$(val w3 tag)\" = en-CH-u-fw-mon-hc-h23-mu-celsius ]"
chk "... 24 hours, Monday, Celsius, the language still English (the time is read in English format)" \
  "[ \"\$(val w3 hour24)\" = true ] && [ \"\$(val w3 firstday)\" = 2 ] && val w3 temperature | grep -q '°C' && val w3 time | grep -qx '13:05'"
chk "C: no locale of the desktop, the broker changes none (the device build's language stays)" "! grep -q 'desktop state: language' $O/w4-broker.log && [ -n \"\$(val w4 tag)\" ]"
for w in w1 w2 w3; do chk "$w: AHL Settings' page Display shows the language and region of the desktop" "grep -qx '$w language_region' $O/steps.txt"; done
chk "a screenshot of the page Display in each world" "[ \$(ls $O/shot-w*-display.png 2>/dev/null | wc -l) -ge 4 ]"
world_end
