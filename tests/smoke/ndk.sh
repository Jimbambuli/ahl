#!/bin/bash
# Smoke test "ndk": the NDK's public names as an app's linker resolves them on the device world. Names come from the AOSP version scripts (tools/ndk-symbols.py); ndktest has a table library per NDK library with weak references and reports the names not found, as x86_64 (the world's libraries) and as arm64-v8a (guest libraries via the native bridge).
# Names not found are compared with known gaps with reasons (data/ndk-exceptions.txt, ndk-arm64-exceptions.txt): a gap without reason fails, as does a listed name that is no gap.
# usage: ndk.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2"
P=io.github.jimbambuli.ahl.ndktest
world_start
for abi in x86_64 arm64-v8a; do
  sh package install --abi $abi -S $(stat -c %s $B/ndktest.apk) < $B/ndktest.apk > $O/install-$abi.txt 2>&1
  n=$(grep -acE 'System.err: NDKT (done|FAILED) ndk' $L)
  sh activity start-activity -W -n $P/.Main --es url ndk > $O/start-$abi.txt 2>&1
  for i in $(seq 900); do [ $(grep -acE 'System.err: NDKT (done|FAILED) ndk' $L) -gt $n ] && break; sleep 0.1; done
  sh activity force-stop $P >> $O/drive.txt 2>&1; sh package uninstall $P >> $O/drive.txt 2>&1
done
world_stop
# the lines of each run: first process (x86_64), then second (arm64)
grep -a 'System.err: NDKT ' $L | awk -v o=$O '{p = $3; if (!(p in k)) k[p] = ++n; sub(/.*System.err: /, ""); print > (o "/" (k[p] == 1 ? "x86_64" : "arm64-v8a") ".lines")}'
for abi in x86_64:ndk-exceptions.txt arm64-v8a:ndk-arm64-exceptions.txt; do f=$O/${abi%:*}.lines; touch $f
  libs=$(grep -c '^NDKT library ' $f); names=$(sed -n 's/^NDKT library [^ ]* \([0-9]*\) names.*/\1/p' $f | awk '{s += $1} END {print s + 0}')
  chk "ndktest as ${abi%:*} code: every table library loaded ($libs libraries, $names names, $(grep -c '^NDKT missing ' $f) not found)" \
    "grep -q '^Success' $O/install-${abi%:*}.txt && grep -q '^NDKT done ndk' $f && [ $libs -ge 20 ] && ! grep -q 'NOT LOADED' $f"
  python3 -I $B/ndkcheck.py $f $T/data/${abi#*:} missing > $O/gaps-${abi%:*}.txt 2>&1
  chk "... the names not found are the known gaps of ${abi#*:} ($(tail -1 $O/gaps-${abi%:*}.txt))" "! grep -q '^FAIL' $O/gaps-${abi%:*}.txt && grep -q '^ok ' $O/gaps-${abi%:*}.txt"
  grep '^FAIL' $O/gaps-${abi%:*}.txt | head -40 | sed "s/^FAIL/note ${abi%:*}:/" >> $O/summary.txt
done
world_end
