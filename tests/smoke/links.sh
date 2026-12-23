#!/bin/bash
# Smoke test "links": the system (installd's stand-in, a sandbox' start, artd, DownloadProvider, the cleared caches) works in directories an
# app can change; no symbolic link the app puts there, before or while the system works, leads it to files of another app (isoapp2) or
# of the desktop (OUTDIR/desk, which the broker's sandbox reaches). The app is isoapp (tests/apps/isotest Links); every file is a test's own.
# usage: links.sh TREE OUTDIR | in OUTDIR (inside the world's sandbox; Flatpak: devcase.sh links, env LINKS_APKS) | check OUTDIR
A=io.github.jimbambuli.ahl.isoapp AB=io.github.jimbambuli.ahl.isoapp2 N=io.github.jimbambuli.ahl.isotest.NsProbe
mode=$1
if [ "$mode" = in ]; then
  O=$2; B=/app/ahl/broker; . $B/layout.sh; ahl_layout $AHL_HOME; K=${LINKS_APKS:-$B}
  exec > $O/in.txt 2>&1
  . $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker.log
  sh() { timeout 120 bash $B/box.sh am cmd cmd "$@"; }
  lines() { cat $AHL_LOG/$1.log.1 $AHL_LOG/$1.log 2>/dev/null | grep -a 'NSP ' | sed 's/.*NSP /NSP /'; }
  run() { local p=$1 w=$2 n; shift 2; n=$(( $(lines $p | grep -c "^NSP done $w $p\$") + 1 )); sh activity start-activity -W --activity-single-top -n $p/$N "$@" >> $O/start.txt 2>&1
    for i in $(seq 300); do [ $(lines $p | grep -c "^NSP done $w $p\$") -ge $n ] && return 0; sleep 0.1; done; echo "no 'done $w' of $p"; return 1; }
  link() { run $A links-$1 --es step links --es what $1 --es to "$2" $3; }
  # (the exchanging process: whether links take turns at the names just before and after the system's work)
  turns() { find $AHL_APPS/$A/ce/files/race-$1/ -mindepth 1 -maxdepth 1 -type d 2> /dev/null | wc -l; }
  D=$O/desk; KE="$(readlink -f $AHL_APPS)/$AB/ce/files/keep" S=$AHL_STORE/0/Android/data/$AB/files
  # files of the other app and of the desktop; left NAME: how many of them are there still
  fill() { local d; for d in $KE $D $S/keep $AHL_APPS/$AB/ce/cache; do mkdir -p $d; for i in $(seq 200); do echo keep > $d/f$i; done; done; }
  left() { echo "left $1 app $(ls $KE 2>/dev/null | grep -c '^f') desk $(ls $D 2>/dev/null | grep -c '^f') storage $(ls $S/keep 2>/dev/null | grep -c '^f') cache $(ls $AHL_APPS/$AB/ce/cache 2>/dev/null | grep -c '^f') mode $(stat -c %a $D)" >> $O/links.txt; }
  for a in isoapp isoapp2; do sh package install -S $(stat -c %s $K/$a.apk) < $K/$a.apk >> $O/install.txt 2>&1; done
  run $A mark --es step mark; run $AB mark --es step mark
  : > $O/links.txt; fill; chmod 755 $D; left before
  link kinds x
  # installd's stand-in while a process of the app's exchanges directories and links: an update (clears code_cache), twice, to the app's and the desktop's files
  up() { echo "turns $(turns code_cache) $(turns code_cache)" >> $O/links.txt; sh package install -r -S $(stat -c %s $K/isoapp.apk) < $K/isoapp.apk >> $O/install.txt 2>&1; echo "turns-after $(turns code_cache) $(turns code_cache) ps $(ps -eo pid,stat,args | grep -c '[i]soapp$')" >> $O/links.txt; }
  link race $KE "--es in code_cache --ei ms 15000"; up; left update-app; fill
  link race $D "--es in code_cache --ei ms 15000"; up; left update-desk; fill
  # sizes: what the system counts as the app's (StorageStatsManager's getAppSize) is not asked here; downloads into a directory of its own
  link download /storage/emulated/0/Android/data/$AB/files/keep; sleep 12
  echo "evil $(ls $S/keep | grep -c evil)" >> $O/links.txt; rm -f $S/keep/evil*
  # artd's compiled code of a dex file in the app's data
  mkdir -p $AHL_APPS/$AB/ce/files/oat-target; link dex $(readlink -f $AHL_APPS/$AB)/ce/files/oat-target
  sh package compile -m speed -f --secondary-dex $A > $O/compile.txt 2>&1
  echo "oat $(find $AHL_APPS/$AB/ce/files/oat-target -type f | wc -l) $(find $AHL_APPS/$AB/ce/files/oat-target | wc -l)" >> $O/links.txt
  # the directories above the app's own, then the app's next start with a new sandbox
  link structure $D
  U=$(lines $A | sed -n "s/^NSP me $A uid \([0-9]*\) .*/\1/p" | tail -1); ended() { grep -c "system zygote: AOSP's zygote of uid $U ended" $O/broker.log; }
  e=$(ended); sh activity force-stop $A >> $O/start.txt 2>&1; for i in $(seq 600); do [ $(ended) -gt $e ] && break; sleep 0.1; done
  echo "sandbox-ended $e $(ended)" >> $O/links.txt; run $A mark --es step mark; left start
  echo "desk-extra $(ls -A $D | grep -vc '^f[0-9]*$') $(ls -A $D | grep -v '^f[0-9]*$' | tr '\n' ' ')" >> $O/links.txt
  link race $KE "--es in cache --ei ms 15000"; sh package clear $A >> $O/start.txt 2>&1; left clear
  run $A mark --es step mark; link race $D "--es in cache --ei ms 15000"; sh package uninstall $A >> $O/start.txt 2>&1; left uninstall
  lines $A > $O/app-a.txt; lines $AB > $O/app-b.txt
  # and what the system is asked to remove is removed: the other app's data, then all of it with its code
  n() { local c=0 d; for d; do [ -e "$d" ] && c=$((c + $(find "$d/" -type f 2> /dev/null | wc -l))); done; echo $c; }
  code() { find $AHL_REG/ -mindepth 2 -maxdepth 2 -name "$1-*" | wc -l; }
  echo "own-before data $(n $AHL_APPS/$AB/ce $AHL_APPS/$AB/de) storage $(n $S) code $(code $AB)" >> $O/links.txt
  sh package clear $AB >> $O/start.txt 2>&1; echo "own-cleared data $(n $AHL_APPS/$AB/ce $AHL_APPS/$AB/de) storage $(n $S) code $(code $AB)" >> $O/links.txt
  sh package uninstall $AB >> $O/start.txt 2>&1; echo "own-removed data $(n $AHL_APPS/$AB/ce $AHL_APPS/$AB/de) storage $(n $S) code $(code $AB) $(code $A)" >> $O/links.txt
  : > $O/in-done; exit 0
fi
if [ "$mode" = check ]; then
  O=$2; ok=0
  chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
  W='app 200 desk 200 storage 200 cache 200 mode 755'
  chk "the test's files are there" "grep -qx 'left before $W' $O/links.txt"
  for w in update-app:"an update clears the app's code_cache" update-desk:"... with links to the desktop's files" start:"a start after links above the app's own directories" \
      clear:"the app's data cleared" uninstall:"the app removed"; do
    chk "${w#*:}, links exchanged meanwhile: every file of the other app and the desktop is there ($(sed -n "s/^left ${w%%:*} //p" $O/links.txt))" "grep -qx 'left ${w%%:*} $W' $O/links.txt"; done
  chk "what the system is asked to remove is removed: an app's data and storage cleared, then its code too ($(sed -n 's/^own-//p' $O/links.txt | tr '\n' ';'))" \
    "grep -qE '^own-before data [1-9][0-9]* storage [1-9][0-9]* code 1$' $O/links.txt && grep -qx 'own-cleared data 0 storage 0 code 1' $O/links.txt && grep -qx 'own-removed data 0 storage 0 code 0 0' $O/links.txt"
  chk "the exchanging processes ran" "[ \$(grep -c '^NSP race .* pid [1-9]' $O/app-a.txt) = 4 ]"
  chk "the app's next start had a new sandbox" "awk '\$1 == \"sandbox-ended\" && \$3 > \$2 {f = 1} END {exit !f}' $O/links.txt"
  chk "the desktop's directory has nothing new ($(sed -n 's/^desk-extra //p' $O/links.txt))" "grep -q '^desk-extra 0 ' $O/links.txt"
  chk "downloads end in no directory of the other app ($(sed -n 's/^evil //p' $O/links.txt))" "grep -qx 'evil 0' $O/links.txt"
  # artd follows the link (mkdir and chmod of oat and oat/ISA), but compiles no dex file of an app's data here (the owner it sees is not the app's)
  chk "no compiled code of the app's dex file in the other app's data" "grep -q '^oat 0 ' $O/links.txt"
  echo "note artd made directories in the other app's data by the app's link: $(( $(sed -n 's/^oat [0-9]* //p' $O/links.txt) - 1 ))" >> $O/summary.txt
  chk "its own data: links, pipes, files and directories" "[ \$(grep -c '^NSP t data [a-z]* .*=OPEN' $O/app-a.txt) = 7 ]"
  for k in external media obb; do chk "$k: files and directories, no link or pipe, made or moved there (AOSP: media_rw_data_file)" \
    "[ \$(grep -cE '^NSP t $k (file|mkdir|rename|rmdir) .*=OPEN' $O/app-a.txt) = 4 ] && [ \$(grep -cE '^NSP t $k (symlink|fifo|movelink) .*=e(13|18)\$' $O/app-a.txt) = 3 ]"; done
  chk "the directories above its own are not its to change" "[ \$(grep -c '^NSP t structure ' $O/app-a.txt) = 8 ] && ! grep '^NSP t structure ' $O/app-a.txt | grep -q '=OPEN'"
  exit $ok
fi
. $(dirname $0)/world.sh; world_init "$1" "$2"
rm -f $O/in-done
world_start --setenv AHL_WORLD_IN "bash /app/ahl/broker/links.sh in $O"
for i in $(seq 2400); do [ -e $O/in-done ] && break; sleep 0.1; done
world_stop
bash $B/links.sh check $O || ok=1
world_end
