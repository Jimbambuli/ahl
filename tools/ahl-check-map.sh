#!/bin/bash
# AHL check of AHL Settings: the detailed map in a large window (3840x2160 at scale 1.5) asks its source for each tile once and is then quiet.
# usage: ahl-check-map.sh TREE OUTDIR    env AHL_SETTINGS_APK: a build whose MapTiles.URL is http://127.0.0.1:18226/%d/%d/%d.png (cleartext allowed); the source is ahl-check-map-tiles.py
SELF=$(dirname "$(readlink -f "$0")"); TT=$(readlink -f "$1")/broker
WORLD_OUTPUT=3840x2160 WORLD_SCALE=1.5; . $TT/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.settings S=$(readlink -f $AHL_SETTINGS_APK)
. $TT/settingsdrive.sh
python3 -I $SELF/ahl-check-map-tiles.py $O/tiles.txt & TS=$!
SB_ARGS=(--ro-bind $S /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk)
WH=$(mktemp -d /tmp/ahl-world.XXXXXX); WORLD_MAX_S=280 world_start "${SB_ARGS[@]}"
timeout 60 bash $B/box.sh am config location put latitude 55.676 longitude 12.5683 accuracy 1000 altitude 1 > $O/drive.txt 2>&1
window large 2500x1350
open_page location; taprow location_detailed_map; sleep 3; for i in 1 2 3 4; do taprow location_zoom_in; sleep 1.5; done; sleep 15
shot map; n=$(wc -l < $O/tiles.txt); f=$(frames $P); sleep 10; m=$(wc -l < $O/tiles.txt); g=$(frames $P)
world_stop; kill $TS
twice=$(awk '{print $2}' $O/tiles.txt | sort | uniq -d | wc -l)
chk "a large map: more tiles than the 48 a small one keeps ($n)" "[ $n -gt 48 ]"
chk "each tile asked for once ($twice twice or more)" "[ $twice = 0 ]"
chk "all there: no request and no frame in the next 10 s (requests $n to $m, frames $f to $g)" "[ $n = $m ] && [ $(( g - f )) -le 2 ]"
world_end
