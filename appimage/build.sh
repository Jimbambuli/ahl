#!/bin/bash
# build.sh TREE WORK SRC: AHL as an AppImage from a build tree (parts may be links into build's store): WORK/ahl-ARCH.AppImage and its .zsync
#   SRC: the sources and the AppImage runtime (sources.sh, fetched by make-ahl). What links the desktop's libraries, and what a desktop may lack or has with
#   another soname, is built in or taken from org.freedesktop.Sdk (AI_SDK), whose programs run from glibc 2.39 on (checked below); the rest is the system's:
#   glibc, the Vulkan driver, libva, PipeWire's, PulseAudio's and GLib's libraries.
#   env AI_ARCH: the tree's architecture (default: this machine's); another one's SDK runs with qemu-user (binfmt_misc)
#   AI_STARTER: AHL Settings' APK (default: the tree's starter/, if any); AI_TRACES=stop|warn, AI_TRACE_PATHS: paths and names of this machine looked for (tools/buildpaths.py)
#   AI_SIGN_HOME, AI_SIGN_KEY: a GnuPG home and its key the AppImage is signed with, in itself (sign.sh); only a signed one with an address gets updates (rust/update)
#   AI_UPDATE: the update address in the AppImage (empty: none), AI_FILE_URL: where the file itself will be, for its .zsync (default: beside it), AI_LEVEL: zstd's level (default 19), AI_GLIBC: the oldest glibc (default 2.39)
set -e
T=$(readlink -f $1) WK=$(mkdir -p $2 && readlink -f $2) SRC=$(readlink -f $3) H=$(cd $(dirname $0) && pwd -P); ARCH=${AI_ARCH:-$(uname -m)}; R=$H/..
. $R/components/arch.sh || exit 2
. $H/sources.sh; . $R/components/android.sh
for d in broker own data device venus; do [ -d $T/$d ] || { echo "appimage: $T/$d missing" >&2; exit 2; }; done
[ -s $T/data/version ] || { echo "appimage: $T/data/version missing (build writes it)" >&2; exit 2; }
A=$WK/AppDir; [ ! -e $A ] || rm -rf --one-file-system $A; mkdir -p $A/ahl/bin
android_part $T $A/ahl $AI_STARTER
# the Linux half: Venus' render server of the tree; the programs and bwrap are built in the SDK (below)
mkdir -p $A/ahl/venus $A/ahl/own/bin $A/ahl/own/lib; cp -a --reflink=auto $(readlink -f $T/venus)/. $A/ahl/venus/; chmod -R u+w $A/ahl/venus; rm -f $A/ahl/venus/.keytext
ID=io.github.Jimbambuli.AHL
cp $R/data/desktop/$ID.desktop $R/data/desktop/$ID.svg $A/; ln -s $ID.svg $A/.DirIcon
install -Dm644 $R/data/desktop/$ID.metainfo.xml $A/usr/share/metainfo/$ID.appdata.xml
sed -i "s|@VERSION@|$(cat $T/data/version)|" $A/usr/share/metainfo/$ID.appdata.xml
ln -s ahl/own/bin/ahl $A/AppRun   # AHL's command is a program: no shell

# in the SDK: AHL's own programs (components/linux.sh: the desktop's libraries are the SDK's there instead of this machine's, with other sonames), bwrap (a program of the AppImage's own, which AppArmor's profile of AHL covers), the D-Bus filter, an FFmpeg of only what the VA-API helper uses, pcsc-lite's client library, zsyncmake, AppImageUpdate's tool
key=$(cd $R && { cat appimage/{sdk,sources,updatetool}.sh; find components/linux.sh appimage/*.diff rust broker/jni aosp/vendor/ahl/hal -type f | LC_ALL=C sort | xargs sha256sum; } | sha256sum | cut -c1-16)
S=$WK/sdk-$key
if [ ! -f $S/done ]; then
  [ ! -e $S ] || rm -rf --one-file-system $S; flatpak build-init --arch=$ARCH $S $ID.Build org.freedesktop.Sdk org.freedesktop.Platform $AI_SDK
  cp $H/{sdk,updatetool}.sh $H/musl-COPYRIGHT $H/*.diff $S/files/; mkdir $S/files/ahl; (cd $R && cp -r --parents components/linux.sh appimage/*.diff rust broker/jni aosp/vendor/ahl/hal $S/files/ahl/); for s in $AI_SOURCES $AI_RUST; do cp $SRC/$s $S/files/; done
  flatpak build --unshare=network $S bash /app/sdk.sh > $S/build.log 2>&1 || { tail -20 $S/build.log >&2; exit 1; }
  touch $S/done
fi
cp -P $S/files/own/bin/* $A/ahl/own/bin/
cp $S/files/own/bwrap $S/files/bin/xdg-dbus-proxy $A/ahl/bin/
cp $S/files/lib/libturbojpeg.so.0 $S/files/lib/libpcsclite.so.1 $S/files/lib/libpcsclite_real.so.1 $A/ahl/own/lib/; cp $S/files/lib/libepoxy.so.0 $A/ahl/venus/lib/
# AppImageUpdate's tool (rust/update); update/key: updates are possible
mkdir $A/ahl/update; cp $S/files/bin/appimageupdatetool $A/ahl/update/
[ -z "$AI_UPDATE" ] || [ -z "$AI_SIGN_KEY" ] || echo "$AI_SIGN_KEY" > $A/ahl/update/key
flatpak build --unshare=network --filesystem=$WK $S bash -c 'find "$@" -type f -exec sh -c '\''[ "$(head -c4 "$1" | tail -c3)" != ELF ] || strip --strip-unneeded "$1"'\'' - {} \;' - $A/ahl/{broker,own,venus,update}

# every program and library for the system's glibc runs on the oldest one named
bad=0; while read -r f; do
  readelf -d "$f" 2> /dev/null | grep -q 'NEEDED.*libc\.so\.6' || continue
  v=$(readelf -VW "$f" | grep -oE 'GLIBC_(ABI_[A-Z0-9_]+|[0-9.]+)' | sort -uV | tail -1)
  case $v in GLIBC_ABI_DT_RELR) v=;; GLIBC_ABI*) ;; *) [ "$(printf '%s\n' ${v#GLIBC_} ${AI_GLIBC:-2.39} | sort -V | tail -1)" != ${AI_GLIBC:-2.39} ] || v=;; esac
  [ -z "$v" ] || { echo "appimage: ${f#$A/} needs $v" >&2; bad=1; }
done < <(find $A/ahl/{bin,broker,own,venus,update} -type f)
[ $bad = 0 ] || exit 1

# the licence texts of all that is in it: a file without a licence ends the build
mkdir -p $A/share/licenses/$ID; cp -r $S/files/licenses/. $A/share/licenses/$ID/
python3 -I $R/tools/licenses.py app $A --map $R/data/licenses.txt --license $R/aosp/vendor/ahl/LICENSE --readme $H/licenses-README
python3 -I $R/tools/abis.py $A --arch $ARCH || { echo "appimage: code that is not 64-bit" >&2; exit 1; }   # with AHL Settings
if [ -n "$AI_TRACES" ]; then
  python3 -I $R/tools/buildpaths.py $A $(printf ' --path %s' $AI_TRACE_PATHS) || [ $AI_TRACES = warn ] || { echo "appimage: traces of the build machine: not a release" >&2; exit 1; }
fi

# which build it is (rust/host/src/lib.rs: build): the same in every mount of this file, another in the next build's
(cd $A/ahl && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum | sed 's/ .*//; s/^/appimage /') > $WK/components.txt; mv $WK/components.txt $A/ahl/

# the image behind the runtime, the update address in its section of the runtime
I=$WK/ahl-$ARCH.AppImage; rm -f $I $I.zsync $WK/fs.sqfs
mksquashfs $A $WK/fs.sqfs -comp zstd -Xcompression-level ${AI_LEVEL:-19} -b 256K -root-owned -noappend -no-xattrs -no-progress -mkfs-time 0 > $WK/mksquashfs.txt
cat $SRC/$AI_RUNTIME $WK/fs.sqfs > $I; rm $WK/fs.sqfs; chmod 755 $I
if [ -n "$AI_UPDATE" ]; then
  read -r off size < <(readelf -SW $SRC/$AI_RUNTIME | sed -n 's/.*\.upd_info *PROGBITS *[0-9a-f]* \([0-9a-f]*\) \([0-9a-f]*\) .*/\1 \2/p')
  [ -n "$off" ] && [ ${#AI_UPDATE} -lt $((16#$size)) ] || { echo "appimage: no room for the update address" >&2; exit 1; }
  printf %s "$AI_UPDATE" | dd of=$I bs=1 seek=$((16#$off)) conv=notrunc status=none
  [ -z "$AI_SIGN_KEY" ] || bash $H/sign.sh $I $AI_SIGN_HOME $AI_SIGN_KEY
  (cd $WK && flatpak build --unshare=network --filesystem=$WK $S /app/bin/zsyncmake -u ${AI_FILE_URL:-${I##*/}} -o $I.zsync $I)
fi
echo "appimage: $I, $(stat -c %s $I) bytes"
