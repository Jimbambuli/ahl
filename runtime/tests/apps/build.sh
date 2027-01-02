# build.sh: (sourced by components/broker.sh) the smoke tests' apps, without Gradle: javac, D8, aapt2 and clang of the AOSP tree X.
# From the recipe: S the class files and android.jar of the component aosp, W a directory for what is in between, OUT the component.
# An app is built against the public SDK where nothing else is said. Its APK lies in $W/apk until all are signed (sign_apps).
# To add an app: its directory here, a line in simple_apps or a function of its own that test_apps calls.
APPS=$R/tests/apps PKG=io.github.jimbambuli.ahl
JNI="-isystem $X/libnativehelper/include_jni" NATIVE="-isystem $X/frameworks/native/include"
WINDOW="-isystem $X/frameworks/native/libs/nativewindow/include -isystem $X/frameworks/native/libs/arect/include"

test_apps() {
  mkdir -p $W/apk
  native_stubs
  hello; systest; simple_apps; camtest; gesturetest; gmstest; musictest; crashtest; ndktest; nattest; audtest; perftest
  isotest; landlock_preloads; apprun; idtest; nbtest; nbnet; envtest; libdirtest; shelltest; modtest; filetest; pimtest; a11ytest; wintest; starttest
  bash $APPS/work/mkwork.sh $X $JDK $S $OUT/work.apk   # WorkManager: androidx.work and its libraries from the tree's prebuilts, signed there
  bttest; calltest; devtest; opentest; splittest
  sign_apps
}

# --- Java and packages

# classes TO CLASSPATH SOURCE...: a SOURCE is a .java file or a directory of them
classes() {
  local to=$1 cp=$2; shift 2; mkdir -p $to
  $JDK/bin/javac --release 11 -nowarn -cp $cp -d $to $(find "$@" -name '*.java')
}
# dex MIN_SDK TO FROM: FROM's class files as TO/classes.dex
dex() {
  mkdir -p $2
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api $1 --lib $S/android.jar --output $2 $(find $3 -name '*.class')
}
# app_dex DIR MIN_SDK [SOURCE...]: the code of the app in DIR (default: its src) as $W/dex/DIR. APP_CP: another class path than the public SDK
app_dex() {
  local d=$1 min=$2; shift 2; [ $# -gt 0 ] || set -- $APPS/$d/src
  classes $W/classes/$d ${APP_CP:-$S/android.jar} "$@"
  dex $min $W/dex/$d $W/classes/$d
}
# apk NAME MANIFEST [ARGUMENT of aapt2 link...]: an APK without code
apk() { local n=$1 m=$2; shift 2; $AAPT2 link --manifest $m -I $S/android.jar "$@" -o $W/apk/$n.apk; }
# with_dex DIR NAME...: the code of the app in DIR into these APKs
with_dex() { local d=$1 n; shift; for n; do (cd $W/dex/$d && $JDK/bin/jar -u -M -f $W/apk/$n.apk classes.dex); done; }
# with_libs APP NAME [-0]: APP's native libraries into the APK, compressed or (-0) not
with_libs() { (cd $W/native/$1 && $JDK/bin/jar -u ${3:-} -M -f $W/apk/$2.apk lib); }
# java_app NAME DIR MIN_SDK [ARGUMENT of aapt2 link...]: the app in DIR, which has nothing but Java code
java_app() { local n=$1 d=$2 min=$3; shift 3; app_dex $d $min; apk $n $APPS/$d/AndroidManifest.xml "$@"; with_dex $d $n; }
# resources ZIP DIR: compiled for aapt2 link
resources() { $AAPT2 compile -o $W/$1 --dir $2; }
# as_package DIR OLD NEW [ARGUMENT of sed...]: the manifest of the app in DIR as that of the package ahl.NEW, with the classes of ahl.OLD
as_package() {
  local m=$APPS/$1/AndroidManifest.xml old=$2 new=$3; shift 3
  sed -e "s/package=\"$PKG.$old\"/package=\"$PKG.$new\"/" -e "s/android:name=\"\.\([A-Z]\)/android:name=\"$PKG.$old.\1/" "$@" $m
}

# --- native code. ABI is one of components/arch.sh: "ABI:clang's name:kernel's name" (A_APP_ABIS: all the world runs; OWN_ABI: the architecture's own)
OWN_ABI=$A_ABI:$ARCH:$A_UAPI

# android_clang TARGET API ARGUMENT...
android_clang() { local t=$1 api=$2; shift 2; $X/prebuilts/clang/host/linux-x86/$CLV/bin/clang $A_CLANG --target=$t-linux-android$api -nostdlib -fuse-ld=lld "$@"; }
# bionic KERNEL'S_NAME: the include arguments of its headers in the tree
bionic() { local d; for d in include kernel/uapi kernel/uapi/asm-$1 kernel/android/uapi; do printf ' -isystem %s' $X/bionic/libc/$d; done; }
# app_library APP ABI API NAME ARGUMENT...: libNAME.so of APP against bionic's and JNI's headers and the stubs
app_library() {
  local app=$1 abi t k api=$3 n=$4; IFS=: read abi t k <<< $2; shift 4; mkdir -p $W/native/$app/lib/$abi
  android_clang $t $api -shared -fPIC $(bionic $k) $JNI -L$W/lib/$t -o $W/native/$app/lib/$abi/lib$n.so "$@"
}
# stub TARGET NAME [ARGUMENT...]: libNAME.so to link with, as the NDK has them; without a source it is empty
stub() {
  local t=$1 n=$2; shift 2; [ $# -gt 0 ] || set -- -x c /dev/null
  android_clang $t 29 -shared -Wl,-soname,lib$n.so -o $W/lib/$t/lib$n.so "$@"
}
stub_if_missing() { [ -f $W/lib/$1/lib$2.so ] || stub $1 $2; }
native_stubs() {
  local a abi t k jni=$APPS/hello/jni
  for a in $A_APP_ABIS; do IFS=: read abi t k <<< $a; mkdir -p $W/lib/$t
    stub $t c -Wl,--version-script=$jni/libc.map $jni/libc_stub.c
    stub $t vulkan $jni/vk_stub.c
    stub $t android -DSTUB_ANDROID $jni/vk_stub.c
    stub $t nativewindow -DSTUB_NATIVEWINDOW $jni/vk_stub.c
    stub $t EGL -DSTUB_EGL $jni/vk_stub.c
  done
}
# The NDK Soong makes has the start and end files of a program for the architecture's own code; else they are bionic's intermediates
NDK=$X/$A_OUT/soong/ndk/sysroot BIONIC_OUT=$X/$A_OUT/soong/.intermediates/bionic/libc
# crt API NAME: the path of NAME.o
crt() { ls $NDK/usr/lib/$ARCH-linux-android/$1/$2.o $BIONIC_OUT/$2/android_$A_VARIANT/$2.o 2> /dev/null | head -1; }
# program TO SOURCE LIBRARY...: an executable for the NDK, API 36
program() {
  local to=$1 c=$2; shift 2
  android_clang $ARCH 36 --sysroot=$NDK -O2 -Wall -Werror -fPIE -pie -Wl,--no-undefined -o $to $c $(crt 36 crtbegin_dynamic) \
    -L$NDK/usr/lib/$ARCH-linux-android/36 "$@" $(crt 36 crtend_android)
}

# --- the apps

# the app of most parts, with a JNI library; prov: another package with the same code; hellooverlay: a static overlay of its resource (zygend.sh)
hello() {
  local a
  app_dex hello 26
  resources hello.zip $APPS/hello/res
  apk hello $APPS/hello/AndroidManifest.xml $W/hello.zip
  apk prov $APPS/prov/AndroidManifest.xml
  with_dex hello hello prov
  for a in $A_APP_ABIS; do
    app_library hello $a 29 hellojni -O2 -isystem $X/external/vulkan-headers/include $NATIVE $WINDOW $APPS/hello/jni/hello_jni.c $APPS/hello/jni/hello_vk.c \
      -lc -lvulkan -landroid -lnativewindow
    app_library hello $a 29 helloegl -O2 $APPS/hello/jni/hello_egl.c -lc -lEGL
  done
  with_libs hello hello
  resources overlay.zip $APPS/hello/overlay-res
  apk hellooverlay $APPS/hello/overlay.xml $W/overlay.zip
}
# network, audio, background work; systest28: the same built for Android 9 (wifi.sh); wifioff: an overlay of the Wi-Fi module's resources with
# config_wifiExternallyManaged off (wifi.sh)
systest() {
  local assets="-A $APPS/systest/assets -0 ogg -0 mp3"
  app_dex systest 26 $APPS/systest/src $APPS/rofd/RoFd.java
  apk systest $APPS/systest/AndroidManifest.xml $assets
  sed 's/android:targetSdkVersion="36"/android:targetSdkVersion="28"/' $APPS/systest/AndroidManifest.xml > $W/systest28.xml
  apk systest28 $W/systest28.xml --rename-manifest-package $PKG.systest28 $assets
  with_dex systest systest systest28
  resources wifioff.zip $APPS/wifioff/res
  apk wifioff $APPS/wifioff/AndroidManifest.xml $W/wifioff.zip
}
simple_apps() {
  java_app evtest evtest 26             # system broadcasts (events.sh)
  java_app screentest screentest 26     # a video on a SurfaceView (screen.sh)
  java_app mediatest mediatest 26       # MediaCodec, MediaExtractor, MediaMuxer, MediaPlayer
  java_app casttest casttest 29         # screen capture
  java_app textest textest 26           # TextureView, SurfaceTexture
  java_app gamepad gamepad 26           # input devices
  java_app fix fixtest 26               # a game as Unity builds one, a video activity with picture-in-picture
  java_app senstest senstest 26         # sensors
  java_app usbtest usbtest 26           # USB
  java_app loctest loctest 26           # location
  java_app localetest localetest 26     # formats of languages and regions (locale.sh)
  java_app sharetest sharetest 26       # the chooser
  java_app printtest printtest 26       # printing
  java_app permtest permtest 26         # permissions, configuration, toasts
  java_app clocktest clocktest 26       # alarms and timers an app asks for
  java_app backuptest backuptest 26     # what a backup has to bring back
  java_app contract contracttest 29     # what apps expect of the system beside their window
  java_app af aftest 26                 # autofill: a login form and its own autofill service
  java_app surf surftest 29             # Surfaces and layers in a second process (zygcost.sh starts it)
  java_app nettest nettest 29           # what an app reaches (ownnet.sh)
  resources field.zip $APPS/fieldtest/res; java_app field fieldtest 26 $W/field.zip   # a page whose text field has the focus (softkeyboard.sh, keyboardback.sh)
  java_app background backgroundtest 26 # Back to the background, Back that finishes (background.sh)
  java_app web web 26 -A $APPS/web/assets   # WebView
}
# the camera; camtest2: another uid that opens it (cam.sh)
camtest() {
  java_app camtest camtest 26
  apk camtest2 $APPS/camtest/AndroidManifest.xml --rename-manifest-package $PKG.camtest2
  with_dex camtest camtest2
}
# touch gestures; gesturegame: the same as a game; gestureengine: as an app that has a game engine's library and does not say it is a game (touch.sh)
gesturetest() {
  java_app gesturetest gesturetest 26
  sed 's/package="[^"]*"/package="'$PKG'.gesturegame"/; s/<application /&android:appCategory="game" /; s/android:name="\.Main"/android:name="'$PKG'.gesturetest.Main"/' \
    $APPS/gesturetest/AndroidManifest.xml > $W/gesturegame.xml
  apk gesturegame $W/gesturegame.xml
  with_dex gesturetest gesturegame
  apk gestureengine $APPS/gesturetest/AndroidManifest.xml --rename-manifest-package $PKG.gestureengine
  with_dex gesturetest gestureengine
  mkdir -p $W/native/gestureengine/lib/$A_ABI; echo "no library" > $W/native/gestureengine/lib/$A_ABI/libunity.so; with_libs gestureengine gestureengine
}
# microG: Play Services' signature, accounts, push, licensing, location
gmstest() {
  java_app gmstest gmstest 26
  apk fakegms $APPS/gmstest/fakegms.xml         # named as GmsCore and not microG's: never reported with Google's certificate
  apk fakevending $APPS/gmstest/fakegms.xml --rename-manifest-package com.android.vending
  apk fakepush $APPS/gmstest/fakegms.xml --rename-manifest-package $PKG.fakepush   # the same services in an ordinary app
  app_dex gmstest/push 26; with_dex gmstest/push fakegms fakevending fakepush
  apk fakeaurora $APPS/gmstest/fakeaurora.xml   # named as Aurora Store: AHL Settings' «Get apps» hides while it is installed
}
# MIDI through the SDK and the NDK, the equalizer page (parts midi and musicfx)
musictest() {
  java_app musictest musictest 29
  stub $ARCH amidi
  app_library musictest $OWN_ABI 29 musictest -O2 -nostdlibinc -isystem $X/frameworks/base/media/native/midi/include -isystem $X/frameworks/av/media/ndk/include \
    -Wl,--unresolved-symbols=ignore-all $APPS/musictest/jni/musictest.c -lc -lamidi
  with_libs musictest musictest
}
# native crashes (nativecrash.sh)
crashtest() {
  local a
  java_app crash crashtest 30
  for a in $A_APP_ABIS; do app_library crash $a 30 crash -O2 -nostdlibinc $APPS/crashtest/jni/crash.c -lc; done
  with_libs crash crash
}
# what there is of the NDK and JNI (ndk.sh): a table library for each NDK library
ndktest() {
  local a abi t k f lib tables
  APP_CP=$S/framework-classes.jar:$S/android.jar java_app ndktest ndktest 29
  for a in $A_APP_ABIS; do IFS=: read abi t k <<< $a; tables=$W/ndk-tables/$abi; mkdir -p $W/native/ndktest/lib/$abi $tables
    python3 -I $R/tools/ndk-symbols.py $X $tables ${abi%-v8a}
    for f in $tables/*.c; do lib=$(basename $f .c)
      [ $lib = libc ] || stub_if_missing $t ${lib#lib}
      android_clang $t 29 -O1 -w -fPIC -shared -Wl,--no-as-needed -o $W/native/ndktest/lib/$abi/libt_${lib#lib}.so $f -L$W/lib/$t -lc -l${lib#lib}
    done
    app_library ndktest $a 29 ndktest -O2 -nostdlibinc $APPS/ndktest/jni/ndktest.c $APPS/ndktest/jni/works.c -lc -ldl
  done
  with_libs ndktest ndktest
}
# NativeActivity through the NDK's glue, no Java (native.sh)
nattest() {
  local a glue=$X/prebuilts/ndk/current/sources/android/native_app_glue
  apk nattest $APPS/nattest/AndroidManifest.xml -A $APPS/nattest/assets
  for a in $A_APP_ABIS; do
    app_library nattest $a 33 nattest -O2 -w -nostdlibinc -Wl,--no-as-needed -Wl,-u,ANativeActivity_onCreate $NATIVE -isystem $X/frameworks/native/opengl/include $WINDOW \
      -isystem $X/system/logging/liblog/include -I$glue $APPS/nattest/jni/nattest.c $glue/android_native_app_glue.c -lc -landroid -lEGL -lGLESv2 -llog
  done
  with_libs nattest nattest
}
# sound output of native code: AAudio, OpenSL ES, AudioTrack (audiotrack.sh)
audtest() {
  local a abi t k f
  cp -r $APPS/audtest/res $W/audtest-res   # a notification sound of its own; an image of 30000 x 30000 pixels, not scaled to the display's density
  mkdir -p $W/audtest-res/raw-nodpi; big_png $W/audtest-res/raw-nodpi/big.png
  resources audtest.zip $W/audtest-res
  java_app audtest audtest 29 $W/audtest.zip
  for a in $A_APP_ABIS; do IFS=: read abi t k <<< $a; mkdir -p $W/native/audtest/lib/$abi
    f=; [ $t != aarch64 ] || f=-mno-outline-atomics   # without -nostdlib the atomics would come from compiler-rt
    android_clang $t 29 --sysroot=$NDK -O2 -Wall -Werror $f -fPIC -shared $JNI -o $W/native/audtest/lib/$abi/libaudtest.so $APPS/audtest/jni/audtest.c \
      -L$W/lib/$t -laaudio -lOpenSLES -lm -lc
  done
  with_libs audtest audtest
}
big_png() {
  python3 -I - $1 <<'PY'
import struct, sys, zlib
n = 30000; chunk = lambda t, d: struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d))
open(sys.argv[1], 'wb').write(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', n, n, 1, 0, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(bytes(n * (n // 8 + 1)), 9)) + chunk(b'IEND', b''))
PY
}
# frames and sound for AHL Settings' page Performance (settingsui.sh); its languages: AHL Settings' link to Android's App languages
perftest() {
  resources perftest.zip $APPS/perftest/res
  java_app perftest perftest 29 $W/perftest.zip
}
# isolated processes, direct system calls (iso.sh), for arm64 through the native bridge too (--abi arm64-v8a). With the same code: isoapp, isoapp2, isoshare,
# isoshare2, isopcc (isolation between apps, pidns.sh), isoaside (reserve.sh) and isophone, isobluetooth, isonfc, isosystem with the uid of that part of the system (keyctx.sh)
isotest() {
  local a t n
  app_dex isotest 29 $APPS/isotest/src $APPS/rofd/RoFd.java
  for a in $A_APP_ABIS; do t=${a#*:}; t=${t%:*}
    app_library isotest $a 29 iso -O2 $APPS/isotest/jni/iso.c
    stub $t binder_ndk   # its services of native code alone (the native service API of 37)
    app_library isotest $a 37 isonative -O2 -nostdlibinc $NATIVE -isystem $X/frameworks/native/libs/binder/ndk/include_ndk $APPS/isotest/jni/native.c \
      -Wl,--unresolved-symbols=ignore-all -landroid -lbinder_ndk -lc
    app_library isotest $a 29 isosh -O2 -nostdlibinc $APPS/isotest/jni/sh.c -lc   # bionic's popen
  done
  apk isotest $APPS/isotest/AndroidManifest.xml
  for n in isoapp isoapp2 isoshare isoshare2 isoaside isopcc; do apk $n $APPS/isotest/$n/AndroidManifest.xml; done
  for n in phone bluetooth nfc system; do
    sed -e "s/ahl\.isoshare\"/ahl.iso$n\"/; s/sharedUserId=\"[^\"]*\"/sharedUserId=\"android.uid.$n\"/" $APPS/isotest/isoshare/AndroidManifest.xml > $W/iso$n.xml
    apk iso$n $W/iso$n.xml
  done
  for n in isotest isoapp isoapp2 isoshare isoshare2 isoaside isopcc isophone isobluetooth isonfc isosystem; do with_dex isotest $n; with_libs isotest $n; done
}
# the app sandbox' preload as on a kernel with an older Landlock (ABI 5, 1) or none (0), for isoprot.sh only
landlock_preloads() {
  local v
  for v in 0 1 5; do
    android_clang $ARCH 35 --sysroot=$NDK -O2 -Wall -fPIC -shared -DAHL_TEST_LANDLOCK_ABI=$v -I$X/libnativehelper/include_jni -Wl,-soname,libahl_d_appzygote.so -Wl,--no-undefined \
      -o $OUT/appzygote-abi$v.so $R/broker/jni/appzygote_device.c $(crt 35 crtbegin_so) -L$NDK/usr/lib/$ARCH-linux-android/35 -lc -ldl $(crt 35 crtend_so)
  done
}
# native test programs of the parts devaudio and media2 as processes of an app, which runs them from its native library directory: executables as libNAME.so
apprun() {
  local p to=$W/native/apprun/lib/$A_ABI
  java_app apprun apprun 29
  mkdir -p $to
  for p in apptone mediaplay extractload; do program $to/libahl_$p.so $APPS/apprun/jni/$p.c -lmediandk -laaudio -lm -lc -ldl; done
  with_libs apprun apprun
}
# identity of an app's processes: the uid as libc and the kernel answer it (id.sh)
idtest() {
  java_app idtest idtest 29
  app_library idtest $OWN_ABI 29 idtest -O2 -nostdlibinc $APPS/idtest/jni/id.c -lc
  with_libs idtest idtest
}
# native code as x86_64 and as arm64 code (arm64.sh); libnbexec.so is a program it runs by execve, for arm64 against the native bridge's guest libc
nbnet() {
  local a
  java_app nbnet nbnet 29
  for a in $A_APP_ABIS; do app_library nbnet $a 29 nbnet -O2 -Wall -nostdlibinc $APPS/nbnet/jni/nbnet.c -lc; done
  with_libs nbnet nbnet
}

nbtest() {
  local a to=$W/native/nbtest/lib guest=$X/$A_OUT/soong/.intermediates/frameworks/libs/native_bridge_support/android_api/libc/libnative_bridge_guest_libc/android_native_bridge_arm64_armv8-a_shared
  java_app nbtest nbtest 29
  for a in $A_APP_ABIS; do app_library nbtest $a 29 nbtest -O2 -Wall -nostdlibinc $APPS/nbtest/jni/nbtest.c -lc; done
  program $to/$A_ABI/libnbexec.so $APPS/nbtest/jni/nbexec.c -lc -ldl
  [ -z "$A_BRIDGE" ] || android_clang aarch64 36 -O2 -Wall -Werror -fPIE -pie -nostdlibinc -Wl,--no-undefined -Wl,--allow-shlib-undefined $(bionic arm64) \
    -o $to/arm64-v8a/libnbexec.so $APPS/nbtest/jni/nbexec.c $BIONIC_OUT/crtbegin_dynamic/android_native_bridge_arm64_armv8-a/crtbegin_dynamic.o -L$guest -lc \
    $BIONIC_OUT/crtend_android/android_native_bridge_arm64_armv8-a/crtend_android.o
  with_libs nbtest nbtest
}
# what an app sees of its process (env.sh); libenv2.so, the same library, loads from the APK
envtest() {
  local a abi t k
  java_app envtest envtest 29
  for a in $A_APP_ABIS; do IFS=: read abi t k <<< $a
    stub_if_missing $t dl
    app_library envtest $a 29 env -O1 -Wall -nostdlibinc -Wl,-z,max-page-size=16384 -Wl,--unresolved-symbols=ignore-all $APPS/envtest/jni/env.c -lc -ldl
    cp $W/native/envtest/lib/$abi/libenv.so $W/native/envtest/lib/$abi/libenv2.so
  done
  with_libs envtest envtest -0
}
# where an app's library is when loaded from its APK (nblibs.sh), stored uncompressed: libdir_base and its ABI split libdir_arm64, the same as version 2
# (libdir2_*), libdirx with the device's own ABI only, libdirxe with extractNativeLibs=true
libdirtest() {
  local m=$APPS/libdirtest arm64=arm64-v8a:aarch64:arm64
  app_dex libdirtest 29
  sed 's/package="'$PKG'.libdir"/package="'$PKG'.libdirx"/; s/label="Libdir"/label="Libdirx"/' $m/AndroidManifest.xml > $W/libdirx.xml
  sed 's/package="'$PKG'.libdirx"/package="'$PKG'.libdirxe"/; s/label="Libdirx"/label="Libdirxe"/; s/extractNativeLibs="false"/extractNativeLibs="true"/' $W/libdirx.xml > $W/libdirxe.xml
  versioned() { apk $1 $3 --version-code $2 --version-name $2.0 --replace-version; }   # NAME VERSION MANIFEST
  versioned libdir_base 1 $m/AndroidManifest.xml; versioned libdir2_base 2 $m/AndroidManifest.xml
  versioned libdir_arm64 1 $m/split.xml; versioned libdir2_arm64 2 $m/split.xml
  versioned libdirx 1 $W/libdirx.xml; versioned libdirxe 1 $W/libdirxe.xml
  with_dex libdirtest libdir_base libdir2_base libdirx libdirxe
  libdir_library libdir_arm64 1 $arm64; libdir_library libdir2_arm64 2 $arm64
  libdir_library libdirx 1 $OWN_ABI probe; libdir_library libdirxe 1 $OWN_ABI probe
}
# libdir_library NAME VERSION ABI [probe]: the library that says its version, and one more to look for
libdir_library() {
  local n=$1 v=$2 abi t k i; IFS=: read abi t k <<< $3; i=$X/bionic/libc; mkdir -p $W/native/$n/lib/$abi
  android_clang $t 29 -O2 -Wall -Werror -fPIC -shared -nostdlibinc -isystem $i/include -isystem $i/kernel/uapi -isystem $i/kernel/uapi/asm-$k $JNI -DLIBDIR_VERSION="\"v$v\"" \
    -o $W/native/$n/lib/$abi/liblibdir.so $APPS/libdirtest/jni/libdir.c
  [ -z "${4:-}" ] || android_clang $t 29 -O2 -Wall -Werror -fPIC -shared -o $W/native/$n/lib/$abi/libprobe.so $APPS/libdirtest/jni/probe.c
  with_libs $n $n -0
}
# a test's shell commands by instrumentation (shell.sh); shell2: another app
shelltest() {
  java_app shell shelltest 31
  as_package shelltest shell shell2 > $W/shell2.xml
  apk shell2 $W/shell2.xml
  with_dex shelltest shell2
}
# modules and the life cycle (modules.sh); mod2: another app, for an old Android
modtest() {
  app_dex modtest 23 $APPS/modtest/src $APPS/rofd/RoFd.java
  apk mod $APPS/modtest/AndroidManifest.xml
  as_package modtest mod mod2 -e 's/Version="\(26\|36\)"/Version="23"/g' > $W/mod2.xml
  apk mod2 $W/mod2.xml
  with_dex modtest mod mod2
}
# the shared storage (files.sh), with a library for the NDK's side of it (Pa.java: fopen, a forked child by path); files2: another app that may see media
filetest() {
  local p permissions=
  for p in READ_MEDIA_IMAGES READ_MEDIA_AUDIO READ_MEDIA_VIDEO READ_MEDIA_VISUAL_USER_SELECTED ACCESS_MEDIA_LOCATION MANAGE_EXTERNAL_STORAGE REQUEST_INSTALL_PACKAGES; do
    permissions+=$(uses_permission $p); done
  app_dex filetest 29 $APPS/filetest/src $APPS/rofd/RoFd.java
  apk files $APPS/filetest/AndroidManifest.xml
  as_package filetest files files2 -e '/<provider android:name/s/ahl.files.give/ahl.files2.give/' -e "s|<!-- files2 only: READ_MEDIA_IMAGES.*-->|$permissions|" > $W/files2.xml
  apk files2 $W/files2.xml
  with_dex filetest files files2
  app_library filetest $OWN_ABI 29 filetest -O2 -Wall -nostdlibinc $APPS/filetest/jni/filetest.c -lc
  with_libs filetest files; with_libs filetest files2
}
uses_permission() { printf '<uses-permission android:name="android.permission.%s"%s />' $1 "${2:+ $2}"; }
# contacts and calendar (pim.sh); pim2: an app without its permissions granted
pimtest() {
  java_app pim pimtest 26
  as_package pimtest pim pim2 > $W/pim2.xml
  apk pim2 $W/pim2.xml
  with_dex pimtest pim2
}
# an accessibility service (a11y.sh)
a11ytest() {
  resources a11y.zip $APPS/a11ytest/res
  java_app a11y a11ytest 26 $W/a11y.zip
}
# windows on the desktop (dnd.sh); win2: another app with the same activities (dialogwindow.sh)
wintest() {
  resources win.zip $APPS/wintest/res
  apk win $APPS/wintest/AndroidManifest.xml --java $W/win-gen $W/win.zip
  app_dex wintest 29 $APPS/wintest/src $W/win-gen
  as_package wintest win win2 -e 's/ahl.win.files"/ahl.win2.files"/; s/label="Window test"/label="Window test 2"/' > $W/win2.xml
  apk win2 $W/win2.xml $W/win.zip
  with_dex wintest win win2
}
# starts and what the starter app may (startertest.sh)
starttest() {
  local m=$APPS/starttest/AndroidManifest.xml camera t n permissions=
  camera=$(uses_permission CAMERA)   # (what a variant asks for more is put behind this one)
  app_dex starttest 26
  # start_variant NAME PACKAGE [ARGUMENT of sed...]: st as another package
  start_variant() { local n=$1 p=$2; shift 2; sed -e "s/package=\"$PKG.st\"/package=\"$PKG.$p\"/" "$@" $m > $W/$n.xml; apk $n $W/$n.xml; }
  apk st $m
  apk st2 $m --version-code 2 --version-name 2.0 --replace-version
  # st3: an update that asks for one more permission (the microphone; the starter app's details show it at once)
  sed "s|$camera|&$(uses_permission RECORD_AUDIO)|" $m > $W/st3.xml
  apk st3 $W/st3.xml --version-code 3 --version-name 3.0 --replace-version
  # the starter's stand-in, with the starter app's texts of the window bars, English and German: WindowBar reads them from the starter app
  resources ststarter.zip $APPS/starttest/starter-res
  apk ststarter $APPS/starttest/starter.xml $W/ststarter.zip
  start_variant st_arm starm   # code for 32-bit ARM alone: refused
  start_variant st_old stold -e 's/minSdkVersion="26" android:targetSdkVersion="36"/minSdkVersion="21" android:targetSdkVersion="22"/; s/label="Start test"/label="Old test"/'
  # st_files, st_files28: apps asking for storage permissions as Android 13+ does, built for Android 16 and 9: PermissionController shows the group Files only for the old one
  for t in 36 28; do n=; [ $t != 28 ] || n=28
    start_variant st_files$n stfiles$n -e "s/android:targetSdkVersion=\"36\"/android:targetSdkVersion=\"$t\"/; s/label=\"Start test\"/label=\"Files test $t\"/" \
      -e "s|$camera|&$(uses_permission WRITE_EXTERNAL_STORAGE)$(uses_permission READ_EXTERNAL_STORAGE 'android:maxSdkVersion="32"')$(uses_permission READ_MEDIA_AUDIO)|"
  done
  # st_groups: a permission of each runtime group (perm.sh)
  for n in RECORD_AUDIO ACCESS_FINE_LOCATION READ_CONTACTS READ_CALENDAR READ_PHONE_STATE READ_CALL_LOG SEND_SMS BODY_SENSORS ACTIVITY_RECOGNITION READ_MEDIA_IMAGES READ_MEDIA_AUDIO \
    BLUETOOTH_CONNECT NEARBY_WIFI_DEVICES POST_NOTIFICATIONS UWB_RANGING; do permissions+=$(uses_permission $n); done
  start_variant st_groups stgroups -e 's/label="Start test"/label="Groups test"/' -e "s|$camera|&$permissions|"
  start_variant st_dbg stdbg -e 's/label="Start test"/label="Debug test" android:debuggable="true"/'   # (jdwptest.sh)
  with_dex starttest st st2 st3 ststarter st_arm st_old st_files st_files28 st_groups st_dbg
  mkdir -p $W/native/st_arm/lib/armeabi-v7a; echo x > $W/native/st_arm/lib/armeabi-v7a/libx.so; with_libs st_arm st_arm
  cp $W/apk/st.apk $W/apk/st_key.apk; cp $W/apk/st2.apk $W/apk/st2_key.apk   # another signer (sign_apps)
}
# Bluetooth (bt.sh): bt (neverForLocation), bt2 (without), bt3 (built for Android 11), bt4 (Bluetooth's uid and the platform key: the only uid the stack's helper serves)
bttest() {
  local n
  app_dex bttest 26
  for n in "" 2 3 4; do as_package bttest bt bt$n -e "s/label=\"Bttest\"/label=\"Bttest$n\"/" > $W/bt$n.xml; done
  sed -i 's/ android:usesPermissionFlags="neverForLocation"//' $W/bt2.xml
  sed -i -e 's/Version="36"/Version="30"/' -e 's/ android:maxSdkVersion="30"//' -e '/BLUETOOTH_\(SCAN\|CONNECT\|ADVERTISE\)/d' $W/bt3.xml
  sed -i -e 's/package="'$PKG'.bt4"/& android:sharedUserId="android.uid.bluetooth"/' \
    -e "s|$(uses_permission INTERNET)|&\n    $(uses_permission WRITE_DEVICE_CONFIG)|" $W/bt4.xml   # (the stack's DeviceConfig)
  for n in "" 2 3 4; do apk bt$n $W/bt$n.xml; with_dex bttest bt$n; done
}
# a messenger's calls (calls.sh): call with a self-managed ConnectionService, call2 with CallControl
calltest() {
  local n
  resources call.zip $APPS/calltest/res
  app_dex calltest 34
  for n in "" 2; do
    as_package calltest call call$n -e "s/label=\"Calltest\"/label=\"Calltest$n\"/" > $W/call$n.xml
    apk call$n $W/call$n.xml $W/call.zip; with_dex calltest call$n
  done
}
# the modem, the readers for cards and fingerprints (phone.sh, sms.sh, nfc.sh, fprint.sh); dev2: an app without permissions
devtest() {
  local n
  resources dev.zip $APPS/devtest/res
  # framework-classes.jar behind the SDK: FingerprintManager, which Android 17 has only for apps built before it
  classes $W/classes/devtest $S/android.jar:$S/framework-classes.jar $APPS/devtest/src
  cp -r $W/classes/modtest/. $W/classes/devtest/   # (modtest's classes are in it too)
  dex 26 $W/dex/devtest $W/classes/devtest
  as_package devtest dev dev > $W/dev.xml
  as_package devtest dev dev2 -e '/<uses-permission/d' -e '/<!-- dev only/,/<!-- .dev only/d' -e 's/ahldev"/ahldev2"/' > $W/dev2.xml
  for n in dev dev2; do apk $n $W/$n.xml $W/dev.zip; with_dex devtest $n; done
}
# files of the desktop opened with an app (opentest.sh); open2: version 2, for EPUB instead of PDF
opentest() {
  classes $W/classes/opentest $S/android.jar $APPS/opentest/src
  cp -r $W/classes/sharetest/. $W/classes/opentest/   # (sharetest's classes are in it too)
  dex 26 $W/dex/opentest $W/classes/opentest
  sed -e 's/android:versionCode="1" android:versionName="1.0"/android:versionCode="2" android:versionName="2.0"/' -e 's|"application/pdf"|"application/epub+zip"|' \
    $APPS/opentest/AndroidManifest.xml > $W/open2.xml
  apk open $APPS/opentest/AndroidManifest.xml
  apk open2 $W/open2.xml
  with_dex opentest open open2
}
# an app of several APKs: split requires its language split split_de, which has code too (dexopt), and has a feature split split_extra, whose manifest has code: ART
# Service compiles it (a language split's has none by AOSP's reading)
splittest() {
  local m=$APPS/splittest/AndroidManifest.xml
  app_dex splittest 26
  app_dex splittest-feature 26 $APPS/splittest/feature
  resources split.zip $APPS/splittest/res
  apk split $m --split $W/apk/split_de.apk:de $W/split.zip
  with_dex splittest split; with_dex splittest-feature split_de
  printf '<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="%s.split" split="extra" android:isFeatureSplit="true" android:versionCode="1"><uses-sdk android:minSdkVersion="26" android:targetSdkVersion="36" /><application android:hasCode="true" /></manifest>' $PKG > $W/split_extra.xml
  apk split_extra $W/split_extra.xml --package-id 0x80; with_dex splittest-feature split_extra
  # its base again: one that requires a library nobody has (split_m), one for Android 8 that names none (split_o)
  sed "s/android.test.runner/$PKG.none/; /$PKG.none.*false/d" $m > $W/split_m.xml
  sed 's/targetSdkVersion="36"/targetSdkVersion="27"/; /uses-library/d' $m > $W/split_o.xml
  apk split_m $W/split_m.xml --split $W/split_m_de.apk:de $W/split.zip; apk split_o $W/split_o.xml --split $W/split_o_de.apk:de $W/split.zip
  with_dex splittest split_m split_o
}

# --- signatures
# sign KEY APK [ARGUMENT of apksigner...]: with AOSP's test key KEY
sign() { local k=$X/build/make/target/product/security/$1 f=$2; shift 2; $JDK/bin/java -jar $APKSIGNER sign --key $k.pk8 --cert $k.x509.pem "$@" $f; }
# the PackageManager verifies certificates as at an install. Those that have the uid of a part of the system need its key; st_key, st2_key: another one than st's
sign_apps() {
  local f key
  for f in $W/apk/*.apk; do
    case $(basename $f .apk) in st_key|st2_key|bt4|isophone|isobluetooth|isosystem) key=platform;; isonfc) key=nfc;; *) key=testkey;; esac
    sign $key $f
  done
  mv $W/apk/*.apk $OUT/
  sign testkey $OUT/hello.apk --v4-signing-enabled true --out $OUT/hello4.apk   # with a v4 signature, hello4.apk.idsig (contract.sh)
}
