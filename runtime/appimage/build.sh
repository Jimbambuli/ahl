#!/bin/bash
# build.sh TREE WORK SRC: AHL as an AppImage from a build tree (parts may be links into build's store): WORK/ahl-ARCH.AppImage and its .zsync
#   SRC: the sources and the AppImage runtime (sources.sh, fetched by make-ahl). What links the desktop's libraries, and what a desktop may lack or has with
#   another soname, is built in or taken from org.freedesktop.Sdk (AI_SDK), whose programs run from glibc 2.39 on (checked below); the rest is the system's:
#   glibc, the Vulkan driver, libva, PipeWire's and PulseAudio's libraries.
# env:
#   AI_ARCH: the tree's architecture (default: this machine's); another one's SDK runs with qemu-user (binfmt_misc)
#   AI_STARTER: AHL Settings' APK (default: the tree's starter/, if any)
#   AI_TRACES=stop|warn, AI_TRACE_PATHS: paths and names of this machine looked for (tools/buildpaths.py)
#   AI_SIGN_HOME, AI_SIGN_KEY: a GnuPG home and its key the AppImage is signed with, in itself (sign.sh); only a signed one with an address gets updates (rust/update)
#   AI_UPDATE: the update address in the AppImage (empty: none); AI_FILE_URL: where the file itself will be, for its .zsync (default: beside it)
#   AI_LEVEL: zstd's level (default 19); AI_GLIBC: the oldest glibc (default 2.39)
set -e
T=$(readlink -f $1) WK=$(mkdir -p $2 && readlink -f $2) SRC=$(readlink -f $3) H=$(cd $(dirname $0) && pwd -P); ARCH=${AI_ARCH:-$(uname -m)}; R=$H/..
. $R/components/arch.sh || exit 2
. $H/sources.sh; . $R/components/android.sh
ID=io.github.Jimbambuli.AHL
A=$WK/AppDir L=$WK/AppDir/ahl         # the AppImage's directory, AHL's in it
I=$WK/ahl-$ARCH.AppImage
die() { echo "appimage: $*" >&2; exit 1; }

main() {
  check_tree
  [ ! -e $A ] || rm -rf --one-file-system $A
  mkdir -p $L/bin
  android_part $T $L $AI_STARTER
  desktop_files
  build_in_sdk
  linux_part
  check_glibc
  licences
  check_contents
  build_id
  image
  [ -z "$AI_UPDATE" ] || updates
  echo "appimage: $I, $(stat -c %s $I) bytes"
}

check_tree() {
  local d
  for d in broker own data device venus; do [ -d $T/$d ] || { echo "appimage: $T/$d missing" >&2; exit 2; }; done
  [ -s $T/data/version ] || { echo "appimage: $T/data/version missing (build writes it)" >&2; exit 2; }
}
desktop_files() {
  cp $R/data/desktop/$ID.desktop $R/data/desktop/$ID.svg $A/; ln -s $ID.svg $A/.DirIcon
  sed -i "/^\[Desktop Entry\]$/a X-AppImage-Version=$(cat $T/data/version)" $A/$ID.desktop   # what AppImage managers show and compare
  install -Dm644 $R/data/desktop/$ID.metainfo.xml $A/usr/share/metainfo/$ID.appdata.xml
  local v=$(cat $T/data/version); sed -i "s|@VERSION@|$v|; s|@DATE@|$(. $R/components/version.sh; ahl_date ${v%-dev*})|" $A/usr/share/metainfo/$ID.appdata.xml
  ln -s ahl/own/bin/ahl $A/AppRun   # AHL's command is a program: no shell
}

# in_sdk OPTION... COMMAND...: in the build directory SDK, without the network
in_sdk() { flatpak build --unshare=network "$@"; }
# In the SDK (sdk.sh): AHL's own programs, bwrap (a program of the AppImage's own, which AppArmor's profile of AHL covers), the D-Bus filter, an FFmpeg of only what
# the VA-API helper uses, pcsc-lite's client library, zsyncmake and AppImageUpdate's tool. Kept as long as what it is made of is the same
build_in_sdk() {
  local key s parts="components/linux.sh appimage/*.diff data/logo.txt data/dbus-names.txt rust broker/jni aosp/vendor/ahl/hal"
  key=$(cd $R && { cat appimage/{sdk,sources,updatetool}.sh; find $parts -type f | LC_ALL=C sort | xargs sha256sum; } | sha256sum | cut -c1-16)
  SDK=$WK/sdk-$key
  [ ! -f $SDK/done ] || return 0
  [ ! -e $SDK ] || rm -rf --one-file-system $SDK
  flatpak build-init --arch=$ARCH $SDK $ID.Build org.freedesktop.Sdk org.freedesktop.Platform $AI_SDK
  cp $H/{sdk,updatetool}.sh $H/musl-COPYRIGHT $H/*.diff $SDK/files/
  mkdir $SDK/files/ahl; (cd $R && cp -r --parents $parts $SDK/files/ahl/)
  for s in $AI_SOURCES $AI_RUST; do cp $SRC/$s $SDK/files/; done
  in_sdk $SDK bash /app/sdk.sh > $SDK/build.log 2>&1 || { tail -20 $SDK/build.log >&2; exit 1; }
  touch $SDK/done
}
# the Linux half: Venus' render server of the tree, the rest from the SDK
linux_part() {
  local built=$SDK/files
  mkdir -p $L/venus $L/own/bin $L/own/lib $L/update
  cp -a --reflink=auto $(readlink -f $T/venus)/. $L/venus/; chmod -R u+w $L/venus; rm -f $L/venus/.keytext
  cp -P $built/own/bin/* $L/own/bin/
  cp $built/own/bwrap $built/bin/xdg-dbus-proxy $L/bin/
  cp $built/lib/libturbojpeg.so.0 $built/lib/libpcsclite.so.1 $built/lib/libpcsclite_real.so.1 $L/own/lib/
  cp $built/bin/appimageupdatetool $L/update/
  [ -z "$AI_UPDATE" ] || [ -z "$AI_SIGN_KEY" ] || echo "$AI_SIGN_KEY" > $L/update/key   # with it updates are possible (rust/update)
  # (with the SDK's strip, which knows the architecture)
  in_sdk --filesystem=$WK $SDK bash -c 'find "$@" -type f -exec sh -c '\''[ "$(head -c4 "$1" | tail -c3)" != ELF ] || strip --strip-unneeded "$1"'\'' - {} \;' - $L/{broker,own,venus,update}
}

# every program and library for the system's glibc runs on the oldest one named
check_glibc() {
  local f v oldest=${AI_GLIBC:-2.39} bad=0
  while read -r f; do
    readelf -d "$f" 2> /dev/null | grep -q 'NEEDED.*libc\.so\.6' || continue
    v=$(readelf -VW "$f" | grep -oE 'GLIBC_(ABI_[A-Z0-9_]+|[0-9.]+)' | sort -uV | tail -1)
    case $v in
      GLIBC_ABI_DT_RELR) v=;;
      GLIBC_ABI*) ;;
      *) [ "$(printf '%s\n' ${v#GLIBC_} $oldest | sort -V | tail -1)" != $oldest ] || v=;;
    esac
    [ -z "$v" ] || { echo "appimage: ${f#$A/} needs $v" >&2; bad=1; }
  done < <(find $L/{bin,broker,own,venus,update} -type f)
  [ $bad = 0 ] || exit 1
}
# the licence texts of all that is in it: a file without a licence ends the build
licences() {
  mkdir -p $A/share/licenses/$ID; cp -r $SDK/files/licenses/. $A/share/licenses/$ID/
  python3 -I $R/tools/licenses.py app $A --map $R/data/licenses.txt --license $R/aosp/vendor/ahl/LICENSE --readme $H/licenses-README
}
# 64-bit code alone, with AHL Settings; nothing of the build machine
check_contents() {
  python3 -I $R/tools/abis.py $A --arch $ARCH || die "code that is not 64-bit"
  [ -n "$AI_TRACES" ] || return 0
  python3 -I $R/tools/buildpaths.py $A $(printf ' --path %s' $AI_TRACE_PATHS) || [ $AI_TRACES = warn ] || die "traces of the build machine: not a release"
}
# which build it is (rust/host/src/lib.rs: build): the same in every mount of this file, another in the next build's
build_id() {
  (cd $L && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum | sed 's/ .*//; s/^/appimage /') > $WK/components.txt; mv $WK/components.txt $L/
}

# the file system behind the runtime
image() {
  rm -f $I $I.zsync $WK/fs.sqfs
  mksquashfs $A $WK/fs.sqfs -comp zstd -Xcompression-level ${AI_LEVEL:-19} -b 256K -root-owned -noappend -no-xattrs -no-progress -mkfs-time 0 > $WK/mksquashfs.txt
  cat $SRC/$AI_RUNTIME $WK/fs.sqfs > $I; rm $WK/fs.sqfs; chmod 755 $I
}
# the update address in its section of the runtime, then the signature, then the .zsync, which has the file's checksums
updates() {
  local off size
  read -r off size < <(readelf -SW $SRC/$AI_RUNTIME | sed -n 's/.*\.upd_info *PROGBITS *[0-9a-f]* \([0-9a-f]*\) \([0-9a-f]*\) .*/\1 \2/p') || :
  [ -n "$off" ] && [ ${#AI_UPDATE} -lt $((16#$size)) ] || die "no room for the update address"
  printf %s "$AI_UPDATE" | dd of=$I bs=1 seek=$((16#$off)) conv=notrunc status=none
  [ -z "$AI_SIGN_KEY" ] || bash $H/sign.sh $I $AI_SIGN_HOME $AI_SIGN_KEY
  (cd $WK && in_sdk --filesystem=$WK $SDK /app/bin/zsyncmake -u ${AI_FILE_URL:-${I##*/}} -o $I.zsync $I)
}

main
