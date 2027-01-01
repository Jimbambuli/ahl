# The release's signatures (docs/signing.md): the device world signed again with the keys of $AHL_KEYS/world. A component only of such a build; the AOSP
# tree and the components it takes stay as they are.
# AOSP's sign_target_files_apks does it, on a target-files archive of the parts that carry a signature or name the keys; the unpacked APEXes are made
# again from the signed packages.
DEPS="device"
LUNCH=$(source $R/components/aosp.sh; echo $LUNCH)
SEC=build/make/target/product/security
keytext() {
  echo "lunch $LUNCH"
  (cd $AHL_KEYS/world && sha256sum *.x509.pem apex.avbpubkey)   # public parts only
  hashfiles tools/apex.sh data/device-modules.txt
}
build() {
  local K HX=$X/$A_OUT/host/linux-x86 PK=$X/$A_OUT/target/product/$A_PRODUCT/obj/PACKAGING T=$OUT/.tf f n c maps=
  K=$(readlink -f $AHL_KEYS/world)
  signing_tools
  target_files
  sign_packages
  apexes_again
  cp -r --reflink=auto $T/SYSTEM/. $OUT/system/; cp -r --reflink=auto $T/VENDOR/. $OUT/vendor/
  rmtree $T; rm $OUT/.in.zip $OUT/.out.zip
}

signing_tools() {
  # AOSP's signing tools and its lists of which package has which key, from the tree as the aosp component leaves it
  ( source $R/components/aosp.sh; sync_manifest && apply_series ) || return 1
  ( source $R/components/aosp.sh; sync_vendor ) || return 1
  ( source $R/components/aosp.sh; cd $X && aosp_env && source build/envsetup.sh >/dev/null && lunch $LUNCH >/dev/null \
    && nice -n 19 ionice -c3 m -j$(aosp_jobs) apkcerts-list apexkeys.txt \
      sign_target_files_apks sign_virt_apex signapk zip2zip avbtool apexer deapexer debugfs_static fsck.erofs aapt2 ) > $LOG.m 2>&1 \
    || { tail -30 $LOG.m | grep -E 'FAILED|error' | head; return 1; }
}

# T: the archive the tool takes, with the packages and what names their keys
target_files() {
  cp -a --reflink=auto $D_device/. $OUT/; mkdir -p $T/META; . $R/tools/apex.sh
  rmtree $OUT/test/packages   # the full packages, test keys
  (cd $D_device && find system vendor -type f \( -name '*.apk' -o -name build.prop -o -name '*mac_permissions.xml' -o -name otacerts.zip \) \
    -exec cp --parents --reflink=auto -t $T {} +) || return 1
  cp -r --reflink=auto $D_device/test/packages/. $T/ || return 1
  mv $T/system $T/SYSTEM; mv $T/vendor $T/VENDOR
  # no images to make: only what the tool asks of a target-files archive
  printf '%s\n' recovery_api_version=3 fstab_version=2 no_boot=true no_recovery=true avb_avbtool=avbtool \
    default_system_dev_certificate=$SEC/testkey > $T/META/misc_info.txt
  : > $T/META/otakeys.txt; cp $PK/apkcerts_intermediates/$A_PRODUCT-apkcerts.txt $T/META/apkcerts.txt
  # every APEX: one payload key, one container key; a module's own tool for its contents as AOSP's list names it
  for f in $(cd $T && find SYSTEM VENDOR -name '*.apex'); do
    n=$(basename ${f%.*}).apex
    echo "name=\"$n\" public_key=\"$K/apex.avbpubkey\" private_key=\"$K/apex.pem\" container_certificate=\"$K/apex.x509.pem\" container_private_key=\"$K/apex.pk8\" partition=\"system\"$(grep -F "name=\"$n\"" $PK/apexkeys_intermediates/apexkeys.txt | grep -o ' *sign_tool="[^"]*"' || true)"
  done > $T/META/apexkeys.txt
}

sign_packages() {
  # -d maps testkey, platform, shared, media, networkstack and sdk_sandbox; the rest here, a module's certificate of its own to "module"
  for c in $(grep -oP 'certificate="\K[^"]+(?=\.x509\.pem")' $T/META/apkcerts.txt | sort -u); do
    case $c in $SEC/bluetooth|$SEC/nfc) maps="$maps -k $c=$K/${c##*/}";; $SEC/*) ;; *) maps="$maps -k $c=$K/module";; esac
  done
  (cd $T && zip -q -0 -r $OUT/.in.zip .) || return 1
  rmtree $T; mkdir -p $T
  (cd $X && TMPDIR=$T PATH=$HX/bin:$JDK/bin:$PATH \
    sign_target_files_apks -p $HX -o -d $K $maps -t -test-keys,+release-keys $OUT/.in.zip $OUT/.out.zip) > $LOG.sign 2>&1 \
    || { tail -20 $LOG.sign; return 1; }
  rmtree $T; mkdir -p $T
  unzip -q $OUT/.out.zip 'SYSTEM/*' 'VENDOR/*' -d $T || return 1
}

apexes_again() {
  # the unpacked APEXes and the packages without image, as components/device.sh makes them (their names, versions and labels are the same)
  for f in $(cd $T && find SYSTEM VENDOR -name '*.apex'); do f=$T/$f
    n=$($HX/bin/deapexer info $f | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["name"])')
    [ -d $OUT/apex/$n ] || { echo "sign: $n is not unpacked in the device world"; return 1; }
    rmtree $OUT/apex/$n
    $HX/bin/deapexer --debugfs_path $HX/bin/debugfs_static --fsckerofs_path $HX/bin/fsck.erofs extract $f $OUT/apex/$n > /dev/null || return 1
    if [ -d $OUT/apex/$n/lib ]; then rmtree $OUT/apex/$n/lib; fi
    apex_trim $n || return 1
    apex_delivered $f $OUT/.stub $K/apex.x509.pem $K/apex.pk8 $OUT/.tmp && mv $OUT/.stub $f || return 1
  done
  rmtree $OUT/.tmp
}

