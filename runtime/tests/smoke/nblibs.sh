#!/bin/bash
# Smoke test "nblibs": the native libraries of an app whose code runs through the native bridge, when the app asks to load
# them from its APK (extractNativeLibs=false, uncompressed in the APK or its ABI split): the PackageManager extracts them
# into the app's native library directory (aosp/patches frameworks-base-0027, a named deviation: tests/smoke/new-path-open.txt
# nblibs-extract), as for an app that extracts; libraries of the host's ABI stay in the APK, as AOSP keeps them.
# libdirtest (tests/apps/libdirtest) logs a line "LIBDIR ..." at its start: its ApplicationInfo's flag, the device's ABI
# list, its native library directory's files, the build of its library that loaded and the file its code is mapped from.
#  - libdirx (x86_64 library only): the library is loaded from the APK, the directory stays empty;
#  - libdir as a base without library, then its ABI split config.arm64_v8a added to it (an installer session that inherits
#    the base): the library is extracted, the same bytes as in the split, and loaded from there;
#  - libdir's version 2 (base and split): the new library is loaded, the old version's code directory is gone;
#  - removed: the code directories are gone.
# Its line "LIBLOAD ..." before: libprobe loaded by its absolute path through a class loader of the app's own without a
# library path (a split's or a plugin's, Chrome's split_on_demand: the linker permits only /data there, by the file's real
# path), from the APK, from the native library directory and from the app's files directory:
#  - libdirx (kept in the APK) from the APK and the files directory; libdirxe (extractNativeLibs=true) from all three.
# Its line "DATADIR ...": its data directories by the device's paths are directories. libdirxe's line "OTHER ...": libdirx's
# code as a dynamite module's user has it (createPackageContext with its code, D2 of 20.12.2026): its APK by its path in the
# context's resources (no "Failed to open APK"), libprobe from it through libdirx's class loader; /data/app and its ~~
# directory are not listed, libdirx's code directory is (as on a device).
# Build.SUPPORTED_ABIS and the app's flag stay as AOSP has them.
# usage: nblibs.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.libdir; PX=io.github.jimbambuli.ahl.libdirx; PXE=io.github.jimbambuli.ahl.libdirxe
world_start
# sess NAME [-p PACKAGE] APK...: one installer session of the APKs (-p: it inherits the installed package's other APKs)
sess() {
  local n=$1 a t=0 sid x=(); shift; [ "$1" = -p ] && { x=(-p $2); shift 2; }
  for a; do t=$((t + $(stat -c %s $a))); done
  sid=$(sh package install-create "${x[@]}" -S $t 2>&1 | tee $O/install-$n.txt | sed -n 's/.*\[\([0-9]*\)\].*/\1/p')
  for a; do sh package install-write -S $(stat -c %s $a) $sid $(basename $a) - < $a; done >> $O/install-$n.txt 2>&1
  sh package install-commit $sid >> $O/install-$n.txt 2>&1
}
# run NAME PACKAGE [OTHER]: the app started, its line in OUTDIR/NAME.txt; its code directory (on the host, AHL_REG) in OUTDIR/NAME.dir
run() {
  local k=$(applog $2 | grep -ac 'LIBDIR ')
  start $1 $2/io.github.jimbambuli.ahl.libdir.Main --ez io.github.jimbambuli.ahl.libdir.data true ${3:+--es io.github.jimbambuli.ahl.libdir.other $3}   # the same class in all packages
  for i in $(seq 300); do [ $(applog $2 | grep -ac 'LIBDIR ') -gt $k ] && break; sleep 0.1; done
  applog $2 | grep -a 'LIBDIR ' | tail -1 | sed 's/.*LIBDIR //' > $O/$1.txt
  applog $2 | grep -a 'LIBLOAD ' | tail -1 | sed 's/.*LIBLOAD //' > $O/$1.load
  applog $2 | grep -a 'DATADIR ' | tail -1 | sed 's/.*DATADIR //' > $O/$1.data
  applog $2 | grep -a 'OTHER ' | tail -1 | sed 's/.*OTHER //' > $O/$1.other
  codedir $2 > $O/$1.dir; cp -r $(cat $O/$1.dir)/lib $O/$1-lib 2>/dev/null
}
codedir() { local p=$(sh package path $1 | sed -n 's#^package:/data/app/\(.*\)/base.apk$#\1#p'); [ -n "$p" ] && echo $AHL_REG/$p; }
sess x86 $B/libdirx.apk; run x86 $PX
sess xe $B/libdirxe.apk; run xe $PXE $PX
applog $PXE | grep -a 'Failed to open APK\|failed to add asset path' > $O/xe-apkfail.txt
sess base $B/libdir_base.apk; codedir $P > $O/base.dir
sess split -p $P $B/libdir_arm64.apk; run v1 $P
sess update $B/libdir2_base.apk $B/libdir2_arm64.apk; run v2 $P
du -sb $(cat $O/v2.dir)/lib > $O/v2-du.txt 2>&1
ls -d $(cat $O/base.dir $O/v1.dir $O/x86.dir $O/v2.dir | sort -u) 2>/dev/null | sort -u > $O/left-update.txt
sh package uninstall $P > $O/uninstall.txt 2>&1; sh package uninstall $PX >> $O/uninstall.txt 2>&1; sh package uninstall $PXE >> $O/uninstall.txt 2>&1
ls -d $(cat $O/x86.dir $O/xe.dir $O/v2.dir) > $O/left-uninstall.txt 2>/dev/null
world_stop
abis=$(sed -n 's/.* abis \([^ ]*\) .*/\1/p' $O/x86.txt)
chk "an x86_64 library the app keeps in its APK stays there and loads from it: $(cat $O/x86.txt)" \
  "grep -q '^Success' $O/install-x86.txt && grep -qE '^flag keep abis [^ ]+ dir /data/app/[^ ]+/lib/x86_64 files none build x86_64 v1 from /data/app/[^ ]+/base.apk$' $O/x86.txt && [ -d $O/x86-lib/x86_64 ] && [ -z \"\$(ls -A $O/x86-lib/x86_64)\" ]"
chk "libprobe by absolute paths through a class loader of the app's own (only /data permitted): from the APK and the files directory: $(cat $O/x86.load)" \
  "[ \"\$(cat $O/x86.load)\" = 'apk ok | dir none | data ok' ]"
chk "an x86_64 library the app extracts (extractNativeLibs=true) is in its native library directory and loads from there: $(cat $O/xe.txt)" \
  "grep -q '^Success' $O/install-xe.txt && grep -qE '^flag extract abis [^ ]+ dir (/data/app/[^ ]+/lib/x86_64) files liblibdir.so,libprobe.so build x86_64 v1 from \\1/liblibdir.so$' $O/xe.txt"
chk "libprobe through the class loader of its own from the APK, the native library directory and the files directory: $(cat $O/xe.load)" \
  "[ \"\$(cat $O/xe.load)\" = 'apk ok | dir ok | data ok' ]"
chk "its data directories by the device's paths are directories: $(cat $O/xe.data)" "[ \"\$(cat $O/xe.data)\" = '/data/data dir /data/user/0 dir /data/user_de/0 dir' ]"
chk "another package's code (libdirx: createPackageContext with its code): its APK in the resources, its libprobe through its class loader; /data/app and its ~~ directory not listed, the package's directory listed: $(cat $O/xe.other)" \
  "[ \"\$(cat $O/xe.other)\" = 'res ok | lib ok | list app none | list tilde none | list pkg listed' ] && [ ! -s $O/xe-apkfail.txt ]"
chk "the device's ABI list is AOSP's (x86_64 first, the bridge's arm64-v8a after it): $abis" "[ '$abis' = x86_64,arm64-v8a ]"
chk "an arm64 library the app keeps in its ABI split (added to its base by a session that inherits it) is extracted into its native library directory and loads from there: $(cat $O/v1.txt)" \
  "grep -q '^Success' $O/install-base.txt && grep -q '^Success' $O/install-split.txt && grep -qE '^flag keep abis x86_64,arm64-v8a dir (/data/app/[^ ]+/lib/arm64) files liblibdir.so build arm64 v1 from \\1/liblibdir.so$' $O/v1.txt"
chk "the extracted file is the split's library" "unzip -p $B/libdir_arm64.apk lib/arm64-v8a/liblibdir.so | cmp - $O/v1-lib/arm64/liblibdir.so"
chk "an update (base and split of version 2): its library extracted and loaded: $(cat $O/v2.txt)" \
  "grep -q '^Success' $O/install-update.txt && grep -qE '^flag keep abis x86_64,arm64-v8a dir (/data/app/[^ ]+/lib/arm64) files liblibdir.so build arm64 v2 from \\1/liblibdir.so$' $O/v2.txt && unzip -p $B/libdir2_arm64.apk lib/arm64-v8a/liblibdir.so | cmp - $O/v2-lib/arm64/liblibdir.so"
chk "after the update only its code directory and libdirx' are left of the four" "[ -s $O/v2.dir ] && [ -s $O/x86.dir ] && [ \"\$(cat $O/left-update.txt)\" = \"\$(cat $O/x86.dir $O/v2.dir | sort -u)\" ]"
chk "removed: no code directory of the three apps is left" "[ \$(grep -c '^Success' $O/uninstall.txt) = 3 ] && [ ! -s $O/left-uninstall.txt ]"
echo "size   nblibs: the extracted libraries of version 2: $(cut -f1 $O/v2-du.txt) bytes" >> $O/times.txt
world_end
