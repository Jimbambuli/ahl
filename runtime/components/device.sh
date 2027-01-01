# The device world: /system, /vendor and /apex of the device build (bionic), as ahl world runs it. Only what
# data/device-modules.txt installs, no 32-bit files, APEXes unpacked as apexd activates them; init's build-time role (linker
# configuration with the world's real paths, as the linker checks namespaces at the realpath), composer3, the broker's natives.
DEPS="aosp"
LUNCH=$(source $R/components/aosp.sh; echo $LUNCH)   # the product of the tree $X: every m in the tree has the same environment (aosp_env)
WORLD_ROOT=/app/ahl/device   # where the world's sandbox has this (rust/host/src/world.rs)
HWC3=$A_OUT/soong/.intermediates/device/generic/goldfish/hals/hwc3/android.hardware.graphics.composer3-service.ranchu/android_vendor_$A_VARIANT/android.hardware.graphics.composer3-service.ranchu
keytext() {
  echo "lunch $LUNCH"; echo "root $WORLD_ROOT"
  ( source $R/components/webview.sh; webview_pick $A_ISA && echo "webview $WV_SUM" ) || return 1   # the finished APK or the user's own
  meson --version; ninja --version; python3 -c 'import mako; print("mako", mako.__version__)'   # Mesa's Venus driver (mesa_venus)
  hashfiles components/webview.sh data/webview-sources.txt tools/licenses.py tools/apex.sh tools/device-files.py \
    data/aosp-test-keys.txt data/licenses.txt data/device-modules.txt data/aosp-font-targets.txt \
    data/ahl_audio_hal.rc data/ahl_audio_hal.xml data/ahl_audio_effect_hal.rc data/ahl_audio_effect_hal.xml data/audio_effects_config.xml \
    data/ahl_health.xml data/primary_audio_policy_configuration.xml data/seccomp \
    broker/jni/lock_device.c broker/jni/prio_device.c broker/jni/alarm_device.c broker/jni/owner_device.c broker/jni/uinput_device.c \
    broker/jni/ahlpath.c broker/jni/appzygote_device.c broker/jni/appnet.h broker/jni/seal.h broker/jni/seal_device.c broker/jni/resolv_device.c \
    broker/jni/ids_device.c broker/jni/initsock_device.c broker/jni/preload_test.c data/ahl_resolv.rc broker/jni/hostname_device.c \
    aosp/vendor/ahl/appconfig tests/cts/adbd
}
build() {
  # the tree as the aosp component leaves it (another branch may have built in between)
  ( source $R/components/aosp.sh; sync_manifest && apply_series )
  ( source $R/components/aosp.sh; sync_vendor )
  local rel=$A_OUT/target/product/$A_PRODUCT HB=$A_OUT/host/linux-x86/bin
  local mods=$(sed "s/#.*//; s/^only $ARCH //; /^only /d; /^absent /d; /^without /d" $R/data/device-modules.txt \
    | xargs | sed -E 's#(^| )((system|vendor)/)#\1'$rel'/\2#g')
  more_modules
  local stubs=$OUT/.extra_stubs   # (envsetup.sh has an OUT of its own)
  make_modules
  local PO=$X/$rel HX=$X/$A_OUT/host/linux-x86 I=$X/$A_OUT/soong/.intermediates f l
  install_closure
  installed_files
  test_files
  vendor_config
  linker_config_pb
  task_profiles
  apexes
  gatekeeper
  composer
  bionic_programs
  cp $I/system/core/rootdir/public.libraries.android.txt/android_$A_VARIANT/public.libraries.txt $OUT/system/etc/public.libraries.txt || return 1
  mesa_venus $X/external/mesa3d || return 1
  linker_config
  rm -f $OUT/.inputs; mv $OUT/.files $OUT/files.txt
  check_files
  rm $OUT/.product; du -sh $OUT/system $OUT/vendor $OUT/apex
}

# the fonts, the bridge for arm64 apps and the sounds, as the product names them
more_modules() {
  mods="$mods $(cat $R/data/aosp-font-targets.txt | xargs)"   # the system fonts (Typeface: system_server's and the apps' font map)
  if [ -n "$A_BRIDGE" ]; then
    local nb; nb=$( source $R/components/aosp.sh; cd $X && aosp_env && source build/envsetup.sh >/dev/null && lunch $LUNCH >/dev/null \
      && get_build_var BERBERIS_PRODUCT_PACKAGES_ARM64_TO_X86_64 ) && [ -n "$nb" ] || { echo "device: no native bridge packages in the product"; return 1; }
    mods="$mods $nb"
  fi
  local snd; snd=$( source $R/components/aosp.sh; cd $X && aosp_env && source build/envsetup.sh >/dev/null && lunch $LUNCH >/dev/null \
    && get_build_var PRODUCT_COPY_FILES | tr ' ' '\n' | cut -d: -f2 | grep -E '^system/product/media/audio/' | sort -u ) && [ -n "$snd" ] \
    || { echo "device: no sounds in the product"; return 1; }
  mods="$mods $(echo "$snd" | sed "s#^#$rel/#" | xargs)"
}

make_modules() {
  # neither Soong nor Make makes these again when their date (aosp_env) is another one than in the tree's last build
  ( source $R/components/aosp.sh; aosp_env
    for f in $X/$A_OUT/soong/.intermediates/build/soong/*-build.prop/android_common/build.prop $X/$PRODUCT_OUT/vendor/build.prop; do
      [ ! -f $f ] || grep -q "build\.date\.utc=$BUILD_DATETIME$" $f || rm $f
    done ) || return 1
  ( source $R/components/aosp.sh; cd $X && aosp_env && source build/envsetup.sh >/dev/null && lunch $LUNCH >/dev/null \
    && nice -n 19 ionice -c3 m -j$(aosp_jobs) $mods $HWC3 $HB/linkerconfig deapexer signapk zip2zip avbtool debugfs_static fsck.erofs \
      conv_linker_config ahl_rpcbinder ahl_camerabuf abb uinput telecom glslang $HB/adb compliance-metadata.db $HB/brotli \
    && get_build_var PRODUCT_EXTRA_STUB_LIBRARIES > $stubs) > $LOG.m 2>&1 \
    || { tail -30 $LOG.m | grep -E 'FAILED|error' | head; return 1; }
}

# OUT/.inputs: every file of the product that the modules install
install_closure() {
  # the install closure: `ninja -t inputs` misses installed files (inputs of a phony target), so walk `ninja -t query` through them
  local front=$mods next n seen=" " lvl=0 q
  for n in $front; do seen="$seen$n "; done
  for n in $front; do [[ $n = $rel/* ]] && echo "${n#$rel/}"; done > $OUT/.inputs
  while [ -n "$front" ]; do lvl=$((lvl + 1)); [ $lvl -le 64 ] || { echo "device: install closure deeper than 64 levels"; return 1; }
    q=$(cd $X && prebuilts/build-tools/linux-x86/bin/ninja -f $A_OUT/combined-${LUNCH%%-*}.ninja -t query $front) \
      || { echo "device: ninja query failed"; return 1; }
    next=
    for n in $(echo "$q" | awk '/^  input:/{i=1;next} /^  [a-z]+:/{i=0} i&&/^    /{sub(/^ +(\|[|@]? )?/,""); print}' | sort -u); do
      case $n in $rel/system/*|$rel/vendor/*|$rel/root/*) ;; */*) continue;; esac
      [[ "$seen" = *" $n "* ]] && continue; seen="$seen$n "; next="$next $n"
      [[ $n = $rel/* ]] && echo "${n#$rel/}" >> $OUT/.inputs
    done
    front=$next
  done
  sort -u -o $OUT/.inputs $OUT/.inputs
}

installed_files() {
  grep -E '^(system|vendor)/' $OUT/.inputs | grep -vE '^(system|vendor)/lib/|/x86/|^(system|vendor|system/system_ext)/apex/' > $OUT/.files \
    || { echo "device: no installed files in the closure of data/device-modules.txt"; return 1; }
  while read -r f; do [ -f $PO/$f ] || [ -L $PO/$f ] || continue;   # symlinks too: /system/bin/linker64, /system/lib64/libc.so point into /apex
    mkdir -p $OUT/${f%/*}; cp -a --reflink=auto $PO/$f $OUT/$f; done < $OUT/.files
  cp $PO/root/init.environ.rc $OUT/init.environ.rc; mkdir -p $OUT/vendor/etc
  mkdir -p $OUT/odm $OUT/oem
}

# what only tests use: OUT/test, which no package has
test_files() {
  mkdir -p $OUT/test/bin; cp $PO/data/nativetest64/ahl_rpcbinder/ahl_rpcbinder $PO/data/nativetest64/vendor/ahl_camerabuf/ahl_camerabuf $OUT/test/bin/
  # a CTS test world's adbd (tests/cts/adbd): all it needs beside the APEX' adbd is here, in the part no package has
  mkdir -p $OUT/test/adbd $OUT/test/lib64
  cp $PO/system/bin/abb $OUT/test/bin/
  mkdir -p $OUT/test/host
  cp $HX/bin/adb $OUT/test/host/
  cp $R/tests/cts/adbd/{world.sh,adbd.args,app.args,app-debug.args,init.sh,build.prop} $OUT/test/adbd/
  # AOSP's uinput command, which CTS starts in the shell, with /dev/uinput as the world has it (broker/jni/uinput_device.c). No hid: /dev/uhid would
  # make devices of the machine
  mkdir -p $OUT/test/framework
  cp $PO/system/framework/uinput.jar $OUT/test/framework/ && cp $PO/system/lib64/libuinputcommand_jni.so $OUT/test/lib64/ || return 1
  sed -e 's#^export LD_PRELOAD=#export LD_LIBRARY_PATH=/test/lib64\n&/system/lib64/libahl_d_prio.so:/system/lib64/libahl_d_uinput.so:#' \
    -e 's#/system/framework/#/test/framework/#' $PO/system/bin/uinput > $OUT/test/bin/uinput
  chmod 755 $OUT/test/bin/uinput
  grep -q 'libahl_d_uinput.*uinputcommand' $OUT/test/bin/uinput || { echo "device: uinput's script has changed"; return 1; }
  # AOSP's telecom command, with which CTS sets the default dialer
  cp $PO/system/framework/telecom.jar $OUT/test/framework/ \
    && sed -e 's#^base=/system$#base=/test#' -e 's#\$base/bin com#/system/bin com#' $PO/system/bin/telecom > $OUT/test/bin/telecom \
    || return 1
  chmod 755 $OUT/test/bin/telecom; grep -qx 'base=/test' $OUT/test/bin/telecom || { echo "device: telecom's script has changed"; return 1; }
}

# the vendor partition's configuration: sound, health, seccomp
vendor_config() {
  mkdir -p $OUT/vendor/etc/init $OUT/vendor/etc/vintf/manifest
  cp $R/data/ahl_audio_hal.rc $R/data/ahl_audio_effect_hal.rc $OUT/vendor/etc/init/
  cp $R/data/ahl_audio_hal.xml $R/data/ahl_audio_effect_hal.xml $OUT/vendor/etc/vintf/manifest/
  cp $R/data/ahl_health.xml $OUT/vendor/etc/vintf/manifest/
  # the device's additions to the media services' seccomp policies (minijail reads them after the APEX's own)
  mkdir -p $OUT/vendor/etc/seccomp_policy; cp $R/data/seccomp/*.policy $OUT/vendor/etc/seccomp_policy/
  # the audio policy configuration of a generic device (not in the product's Soong namespace)
  local ap=$X/frameworks/av/services/audiopolicy/config
  cp $ap/audio_policy_configuration_generic.xml $OUT/vendor/etc/audio_policy_configuration.xml
  for f in r_submix_audio_policy_configuration audio_policy_volumes default_volume_tables surround_sound_configuration_5_0; do
    cp $ap/$f.xml $OUT/vendor/etc/; done
  cp $R/data/primary_audio_policy_configuration.xml $OUT/vendor/etc/   # AHL's primary module: the desktop's devices that come and go
  # the effects HAL's configuration (enabled only by a Soong variable the product does not set): AOSP's without the echo canceller
  cp $R/data/audio_effects_config.xml $OUT/vendor/etc/
}

linker_config_pb() {
  # linker.config.pb as the make part writes it; without it linkerconfig links the default namespace to no APEX
  local mv=$X/$A_OUT/soong/make_vars-${LUNCH%%-*}.mk clc=$HX/bin/conv_linker_config lc=$OUT/system/etc/linker.config.pb
  $clc proto --force -s $X/system/core/rootdir/etc/linker.config.json -o $lc.step1
  $clc systemprovide --source $lc.step1 --output $lc --value "$(sed -n 's/^SOONG_STUB_LIBRARIES := //p' $mv)" --system $OUT/system
  $clc append --source $lc --output $lc --key requireLibs \
    --value "$(for l in $(sed -n 's/^SOONG_LLNDK_MOVED_TO_APEX_LIBRARIES := //p' $mv); do printf ' %s.so' $l; done)"
  $clc append --source $lc --output $lc --key provideLibs --value "$(for l in $(cat $stubs); do printf ' %s.so' $l; done)"
  rm -f $lc.step1 $stubs
}

task_profiles() {
  # task profiles without actions (no cgroup is writable): the names stay so that applying one succeeds, else setThreadGroup throws
  python3 -I -c 'import json,sys
j = json.load(open(sys.argv[1]))
for p in j.get("Profiles", []): p["Actions"] = []
j["Attributes"] = []
json.dump(j, open(sys.argv[2], "w"), indent=1)' $X/system/core/libprocessgroup/profiles/task_profiles.json $OUT/vendor/etc/task_profiles.json
  ln -s system/product $OUT/product; ln -s system/system_ext $OUT/system_ext   # system-as-root: /product, /system_ext
}

# the APEXes: unpacked in OUT/apex, listed as apexd lists them, their package files without the image
apexes() {
  mkdir -p $OUT/apex; local a info n v k; . $R/tools/apex.sh
  { echo '<?xml version="1.0" encoding="utf-8"?>'; echo '<apex-info-list>'; } > $OUT/apex/apex-info-list.xml
  : > $OUT/apex/apex_file_contexts
  # package files stay where the system image has them (PackageManagerService scans every active APEX); none is compressed (PRODUCT_COMPRESSED_APEX)
  # They are delivered without their image (tools/apex.sh), whose content is /apex; the full ones stay in test/packages, for components/sign.sh
  for f in $(grep -E '^(system|vendor|system/system_ext)/apex/[^/]+\.c?apex$' $OUT/.inputs); do   # vendor: com.android.hardware.audio
    mkdir -p $OUT/${f%/*} $OUT/test/packages/${f%/*}; cp --reflink=auto $PO/$f $OUT/test/packages/$f
    [[ $f != *.capex ]] || { echo "device: $f is compressed"; return 1; }
    a=$PO/$f
    info=$($HX/bin/deapexer info $a); n=$(echo "$info" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["name"])')
    v=$(echo "$info" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("version",0))')
    $HX/bin/deapexer --debugfs_path $HX/bin/debugfs_static --fsckerofs_path $HX/bin/fsck.erofs extract $a $OUT/apex/$n > /dev/null
    # the labels its image gives its programs (from the APEX's file_contexts), which init reads when it starts a service: the unpacked files carry none,
    # so write them as file_contexts lines under /apex (Rpc.execDomain)
    $HX/bin/deapexer --debugfs_path $HX/bin/debugfs_static --fsckerofs_path $HX/bin/fsck.erofs list -Z $a | python3 -I -c 'import re, sys
for l in sys.stdin:
    p, _, c = l.rstrip("\n").rpartition(" ")
    if p.startswith("./bin/") and not p.endswith("/"): print(re.escape("/apex/" + sys.argv[1] + p[1:]), c)' $n >> $OUT/apex/apex_file_contexts
    rm -rf $OUT/apex/$n/lib   # no 32 bit
    apex_trim $n || return 1
    # the container's key by its certificate (the product's apexkeys.txt lacks the vendor's APEXes, which are no PRODUCT_PACKAGES)
    k=$($JDK/bin/java -jar $X/prebuilts/sdk/tools/linux/lib/apksigner.jar verify --print-certs --min-sdk-version 35 $a \
      | sed -n -E 's/^(V[0-9.]+ )?Signer.* certificate SHA-256 digest: //p')
    k=$(sed -n "s/^$k \(.*\)\.x509\.pem$/\1/p" $R/data/aosp-test-keys.txt | head -1)
    [ -n "$k" ] && [ -f $X/$k.pk8 ] || { echo "device: no key of the container of $f in data/aosp-test-keys.txt"; return 1; }
    apex_delivered $a $OUT/$f $k.x509.pem $k.pk8 $OUT/.tmp || return 1
    echo "  <apex-info moduleName=\"$n\" modulePath=\"/$f\" preinstalledModulePath=\"/$f\" versionCode=\"$v\" versionName=\"\" isFactory=\"true\" isActive=\"true\" lastUpdateMillis=\"0\" provideSharedApexLibs=\"false\" partition=\"$(echo ${f%/apex/*} | sed 's|.*/||' | tr a-z A-Z)\"/>" >> $OUT/apex/apex-info-list.xml
  done
  echo '</apex-info-list>' >> $OUT/apex/apex-info-list.xml; rm -rf $OUT/.tmp
}

gatekeeper() {
  mkdir -p $OUT/vendor/etc/init $OUT/vendor/etc/vintf/manifest
  cp $OUT/apex/com.android.hardware.gatekeeper/etc/*.rc $OUT/vendor/etc/init/ \
    && cp $OUT/apex/com.android.hardware.gatekeeper/etc/vintf/*.xml $OUT/vendor/etc/vintf/manifest/ \
    || { echo "device: no gatekeeper HAL in the APEX com.android.hardware.gatekeeper"; return 1; }
}

# composer3 with its init service and the vendor libraries it needs
composer() {
  mkdir -p $OUT/vendor/bin/hw $OUT/vendor/lib64 $OUT/vendor/etc/init $OUT/vendor/etc/vintf/manifest; cp $X/$HWC3 $OUT/vendor/bin/hw/
  cp $X/device/generic/goldfish/hals/hwc3/hwc3.rc $OUT/vendor/etc/init/
  cp $X/device/generic/goldfish/hals/hwc3/hwc3.xml $OUT/vendor/etc/vintf/manifest/   # its init service and instance
  local re=$(ls $X/prebuilts/clang/host/linux-x86/clang-*/bin/llvm-readelf | tail -1) q=($OUT/vendor/bin/hw/${HWC3##*/}) seen=" " c
  while [ ${#q[@]} -gt 0 ]; do f=${q[0]}; q=("${q[@]:1}")
    for l in $($re -d $f | sed -n 's/.*NEEDED.*\[\(.*\)\]/\1/p'); do
      [[ "$seen" = *" $l "* ]] && continue; seen="$seen$l "
      [ -f $OUT/vendor/lib64/$l ] || grep -qx "$l" $OUT/system/etc/llndk.libraries.txt || [ -f $OUT/apex/com.android.runtime/lib64/bionic/$l ] && continue
      c=$(find $I -path "*/android_vendor_${A_VARIANT}_shared*/$l" -not -path '*unstripped*' | head -1)
      [ -n "$c" ] || { echo "device: $l (of ${f##*/}) not built"; return 1; }
      cp $c $OUT/vendor/lib64/$l; q+=($OUT/vendor/lib64/$l)
    done
  done
}

# the broker's natives (broker/jni) and those of the tests, by the tree's clang against the NDK's sysroot
bionic_programs() {
  local S=$X/$A_OUT/soong/ndk/sysroot CL=$(ls -d $X/prebuilts/clang/host/linux-x86/clang-r* | sort | tail -1)/bin/clang; CL="$CL $A_CLANG"
  local n
  for n in prio:prio_device.c,alarm_device.c,ahlpath.c,hostname_device.c ids:ids_device.c lock:lock_device.c \
      owner:owner_device.c uinput:uinput_device.c appzygote:appzygote_device.c path:ahlpath.c seal:seal_device.c; do
    $CL --target=$ARCH-linux-android35 --sysroot=$S -O2 -Wall -fPIC -shared -nostdlib -fuse-ld=lld -I$X/libnativehelper/include_jni \
      -Wl,-soname,libahl_d_${n%%:*}.so -Wl,--no-undefined \
      -o $OUT/system/lib64/libahl_d_${n%%:*}.so $(printf "$R/broker/jni/%s " $(echo ${n#*:} | tr , ' ')) \
      $(ls $S/usr/lib/$ARCH-linux-android/35/crtbegin_so.o \
        $X/$A_OUT/soong/.intermediates/bionic/libc/crtbegin_so/android_$A_VARIANT/crtbegin_so.o 2>/dev/null | head -1) \
      -L$S/usr/lib/$ARCH-linux-android/35 -lc -ldl $(ls $S/usr/lib/$ARCH-linux-android/35/crtend_so.o \
        $X/$A_OUT/soong/.intermediates/bionic/libc/crtend_so/android_$A_VARIANT/crtend_so.o 2>/dev/null | head -1) || return 1
  done
  cp $OUT/system/lib64/libahl_d_prio.so $OUT/vendor/lib64/ || return 1   # for the vendor's HALs, whose namespace does not reach /system/lib64
  mkdir -p $OUT/system/system_ext/bin $OUT/system/system_ext/etc/init
  $CL --target=$ARCH-linux-android35 --sysroot=$S -O2 -Wall -fPIE -pie -nostdlib -fuse-ld=lld -Wl,--no-undefined -o $OUT/system/system_ext/bin/ahl_resolv \
    $R/broker/jni/resolv_device.c $X/$A_OUT/soong/.intermediates/bionic/libc/crtbegin_dynamic/android_$A_VARIANT/crtbegin_dynamic.o \
    -L$S/usr/lib/$ARCH-linux-android/35 -lc -ldl -llog -lbinder_ndk $X/$A_OUT/soong/.intermediates/bionic/libc/crtend_android/android_$A_VARIANT/crtend_android.o || return 1
  cp $R/data/ahl_resolv.rc $OUT/system/system_ext/etc/init/
  $CL --target=$ARCH-linux-android35 --sysroot=$S -O2 -Wall -fPIE -pie -nostdlib -fuse-ld=lld -Wl,--no-undefined -o $OUT/system/bin/ahl_init_sockets \
    $R/broker/jni/initsock_device.c $X/$A_OUT/soong/.intermediates/bionic/libc/crtbegin_dynamic/android_$A_VARIANT/crtbegin_dynamic.o \
    -L$S/usr/lib/$ARCH-linux-android/35 -lc -ldl $X/$A_OUT/soong/.intermediates/bionic/libc/crtend_android/android_$A_VARIANT/crtend_android.o || return 1
  $CL --target=$ARCH-linux-android35 --sysroot=$S -O2 -Wall -fPIE -pie -nostdlib -fuse-ld=lld -Wl,--no-undefined -Wl,--export-dynamic-symbol=dlsym \
    -o $OUT/test/bin/ahl_preload \
    $R/broker/jni/preload_test.c $X/$A_OUT/soong/.intermediates/bionic/libc/crtbegin_dynamic/android_$A_VARIANT/crtbegin_dynamic.o \
    -L$S/usr/lib/$ARCH-linux-android/35 -lc -ldl $X/$A_OUT/soong/.intermediates/bionic/libc/crtend_android/android_$A_VARIANT/crtend_android.o || return 1
  for n in libahl_t_adbd:adbd_rights libahl_t_testtap:testtap libahl_t_prio:shell_prio; do
    $CL --target=$ARCH-linux-android35 --sysroot=$S -O2 -Wall -fPIC -shared -nostdlib -fuse-ld=lld -Wl,-soname,${n%:*}.so -Wl,--no-undefined \
      -o $OUT/test/lib64/${n%:*}.so \
      $R/tests/cts/adbd/${n#*:}.c $X/$A_OUT/soong/.intermediates/bionic/libc/crtbegin_so/android_$A_VARIANT/crtbegin_so.o \
      -L$S/usr/lib/$ARCH-linux-android/35 -lc -ldl $X/$A_OUT/soong/.intermediates/bionic/libc/crtend_so/android_$A_VARIANT/crtend_so.o || return 1
  done
  for n in ahl_t_jdwp:jdwp_relay run-as:run_as; do
    $CL --target=$ARCH-linux-android35 --sysroot=$S -O2 -Wall -fPIE -pie -nostdlib -fuse-ld=lld -Wl,--no-undefined -o $OUT/test/bin/${n%:*} \
      $R/tests/cts/adbd/${n#*:}.c $X/$A_OUT/soong/.intermediates/bionic/libc/crtbegin_dynamic/android_$A_VARIANT/crtbegin_dynamic.o \
      -L$S/usr/lib/$ARCH-linux-android/35 -lc $X/$A_OUT/soong/.intermediates/bionic/libc/crtend_android/android_$A_VARIANT/crtend_android.o || return 1
  done
}

linker_config() {
  mkdir -p $OUT/linkerconfig
  $HX/bin/linkerconfig --root $OUT --treblelize --target $OUT/linkerconfig > $OUT/.linkerconfig.log 2>&1 || { tail -5 $OUT/.linkerconfig.log; return 1; }
  # an app's sandbox has product and system_ext as mounts, so their files' real paths are below /product and /system_ext as on a device
  for f in $OUT/linkerconfig/ld.config.txt $OUT/linkerconfig/*/ld.config.txt; do [ -f "$f" ] || continue
    sed -E -i 's#^(namespace\.[^ ]+\.permitted\.paths) *\+?= */system(/(product|system_ext)(/.*)?)$#&\n\1 += \2#' $f
    sed -E -i 's#^(namespace\.[^ ]+\.permitted\.paths) *\+?= *(/(system|vendor|apex|product|system_ext|odm)(/.*)?)$#&\n\1 += '$WORLD_ROOT'\2#' $f; done
}

check_files() {
  # the licence texts of all of it: /system/etc/NOTICE.xml.gz (Settings' page) and licenses/ for the package
  python3 -I $R/tools/licenses.py world --aosp $X --soong $A_OUT --product $A_PRODUCT --out $OUT --map $R/data/licenses.txt --brotli $HX/bin/brotli \
    --manifest $R/aosp/manifest.xml --manifest $R/aosp/local_manifests/ahl.xml || return 1
  # what of the product's files is not there has a reason in data/device-modules.txt
  (cd $X && prebuilts/build-tools/linux-x86/bin/ninja -f $A_OUT/combined-${LUNCH%%-*}.ninja -t query $rel/installed-files.txt files) > $OUT/.product \
    && python3 -I $R/tools/device-files.py $OUT/.product $OUT $R/data/device-modules.txt $ARCH || return 1
}

# Vulkan of the world's bionic processes: Mesa's Venus driver as vendor/lib64/hw/vulkan.virtio.so; Soong builds no Venus, so Meson with the tree's clang
# against the NDK sysroot.
mesa_venus() {   # SRC: Mesa's source
  local src=$1 B=$BUILD/mesa-venus-$ARCH S=$X/$A_OUT/soong/ndk/sysroot I=$X/$A_OUT/soong/.intermediates
  local CLV=$(sed -n 's/^[[:space:]]*ClangDefaultVersion *= *"\(clang-r[0-9a-z]*\)".*/\1/p' $X/build/soong/cc/config/global.go)
  local CLD=$X/prebuilts/clang/host/linux-x86/$CLV/bin CXX=$X/prebuilts/clang/host/linux-x86/$CLV/android_libc++/ndk/$ARCH
  local map="['-ffile-prefix-map=$(realpath -m --relative-to=$B $src)=external/mesa3d', '-ffile-prefix-map=$src=external/mesa3d', '-ffile-prefix-map=$B=mesa-venus']"
  mkdir -p $B.crt $B.pc
  for f in crtbegin_so crtend_so crtbegin_dynamic crtend_android; do ln -sfn $I/bionic/libc/$f/android_$A_VARIANT/$f.o $B.crt/$f.o; done
  local v=$(sed -n "s/^ *version *: *'\(2\.4\.[0-9]*\)'.*/\1/p" $X/external/libdrm/meson.build | head -1)
  printf 'Name: libdrm\nDescription: libdrm of the device world\nVersion: %s\nCflags: -I%s -I%s/include/drm\nLibs: -ldrm\n' \
    $v $X/external/libdrm $X/external/libdrm > $B.pc/libdrm.pc
  { echo "[binaries]"
    echo "c = ['$CLD/clang', '--target=$ARCH-linux-android35', '--sysroot=$S', '-B$B.crt']"
    echo "cpp = ['$CLD/clang++', '--target=$ARCH-linux-android35', '--sysroot=$S', '-B$B.crt']"
    echo "ar = '$CLD/llvm-ar'"; echo "strip = '$CLD/llvm-strip'"; echo "pkg-config = 'pkg-config'"
    echo "[built-in options]"
    # nothing of this machine's paths in the library
    echo "c_args = $map"
    echo "cpp_args = $map + ['-nostdinc++', '-isystem', '$CXX/include/c++/v1', '-isystem', '$CLD/../include/c++/v1']"
    # libdrm's directory here, not in libdrm.pc: Meson would make it a run path of the library
    echo "c_link_args = ['-L$OUT/vendor/lib64']"
    echo "cpp_link_args = ['-L$OUT/vendor/lib64', '-nostdlib++', '-L$CXX/lib', '-lc++_static', '-lc++abi']"
    echo "[properties]"; echo "pkg_config_libdir = '$B.pc'"
    echo "[host_machine]"; echo "system = 'android'"; echo "cpu_family = '$ARCH'"; echo "cpu = '$ARCH'"; echo "endian = 'little'"; } > $B.cross
  rm -rf $B
  # the tree's compiler of the shaders with which Venus decodes textures, by the name Mesa looks for
  mkdir -p $B.bin; ln -sfn $X/$A_OUT/host/linux-x86/bin/glslang $B.bin/glslangValidator
  PATH=$B.bin:$PATH PKG_CONFIG_LIBDIR=$B.pc meson setup $B $src --cross-file $B.cross --buildtype=release -Dplatforms=android -Dandroid-stub=true \
    -Dplatform-sdk-version=35 -Dvulkan-drivers=virtio -Dgallium-drivers= -Dopengl=false -Degl=disabled -Dgles1=disabled -Dgles2=disabled \
    -Dgbm=disabled -Dglx=disabled -Dllvm=disabled -Dshader-cache=disabled -Dzstd=disabled -Dexpat=disabled -Dxmlconfig=disabled \
    -Dvalgrind=disabled -Dlibunwind=disabled -Dandroid-libbacktrace=disabled -Dperfetto=false -Dbuild-tests=false > $LOG.mesa 2>&1 \
    || { tail -20 $LOG.mesa; return 1; }
  nice -n 19 ionice -c3 ninja -C $B -j 4 src/virtio/vulkan/libvulkan_virtio.so >> $LOG.mesa 2>&1 || { tail -20 $LOG.mesa; return 1; }
  mkdir -p $OUT/vendor/lib64/hw; cp $B/src/virtio/vulkan/libvulkan_virtio.so $OUT/vendor/lib64/hw/vulkan.virtio.so
  $CLD/llvm-strip --strip-unneeded $OUT/vendor/lib64/hw/vulkan.virtio.so
}
