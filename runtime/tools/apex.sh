# apex.sh (sourced by components/device.sh and components/sign.sh; X, HX, JDK set): what of an APEX package AHL delivers.
# A device mounts the package's image, so the content is there once. AHL cannot mount (no root, no loop devices): the content is unpacked
# to /apex, and the image beside it would only be the same again. The package keeps all PackageManager reads: manifests, public key, notice.
# apex_delivered IN OUT CERT KEY TMP: IN, its image verified against its public key, to OUT without the image, signed as Soong signs a container
apex_delivered() {
  local in=$1 out=$2 cert=$3 key=$4 t=$5/apex_payload s
  rm -rf $t; mkdir -p $t
  unzip -q $in apex_payload.img apex_pubkey -d $t || return 1
  s=$($HX/bin/avbtool info_image --image $t/apex_payload.img | sed -n 's/^ *Public key (sha1): *//p') || return 1
  [ -n "$s" ] && [ "$s" = "$(sha1sum < $t/apex_pubkey | cut -d' ' -f1)" ] && $HX/bin/avbtool verify_image --image $t/apex_payload.img > /dev/null \
    || { echo "apex: the image of ${in##*/} is not signed with its apex_pubkey"; return 1; }
  $HX/bin/zip2zip -i $in -o $t/unsigned -x apex_payload.img && rm -f $out \
    && (cd $X && $JDK/bin/java -Djava.library.path=$HX/lib64 -jar $HX/framework/signapk.jar -a 4096 --align-file-size $cert $key $t/unsigned $out) || return 1
  rm -rf $t
}
# apex_trim NAME: the unpacked APEX $OUT/apex/NAME without what no one uses here (data/device-modules.txt: "without NAME PATTERN,PATTERN reason")
apex_trim() {
  local n=$1 k a pats reason p f all
  while read -r k a pats reason; do
    [ "$k" = without ] && [ "$a" = "$n" ] || continue
    [ -n "$reason" ] || { echo "apex: $n: no reason for leaving out $pats"; return 1; }
    IFS=, read -ra all <<< "$pats"   # (no word of the shell's, which would take a pattern as names of the current directory)
    for p in "${all[@]}"; do
      f=$(compgen -G "$OUT/apex/$n/$p") || { echo "apex: $n has no $p to leave out"; return 1; }
      while read -r p; do rm -rf --one-file-system -- "$p"; done <<< "$f"
    done
  done < $R/data/device-modules.txt
}
