# android.sh: the Android half of AHL, which no distribution's library touches: the world with its WebView, the broker, the data and AHL Settings.
# The AppImage (appimage/build.sh) and the archive for distributions (make-ahl android) take it from here; the other half: linux.sh
# android_part TREE DIR [APK]: that of the build tree TREE into DIR; APK: AHL Settings instead of the tree's
android_part() {
  local e
  # the tree with only its own links resolved: the device world inside keeps its absolute links into /system and /apex
  for e in broker data device starter; do [ ! -d $1/$e ] || { mkdir -p $2/$e; cp -a --reflink=auto $(readlink -f $1/$e)/. $2/$e/; }; done
  [ -z "$3" ] || { mkdir -p $2/starter; cp $3 $2/starter/ahl-settings.apk; }
  chmod -R u+w $2/broker
  # not part of the product: the test apps and scripts, the world's test part, the build's own records
  rm -r $2/device/test $2/broker/test $2/broker/*.apk $2/broker/*.idsig $2/broker/appzygote-abi*.so
  for e in $R/tests/smoke/*.*; do rm -f $2/broker/${e##*/}; done
  find $2 -maxdepth 2 '(' -name .keytext -o -name .linkerconfig.log ')' -delete
}
