# The device world (variant A): /system, /vendor and /apex of the device build (bionic x86_64), as broker/device-world.sh runs it.
# Only what data/device-modules.txt installs (install closure in the ninja graph; the product directory is shared by all builds), no 32-bit files,
# APEXes unpacked as apexd activates them; init's build-time role (linker configuration, real paths of the world in a Flatpak since the linker
# checks namespaces at the realpath but compares permitted paths unresolved); composer3 with the Wayland bridge from the intermediates;
# the broker's natives for bionic (libahl_d_rt, libahl_d_lock public, libahl_d_prio preloaded).
DEPS="aosp"
LUNCH=ahl_x86_64-bp4a-userdebug   # the product of the tree $X (aosp.sh): every m in the tree has the same environment (aosp_env)
FLATPAK_ROOT=/app/ahl/device   # where the Flatpak has this world (flatpak/io.github.Jimbambuli.AHL.yml)
HWC3=out/soong/.intermediates/device/generic/goldfish/hals/hwc3/android.hardware.graphics.composer3-service.ranchu/android_vendor_x86_64/android.hardware.graphics.composer3-service.ranchu
keytext() {
  echo "lunch $LUNCH"; echo "root $FLATPAK_ROOT"
  meson --version; ninja --version; python3 -c 'import mako; print("mako", mako.__version__)'   # Mesa's Venus driver (mesa_venus)
  hashfiles data/device-modules.txt data/aosp-font-targets.txt data/ahl_audio_hal.rc data/ahl_audio_hal.xml data/ahl_audio_effect_hal.rc data/ahl_audio_effect_hal.xml data/audio_effects_config.xml data/ahl_health.xml data/primary_audio_policy_configuration.xml data/seccomp broker/jni/lock_device.c broker/jni/prio_device.c broker/jni/alarm_device.c broker/jni/owner_device.c broker/jni/ahlpath.c broker/jni/storage_device.c broker/jni/appzygote_device.c broker/jni/seal.h broker/jni/seal_device.c broker/jni/resolv_device.c broker/jni/initsock_device.c broker/jni/preload_test.c data/ahl_resolv.rc \
    aosp/vendor/ahl/appconfig
}
build() {
  # the tree as the aosp component leaves it (another branch may have built in between): series and vendor/ahl
  ( source $R/components/aosp.sh; sync_manifest && apply_series )
  ( source $R/components/aosp.sh; sync_vendor )
  # modules, and make-part files no module's install brings (system/..., vendor/...)
  local mods=$(sed 's/#.*//' $R/data/device-modules.txt | xargs | sed -E 's#(^| )((system|vendor)/)#\1out/target/product/ahl_x86_64/\2#g')
  mods="$mods $(cat $R/data/aosp-font-targets.txt | xargs)"   # the system fonts (Typeface: system_server's and the apps' font map)
  # the native bridge's packages, as the product names them
  local nb; nb=$( source $R/components/aosp.sh; cd $X && aosp_env && source build/envsetup.sh >/dev/null && lunch $LUNCH >/dev/null \
    && get_build_var BERBERIS_PRODUCT_PACKAGES_ARM64_TO_X86_64 ) && [ -n "$nb" ] || { echo "device: no native bridge packages in the product"; return 1; }
  mods="$mods $nb"
  # the product's sounds (PRODUCT_COPY_FILES into media/audio): AudioService's effects, ringtones, notifications, alarms
  local snd; snd=$( source $R/components/aosp.sh; cd $X && aosp_env && source build/envsetup.sh >/dev/null && lunch $LUNCH >/dev/null \
    && get_build_var PRODUCT_COPY_FILES | tr ' ' '\n' | cut -d: -f2 | grep -E '^system/product/media/audio/' | sort -u ) && [ -n "$snd" ] \
    || { echo "device: no sounds in the product"; return 1; }
  mods="$mods $(echo "$snd" | sed 's#^#out/target/product/ahl_x86_64/#' | xargs)"
  ( source $R/components/aosp.sh; cd $X && aosp_env && source build/envsetup.sh >/dev/null && lunch $LUNCH >/dev/null \
    && nice -n 19 ionice -c3 m -j$(aosp_jobs) $mods $HWC3 out/host/linux-x86/bin/linkerconfig deapexer debugfs_static fsck.erofs conv_linker_config out/host/linux-x86/bin/ahl_audio_hal out/host/linux-x86/bin/ahl_desktop_bridge out/host/linux-x86/bin/ahl_rpcbinder ahl_camerabuf \
    && get_build_var PRODUCT_EXTRA_STUB_LIBRARIES > $OUT/.extra_stubs) > $LOG.m 2>&1 \
    || { tail -30 $LOG.m | grep -E 'FAILED|error' | head; return 1; }
  local PO=$X/out/target/product/ahl_x86_64 HX=$X/out/host/linux-x86 I=$X/out/soong/.intermediates rel=out/target/product/ahl_x86_64 f l
  # the install closure of the modules: `ninja -t inputs` misses installed files (they are inputs of a phony target), so walk `ninja -t query` level by level through phony targets and installed files only
  local front=$mods next n seen=" " lvl=0 q
  for n in $front; do seen="$seen$n "; done
  for n in $front; do [[ $n = $rel/* ]] && echo "${n#$rel/}"; done > $OUT/.inputs
  while [ -n "$front" ]; do lvl=$((lvl + 1)); [ $lvl -le 64 ] || { echo "device: install closure deeper than 64 levels"; return 1; }
    q=$(cd $X && prebuilts/build-tools/linux-x86/bin/ninja -f out/combined-${LUNCH%%-*}.ninja -t query $front) || { echo "device: ninja query failed"; return 1; }
    next=
    for n in $(echo "$q" | awk '/^  input:/{i=1;next} /^  [a-z]+:/{i=0} i&&/^    /{sub(/^ +(\|[|@]? )?/,""); print}' | sort -u); do
      case $n in $rel/system/*|$rel/vendor/*|$rel/root/*) ;; */*) continue;; esac
      [[ "$seen" = *" $n "* ]] && continue; seen="$seen$n "; next="$next $n"
      [[ $n = $rel/* ]] && echo "${n#$rel/}" >> $OUT/.inputs
    done
    front=$next
  done
  sort -u -o $OUT/.inputs $OUT/.inputs
  grep -E '^(system|vendor)/' $OUT/.inputs | grep -vE '^(system|vendor)/lib/|/x86/|^(system|vendor|system/system_ext)/apex/' > $OUT/.files \
    || { echo "device: no installed files in the closure of data/device-modules.txt"; return 1; }
  while read -r f; do [ -f $PO/$f ] || [ -L $PO/$f ] || continue;   # symlinks too: /system/bin/linker64, /system/lib64/libc.so point into /apex
    mkdir -p $OUT/${f%/*}; cp -a --reflink=auto $PO/$f $OUT/$f; done < $OUT/.files
  cp $PO/root/init.environ.rc $OUT/init.environ.rc; mkdir -p $OUT/vendor/etc
  # the empty mount points of the root, /odm and /oem (a device without those partitions has them read only on its root)
  mkdir -p $OUT/odm $OUT/oem
  # the AHL audio HAL (PipeWire) and the desktop bridge: host programs (glibc role) with their host libraries beside them (RUNPATH $ORIGIN/../lib64)
  mkdir -p $OUT/host/bin $OUT/host/lib64; cp $HX/bin/ahl_audio_hal $HX/bin/ahl_desktop_bridge $OUT/host/bin/
  local todo="$OUT/host/bin/ahl_audio_hal $OUT/host/bin/ahl_desktop_bridge" more
  while [ -n "$todo" ]; do more=
    for f in $todo; do for l in $(readelf -d $f | sed -n 's/.*(NEEDED).*\[\(.*\)\]$/\1/p'); do
      [ -f $HX/lib64/$l ] && [ ! -f $OUT/host/lib64/$l ] && { cp $HX/lib64/$l $OUT/host/lib64/; more="$more $OUT/host/lib64/$l"; }; done; done
    todo=$more; done
  # test programs of the smoke parts, not in the world's partitions: test/bin, which the Flatpak leaves out
  mkdir -p $OUT/test/bin; cp $HX/bin/ahl_rpcbinder $PO/data/nativetest64/vendor/ahl_camerabuf/ahl_camerabuf $OUT/test/bin/
  # its init service and VINTF fragment, where the broker reads those of the world's HALs
  mkdir -p $OUT/vendor/etc/init $OUT/vendor/etc/vintf/manifest
  cp $R/data/ahl_audio_hal.rc $R/data/ahl_audio_effect_hal.rc $OUT/vendor/etc/init/; cp $R/data/ahl_audio_hal.xml $R/data/ahl_audio_effect_hal.xml $OUT/vendor/etc/vintf/manifest/
  # the health HAL's instance: a service of the broker on UPower (ahl.HealthHal)
  cp $R/data/ahl_health.xml $OUT/vendor/etc/vintf/manifest/
  # the device's additions to the media services' seccomp policies (minijail reads them after the APEX's own)
  mkdir -p $OUT/vendor/etc/seccomp_policy; cp $R/data/seccomp/*.policy $OUT/vendor/etc/seccomp_policy/
  # the audio policy configuration of a generic device (its own Soong namespace, which the product does not import): the HAL makes its modules from it, audioserver its policy
  local ap=$X/frameworks/av/services/audiopolicy/config
  cp $ap/audio_policy_configuration_generic.xml $OUT/vendor/etc/audio_policy_configuration.xml
  for f in r_submix_audio_policy_configuration audio_policy_volumes default_volume_tables surround_sound_configuration_5_0; do
    cp $ap/$f.xml $OUT/vendor/etc/; done
  cp $R/data/primary_audio_policy_configuration.xml $OUT/vendor/etc/   # AHL's primary module: the desktop's devices that come and go
  # the effects HAL's configuration (enabled only by a Soong variable the product does not set): AOSP's without the echo canceller
  cp $R/data/audio_effects_config.xml $OUT/vendor/etc/
  # system/etc/linker.config.pb as the make part writes it (stub libraries, APEX requirements); without it linkerconfig links the default namespace to no APEX
  local mv=$X/out/soong/make_vars-${LUNCH%%-*}.mk clc=$HX/bin/conv_linker_config lc=$OUT/system/etc/linker.config.pb
  $clc proto --force -s $X/system/core/rootdir/etc/linker.config.json -o $lc.step1
  $clc systemprovide --source $lc.step1 --output $lc --value "$(sed -n 's/^SOONG_STUB_LIBRARIES := //p' $mv)" --system $OUT/system
  $clc append --source $lc --output $lc --key requireLibs \
    --value "$(for l in $(sed -n 's/^SOONG_LLNDK_MOVED_TO_APEX_LIBRARIES := //p' $mv); do printf ' %s.so' $l; done)"
  $clc append --source $lc --output $lc --key provideLibs --value "$(for l in $(cat $OUT/.extra_stubs); do printf ' %s.so' $l; done)"
  rm -f $lc.step1 $OUT/.extra_stubs
  # task profiles of libprocessgroup as the vendor file, each without actions (no cgroup is writable). NAMED DEVIATION: names stay so that applying one succeeds; without the file setThreadGroup/setProcessGroup throw
  python3 -I -c 'import json,sys
j = json.load(open(sys.argv[1]))
for p in j.get("Profiles", []): p["Actions"] = []
j["Attributes"] = []
json.dump(j, open(sys.argv[2], "w"), indent=1)' $X/system/core/libprocessgroup/profiles/task_profiles.json $OUT/vendor/etc/task_profiles.json
  ln -s system/product $OUT/product; ln -s system/system_ext $OUT/system_ext   # system-as-root: /product, /system_ext
  # the WebView provider of the tree (330 MB, not copied) where the registry links it (/system/webview/webview.apk)
  ln -s /app/ahl/webview $OUT/system/webview
  # APEX packages, unpacked as apexd activates them (flattened, apex-info-list.xml)
  mkdir -p $OUT/apex; local a info n v m
  { echo '<?xml version="1.0" encoding="utf-8"?>'; echo '<apex-info-list>'; } > $OUT/apex/apex-info-list.xml
  : > $OUT/apex/apex_file_contexts
  # package files stay where the system image has them (PackageManagerService scans every active APEX); a compressed one is also decompressed as in /data/apex/decompressed; their paths are as apexd writes them since /system and /vendor are mount points here
  mkdir -p $OUT/system/apex/decompressed
  for f in $(grep -E '^(system|vendor|system/system_ext)/apex/[^/]+\.c?apex$' $OUT/.inputs); do   # vendor: com.android.hardware.audio; system_ext: com.android.compos
    mkdir -p $OUT/${f%/*}; cp --reflink=auto $PO/$f $OUT/${f%/*}/
    a=$PO/$f; if [[ $f = *.capex ]]; then a=$OUT/.tmp.apex; $HX/bin/deapexer decompress --input $PO/$f --output $a; fi
    info=$($HX/bin/deapexer info $a); n=$(echo "$info" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["name"])')
    v=$(echo "$info" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("version",0))')
    $HX/bin/deapexer --debugfs_path $HX/bin/debugfs_static --fsckerofs_path $HX/bin/fsck.erofs extract $a $OUT/apex/$n > /dev/null
    # the labels its image gives its programs (from the APEX's file_contexts), which init reads when it starts a service: the unpacked files carry none, so write them as file_contexts lines under /apex (Rpc.execDomain)
    $HX/bin/deapexer --debugfs_path $HX/bin/debugfs_static --fsckerofs_path $HX/bin/fsck.erofs list -Z $a | python3 -I -c 'import re, sys
for l in sys.stdin:
    p, _, c = l.rstrip("\n").rpartition(" ")
    if p.startswith("./bin/") and not p.endswith("/"): print(re.escape("/apex/" + sys.argv[1] + p[1:]), c)' $n >> $OUT/apex/apex_file_contexts
    rm -rf $OUT/apex/$n/lib   # no 32 bit
    m=/$f; if [[ $f = *.capex ]]; then m=/system/apex/decompressed/$n@$v.decompressed.apex; mv $a $OUT$m; fi
    echo "  <apex-info moduleName=\"$n\" modulePath=\"$m\" preinstalledModulePath=\"/$f\" versionCode=\"$v\" versionName=\"\" isFactory=\"true\" isActive=\"true\" lastUpdateMillis=\"0\" provideSharedApexLibs=\"false\" partition=\"$(echo ${f%/apex/*} | sed 's|.*/||' | tr a-z A-Z)\"/>" >> $OUT/apex/apex-info-list.xml
  done
  echo '</apex-info-list>' >> $OUT/apex/apex-info-list.xml
  # the gatekeeper HAL's init service and VINTF fragments (in its vendor APEX on a device), where the broker reads those of the world's HALs
  mkdir -p $OUT/vendor/etc/init $OUT/vendor/etc/vintf/manifest
  cp $OUT/apex/com.android.hardware.gatekeeper/etc/*.rc $OUT/vendor/etc/init/ && cp $OUT/apex/com.android.hardware.gatekeeper/etc/vintf/*.xml $OUT/vendor/etc/vintf/manifest/ \
    || { echo "device: no gatekeeper HAL in the APEX com.android.hardware.gatekeeper"; return 1; }
  # composer3 with the Wayland bridge and the vendor libraries the world lacks
  mkdir -p $OUT/vendor/bin/hw $OUT/vendor/lib64 $OUT/vendor/etc/init $OUT/vendor/etc/vintf/manifest; cp $X/$HWC3 $OUT/vendor/bin/hw/
  cp $X/device/generic/goldfish/hals/hwc3/hwc3.rc $OUT/vendor/etc/init/; cp $X/device/generic/goldfish/hals/hwc3/hwc3.xml $OUT/vendor/etc/vintf/manifest/   # its init service and instance
  local re=$(ls $X/prebuilts/clang/host/linux-x86/clang-*/bin/llvm-readelf | tail -1) q=($OUT/vendor/bin/hw/${HWC3##*/}) seen=" " c
  while [ ${#q[@]} -gt 0 ]; do f=${q[0]}; q=("${q[@]:1}")
    for l in $($re -d $f | sed -n 's/.*NEEDED.*\[\(.*\)\]/\1/p'); do
      [[ "$seen" = *" $l "* ]] && continue; seen="$seen$l "
      # a vendor program links vendor libraries, the LLNDK and bionic only
      [ -f $OUT/vendor/lib64/$l ] || grep -qx "$l" $OUT/system/etc/llndk.libraries.txt || [ -f $OUT/apex/com.android.runtime/lib64/bionic/$l ] && continue
      c=$(find $I -path "*/android_vendor_x86_64_shared*/$l" -not -path '*unstripped*' | head -1)
      [ -n "$c" ] || { echo "device: $l (of ${f##*/}) not built"; return 1; }
      cp $c $OUT/vendor/lib64/$l; q+=($OUT/vendor/lib64/$l)
    done
  done
  # the broker's natives for bionic: libahl_d_rt (above), the others with the tree's clang against the NDK sysroot
  local S=$X/out/soong/ndk/sysroot CL=$(ls -d $X/prebuilts/clang/host/linux-x86/clang-r* | sort | tail -1)/bin/clang
  local n; for n in prio:prio_device.c,alarm_device.c,ahlpath.c lock:lock_device.c owner:owner_device.c appzygote:appzygote_device.c path:ahlpath.c storage:storage_device.c seal:seal_device.c; do
    $CL --target=x86_64-linux-android35 --sysroot=$S -O2 -Wall -fPIC -shared -nostdlib -fuse-ld=lld -I$X/libnativehelper/include_jni -Wl,-soname,libahl_d_${n%%:*}.so -Wl,--no-undefined \
      -o $OUT/system/lib64/libahl_d_${n%%:*}.so $(printf "$R/broker/jni/%s " $(echo ${n#*:} | tr , ' ')) $(ls $S/usr/lib/x86_64-linux-android/35/crtbegin_so.o $X/out/soong/.intermediates/bionic/libc/crtbegin_so/android_x86_64/crtbegin_so.o 2>/dev/null | head -1) \
      -L$S/usr/lib/x86_64-linux-android/35 -lc -ldl $([ ${n%%:*} = storage ] && echo -lbinder_ndk) $(ls $S/usr/lib/x86_64-linux-android/35/crtend_so.o $X/out/soong/.intermediates/bionic/libc/crtend_so/android_x86_64/crtend_so.o 2>/dev/null | head -1) || return 1
  done
  # ahl_resolv: DnsResolver's host (netd's part), a system_ext native service with its init service and netd_exec label so init starts it in netd's domain
  mkdir -p $OUT/system/system_ext/bin $OUT/system/system_ext/etc/init
  $CL --target=x86_64-linux-android35 --sysroot=$S -O2 -Wall -fPIE -pie -nostdlib -fuse-ld=lld -Wl,--no-undefined -o $OUT/system/system_ext/bin/ahl_resolv \
    $R/broker/jni/resolv_device.c $X/out/soong/.intermediates/bionic/libc/crtbegin_dynamic/android_x86_64/crtbegin_dynamic.o -L$S/usr/lib/x86_64-linux-android/35 \
    -lc -ldl -llog -lbinder_ndk $X/out/soong/.intermediates/bionic/libc/crtend_android/android_x86_64/crtend_android.o || return 1
  cp $R/data/ahl_resolv.rc $OUT/system/system_ext/etc/init/
  # ahl_init_sockets: init's sockets of a native service (rc "socket NAME TYPE PERM"), made before its program runs
  $CL --target=x86_64-linux-android35 --sysroot=$S -O2 -Wall -fPIE -pie -nostdlib -fuse-ld=lld -Wl,--no-undefined -o $OUT/system/bin/ahl_init_sockets \
    $R/broker/jni/initsock_device.c $X/out/soong/.intermediates/bionic/libc/crtbegin_dynamic/android_x86_64/crtbegin_dynamic.o -L$S/usr/lib/x86_64-linux-android/35 \
    -lc -ldl $X/out/soong/.intermediates/bionic/libc/crtend_android/android_x86_64/crtend_android.o || return 1
  # ahl_preload: test program of the preloaded libraries (smoke part devhal); its dlsym is the one they call
  $CL --target=x86_64-linux-android35 --sysroot=$S -O2 -Wall -fPIE -pie -nostdlib -fuse-ld=lld -Wl,--no-undefined -Wl,--export-dynamic-symbol=dlsym -o $OUT/test/bin/ahl_preload \
    $R/broker/jni/preload_test.c $X/out/soong/.intermediates/bionic/libc/crtbegin_dynamic/android_x86_64/crtbegin_dynamic.o -L$S/usr/lib/x86_64-linux-android/35 \
    -lc -ldl $X/out/soong/.intermediates/bionic/libc/crtend_android/android_x86_64/crtend_android.o || return 1
  # the system's public libraries (no install rule: no_full_install), then AHL's
  cp $I/system/core/rootdir/public.libraries.android.txt/android_x86_64/public.libraries.txt $OUT/system/etc/public.libraries.txt || return 1
  printf '%s\n' libahl_d_rt.so libahl_d_lock.so libahl_d_seal.so libandroid_servers.so libalarm_jni.so >> $OUT/system/etc/public.libraries.txt
  mesa_venus $X/external/mesa3d || return 1
  # init's linker configuration for this world, with its real paths in the Flatpak
  mkdir -p $OUT/linkerconfig
  $HX/bin/linkerconfig --root $OUT --treblelize --target $OUT/linkerconfig > $OUT/.linkerconfig.log 2>&1 || { tail -5 $OUT/.linkerconfig.log; return 1; }
  for f in $OUT/linkerconfig/ld.config.txt $OUT/linkerconfig/*/ld.config.txt; do [ -f "$f" ] || continue
    sed -E -i 's#^(namespace\.[^ ]+\.permitted\.paths) *\+?= *(/(system|vendor|apex|product|system_ext|odm)(/.*)?)$#&\n\1 += '$FLATPAK_ROOT'\2#' $f; done
  rm -f $OUT/.inputs; mv $OUT/.files $OUT/files.txt
  du -sh $OUT/system $OUT/vendor $OUT/apex
}
# Vulkan of the world's bionic processes: Mesa's Venus driver (external/mesa3d plus aosp/patches) as vendor/lib64/hw/vulkan.virtio.so; Soong builds no Venus, so Meson with the tree's clang against the NDK sysroot, Mesa's stub libraries for the link; reaches its render server over vtest, Gralloc via minigbm's gralloc0.
mesa_venus() {   # SRC: Mesa's source
  local src=$1 B=$BUILD/mesa-venus-$ARCH S=$X/out/soong/ndk/sysroot I=$X/out/soong/.intermediates
  # the tree's default clang and its NDK libc++, linked statically (Mesa's few C++ files)
  local CLV=$(sed -n 's/^[[:space:]]*ClangDefaultVersion *= *"\(clang-r[0-9a-z]*\)".*/\1/p' $X/build/soong/cc/config/global.go)
  local CLD=$X/prebuilts/clang/host/linux-x86/$CLV/bin CXX=$X/prebuilts/clang/host/linux-x86/$CLV/android_libc++/ndk/x86_64
  mkdir -p $B.crt $B.pc
  # the crt objects of the device build (the NDK sysroot has none for API 35)
  for f in crtbegin_so crtend_so crtbegin_dynamic crtend_android; do ln -sfn $I/bionic/libc/$f/android_x86_64/$f.o $B.crt/$f.o; done
  local v=$(sed -n "s/^ *version *: *'\(2\.4\.[0-9]*\)'.*/\1/p" $X/external/libdrm/meson.build | head -1)
  printf 'Name: libdrm\nDescription: libdrm of the device world\nVersion: %s\nCflags: -I%s -I%s/include/drm\nLibs: -L%s -ldrm\n' \
    $v $X/external/libdrm $X/external/libdrm $OUT/vendor/lib64 > $B.pc/libdrm.pc
  { echo "[binaries]"
    echo "c = ['$CLD/clang', '--target=x86_64-linux-android35', '--sysroot=$S', '-B$B.crt']"
    echo "cpp = ['$CLD/clang++', '--target=x86_64-linux-android35', '--sysroot=$S', '-B$B.crt']"
    echo "ar = '$CLD/llvm-ar'"; echo "strip = '$CLD/llvm-strip'"; echo "pkg-config = 'pkg-config'"
    echo "[built-in options]"
    echo "cpp_args = ['-nostdinc++', '-isystem', '$CXX/include/c++/v1', '-isystem', '$CLD/../include/c++/v1']"
    echo "cpp_link_args = ['-nostdlib++', '-L$CXX/lib', '-lc++_static', '-lc++abi']"
    echo "[properties]"; echo "pkg_config_libdir = '$B.pc'"
    echo "[host_machine]"; echo "system = 'android'"; echo "cpu_family = 'x86_64'"; echo "cpu = 'x86_64'"; echo "endian = 'little'"; } > $B.cross
  rm -rf $B
  PKG_CONFIG_LIBDIR=$B.pc meson setup $B $src --cross-file $B.cross --buildtype=release -Dplatforms=android -Dandroid-stub=true \
    -Dplatform-sdk-version=35 -Dvulkan-drivers=virtio -Dgallium-drivers= -Dopengl=false -Degl=disabled -Dgles1=disabled -Dgles2=disabled \
    -Dgbm=disabled -Dglx=disabled -Dllvm=disabled -Dshader-cache=disabled -Dzstd=disabled -Dexpat=disabled -Dxmlconfig=disabled \
    -Dvalgrind=disabled -Dlibunwind=disabled -Dandroid-libbacktrace=disabled -Dperfetto=false -Dbuild-tests=false > $LOG.mesa 2>&1 \
    || { tail -20 $LOG.mesa; return 1; }
  nice -n 19 ionice -c3 ninja -C $B -j 4 src/virtio/vulkan/libvulkan_virtio.so >> $LOG.mesa 2>&1 || { tail -20 $LOG.mesa; return 1; }
  mkdir -p $OUT/vendor/lib64/hw; cp $B/src/virtio/vulkan/libvulkan_virtio.so $OUT/vendor/lib64/hw/vulkan.virtio.so
  $CLD/llvm-strip --strip-unneeded $OUT/vendor/lib64/hw/vulkan.virtio.so
}
