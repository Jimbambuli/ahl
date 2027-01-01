#!/bin/bash
# parts.sh: the parts of the Android half (tools/parts.py, data/parts.txt) on a made-up tree: every file in exactly one, the same content the same part, and which version it gets.
# parts.sh DIR ARCH: also that the real half in DIR (lib/ahl, share) is divided whole
R=$(cd "$(dirname "$0")/.." && pwd -P); W=$(mktemp -d); trap 'rm -rf --one-file-system "$W"' EXIT; FAILED=0
ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; FAILED=1; head -20 $W/out | sed 's/^/     /'; }
passes() { local n=$1; shift; "$@" > $W/out 2>&1 && ok "$n" || bad "$n"; }
refuses() { local n=$1 w=$2; shift 2; if "$@" > $W/out 2>&1 || ! grep -q -- "$w" $W/out; then bad "$n"; else ok "$n"; fi; }   # NAME ITS-WORDS CMD...
D=$W/half/lib/ahl L=$W/half/share/licenses/x
tree() {   # a half with a file for each line of the map below
  rm -rf $W/half; mkdir -p $D/{broker,device/{system/{fonts,bin,web},vendor/bin,odm}} $L
  echo b > $D/broker/b.dex; echo a > $D/device/system/bin/app; chmod 755 $D/device/system/bin/app; echo f > $D/device/system/fonts/F.ttf; echo w > $D/device/system/web/W.apk
  echo o > $D/device/system/web/W.odex; echo v > $D/device/vendor/bin/hal; ln -s bin/app $D/device/system/link; echo l > $L/NOTICE; printf 'ro.build.version.release=17\nro.build.version.security_patch=2027-01-05\n' > $D/device/system/build.prop
}
map() { printf '%s\n' 'name core ahl-core' 'name system ahl-sys' 'name webview ahl-webview' 'name fonts ahl-fonts' 'system lib/ahl/device/*' 'core lib/ahl/broker/*' 'core lib/ahl/device/vendor/*' 'core lib/ahl/device/*.odex' 'core share/*' 'webview *.apk' 'fonts */fonts/*' 'version fonts 17.1' "$@" > $W/map; }
divide() { local o=$1; shift; python3 -I $R/tools/parts.py divide $W/half --map $W/map --arch x86_64 --out $W/$o "$@"; }
packed() { cat $W/$1/*.list | tr '\0' '\n' | while read -r f; do [ -d $W/half/$f ] && [ ! -L $W/half/$f ] || echo $f; done | sort; }
there() { (cd $W/half; find . ! -type d | sed 's|^\./||' | sort); }
version() { awk -v p=$2 '$1 == "part" && $2 == p {print $3}' $W/$1/parts.txt; }
tar_sum() { tar -C $W/half --no-recursion --null -T $W/$1/ahl-$2.list --owner=0 --group=0 --numeric-owner --mode=u=rwX,go=rX --mtime=@0 -c | sha256sum; }

tree; map; passes "divided" divide a --set core=2-1 --set webview=160-1
passes "every file is in one part, none in two" diff <(packed a) <(there)
passes "an empty directory too" grep -qz lib/ahl/device/odm $W/a/ahl-sys.list
passes "the last line that fits counts" grep -qzx lib/ahl/device/system/web/W.odex $W/a/ahl-core.list
passes "what ahl needs" diff <(cut -d' ' -f1-3 $D/parts/needed) <(printf '%s\n' "ahl-fonts >= 17.1" "ahl-sys = 17.2027.01.05" "ahl-webview >= 160-1")
refuses "not twice" "divided already" divide a --set core=2-1 --set webview=160-1
refuses "a version is missing" "no version of ahl-webview" eval 'tree; divide b --set core=2-1'
tar_sum a sys > $W/sum 2> /dev/null; tree; divide a --set core=2-1 --set webview=160-1 > /dev/null; tar_sum a sys > $W/sum

tree; find $W/half -exec touch -h -d 2001-01-01 {} +; echo new > $D/broker/b.dex; chmod g-r $D/device/system/bin/app
passes "the next version, only the broker new" divide b --set core=3-1 --set webview=160-1 --released $W/a/parts.txt
cp $W/out $W/said; passes "... and the build says so" eval '[ "$(grep -c "as released" $W/said)" = 3 ]'
passes "... and its archive is the same, byte for byte, whatever the times and the build's umask" diff $W/sum <(tar_sum b sys)
other() { refuses "$1: needs a new version" "ahl-sys 17.2027.01.05 is released with another content.*1 files differ from 17.2027.01.05: $2" divide c --set core=3-1 --set webview=160-1 --released $W/a/parts.txt; }   # NAME FILE
tree; chmod 644 $D/device/system/bin/app; other "a program that is none any more" lib/ahl/device/system/bin/app
tree; ln -sfn bin $D/device/system/link; other "a link to elsewhere" lib/ahl/device/system/link
tree; echo y > $D/device/system/bin/app; other "another file" lib/ahl/device/system/bin/app
y() { tree; echo y > $D/device/system/bin/app; }
y; map 'rebuild system 17.2026.12.05 3'; other "the number of another patch level" lib/ahl/device/system/bin/app
y; map 'rebuild system 17.2027.01.05 2'; passes "with a number of its own" divide c --set core=3-1 --set webview=160-1 --released $W/a/parts.txt; passes "... behind the patch level" test "$(version c ahl-sys)" = 17.2027.01.05.2
map; tree; sed -i s/01-05/02-05/ $D/device/system/build.prop; passes "the next patch level" divide c --set core=3-1 --set webview=160-1 --released $W/a/parts.txt; passes "... is its version" test "$(version c ahl-sys)" = 17.2027.02.05
tree; echo x > $D/device/system/web/W.apk; refuses "another WebView of the same version" "ahl-webview 160-1 is released with another content" divide c --set core=3-1 --set webview=160-1 --released $W/a/parts.txt
passes "... with a new version of its own" eval 'tree; echo x > $D/device/system/web/W.apk; divide c --set core=2-1 --set webview=161-1 --released $W/a/parts.txt'
passes "... the rest is the released one" test "$(version c ahl-sys) $(version c ahl-webview) $(version c ahl-fonts)" = "17.2027.01.05 161-1 17.1"
# in development: by itself
dev() { local o=$1 v=$2 r=$3; shift $(($# < 3 ? $# : 3)); divide $o --set core=2027.01.$v --set webview=160 ${r:+--released $W/$r/parts.txt} "$@"; }; tree; divide r --set core=2027.01.06 --set webview=160 > /dev/null
passes "in development, no release yet: before it" eval 'tree; dev n 08-0943-a67ae30 && [ "$(version n ahl-sys) $(version n ahl-fonts)" = "17.2027.01.05-202701080943 17.1-202701080943" ]'
passes "... its release comes, nothing else has changed: that one" eval 'tree; dev m 08-0943-a67ae30 r && [ "$(version m ahl-sys) $(version m ahl-webview)" = "17.2027.01.05 160" ]'
passes "... another content than released: behind it" eval 'y; dev k 08-0943-a67ae30 r && [ "$(version k ahl-sys) $(version k ahl-webview)" = "17.2027.01.05.1-202701080943 160" ]'
passes "... what needs it names it" grep -qE '^ahl-sys = 17\.2027\.01\.05\.1-202701080943 ' $D/parts/needed
passes "... the next day, the same content: the same version" eval 'y; dev l 09-1000-b67ae30 k && [ "$(version l ahl-sys)" = 17.2027.01.05.1-202701080943 ]'
passes "... and another one: a later version" eval 'y; echo z > $D/device/system/bin/app; dev j 09-1000-b67ae30 k && [ "$(version j ahl-sys)" = 17.2027.01.05.1-202701091000 ]'
passes "... with changes that are in no commit" eval 'y; echo z > $D/device/system/bin/app; dev i 08-0943-a67ae30-local k && [ "$(version i ahl-sys)" = 17.2027.01.05.1-202701080943-local ]'
refuses "... one commit with two contents" "is released with another content" eval 'y; echo z > $D/device/system/bin/app; dev h 08-0943-a67ae30 k'
# ... and of several lists the later version, whichever has it; what was only built here may come again with another content
passes "... the release behind it has the same content: the release's" eval 'y; map "rebuild system 17.2027.01.05 2"; divide q --set core=2027.01.09 --set webview=160 > /dev/null; map; y; divide p --set core=2027.01.10-1000-b67ae30 --set webview=160 --released $W/q/parts.txt --released $W/k/parts.txt && [ "$(version p ahl-sys)" = 17.2027.01.05.2 ]'
passes "... built here last, the same content" eval 'y; dev g 10-1000-b67ae30 r --last $W/k/parts.txt && [ "$(version g ahl-sys)" = 17.2027.01.05.1-202701080943 ]'
passes "... built here last, one commit with two contents" eval 'y; echo z > $D/device/system/bin/app; dev f 08-0943-a67ae30 r --last $W/k/parts.txt && [ "$(version f ahl-sys)" = 17.2027.01.05.1-202701080943 ]'
tree; echo > $W/half/share/other; map; sed -i 's|share/\*|share/licenses/*|' $W/map; refuses "a file of no part" "files of no part: share/other" divide d --set core=2-1 --set webview=160-1
 map 'cores lib/ahl/broker/*'; refuses "a part without a name" "no name of the part cores" divide d --set core=2-1 --set webview=160-1
tree; map 'core lib/ahl/gone/*'; refuses "a line for nothing" "lines that fit no file: .*gone" divide d --set core=2-1 --set webview=160-1
tree; map 'aarch64 core lib/ahl/gone/*'; passes "... of the other architecture" divide d --set core=2-1 --set webview=160-1
passes "every date of the AOSP build is the patch level's month" eval '(C=/x A_OUT=o; . $R/components/aosp.sh; aosp_env; [ $(date -u -d @$BUILD_DATETIME +%F) = $(sed -n "s/^month //p" $R/aosp/security/STATE)-01 ])'
if [ -n "$1" ]; then
  rm -rf $W/half; cp -a --reflink=auto $1 $W/half && chmod -R u+w $W/half; rm -rf $D/parts
  passes "the real half" python3 -I $R/tools/parts.py divide $W/half --map $R/data/parts.txt --arch $2 --set core=2-1 --set webview=1.1 --out $W/r; cat $W/out
  passes "... whole, nothing twice" diff <(packed r) <(there)
fi
exit $FAILED
