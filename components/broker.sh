# The broker (broker.dex: AOSP's unchanged system services in the device world), the scripts, and the test apps of tests/apps with the smoke parts' scripts.
DEPS="aosp"
AAPT2=$X/prebuilts/sdk/tools/linux/bin/aapt2
APKSIGNER=$X/prebuilts/sdk/tools/linux/lib/apksigner.jar TESTKEY=$X/build/make/target/product/security/testkey PLATKEY=$X/build/make/target/product/security/platform
# the tree's clang, as Soong takes it
CLV=$(sed -n 's/^[[:space:]]*ClangDefaultVersion *= *"\(clang-r[0-9a-z]*\)".*/\1/p' $X/build/soong/cc/config/global.go 2> /dev/null || true)
keytext() { echo "clang $CLV"; hashfiles broker tests tools/ndk-symbols.py tools/service-list.py tools/standin-list.py data/system-services.txt data/dbus-names.txt data/desktop; head -2 $JDK/release; }
build() {
  local S=$D_aosp/sdk W=$OUT/.w; mkdir -p $W/cls $W/hcls $W/hdex
  # every service of AOSP's SystemServer is started or named with a reason (data/system-services.txt)
  python3 -I $R/tools/service-list.py $X/frameworks/base/services/java/com/android/server/SystemServer.java $R/broker/src/ahl/SystemServices.java $R/data/system-services.txt || return 1
  # every method of a stand-in is answered or refused with a reason (data/system-services.txt)
  python3 -I $R/tools/standin-list.py $JDK/bin/javap $S/framework-classes.jar:$S/services-classes.jar:$S/framework-connectivity.jar:$S/framework-connectivity-t.jar $R/broker/src/ahl/StandIns.java $R/data/system-services.txt || return 1
  # the modules' framework jars of the aosp build (components/aosp.sh: framework-wifi with its hidden API for ahl.HostWifi ...)
  $JDK/bin/javac --release 11 -nowarn -cp $S/framework-classes.jar:$S/services-classes.jar:$S/framework-connectivity.jar:$S/framework-connectivity-t.jar:$S/framework-wifi.jar:$S/android.jar -d $W/cls \
    $(find $R/broker/stubs -name '*.java') $(find $R/broker/src -name '*.java') $X/frameworks/base/packages/SystemUI/src/com/android/systemui/media/NotificationPlayer.java   # (ahl.DesktopSounds)
  # the stubs (broker/stubs/README) only shadow framework classes for javac: not in the dex
  local STUBS="$(cd $R/broker/stubs && find . -name '*.java' | sed 's#^\./##; s#\.java$##')"
  # AOSP's color space (ahl.DesktopTheme's gray): the shipped services.jar is shrunk and need not have it
  mkdir -p $OUT/licenses; cp $X/external/libmonet/LICENSE $OUT/licenses/libmonet
  mkdir -p $W/monet; unzip -qo $S/services-classes.jar 'com/google/ux/material/libmonet/hct/*' 'com/google/ux/material/libmonet/utils/*' -d $W/monet
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --release --min-api 26 --lib $S/android.jar --output $W \
    $(find $W/cls -name '*.class' | grep -vE "^$W/cls/($(echo $STUBS | tr ' ' '|'))(\\$.*)?\.class$") $(find $W/monet -name '*.class')
  mv $W/classes.dex $OUT/broker.dex
  # a CTS test world's part of the broker (tests/cts/broker), a dex of its own, which the package leaves out
  mkdir -p $OUT/test $W/tcts $W/tctsdex
  $JDK/bin/javac --release 11 -nowarn -cp $W/cls:$S/framework-classes.jar:$S/services-classes.jar:$S/android.jar -d $W/tcts $(find $R/tests/cts/broker -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --release --min-api 26 --lib $S/android.jar --output $W/tctsdex $(find $W/tcts -name '*.class')
  mv $W/tctsdex/classes.dex $OUT/test/adbd.dex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/hcls $(find $R/tests/apps/hello/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/hdex $(find $W/hcls -name '*.class')
  $AAPT2 compile -o $W/hres.zip --dir $R/tests/apps/hello/res   # its resource, which its overlay replaces (below)
  $AAPT2 link --manifest $R/tests/apps/hello/AndroidManifest.xml -I $S/android.jar -o $W/hello.apk $W/hres.zip
  $AAPT2 link --manifest $R/tests/apps/prov/AndroidManifest.xml -I $S/android.jar -o $W/prov.apk   # same dex
  (cd $W/hdex && $JDK/bin/jar -u -M -f $W/hello.apk classes.dex && $JDK/bin/jar -u -M -f $W/prov.apk classes.dex)
  # hello's JNI test library for the ABIs the world runs (A_APP_ABIS), against bionic (AOSP clang, stub libc.so as the NDK's)
  local CL=$X/prebuilts/clang/host/linux-x86/$CLV/bin/clang BI=$X/bionic/libc a t k; CL="$CL $A_CLANG"
  for a in $A_APP_ABIS; do IFS=: read a t k <<< $a; mkdir -p $W/lib/$t $W/apk/lib/$a
    $CL --target=$t-linux-android29 -shared -nostdlib -fuse-ld=lld -Wl,-soname,libc.so -Wl,--version-script=$R/tests/apps/hello/jni/libc.map \
      -o $W/lib/$t/libc.so $R/tests/apps/hello/jni/libc_stub.c
    $CL --target=$t-linux-android29 -shared -nostdlib -fuse-ld=lld -Wl,-soname,libvulkan.so -o $W/lib/$t/libvulkan.so $R/tests/apps/hello/jni/vk_stub.c
    $CL --target=$t-linux-android29 -shared -nostdlib -fuse-ld=lld -Wl,-soname,libandroid.so -DSTUB_ANDROID -o $W/lib/$t/libandroid.so $R/tests/apps/hello/jni/vk_stub.c
    $CL --target=$t-linux-android29 -shared -nostdlib -fuse-ld=lld -Wl,-soname,libnativewindow.so -DSTUB_NATIVEWINDOW -o $W/lib/$t/libnativewindow.so $R/tests/apps/hello/jni/vk_stub.c
    $CL --target=$t-linux-android29 -O2 -fPIC -shared -nostdlib -fuse-ld=lld -isystem $BI/include -isystem $BI/kernel/uapi \
      -isystem $BI/kernel/uapi/asm-$k -isystem $BI/kernel/android/uapi -isystem $X/libnativehelper/include_jni \
      -isystem $X/external/vulkan-headers/include -isystem $X/frameworks/native/include -isystem $X/frameworks/native/libs/nativewindow/include -isystem $X/frameworks/native/libs/arect/include \
      -o $W/apk/lib/$a/libhellojni.so $R/tests/apps/hello/jni/hello_jni.c $R/tests/apps/hello/jni/hello_vk.c -L$W/lib/$t -lc -lvulkan -landroid -lnativewindow
  done
  (cd $W/apk && $JDK/bin/jar -u -M -f $W/hello.apk lib)
  # system test app (network, audio, background work): public SDK only, assets for MediaPlayer
  mkdir -p $W/scls $W/sdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/scls $(find $R/tests/apps/systest/src -name '*.java') $R/tests/apps/rofd/RoFd.java
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/sdex $(find $W/scls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/systest/AndroidManifest.xml -I $S/android.jar -A $R/tests/apps/systest/assets -0 ogg -0 mp3 -o $W/systest.apk
  (cd $W/sdex && $JDK/bin/jar -u -M -f $W/systest.apk classes.dex)
  # the same app as an app of an old target SDK (systest28, target 28: tests/smoke/wifi.sh, an app before Q and Wi-Fi)
  sed 's/android:targetSdkVersion="36"/android:targetSdkVersion="28"/' $R/tests/apps/systest/AndroidManifest.xml > $W/systest28.xml
  $AAPT2 link --manifest $W/systest28.xml --rename-manifest-package io.github.jimbambuli.ahl.systest28 -I $S/android.jar \
    -A $R/tests/apps/systest/assets -0 ogg -0 mp3 -o $W/systest28.apk
  (cd $W/sdex && $JDK/bin/jar -u -M -f $W/systest28.apk classes.dex)
  # a static overlay of the Wi-Fi module's resources with its switch config_wifiExternallyManaged off (tests/smoke/wifi.sh)
  $AAPT2 compile -o $W/wifioffres.zip --dir $R/tests/apps/wifioff/res
  $AAPT2 link --manifest $R/tests/apps/wifioff/AndroidManifest.xml -I $S/android.jar -o $W/wifioff.apk $W/wifioffres.zip
  # system broadcasts test app (io.github.jimbambuli.ahl.evtest, tests/smoke/events.sh): public SDK only
  mkdir -p $W/ecls $W/edex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/ecls $(find $R/tests/apps/evtest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/edex $(find $W/ecls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/evtest/AndroidManifest.xml -I $S/android.jar -o $W/evtest.apk
  (cd $W/edex && $JDK/bin/jar -u -M -f $W/evtest.apk classes.dex)
  # display test app (io.github.jimbambuli.ahl.screentest, tests/smoke/screen.sh): a video on a SurfaceView; public SDK only
  mkdir -p $W/dcls $W/ddex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/dcls $(find $R/tests/apps/screentest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/ddex $(find $W/dcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/screentest/AndroidManifest.xml -I $S/android.jar -o $W/screentest.apk
  (cd $W/ddex && $JDK/bin/jar -u -M -f $W/screentest.apk classes.dex)
  # media test app (MediaCodec/MediaExtractor/MediaMuxer/MediaPlayer with a SurfaceView): public SDK only
  mkdir -p $W/mcls $W/mdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/mcls $(find $R/tests/apps/mediatest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/mdex $(find $W/mcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/mediatest/AndroidManifest.xml -I $S/android.jar -o $W/mediatest.apk
  (cd $W/mdex && $JDK/bin/jar -u -M -f $W/mediatest.apk classes.dex)
  # camera test app (io.github.jimbambuli.ahl.camtest): public SDK (mode spoof: CameraManager's hidden constructor by reflection)
  mkdir -p $W/ccls $W/cdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/ccls $(find $R/tests/apps/camtest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/cdex $(find $W/ccls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/camtest/AndroidManifest.xml -I $S/android.jar -o $W/camtest.apk
  (cd $W/cdex && $JDK/bin/jar -u -M -f $W/camtest.apk classes.dex)
  # ... and once more as another app (io.github.jimbambuli.ahl.camtest2: another uid that opens the camera; tests/smoke/cam.sh)
  $AAPT2 link --manifest $R/tests/apps/camtest/AndroidManifest.xml --rename-manifest-package io.github.jimbambuli.ahl.camtest2 -I $S/android.jar -o $W/camtest2.apk
  (cd $W/cdex && $JDK/bin/jar -u -M -f $W/camtest2.apk classes.dex)
  # screen capture test app (io.github.jimbambuli.ahl.casttest): public SDK only
  mkdir -p $W/castcls $W/castdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/castcls $(find $R/tests/apps/casttest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 29 --lib $S/android.jar --output $W/castdex $(find $W/castcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/casttest/AndroidManifest.xml -I $S/android.jar -o $W/casttest.apk
  (cd $W/castdex && $JDK/bin/jar -u -M -f $W/casttest.apk classes.dex)
  # TextureView/SurfaceTexture test app (io.github.jimbambuli.ahl.textest): public SDK only
  mkdir -p $W/tcls $W/tdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/tcls $(find $R/tests/apps/textest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/tdex $(find $W/tcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/textest/AndroidManifest.xml -I $S/android.jar -o $W/textest.apk
  (cd $W/tdex && $JDK/bin/jar -u -M -f $W/textest.apk classes.dex)
  # touch gesture test app (io.github.jimbambuli.ahl.gesturetest, tests/smoke/gesture.sh): public SDK only
  mkdir -p $W/gtcls $W/gtdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/gtcls $(find $R/tests/apps/gesturetest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/gtdex $(find $W/gtcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/gesturetest/AndroidManifest.xml -I $S/android.jar -o $W/gesturetest.apk
  # ... and the same as a game (io.github.jimbambuli.ahl.gesturegame, touch.sh)
  mkdir -p $W/ggame
  sed 's/package="[^"]*"/package="io.github.jimbambuli.ahl.gesturegame"/; s/<application /&android:appCategory="game" /; s/android:name="\.Main"/android:name="io.github.jimbambuli.ahl.gesturetest.Main"/' \
    $R/tests/apps/gesturetest/AndroidManifest.xml > $W/ggame/AndroidManifest.xml
  $AAPT2 link --manifest $W/ggame/AndroidManifest.xml -I $S/android.jar -o $W/gesturegame.apk
  for a in gesturetest gesturegame; do (cd $W/gtdex && $JDK/bin/jar -u -M -f $W/$a.apk classes.dex); done
  # input test app (io.github.jimbambuli.ahl.gamepad): public SDK only
  mkdir -p $W/gcls $W/gdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/gcls $(find $R/tests/apps/gamepad/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/gdex $(find $W/gcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/gamepad/AndroidManifest.xml -I $S/android.jar -o $W/gamepad.apk
  (cd $W/gdex && $JDK/bin/jar -u -M -f $W/gamepad.apk classes.dex)
  # a game as Unity builds one, a video activity with picture-in-picture (io.github.jimbambuli.ahl.fix): public SDK only
  mkdir -p $W/fxcls $W/fxdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/fxcls $(find $R/tests/apps/fixtest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/fxdex $(find $W/fxcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/fixtest/AndroidManifest.xml -I $S/android.jar -o $W/fix.apk
  (cd $W/fxdex && $JDK/bin/jar -u -M -f $W/fix.apk classes.dex)
  # sensors test app (io.github.jimbambuli.ahl.senstest): public SDK only
  mkdir -p $W/secls $W/sedex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/secls $(find $R/tests/apps/senstest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/sedex $(find $W/secls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/senstest/AndroidManifest.xml -I $S/android.jar -o $W/senstest.apk
  (cd $W/sedex && $JDK/bin/jar -u -M -f $W/senstest.apk classes.dex)
  # USB test app (io.github.jimbambuli.ahl.usbtest): public SDK only
  mkdir -p $W/ubcls $W/ubdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/ubcls $(find $R/tests/apps/usbtest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/ubdex $(find $W/ubcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/usbtest/AndroidManifest.xml -I $S/android.jar -o $W/usbtest.apk
  (cd $W/ubdex && $JDK/bin/jar -u -M -f $W/usbtest.apk classes.dex)
  # location test app (io.github.jimbambuli.ahl.loctest): public SDK only
  mkdir -p $W/lccls $W/lcdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/lccls $(find $R/tests/apps/loctest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/lcdex $(find $W/lccls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/loctest/AndroidManifest.xml -I $S/android.jar -o $W/loctest.apk
  (cd $W/lcdex && $JDK/bin/jar -u -M -f $W/loctest.apk classes.dex)
  # language and region formats test app (io.github.jimbambuli.ahl.localetest, tests/smoke/locale.sh): public SDK only
  mkdir -p $W/lecls $W/ledex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/lecls $(find $R/tests/apps/localetest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/ledex $(find $W/lecls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/localetest/AndroidManifest.xml -I $S/android.jar -o $W/localetest.apk
  (cd $W/ledex && $JDK/bin/jar -u -M -f $W/localetest.apk classes.dex)
  # chooser test app (io.github.jimbambuli.ahl.share): public SDK only
  mkdir -p $W/ocls $W/odex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/ocls $(find $R/tests/apps/sharetest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/odex $(find $W/ocls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/sharetest/AndroidManifest.xml -I $S/android.jar -o $W/sharetest.apk
  (cd $W/odex && $JDK/bin/jar -u -M -f $W/sharetest.apk classes.dex)
  # printing test app (io.github.jimbambuli.ahl.print): public SDK only
  mkdir -p $W/prcls $W/prdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/prcls $(find $R/tests/apps/printtest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/prdex $(find $W/prcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/printtest/AndroidManifest.xml -I $S/android.jar -o $W/printtest.apk
  (cd $W/prdex && $JDK/bin/jar -u -M -f $W/printtest.apk classes.dex)
  # permission, configuration and toast test app (io.github.jimbambuli.ahl.permtest): public SDK only
  mkdir -p $W/pcls $W/pdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/pcls $(find $R/tests/apps/permtest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/pdex $(find $W/pcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/permtest/AndroidManifest.xml -I $S/android.jar -o $W/permtest.apk
  (cd $W/pdex && $JDK/bin/jar -u -M -f $W/permtest.apk classes.dex)
  # microG test app (io.github.jimbambuli.ahl.gmstest: Play Services signature, accounts, push, licensing, location; part microg): public SDK only
  mkdir -p $W/mscls $W/msdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/mscls $(find $R/tests/apps/gmstest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/msdex $(find $W/mscls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/gmstest/AndroidManifest.xml -I $S/android.jar -o $W/gmstest.apk
  (cd $W/msdex && $JDK/bin/jar -u -M -f $W/gmstest.apk classes.dex)
  # ... and a package named as GmsCore that is not microG's (manifest only, the test key): never reported with Google's certificate
  $AAPT2 link --manifest $R/tests/apps/gmstest/fakegms.xml -I $S/android.jar -o $W/fakegms.apk
  # ... and one named as Aurora Store (AHL Settings' «Get apps» hides while it is installed)
  $AAPT2 link --manifest $R/tests/apps/gmstest/fakeaurora.xml -I $S/android.jar -o $W/fakeaurora.apk
  # hardware test app (io.github.jimbambuli.ahl.hwtest: sensors, location, Wi-Fi ...): public SDK, NDK sensors for x86_64 and arm64
  mkdir -p $W/kcls $W/kdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/kcls $(find $R/tests/apps/hwtest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/kdex $(find $W/kcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/hwtest/AndroidManifest.xml -I $S/android.jar -o $W/hwtest.apk
  (cd $W/kdex && $JDK/bin/jar -u -M -f $W/hwtest.apk classes.dex)
  for a in $A_APP_ABIS; do IFS=: read a t k <<< $a; mkdir -p $W/kapk/lib/$a
    $CL --target=$t-linux-android29 -O2 -fPIC -shared -nostdlib -nostdlibinc -fuse-ld=lld -isystem $BI/include -isystem $BI/kernel/uapi \
      -isystem $BI/kernel/uapi/asm-$k -isystem $BI/kernel/android/uapi -isystem $X/libnativehelper/include_jni \
      -isystem $X/frameworks/native/include -isystem $X/frameworks/native/libs/nativewindow/include -isystem $X/frameworks/native/libs/arect/include \
      -o $W/kapk/lib/$a/libhwtest.so $R/tests/apps/hwtest/jni/hwtest.c -L$W/lib/$t -lc -landroid
  done
  (cd $W/kapk && $JDK/bin/jar -u -M -f $W/hwtest.apk lib)
  # music test app (io.github.jimbambuli.ahl.music: MIDI through the SDK and the NDK, the equalizer page; parts midi and musicfx)
  mkdir -p $W/mucls $W/mudex $W/muapk/lib/$A_ABI
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/mucls $(find $R/tests/apps/musictest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 29 --lib $S/android.jar --output $W/mudex $(find $W/mucls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/musictest/AndroidManifest.xml -I $S/android.jar -o $W/musictest.apk
  $CL --target=$ARCH-linux-android29 -shared -nostdlib -fuse-ld=lld -Wl,-soname,libamidi.so -o $W/lib/$ARCH/libamidi.so -x c /dev/null
  $CL --target=$ARCH-linux-android29 -O2 -fPIC -shared -nostdlib -nostdlibinc -fuse-ld=lld -isystem $BI/include -isystem $BI/kernel/uapi -isystem $BI/kernel/uapi/asm-$A_UAPI \
    -isystem $BI/kernel/android/uapi -isystem $X/libnativehelper/include_jni -isystem $X/frameworks/base/media/native/midi/include -isystem $X/frameworks/av/media/ndk/include \
    -Wl,--unresolved-symbols=ignore-all -o $W/muapk/lib/$A_ABI/libmusictest.so $R/tests/apps/musictest/jni/musictest.c -L$W/lib/$ARCH -lc -lamidi
  (cd $W/mudex && $JDK/bin/jar -u -M -f $W/musictest.apk classes.dex); (cd $W/muapk && $JDK/bin/jar -u -M -f $W/musictest.apk lib)
  # alarms and timers asked for by an app (io.github.jimbambuli.ahl.clock; part clock)
  mkdir -p $W/clcls $W/cldex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/clcls $(find $R/tests/apps/clocktest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/cldex $(find $W/clcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/clocktest/AndroidManifest.xml -I $S/android.jar -o $W/clocktest.apk
  (cd $W/cldex && $JDK/bin/jar -u -M -f $W/clocktest.apk classes.dex)
  # what a backup must bring back (smoke part backup)
  mkdir -p $W/bkcls $W/bkdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/bkcls $(find $R/tests/apps/backuptest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/bkdex $(find $W/bkcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/backuptest/AndroidManifest.xml -I $S/android.jar -o $W/backuptest.apk
  (cd $W/bkdex && $JDK/bin/jar -u -M -f $W/backuptest.apk classes.dex)
  # native crashes (io.github.jimbambuli.ahl.crash, tests/smoke/nativecrash.sh), x86_64 and arm64
  mkdir -p $W/crcls $W/crdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/crcls $(find $R/tests/apps/crashtest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 30 --lib $S/android.jar --output $W/crdex $(find $W/crcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/crashtest/AndroidManifest.xml -I $S/android.jar -o $W/crash.apk
  (cd $W/crdex && $JDK/bin/jar -u -M -f $W/crash.apk classes.dex)
  for a in $A_APP_ABIS; do IFS=: read a t k <<< $a; mkdir -p $W/crapk/lib/$a
    $CL --target=$t-linux-android30 -O2 -fPIC -shared -nostdlib -nostdlibinc -fuse-ld=lld -isystem $BI/include -isystem $BI/kernel/uapi -isystem $BI/kernel/uapi/asm-$k \
      -isystem $BI/kernel/android/uapi -isystem $X/libnativehelper/include_jni -o $W/crapk/lib/$a/libcrash.so $R/tests/apps/crashtest/jni/crash.c -L$W/lib/$t -lc
  done
  (cd $W/crapk && $JDK/bin/jar -u -M -f $W/crash.apk lib)
  # NDK and JNI inventory (io.github.jimbambuli.ahl.ndktest, tests/smoke/ndk.sh): a table library for each NDK library, x86_64 and arm64
  mkdir -p $W/ncls $W/ndex
  $JDK/bin/javac --release 11 -nowarn -cp $S/framework-classes.jar:$S/android.jar -d $W/ncls $(find $R/tests/apps/ndktest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 29 --lib $S/android.jar --output $W/ndex $(find $W/ncls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/ndktest/AndroidManifest.xml -I $S/android.jar -o $W/ndktest.apk
  (cd $W/ndex && $JDK/bin/jar -u -M -f $W/ndktest.apk classes.dex)
  for a in $A_APP_ABIS; do IFS=: read a t k <<< $a; mkdir -p $W/napk/lib/$a $W/nt/$a
    python3 -I $R/tools/ndk-symbols.py $X $W/nt/$a ${a%-v8a}
    for f in $W/nt/$a/*.c; do l=$(basename $f .c); [ $l = libc ] || [ -f $W/lib/$t/$l.so ] || $CL --target=$t-linux-android29 -shared -nostdlib -fuse-ld=lld -Wl,-soname,$l.so -x c /dev/null -o $W/lib/$t/$l.so
      $CL --target=$t-linux-android29 -O1 -w -fPIC -shared -nostdlib -fuse-ld=lld -Wl,--no-as-needed -o $W/napk/lib/$a/libt_${l#lib}.so $f -L$W/lib/$t -lc -l${l#lib}; done
    $CL --target=$t-linux-android29 -O2 -fPIC -shared -nostdlib -nostdlibinc -fuse-ld=lld -isystem $BI/include -isystem $BI/kernel/uapi -isystem $BI/kernel/uapi/asm-$k \
      -isystem $BI/kernel/android/uapi -isystem $X/libnativehelper/include_jni -o $W/napk/lib/$a/libndktest.so $R/tests/apps/ndktest/jni/ndktest.c $R/tests/apps/ndktest/jni/works.c -L$W/lib/$t -lc -ldl
  done
  (cd $W/napk && $JDK/bin/jar -u -M -f $W/ndktest.apk lib)
  # native app (io.github.jimbambuli.ahl.nattest, tests/smoke/native.sh): NativeActivity through the NDK's glue, x86_64 and arm64
  $AAPT2 link --manifest $R/tests/apps/nattest/AndroidManifest.xml -I $S/android.jar -A $R/tests/apps/nattest/assets -o $W/nattest.apk
  local GL=$X/prebuilts/ndk/current/sources/android/native_app_glue
  for a in $A_APP_ABIS; do IFS=: read a t k <<< $a; mkdir -p $W/natapk/lib/$a
    $CL --target=$t-linux-android33 -O2 -w -fPIC -shared -nostdlib -nostdlibinc -fuse-ld=lld -Wl,--no-as-needed -Wl,-u,ANativeActivity_onCreate -isystem $BI/include -isystem $BI/kernel/uapi \
      -isystem $BI/kernel/uapi/asm-$k -isystem $BI/kernel/android/uapi -isystem $X/libnativehelper/include_jni -isystem $X/frameworks/native/include -isystem $X/frameworks/native/opengl/include \
      -isystem $X/frameworks/native/libs/nativewindow/include -isystem $X/frameworks/native/libs/arect/include -isystem $X/system/logging/liblog/include -I$GL \
      -o $W/natapk/lib/$a/libnattest.so $R/tests/apps/nattest/jni/nattest.c $GL/android_native_app_glue.c -L$W/lib/$t -lc -landroid -lEGL -lGLESv2 -llog
  done
  (cd $W/natapk && $JDK/bin/jar -u -M -f $W/nattest.apk lib)
  # sound output of native code (io.github.jimbambuli.ahl.audtest, tests/smoke/audiotrack.sh): AAudio, OpenSL ES, AudioTrack, x86_64 and arm64
  mkdir -p $W/aucls $W/audex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/aucls $(find $R/tests/apps/audtest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 29 --lib $S/android.jar --output $W/audex $(find $W/aucls -name '*.class')
  cp -r $R/tests/apps/audtest/res $W/aures   # a notification sound of its own; an image of 30000 x 30000 pixels, not scaled to the display's density
  mkdir -p $W/aures/raw-nodpi; python3 -I - $W/aures/raw-nodpi/big.png <<'PY' || return 1
import struct, sys, zlib
n = 30000; chunk = lambda t, d: struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d))
open(sys.argv[1], 'wb').write(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', n, n, 1, 0, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(bytes(n * (n // 8 + 1)), 9)) + chunk(b'IEND', b''))
PY
  $AAPT2 compile -o $W/aures.zip --dir $W/aures
  $AAPT2 link --manifest $R/tests/apps/audtest/AndroidManifest.xml -I $S/android.jar -o $W/audtest.apk $W/aures.zip
  (cd $W/audex && $JDK/bin/jar -u -M -f $W/audtest.apk classes.dex)
  # (arm64: atomics inline, as without -nostdlib the compiler-rt builtins would be missing)
  for a in $A_APP_ABIS; do IFS=: read a t k <<< $a; f=; [ $t != aarch64 ] || f=-mno-outline-atomics; mkdir -p $W/auapk/lib/$a
    $CL --target=$t-linux-android29 --sysroot=$X/$A_OUT/soong/ndk/sysroot -O2 -Wall -Werror $f -fPIC -shared -nostdlib -fuse-ld=lld \
      -isystem $X/libnativehelper/include_jni -o $W/auapk/lib/$a/libaudtest.so $R/tests/apps/audtest/jni/audtest.c -L$W/lib/$t -laaudio -lOpenSLES -lm -lc || return 1
  done
  (cd $W/auapk && $JDK/bin/jar -u -M -f $W/audtest.apk lib)
  # frames and sound for AHL Settings' page Performance (io.github.jimbambuli.ahl.perftest, tests/smoke/settingsui.sh)
  mkdir -p $W/pfcls $W/pfdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/pfcls $(find $R/tests/apps/perftest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 29 --lib $S/android.jar --output $W/pfdex $(find $W/pfcls -name '*.class')
  $AAPT2 compile -o $W/pfres.zip --dir $R/tests/apps/perftest/res   # its languages (locales_config.xml: AHL Settings' link to Android's App languages)
  $AAPT2 link --manifest $R/tests/apps/perftest/AndroidManifest.xml -I $S/android.jar -o $W/perftest.apk $W/pfres.zip
  (cd $W/pfdex && $JDK/bin/jar -u -M -f $W/perftest.apk classes.dex)
  # isolated processes (io.github.jimbambuli.ahl.isotest, tests/smoke/iso.sh): JNI library with direct system calls
  mkdir -p $W/icls $W/idex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/icls $(find $R/tests/apps/isotest/src -name '*.java') $R/tests/apps/rofd/RoFd.java
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 29 --lib $S/android.jar --output $W/idex $(find $W/icls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/isotest/AndroidManifest.xml -I $S/android.jar -o $W/isotest.apk
  (cd $W/idex && $JDK/bin/jar -u -M -f $W/isotest.apk classes.dex)
  # (x86_64 and arm64: the app installed with --abi arm64-v8a makes the same calls through the native bridge)
  for a in $A_APP_ABIS; do IFS=: read a t k <<< $a; mkdir -p $W/iapk/lib/$a
    $CL --target=$t-linux-android29 -O2 -fPIC -shared -nostdlib -fuse-ld=lld -isystem $BI/include -isystem $BI/kernel/uapi -isystem $BI/kernel/uapi/asm-$k \
      -isystem $BI/kernel/android/uapi -isystem $X/libnativehelper/include_jni -o $W/iapk/lib/$a/libiso.so $R/tests/apps/isotest/jni/iso.c
    # its services of native code alone (the native service API of 37)
    $CL --target=$t-linux-android29 -shared -nostdlib -fuse-ld=lld -Wl,-soname,libbinder_ndk.so -o $W/lib/$t/libbinder_ndk.so -x c /dev/null
    $CL --target=$t-linux-android37 -O2 -fPIC -shared -nostdlib -nostdlibinc -fuse-ld=lld -isystem $BI/include -isystem $BI/kernel/uapi -isystem $BI/kernel/uapi/asm-$k \
      -isystem $BI/kernel/android/uapi -isystem $X/libnativehelper/include_jni -isystem $X/frameworks/native/include -isystem $X/frameworks/native/libs/binder/ndk/include_ndk \
      -o $W/iapk/lib/$a/libisonative.so $R/tests/apps/isotest/jni/native.c -Wl,--unresolved-symbols=ignore-all -L$W/lib/$t -landroid -lbinder_ndk -lc || return 1
    $CL --target=$t-linux-android29 -O2 -fPIC -shared -nostdlib -nostdlibinc -fuse-ld=lld -isystem $BI/include -isystem $BI/kernel/uapi -isystem $BI/kernel/uapi/asm-$k \
      -isystem $BI/kernel/android/uapi -isystem $X/libnativehelper/include_jni -o $W/iapk/lib/$a/libisosh.so $R/tests/apps/isotest/jni/sh.c -L$W/lib/$t -lc   # bionic's popen
  done
  (cd $W/iapk && $JDK/bin/jar -u -M -f $W/isotest.apk lib)
  # isolation between apps (io.github.jimbambuli.ahl.isoapp, isoapp2: dex and library of isotest; tests/smoke/isoapp.sh)
  for a in isoapp isoapp2 isoshare isoshare2 isopcc; do $AAPT2 link --manifest $R/tests/apps/isotest/$a/AndroidManifest.xml -I $S/android.jar -o $W/$a.apk
    (cd $W/idex && $JDK/bin/jar -u -M -f $W/$a.apk classes.dex); (cd $W/iapk && $JDK/bin/jar -u -M -f $W/$a.apk lib); done
  # ... with the uid of a part of the system, for tests/smoke/keyctx.sh: isophone, isobluetooth, isonfc, isosystem
  for a in phone bluetooth nfc system; do
    sed -e "s/ahl\.isoshare\"/ahl.iso$a\"/; s/sharedUserId=\"[^\"]*\"/sharedUserId=\"android.uid.$a\"/" $R/tests/apps/isotest/isoshare/AndroidManifest.xml > $W/iso$a.xml
    $AAPT2 link --manifest $W/iso$a.xml -I $S/android.jar -o $W/iso$a.apk
    (cd $W/idex && $JDK/bin/jar -u -M -f $W/iso$a.apk classes.dex); (cd $W/iapk && $JDK/bin/jar -u -M -f $W/iso$a.apk lib); done
  # the app sandbox' preload as on a kernel with an older Landlock (ABI 5, 1) or none (0), for tests/smoke/isoprot.sh only
  local NS=$X/$A_OUT/soong/ndk/sysroot NL=$X/$A_OUT/soong/ndk/sysroot/usr/lib/$ARCH-linux-android/35 CI=$X/$A_OUT/soong/.intermediates/bionic/libc v
  for v in 0 1 5; do $CL --target=$ARCH-linux-android35 --sysroot=$NS -O2 -Wall -fPIC -shared -nostdlib -fuse-ld=lld -DAHL_TEST_LANDLOCK_ABI=$v \
    -I$X/libnativehelper/include_jni -Wl,-soname,libahl_d_appzygote.so -Wl,--no-undefined -o $W/appzygote-abi$v.so $R/broker/jni/appzygote_device.c \
    $(ls $NL/crtbegin_so.o $CI/crtbegin_so/android_$A_VARIANT/crtbegin_so.o 2>/dev/null | head -1) -L$NL -lc -ldl $(ls $NL/crtend_so.o $CI/crtend_so/android_$A_VARIANT/crtend_so.o 2>/dev/null | head -1) || return 1; done
  # a process with the broker's pid in the app's pid namespace (io.github.jimbambuli.ahl.pidtest, tests/smoke/pid.sh): JNI library with vfork/execve
  mkdir -p $W/pcls $W/pdex $W/papk/lib/$A_ABI
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/pcls $(find $R/tests/apps/pidtest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 29 --lib $S/android.jar --output $W/pdex $(find $W/pcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/pidtest/AndroidManifest.xml -I $S/android.jar -o $W/pidtest.apk
  (cd $W/pdex && $JDK/bin/jar -u -M -f $W/pidtest.apk classes.dex)
  $CL --target=$ARCH-linux-android29 -O2 -fPIC -shared -nostdlib -nostdlibinc -fuse-ld=lld -isystem $BI/include -isystem $BI/kernel/uapi -isystem $BI/kernel/uapi/asm-$A_UAPI \
    -isystem $BI/kernel/android/uapi -isystem $X/libnativehelper/include_jni -o $W/papk/lib/$A_ABI/libpidtest.so $R/tests/apps/pidtest/jni/pid.c -L$W/lib/$ARCH -lc
  (cd $W/papk && $JDK/bin/jar -u -M -f $W/pidtest.apk lib)
  # native test programs of the smoke parts devaudio and media2 as processes of an app (io.github.jimbambuli.ahl.apprun): executables
  # in the APK's lib/ABI as libNAME.so against the NDK (API 36), which the app runs from its native library directory
  mkdir -p $W/rcls $W/rdex $W/rapk/lib/$A_ABI
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/rcls $(find $R/tests/apps/apprun/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 29 --lib $S/android.jar --output $W/rdex $(find $W/rcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/apprun/AndroidManifest.xml -I $S/android.jar -o $W/apprun.apk
  (cd $W/rdex && $JDK/bin/jar -u -M -f $W/apprun.apk classes.dex)
  local NL36=$NS/usr/lib/$ARCH-linux-android/36 p
  for p in apptone mediaplay extractload; do
    $CL --target=$ARCH-linux-android36 --sysroot=$NS -O2 -Wall -Werror -fPIE -pie -nostdlib -fuse-ld=lld -Wl,--no-undefined -o $W/rapk/lib/$A_ABI/libahl_$p.so \
      $R/tests/apps/apprun/jni/$p.c $(ls $NL36/crtbegin_dynamic.o $CI/crtbegin_dynamic/android_$A_VARIANT/crtbegin_dynamic.o 2>/dev/null | head -1) -L$NL36 -lmediandk -laaudio -lm -lc -ldl $(ls $NL36/crtend_android.o $CI/crtend_android/android_$A_VARIANT/crtend_android.o 2>/dev/null | head -1) || return 1
  done
  (cd $W/rapk && $JDK/bin/jar -u -M -f $W/apprun.apk lib)
  # what apps expect of the system beside their window (io.github.jimbambuli.ahl.contract, tests/smoke/contract.sh): public SDK only
  mkdir -p $W/ctcls $W/ctdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/ctcls $(find $R/tests/apps/contracttest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 29 --lib $S/android.jar --output $W/ctdex $(find $W/ctcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/contracttest/AndroidManifest.xml -I $S/android.jar -o $W/contract.apk
  (cd $W/ctdex && $JDK/bin/jar -u -M -f $W/contract.apk classes.dex)
  # identity of an app's processes (io.github.jimbambuli.ahl.idtest, tests/smoke/id.sh): JNI library with the uid as libc and the kernel answer it
  mkdir -p $W/idcls $W/iddex $W/idapk/lib/$A_ABI
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/idcls $(find $R/tests/apps/idtest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 29 --lib $S/android.jar --output $W/iddex $(find $W/idcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/idtest/AndroidManifest.xml -I $S/android.jar -o $W/idtest.apk
  (cd $W/iddex && $JDK/bin/jar -u -M -f $W/idtest.apk classes.dex)
  $CL --target=$ARCH-linux-android29 -O2 -fPIC -shared -nostdlib -nostdlibinc -fuse-ld=lld -isystem $BI/include -isystem $BI/kernel/uapi -isystem $BI/kernel/uapi/asm-$A_UAPI \
    -isystem $BI/kernel/android/uapi -isystem $X/libnativehelper/include_jni -o $W/idapk/lib/$A_ABI/libidtest.so $R/tests/apps/idtest/jni/id.c -L$W/lib/$ARCH -lc
  (cd $W/idapk && $JDK/bin/jar -u -M -f $W/idtest.apk lib)
  # native code as x86_64 and as arm64 code (io.github.jimbambuli.ahl.nbtest, tests/smoke/arm64.sh): public SDK only
  mkdir -p $W/nbcls $W/nbdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/nbcls $(find $R/tests/apps/nbtest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 29 --lib $S/android.jar --output $W/nbdex $(find $W/nbcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/nbtest/AndroidManifest.xml -I $S/android.jar -o $W/nbtest.apk
  (cd $W/nbdex && $JDK/bin/jar -u -M -f $W/nbtest.apk classes.dex)
  for a in $A_APP_ABIS; do IFS=: read a t k <<< $a; mkdir -p $W/nbapk/lib/$a
    $CL --target=$t-linux-android29 -O2 -Wall -fPIC -shared -nostdlib -nostdlibinc -fuse-ld=lld -isystem $BI/include -isystem $BI/kernel/uapi -isystem $BI/kernel/uapi/asm-$k \
      -isystem $BI/kernel/android/uapi -isystem $X/libnativehelper/include_jni -o $W/nbapk/lib/$a/libnbtest.so $R/tests/apps/nbtest/jni/nbtest.c -L$W/lib/$t -lc
  done
  # its program (libnbexec.so, run by execve): an executable of each ABI; the arm64 one against the native bridge's guest libc
  local GC=$X/$A_OUT/soong/.intermediates/frameworks/libs/native_bridge_support/android_api/libc/libnative_bridge_guest_libc/android_native_bridge_arm64_armv8-a_shared
  $CL --target=$ARCH-linux-android36 --sysroot=$NS -O2 -Wall -Werror -fPIE -pie -nostdlib -fuse-ld=lld -Wl,--no-undefined -o $W/nbapk/lib/$A_ABI/libnbexec.so \
    $R/tests/apps/nbtest/jni/nbexec.c $(ls $NL36/crtbegin_dynamic.o $CI/crtbegin_dynamic/android_$A_VARIANT/crtbegin_dynamic.o 2>/dev/null | head -1) -L$NL36 -lc -ldl \
    $(ls $NL36/crtend_android.o $CI/crtend_android/android_$A_VARIANT/crtend_android.o 2>/dev/null | head -1) || return 1
  [ -z "$A_BRIDGE" ] || $CL --target=aarch64-linux-android36 -O2 -Wall -Werror -fPIE -pie -nostdlib -nostdlibinc -fuse-ld=lld -Wl,--no-undefined -Wl,--allow-shlib-undefined \
    -isystem $BI/include -isystem $BI/kernel/uapi -isystem $BI/kernel/uapi/asm-arm64 -isystem $BI/kernel/android/uapi -o $W/nbapk/lib/arm64-v8a/libnbexec.so \
    $R/tests/apps/nbtest/jni/nbexec.c $CI/crtbegin_dynamic/android_native_bridge_arm64_armv8-a/crtbegin_dynamic.o -L$GC -lc \
    $CI/crtend_android/android_native_bridge_arm64_armv8-a/crtend_android.o || return 1
  (cd $W/nbapk && $JDK/bin/jar -u -M -f $W/nbtest.apk lib)
  # what an app sees of its process (io.github.jimbambuli.ahl.envtest, tests/smoke/env.sh): public SDK only; libenv2.so, the same library, loads from the APK
  mkdir -p $W/envcls $W/envdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/envcls $(find $R/tests/apps/envtest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 29 --lib $S/android.jar --output $W/envdex $(find $W/envcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/envtest/AndroidManifest.xml -I $S/android.jar -o $W/envtest.apk
  (cd $W/envdex && $JDK/bin/jar -u -M -f $W/envtest.apk classes.dex)
  for a in $A_APP_ABIS; do IFS=: read a t k <<< $a; mkdir -p $W/envapk/lib/$a
    [ -f $W/lib/$t/libdl.so ] || $CL --target=$t-linux-android29 -shared -nostdlib -fuse-ld=lld -Wl,-soname,libdl.so -x c /dev/null -o $W/lib/$t/libdl.so
    $CL --target=$t-linux-android29 -O1 -Wall -fPIC -shared -nostdlib -nostdlibinc -fuse-ld=lld -Wl,-z,max-page-size=16384 -Wl,--unresolved-symbols=ignore-all -isystem $BI/include -isystem $BI/kernel/uapi \
      -isystem $BI/kernel/uapi/asm-$k -isystem $BI/kernel/android/uapi -isystem $X/libnativehelper/include_jni -o $W/envapk/lib/$a/libenv.so $R/tests/apps/envtest/jni/env.c -L$W/lib/$t -lc -ldl || return 1
    cp $W/envapk/lib/$a/libenv.so $W/envapk/lib/$a/libenv2.so
  done
  (cd $W/envapk && $JDK/bin/jar -u -0 -M -f $W/envtest.apk lib)
  # where an app's library is when loaded from its APK (tests/smoke/nblibs.sh): extractNativeLibs=false, stored uncompressed; libdir_base + ABI split libdir_arm64, version 2 (libdir2*), libdirx (the device's own ABI only), libdirxe (extractNativeLibs=true)
  mkdir -p $W/ldcls $W/lddex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/ldcls $(find $R/tests/apps/libdirtest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 29 --lib $S/android.jar --output $W/lddex $(find $W/ldcls -name '*.class')
  sed 's/package="io.github.jimbambuli.ahl.libdir"/package="io.github.jimbambuli.ahl.libdirx"/; s/label="Libdir"/label="Libdirx"/' \
    $R/tests/apps/libdirtest/AndroidManifest.xml > $W/libdirx.xml
  sed 's/package="io.github.jimbambuli.ahl.libdirx"/package="io.github.jimbambuli.ahl.libdirxe"/; s/label="Libdirx"/label="Libdirxe"/; s/extractNativeLibs="false"/extractNativeLibs="true"/' $W/libdirx.xml > $W/libdirxe.xml
  for v in 1:libdir_base:AndroidManifest.xml 2:libdir2_base:AndroidManifest.xml 1:libdir_arm64:split.xml 2:libdir2_arm64:split.xml 1:libdirx:x 1:libdirxe:x; do
    IFS=: read v n m <<< $v; [ $m = x ] && m=$W/$n.xml || m=$R/tests/apps/libdirtest/$m
    $AAPT2 link --manifest $m -I $S/android.jar --version-code $v --version-name $v.0 --replace-version -o $W/$n.apk
    case $n in *_base|libdirx*) (cd $W/lddex && $JDK/bin/jar -u -M -f $W/$n.apk classes.dex);; esac
    case $n in *_base) continue;; libdirx*) a=$A_ABI:$ARCH:$A_UAPI;; *) a=arm64-v8a:aarch64:arm64;; esac
    IFS=: read a t k <<< $a; mkdir -p $W/ld-$n/lib/$a
    $CL --target=$t-linux-android29 -O2 -Wall -Werror -fPIC -shared -nostdlib -nostdlibinc -fuse-ld=lld -isystem $BI/include -isystem $BI/kernel/uapi \
      -isystem $BI/kernel/uapi/asm-$k -isystem $X/libnativehelper/include_jni -DLIBDIR_VERSION="\"v$v\"" -o $W/ld-$n/lib/$a/liblibdir.so \
      $R/tests/apps/libdirtest/jni/libdir.c || return 1
    case $n in libdirx*) $CL --target=$t-linux-android29 -O2 -Wall -Werror -fPIC -shared -nostdlib -fuse-ld=lld -o $W/ld-$n/lib/$a/libprobe.so \
      $R/tests/apps/libdirtest/jni/probe.c || return 1;; esac
    (cd $W/ld-$n && $JDK/bin/jar -u -0 -M -f $W/$n.apk lib)
  done
  # a test's shell commands (instrumentation; shell2: another app, same dex; tests/smoke/shell.sh): public SDK only
  mkdir -p $W/shcls $W/shdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/shcls $(find $R/tests/apps/shelltest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 31 --lib $S/android.jar --output $W/shdex $(find $W/shcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/shelltest/AndroidManifest.xml -I $S/android.jar -o $W/shell.apk
  sed -e 's/package="io.github.jimbambuli.ahl.shell"/package="io.github.jimbambuli.ahl.shell2"/' -e 's/android:name="\.\([A-Z]\)/android:name="io.github.jimbambuli.ahl.shell.\1/' \
    $R/tests/apps/shelltest/AndroidManifest.xml > $W/shell2.xml
  $AAPT2 link --manifest $W/shell2.xml -I $S/android.jar -o $W/shell2.apk
  (cd $W/shdex && $JDK/bin/jar -u -M -f $W/shell.apk classes.dex && $JDK/bin/jar -u -M -f $W/shell2.apk classes.dex)
  # broker modules and life cycle (io.github.jimbambuli.ahl.mod, io.github.jimbambuli.ahl.mod2: the same dex; tests/smoke/modules.sh): public SDK only
  mkdir -p $W/vcls $W/vdex; $AAPT2 compile --dir $R/tests/apps/devtest/res -o $W/vres.zip
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/vcls $(find $R/tests/apps/modtest/src -name '*.java') $R/tests/apps/rofd/RoFd.java
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 23 --lib $S/android.jar --output $W/vdex $(find $W/vcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/modtest/AndroidManifest.xml -I $S/android.jar -o $W/mod.apk
  sed -e 's/package="io.github.jimbambuli.ahl.mod"/package="io.github.jimbambuli.ahl.mod2"/' -e 's/Version="\(26\|36\)"/Version="23"/g' -e 's/android:name="\.\([A-Z]\)/android:name="io.github.jimbambuli.ahl.mod.\1/' \
    $R/tests/apps/modtest/AndroidManifest.xml > $W/mod2.xml
  $AAPT2 link --manifest $W/mod2.xml -I $S/android.jar -o $W/mod2.apk
  (cd $W/vdex && $JDK/bin/jar -u -M -f $W/mod.apk classes.dex && $JDK/bin/jar -u -M -f $W/mod2.apk classes.dex)
  # files (io.github.jimbambuli.ahl.files, io.github.jimbambuli.ahl.files2 with READ_MEDIA_IMAGES: the same dex; tests/smoke/files.sh): public SDK only
  mkdir -p $W/flcls $W/fldex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/flcls $(find $R/tests/apps/filetest/src -name '*.java') $R/tests/apps/rofd/RoFd.java
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 29 --lib $S/android.jar --output $W/fldex $(find $W/flcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/filetest/AndroidManifest.xml -I $S/android.jar -o $W/files.apk
  sed -e 's/package="io.github.jimbambuli.ahl.files"/package="io.github.jimbambuli.ahl.files2"/' -e '/<provider android:name/s/ahl.files.give/ahl.files2.give/' -e 's/android:name="\.\([A-Z]\)/android:name="io.github.jimbambuli.ahl.files.\1/' \
    -e 's|<!-- files2 only: READ_MEDIA_IMAGES.*-->|<uses-permission android:name="android.permission.READ_MEDIA_IMAGES" /><uses-permission android:name="android.permission.READ_MEDIA_AUDIO" /><uses-permission android:name="android.permission.READ_MEDIA_VIDEO" /><uses-permission android:name="android.permission.READ_MEDIA_VISUAL_USER_SELECTED" /><uses-permission android:name="android.permission.ACCESS_MEDIA_LOCATION" /><uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE" /><uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES" />|' $R/tests/apps/filetest/AndroidManifest.xml > $W/files2.xml
  $AAPT2 link --manifest $W/files2.xml -I $S/android.jar -o $W/files2.apk
  (cd $W/fldex && $JDK/bin/jar -u -M -f $W/files.apk classes.dex && $JDK/bin/jar -u -M -f $W/files2.apk classes.dex)
  # its NDK part (Pa.java: fopen, a forked child by path)
  mkdir -p $W/flapk/lib/$A_ABI
  $CL --target=$ARCH-linux-android29 -O2 -Wall -fPIC -shared -nostdlib -nostdlibinc -fuse-ld=lld -isystem $BI/include -isystem $BI/kernel/uapi -isystem $BI/kernel/uapi/asm-$A_UAPI \
    -isystem $BI/kernel/android/uapi -isystem $X/libnativehelper/include_jni -o $W/flapk/lib/$A_ABI/libfiletest.so $R/tests/apps/filetest/jni/filetest.c -L$W/lib/$ARCH -lc
  (cd $W/flapk && $JDK/bin/jar -u -M -f $W/files.apk lib && $JDK/bin/jar -u -M -f $W/files2.apk lib)
  # contacts and calendar (io.github.jimbambuli.ahl.pim, io.github.jimbambuli.ahl.pim2 without its permissions granted: the same dex; tests/smoke/pim.sh): public SDK only
  mkdir -p $W/pimcls $W/pimdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/pimcls $(find $R/tests/apps/pimtest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/pimdex $(find $W/pimcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/pimtest/AndroidManifest.xml -I $S/android.jar -o $W/pim.apk
  sed -e 's/package="io.github.jimbambuli.ahl.pim"/package="io.github.jimbambuli.ahl.pim2"/' -e 's/android:name="\.\([A-Z]\)/android:name="io.github.jimbambuli.ahl.pim.\1/' \
    $R/tests/apps/pimtest/AndroidManifest.xml > $W/pim2.xml
  $AAPT2 link --manifest $W/pim2.xml -I $S/android.jar -o $W/pim2.apk
  (cd $W/pimdex && $JDK/bin/jar -u -M -f $W/pim.apk classes.dex && $JDK/bin/jar -u -M -f $W/pim2.apk classes.dex)
  # accessibility service test app (io.github.jimbambuli.ahl.a11y; tests/smoke/a11y.sh): public SDK only
  mkdir -p $W/a11cls $W/a11dex; $AAPT2 compile --dir $R/tests/apps/a11ytest/res -o $W/a11res.zip
  $AAPT2 link --manifest $R/tests/apps/a11ytest/AndroidManifest.xml -I $S/android.jar -o $W/a11y.apk $W/a11res.zip
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/a11cls $(find $R/tests/apps/a11ytest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/a11dex $(find $W/a11cls -name '*.class')
  (cd $W/a11dex && $JDK/bin/jar -u -M -f $W/a11y.apk classes.dex)
  # autofill (io.github.jimbambuli.ahl.af: a login form and its own autofill service; tests/smoke/af.sh): public SDK only
  mkdir -p $W/afcls $W/afdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/afcls $(find $R/tests/apps/aftest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/afdex $(find $W/afcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/aftest/AndroidManifest.xml -I $S/android.jar -o $W/af.apk
  (cd $W/afdex && $JDK/bin/jar -u -M -f $W/af.apk classes.dex)
  # Surfaces and layers between processes (io.github.jimbambuli.ahl.surf, io.github.jimbambuli.ahl.surf2: the same dex; tests/smoke/surf.sh): public SDK only
  mkdir -p $W/sucls $W/sudex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/sucls $(find $R/tests/apps/surftest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 29 --lib $S/android.jar --output $W/sudex $(find $W/sucls -name '*.class')
  sed -e 's/package="io.github.jimbambuli.ahl.surf"/package="io.github.jimbambuli.ahl.surf2"/' $R/tests/apps/surftest/AndroidManifest.xml > $W/surf2.xml
  $AAPT2 link --manifest $R/tests/apps/surftest/AndroidManifest.xml -I $S/android.jar -o $W/surf.apk
  $AAPT2 link --manifest $W/surf2.xml -I $S/android.jar -o $W/surf2.apk
  (cd $W/sudex && $JDK/bin/jar -u -M -f $W/surf.apk classes.dex && $JDK/bin/jar -u -M -f $W/surf2.apk classes.dex)
  # windows on the desktop (io.github.jimbambuli.ahl.win; tests/smoke/win.sh): public SDK only
  mkdir -p $W/wicls $W/widex; $AAPT2 compile --dir $R/tests/apps/wintest/res -o $W/wires.zip
  $AAPT2 link --manifest $R/tests/apps/wintest/AndroidManifest.xml -I $S/android.jar --java $W/wigen -o $W/win.apk $W/wires.zip
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/wicls $(find $R/tests/apps/wintest/src $W/wigen -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 29 --lib $S/android.jar --output $W/widex $(find $W/wicls -name '*.class')
  (cd $W/widex && $JDK/bin/jar -u -M -f $W/win.apk classes.dex)
  # starts and what the starter may (st: the starter's stand-in, tests/smoke/startertest.sh): st2 newer, st_arm armeabi-v7a only, st_key/st2_key another signer, st_old target SDK 22
  mkdir -p $W/stcls $W/stdex $W/stapk/lib/armeabi-v7a
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/stcls $(find $R/tests/apps/starttest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/stdex $(find $W/stcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/starttest/AndroidManifest.xml -I $S/android.jar -o $W/st.apk
  $AAPT2 link --manifest $R/tests/apps/starttest/AndroidManifest.xml -I $S/android.jar --version-code 2 --version-name 2.0 --replace-version -o $W/st2.apk
  # st3: an update that asks for one more permission (the microphone; the starter app's details show it at once)
  sed 's|<uses-permission android:name="android.permission.CAMERA" />|&<uses-permission android:name="android.permission.RECORD_AUDIO" />|' $R/tests/apps/starttest/AndroidManifest.xml > $W/st3.xml
  $AAPT2 link --manifest $W/st3.xml -I $S/android.jar --version-code 3 --version-name 3.0 --replace-version -o $W/st3.apk
  # (the starter app's texts of the window bars, English and German: WindowBar reads them from the starter app)
  $AAPT2 compile -o $W/ststres.zip --dir $R/tests/apps/starttest/starter-res
  $AAPT2 link --manifest $R/tests/apps/starttest/starter.xml -I $S/android.jar -o $W/ststarter.apk $W/ststres.zip
  # an overlay of hello (tests/smoke/zygend.sh: at its install OverlayManagerService has idmap2d make its idmap)
  $AAPT2 compile -o $W/hores.zip --dir $R/tests/apps/hello/overlay-res
  $AAPT2 link --manifest $R/tests/apps/hello/overlay.xml -I $S/android.jar -o $W/hellooverlay.apk $W/hores.zip
  sed 's/package="io.github.jimbambuli.ahl.st"/package="io.github.jimbambuli.ahl.starm"/' $R/tests/apps/starttest/AndroidManifest.xml > $W/starm.xml
  $AAPT2 link --manifest $W/starm.xml -I $S/android.jar -o $W/st_arm.apk; echo x > $W/stapk/lib/armeabi-v7a/libx.so
  sed -e 's/package="io.github.jimbambuli.ahl.st"/package="io.github.jimbambuli.ahl.stold"/; s/minSdkVersion="26" android:targetSdkVersion="36"/minSdkVersion="21" android:targetSdkVersion="22"/; s/label="Start test"/label="Old test"/' $R/tests/apps/starttest/AndroidManifest.xml > $W/stold.xml
  $AAPT2 link --manifest $W/stold.xml -I $S/android.jar -o $W/st_old.apk
  # st_files, st_files28: apps asking for storage permissions as Android 13+ does, built for Android 16 and 9: PermissionController shows the group Files only for the old one
  for t in 36 28; do n=; [ $t = 28 ] && n=28
    sed -e "s/package=\"io.github.jimbambuli.ahl.st\"/package=\"io.github.jimbambuli.ahl.stfiles$n\"/; s/android:targetSdkVersion=\"36\"/android:targetSdkVersion=\"$t\"/; s/label=\"Start test\"/label=\"Files test $t\"/" \
      -e 's|<uses-permission android:name="android.permission.CAMERA" />|&<uses-permission android:name="android.permission.WRITE_EXTERNAL_STORAGE" /><uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE" android:maxSdkVersion="32" /><uses-permission android:name="android.permission.READ_MEDIA_AUDIO" />|' \
      $R/tests/apps/starttest/AndroidManifest.xml > $W/stfiles$n.xml
    $AAPT2 link --manifest $W/stfiles$n.xml -I $S/android.jar -o $W/st_files$n.apk; done
  # st_groups: an app asking for a permission of each runtime group (tests/smoke/perm.sh)
  sed -e 's/package="io.github.jimbambuli.ahl.st"/package="io.github.jimbambuli.ahl.stgroups"/; s/label="Start test"/label="Groups test"/' \
    -e 's|<uses-permission android:name="android.permission.CAMERA" />|&'"$(for p in RECORD_AUDIO ACCESS_FINE_LOCATION READ_CONTACTS READ_CALENDAR READ_PHONE_STATE READ_CALL_LOG SEND_SMS BODY_SENSORS ACTIVITY_RECOGNITION READ_MEDIA_IMAGES READ_MEDIA_AUDIO BLUETOOTH_CONNECT NEARBY_WIFI_DEVICES POST_NOTIFICATIONS UWB_RANGING; do printf '<uses-permission android:name="android.permission.%s" />' $p; done)"'|' \
    $R/tests/apps/starttest/AndroidManifest.xml > $W/stgroups.xml
  $AAPT2 link --manifest $W/stgroups.xml -I $S/android.jar -o $W/st_groups.apk
  # st_dbg: the same app with android:debuggable (tests/smoke/jdwptest.sh: the debug way)
  sed -e 's/package="io.github.jimbambuli.ahl.st"/package="io.github.jimbambuli.ahl.stdbg"/; s/label="Start test"/label="Debug test" android:debuggable="true"/' $R/tests/apps/starttest/AndroidManifest.xml > $W/stdbg.xml
  $AAPT2 link --manifest $W/stdbg.xml -I $S/android.jar -o $W/st_dbg.apk
  for a in st st2 st3 ststarter st_arm st_old st_files st_files28 st_groups st_dbg; do (cd $W/stdex && $JDK/bin/jar -u -M -f $W/$a.apk classes.dex); done; (cd $W/stapk && $JDK/bin/jar -u -M -f $W/st_arm.apk lib)
  cp $W/st.apk $W/st_key.apk; cp $W/st2.apk $W/st2_key.apk
  # WorkManager test app (io.github.jimbambuli.ahl.work): androidx.work and its libraries from the tree's prebuilts, signed there
  bash $R/tests/apps/work/mkwork.sh $X $JDK $S $W/work.apk
  # Bluetooth test app (tests/smoke/bt.sh): bt (neverForLocation), bt2 (without), bt3 (targetSdk 30), bt4 (Bluetooth uid, platform key: the only uid the stack's helper serves), same dex
  mkdir -p $W/bcls $W/bdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/bcls $(find $R/tests/apps/bttest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/bdex $(find $W/bcls -name '*.class')
  for n in "" 2 3 4; do
    sed -e "s/package=\"io.github.jimbambuli.ahl.bt\"/package=\"io.github.jimbambuli.ahl.bt$n\"/" -e 's/android:name="\.\([A-Z]\)/android:name="io.github.jimbambuli.ahl.bt.\1/' -e "s/label=\"Bttest\"/label=\"Bttest$n\"/" $R/tests/apps/bttest/AndroidManifest.xml > $W/bt$n.xml
    [ "$n" = 2 ] && sed -i 's/ android:usesPermissionFlags="neverForLocation"//' $W/bt$n.xml
    [ "$n" = 3 ] && sed -i -e 's/Version="36"/Version="30"/' -e 's/ android:maxSdkVersion="30"//' -e '/BLUETOOTH_\(SCAN\|CONNECT\|ADVERTISE\)/d' $W/bt$n.xml
    [ "$n" = 4 ] && sed -i -e 's/package="io.github.jimbambuli.ahl.bt4"/& android:sharedUserId="android.uid.bluetooth"/' \
      -e 's|<uses-permission android:name="android.permission.INTERNET" />|&\n    <uses-permission android:name="android.permission.WRITE_DEVICE_CONFIG" />|' $W/bt$n.xml   # (the stack's DeviceConfig, bt.sh)
    $AAPT2 link --manifest $W/bt$n.xml -I $S/android.jar -o $W/bt$n.apk; (cd $W/bdex && $JDK/bin/jar -u -M -f $W/bt$n.apk classes.dex)
  done
  # a messenger's calls (tests/smoke/calls.sh): call with a self-managed ConnectionService, call2 with CallControl, same dex
  mkdir -p $W/cacls $W/cadex; $AAPT2 compile --dir $R/tests/apps/calltest/res -o $W/cares.zip
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/cacls $(find $R/tests/apps/calltest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 34 --lib $S/android.jar --output $W/cadex $(find $W/cacls -name '*.class')
  for n in "" 2; do
    sed -e "s/package=\"io.github.jimbambuli.ahl.call\"/package=\"io.github.jimbambuli.ahl.call$n\"/" -e "s/label=\"Calltest\"/label=\"Calltest$n\"/" -e 's/android:name="\.\([A-Z]\)/android:name="io.github.jimbambuli.ahl.call.\1/' $R/tests/apps/calltest/AndroidManifest.xml > $W/call$n.xml
    $AAPT2 link --manifest $W/call$n.xml -I $S/android.jar -o $W/call$n.apk $W/cares.zip; (cd $W/cadex && $JDK/bin/jar -u -M -f $W/call$n.apk classes.dex)
    $JDK/bin/java -jar $APKSIGNER sign --key $TESTKEY.pk8 --cert $TESTKEY.x509.pem $W/call$n.apk; mv $W/call$n.apk $OUT/
  done
  # devices test app (tests/smoke/dev.sh): dev, dev2 (no permissions), dev03 (second SMS app, name hashes before dev's), same dex
  mkdir -p $W/vcls $W/vdex; $AAPT2 compile --dir $R/tests/apps/devtest/res -o $W/vres.zip
  # framework-classes.jar behind it: FingerprintManager, which Android 17 has only for apps built before it
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar:$S/framework-classes.jar -d $W/vcls $(find $R/tests/apps/devtest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/vdex $(find $W/vcls -name '*.class')
  for n in "" 2 3; do
    sed -e "s/package=\"io.github.jimbambuli.ahl.dev\"/package=\"io.github.jimbambuli.ahl.dev$n\"/" -e 's/android:name="\.\([A-Z]\)/android:name="io.github.jimbambuli.ahl.dev.\1/' $R/tests/apps/devtest/AndroidManifest.xml > $W/dev$n.xml
    [ "$n" = 2 ] && sed -i -e '/<uses-permission/d' -e '/<!-- dev only/,/<!-- .dev only/d' -e 's/ahldev"/ahldev2"/' $W/dev$n.xml
    [ "$n" = 3 ] && sed -i -e 's/package="io.github.jimbambuli.ahl.dev3"/package="io.github.jimbambuli.ahl.dev03"/' -e 's/android:label="Devtest"/android:label="Devthree"/' -e 's/ahldev"/ahldev3"/' $W/dev$n.xml
    $AAPT2 link --manifest $W/dev$n.xml -I $S/android.jar -o $W/dev$n.apk $W/vres.zip; (cd $W/vdex && $JDK/bin/jar -u -M -f $W/dev$n.apk classes.dex)
  done
  for a in hello prov systest evtest screentest mediatest camtest camtest2 casttest textest gesturetest gesturegame gamepad senstest loctest localetest usbtest permtest gmstest fakegms fakeaurora hwtest musictest clocktest backuptest crash sharetest printtest isotest isoapp isoapp2 isoshare isoshare2 isopcc pidtest apprun contract idtest nbtest envtest libdir_base libdir_arm64 libdir2_base libdir2_arm64 libdirx libdirxe ndktest nattest surf surf2 win mod mod2 shell shell2 files files2 pim pim2 af a11y bt bt2 bt3 dev dev2 dev3 st st2 st3 ststarter st_arm st_old st_files st_files28 st_groups st_dbg hellooverlay systest28 wifioff audtest perftest fix; do   # signed (AOSP test key): the PackageManager verifies certificates as at install
    $JDK/bin/java -jar $APKSIGNER sign --key $TESTKEY.pk8 --cert $TESTKEY.x509.pem $W/$a.apk; done
  for a in st_key st2_key bt4 isophone isobluetooth isosystem; do $JDK/bin/java -jar $APKSIGNER sign --key $PLATKEY.pk8 --cert $PLATKEY.x509.pem $W/$a.apk; done
  $JDK/bin/java -jar $APKSIGNER sign --key ${PLATKEY%/*}/nfc.pk8 --cert ${PLATKEY%/*}/nfc.x509.pem $W/isonfc.apk
  # files of the desktop opened with an app (tests/smoke/opentest.sh): open, open2 (epub instead of PDF)
  mkdir -p $W/ocls $W/odex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/ocls $(find $R/tests/apps/opentest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/odex $(find $W/ocls -name '*.class')
  sed -e 's/android:versionCode="1" android:versionName="1.0"/android:versionCode="2" android:versionName="2.0"/' -e 's|"application/pdf"|"application/epub+zip"|' \
    $R/tests/apps/opentest/AndroidManifest.xml > $W/open2.xml
  $AAPT2 link --manifest $R/tests/apps/opentest/AndroidManifest.xml -I $S/android.jar -o $W/open.apk
  $AAPT2 link --manifest $W/open2.xml -I $S/android.jar -o $W/open2.apk
  for a in open open2; do (cd $W/odex && $JDK/bin/jar -u -M -f $W/$a.apk classes.dex); $JDK/bin/java -jar $APKSIGNER sign --key $TESTKEY.pk8 --cert $TESTKEY.x509.pem $W/$a.apk; done
  mv $W/open.apk $W/open2.apk $OUT/
  # WebView test app (web.apk)
  mkdir -p $W/wcls $W/wdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/wcls $(find $R/tests/apps/web/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/wdex $(find $W/wcls -name '*.class')
  $AAPT2 link --manifest $R/tests/apps/web/AndroidManifest.xml -I $S/android.jar -A $R/tests/apps/web/assets -o $W/web.apk
  (cd $W/wdex && $JDK/bin/jar -u -M -f $W/web.apk classes.dex)
  $JDK/bin/java -jar $APKSIGNER sign --key $TESTKEY.pk8 --cert $TESTKEY.x509.pem $W/web.apk
  # split test app (io.github.jimbambuli.ahl.split): base + language split (aapt2 --split), the base requires it; public SDK only
  mkdir -p $W/xcls $W/xdex
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/xcls $(find $R/tests/apps/splittest/src -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/xdex $(find $W/xcls -name '*.class')
  $AAPT2 compile --dir $R/tests/apps/splittest/res -o $W/xres.zip
  $AAPT2 link --manifest $R/tests/apps/splittest/AndroidManifest.xml -I $S/android.jar -o $W/split.apk --split $W/split_de.apk:de $W/xres.zip
  (cd $W/xdex && $JDK/bin/jar -u -M -f $W/split.apk classes.dex)
  mkdir -p $W/xfcls $W/xfdex   # the split has code, too (dexopt)
  $JDK/bin/javac --release 11 -nowarn -cp $S/android.jar -d $W/xfcls $(find $R/tests/apps/splittest/feature -name '*.java')
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --min-api 26 --lib $S/android.jar --output $W/xfdex $(find $W/xfcls -name '*.class')
  (cd $W/xfdex && $JDK/bin/jar -u -M -f $W/split_de.apk classes.dex)
  # a feature split of it, whose manifest has code: ART Service compiles it (a language split's has none by AOSP's reading)
  printf '<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="io.github.jimbambuli.ahl.split" split="extra" android:isFeatureSplit="true" android:versionCode="1"><uses-sdk android:minSdkVersion="26" android:targetSdkVersion="36" /><application android:hasCode="true" /></manifest>' > $W/xf.xml
  $AAPT2 link --manifest $W/xf.xml -I $S/android.jar --package-id 0x80 -o $W/split_extra.apk; (cd $W/xfdex && $JDK/bin/jar -u -M -f $W/split_extra.apk classes.dex)
  # its base again: one that requires a library nobody has, one for Android 8 that names none
  sed 's/android.test.runner/io.github.jimbambuli.ahl.none/; /io.github.jimbambuli.ahl.none.*false/d' $R/tests/apps/splittest/AndroidManifest.xml > $W/xm.xml
  sed 's/targetSdkVersion="36"/targetSdkVersion="27"/; /uses-library/d' $R/tests/apps/splittest/AndroidManifest.xml > $W/xo.xml
  for a in m o; do $AAPT2 link --manifest $W/x$a.xml -I $S/android.jar -o $W/x$a.apk --split $W/x${a}_de.apk:de $W/xres.zip; (cd $W/xdex && $JDK/bin/jar -u -M -f $W/x$a.apk classes.dex); mv $W/x$a.apk $W/split_$a.apk; done
  for a in split split_de split_extra split_m split_o; do $JDK/bin/java -jar $APKSIGNER sign --key $TESTKEY.pk8 --cert $TESTKEY.x509.pem $W/$a.apk; done
  mv $W/split.apk $W/split_{de,extra,m,o}.apk $OUT/
  mv $W/envtest.apk $W/surf.apk $W/surf2.apk $W/win.apk $W/hello.apk $W/prov.apk $W/systest.apk $W/evtest.apk $W/screentest.apk $W/mediatest.apk $W/work.apk $W/camtest.apk $W/camtest2.apk $W/casttest.apk $W/textest.apk $W/gesturetest.apk $W/gesturegame.apk $W/gamepad.apk $W/senstest.apk $W/loctest.apk $W/localetest.apk $W/usbtest.apk $W/permtest.apk $W/gmstest.apk $W/fakegms.apk $W/fakeaurora.apk $W/web.apk $W/hwtest.apk $W/musictest.apk $W/clocktest.apk $W/backuptest.apk $W/crash.apk $W/sharetest.apk $W/printtest.apk $W/isotest.apk $W/isoapp.apk $W/isoapp2.apk $W/isoshare.apk $W/isoshare2.apk $W/isopcc.apk $W/isophone.apk $W/isobluetooth.apk $W/isonfc.apk $W/isosystem.apk $W/appzygote-abi0.so $W/appzygote-abi1.so $W/appzygote-abi5.so $W/pidtest.apk $W/apprun.apk $W/contract.apk $W/idtest.apk $W/nbtest.apk $W/libdir_base.apk $W/libdir_arm64.apk $W/libdir2_base.apk $W/libdir2_arm64.apk $W/libdirx.apk $W/libdirxe.apk $W/ndktest.apk $W/nattest.apk $W/st.apk $W/st2.apk $W/st3.apk $W/ststarter.apk $W/st_arm.apk $W/st_old.apk $W/st_files.apk $W/st_files28.apk $W/st_groups.apk $W/st_dbg.apk $W/st_key.apk $W/st2_key.apk $W/mod.apk $W/mod2.apk $W/shell.apk $W/shell2.apk $W/files.apk $W/files2.apk $W/pim.apk $W/pim2.apk $W/af.apk $W/a11y.apk $W/bt.apk $W/bt2.apk $W/bt3.apk $W/bt4.apk $W/dev.apk $W/dev2.apk $W/dev3.apk $W/hellooverlay.apk $W/systest28.apk $W/wifioff.apk $W/audtest.apk $W/perftest.apk $W/fix.apk $OUT/
  # hello with a v4 signature (hello4.apk.idsig, tests/smoke/contract.sh)
  $JDK/bin/java -jar $APKSIGNER sign --key $TESTKEY.pk8 --cert $TESTKEY.x509.pem --v4-signing-enabled true --out $OUT/hello4.apk $OUT/hello.apk
  cp $R/broker/box.sh $R/broker/device-world.sh $R/broker/render-server.sh $R/tests/smoke/device.sh $R/broker/layout.sh $R/broker/host.sh $R/broker/update.sh $R/broker/check.sh $R/broker/backup.sh $R/tests/smoke/dexopt.sh $R/broker/ahl $R/data/system-services.txt $OUT/
  # the smoke parts' scripts and helpers (files= of tests/smoke/parts/*.part); device and dexopt run before the parts
  cp $(sed -n 's/^files="\(.*\)"/\1/p' $R/tests/smoke/parts/*.part | tr ' ' '\n' | grep . | LC_ALL=C sort -u | sed "s#^#$R/tests/smoke/#") $OUT/
  grep -v '^#' $R/data/dbus-names.txt > $OUT/dbus-names   # for the world's D-Bus filter (host.sh)
  cp -r $R/broker/etc $OUT/   # the starter app's privapp-permissions file (device-world.sh)
  mkdir -p $OUT/icons/hicolor/symbolic/apps; cp $R/data/desktop/io.github.Jimbambuli.AHL-symbolic.svg $OUT/icons/hicolor/symbolic/apps/   # for the desktop's tray (ahl.DesktopTray)
  cp -r $R/tests/tablet $OUT/   # the stylus test compositor's source (win.sh part stylus builds it)
  rmtree $W > /dev/null
}
