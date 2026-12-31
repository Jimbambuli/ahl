# The broker (broker.dex: AOSP's unchanged system services in the device world), and the smoke tests' scripts and apps (tests/smoke, tests/apps/build.sh).
DEPS="aosp"
AAPT2=$X/prebuilts/sdk/tools/linux/bin/aapt2 APKSIGNER=$X/prebuilts/sdk/tools/linux/lib/apksigner.jar
# the tree's clang, as Soong takes it
CLV=$(sed -n 's/^[[:space:]]*ClangDefaultVersion *= *"\(clang-r[0-9a-z]*\)".*/\1/p' $X/build/soong/cc/config/global.go 2> /dev/null || true)
keytext() { echo "clang $CLV"; hashfiles quirks -name "*.java"; hashfiles broker tests tools/ndk-symbols.py tools/service-list.py tools/standin-list.py data/system-services.txt data/dbus-names.txt data/desktop; head -2 $JDK/release; }

build() {
  local S=$D_aosp/sdk W=$OUT/.w; mkdir -p $W $OUT/test
  . $R/tests/apps/build.sh
  check_lists
  broker_dex
  cts_dex
  test_apps
  test_scripts
  broker_data
  rmtree $W > /dev/null
}

# every service of AOSP's SystemServer is started and every method of a stand-in is answered, or data/system-services.txt has the reason why not
check_lists() {
  local list=$R/data/system-services.txt
  python3 -I $R/tools/service-list.py $X/frameworks/base/services/java/com/android/server/SystemServer.java $R/broker/src/ahl/SystemServices.java $list
  python3 -I $R/tools/standin-list.py $JDK/bin/javap $S/framework-classes.jar:$S/services-classes.jar:$S/framework-connectivity.jar:$S/framework-connectivity-t.jar $R/broker/src/ahl/StandIns.java $list
}

broker_dex() {
  local stubs monet=com/google/ux/material/libmonet
  # against the class files of the component aosp (framework-wifi with its hidden API: ahl.HostWifi); NotificationPlayer: ahl.DesktopSounds
  classes $W/broker $S/framework-classes.jar:$S/services-classes.jar:$S/framework-connectivity.jar:$S/framework-connectivity-t.jar:$S/framework-wifi.jar:$S/android.jar \
    $R/broker/stubs $R/broker/src $R/quirks $X/frameworks/base/packages/SystemUI/src/com/android/systemui/media/NotificationPlayer.java
  # the stubs (broker/stubs/README) only shadow framework classes for javac: not in the dex
  stubs=$(cd $R/broker/stubs && find . -name '*.java' | sed 's#^\./##; s#\.java$##' | paste -sd'|')
  # AOSP's color space (ahl.DesktopTheme's gray): the shipped services.jar is shrunk and need not have it
  mkdir -p $W/monet $OUT/licenses; cp $X/external/libmonet/LICENSE $OUT/licenses/libmonet
  unzip -qo $S/services-classes.jar "$monet/hct/*" "$monet/utils/*" -d $W/monet
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --release --min-api 26 --lib $S/android.jar --output $W \
    $(find $W/broker -name '*.class' | grep -vE "^$W/broker/($stubs)(\\$.*)?\.class$") $(find $W/monet -name '*.class')
  mv $W/classes.dex $OUT/broker.dex
}

# a CTS test world's part of the broker (tests/cts/broker), a dex of its own, which the package leaves out
cts_dex() {
  mkdir -p $W/cts-dex
  classes $W/cts $W/broker:$S/framework-classes.jar:$S/services-classes.jar:$S/android.jar $R/tests/cts/broker
  $JDK/bin/java -cp $S/r8.jar com.android.tools.r8.D8 --release --min-api 26 --lib $S/android.jar --output $W/cts-dex $(find $W/cts -name '*.class')
  mv $W/cts-dex/classes.dex $OUT/test/adbd.dex
}

# what the smoke parts name with files= in tests/smoke/parts/*.part; device and dexopt run before the parts
test_scripts() {
  cp $R/tests/smoke/device.sh $R/tests/smoke/layout.sh $R/tests/smoke/dexopt.sh $OUT/
  cp $(sed -n 's/^files="\(.*\)"/\1/p' $R/tests/smoke/parts/*.part | tr ' ' '\n' | grep . | LC_ALL=C sort -u | sed "s#^#$R/tests/smoke/#") $OUT/
}

broker_data() {
  cp $R/data/system-services.txt $OUT/
  grep -v '^#' $R/data/dbus-names.txt > $OUT/dbus-names   # for the world's D-Bus filter (rust/host/src/buses.rs)
  cp -r $R/broker/etc $OUT/   # the starter app's privapp-permissions file (ahl world)
  mkdir -p $OUT/icons/hicolor/symbolic/apps; cp $R/data/desktop/io.github.Jimbambuli.AHL-symbolic.svg $OUT/icons/hicolor/symbolic/apps/   # for the desktop's tray (ahl.DesktopTray)
}
