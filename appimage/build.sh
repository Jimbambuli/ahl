#!/bin/bash
# build.sh FILES WORK SRC: AHL as an AppImage from the finished Flatpak's files (flatpak/build.sh: WORK/build/files): WORK/ahl-ARCH.AppImage and its .zsync
#   SRC: the sources and the AppImage runtime (sources.sh, fetched by make-ahl). What a desktop may lack, or has with another soname, is built or
#   taken from the Flatpak's SDK, whose programs run from glibc 2.39 on (checked below); the rest is the system's: glibc, the Vulkan driver, libva,
#   PipeWire's, PulseAudio's and GLib's libraries, bash, coreutils, unzip.
#   env AI_ARCH: the files' architecture (default: this machine's); another one's SDK runs with qemu-user (binfmt_misc)
#   AI_UPDATE: the update address in the AppImage (empty: none), AI_FILE_URL: where the file itself will be, for its .zsync (default: beside it), AI_LEVEL: zstd's level (default 19), AI_GLIBC: the oldest glibc (default 2.39)
set -e
F=$(readlink -f $1) WK=$(mkdir -p $2 && readlink -f $2) SRC=$(readlink -f $3) H=$(cd $(dirname $0) && pwd -P); ARCH=${AI_ARCH:-$(uname -m)}
. $H/../components/arch.sh || exit 2
. $H/sources.sh
[ -s $F/ahl/data/version ] || { echo "appimage: $F is not the Flatpak's files" >&2; exit 2; }
A=$WK/AppDir; [ ! -e $A ] || rm -rf --one-file-system $A; mkdir -p $A
cp -a --reflink=auto $F/ahl $A/; chmod -R u+w $A/ahl/own $A/ahl/broker $A/ahl/venus
mkdir -p $A/share $A/ahl/own/lib $A/ahl/bin; cp -a $F/share/licenses $A/share/
ID=io.github.Jimbambuli.AHL
cp $F/share/applications/$ID.desktop $F/share/icons/hicolor/scalable/apps/$ID.svg $A/; ln -s $ID.svg $A/.DirIcon
install -Dm644 $F/share/metainfo/$ID.metainfo.xml $A/usr/share/metainfo/$ID.appdata.xml
install -m755 $H/AppRun $A/AppRun
cp $F/lib/libpcsclite.so.1 $F/lib/libpcsclite_real.so.1 $A/ahl/own/lib/

# in the SDK: bwrap (a program of the AppImage's own, which AppArmor's profile of AHL covers), the D-Bus filter, the VA-API helper with an FFmpeg of only what it uses, zsyncmake
V=$(sed -n "s/^runtime-version: *'\?\([^']*\)'\?/\1/p" $H/../flatpak/$ID.yml)
key=$(cat $H/sdk.sh $H/sources.sh $F/ahl/own/bin/ahl_vaapi_codec $H/../native/vaapi* $H/../aosp/vendor/ahl/hal/codec2/ahl_vaapi.h | sha256sum | cut -c1-16)
S=$WK/sdk-$key
if [ ! -f $S/done ]; then
  [ ! -e $S ] || rm -rf --one-file-system $S; flatpak build-init --arch=$ARCH $S $ID.Build org.freedesktop.Sdk org.freedesktop.Platform $V
  cp $H/sdk.sh $S/files/; cp -r $H/../native $S/files/native; cp $H/../aosp/vendor/ahl/hal/codec2/ahl_vaapi.h $S/files/native/; for s in $AI_SOURCES; do cp $SRC/$s $S/files/; done
  flatpak build --unshare=network $S bash /app/sdk.sh > $S/build.log 2>&1 || { tail -20 $S/build.log >&2; exit 1; }
  touch $S/done
fi
cp $S/files/bin/bwrap $S/files/bin/xdg-dbus-proxy $A/ahl/bin/; cp $S/files/bin/ahl_vaapi_codec $A/ahl/own/bin/
cp $S/files/lib/libjpeg.so.62 $A/ahl/own/lib/; cp $S/files/lib/libepoxy.so.0 $A/ahl/venus/lib/
cp -r $S/files/licenses/. $A/share/licenses/$ID/

# every program and library for the system's glibc runs on the oldest one named
bad=0; while read -r f; do
  readelf -d "$f" 2> /dev/null | grep -q 'NEEDED.*libc\.so\.6' || continue
  v=$(readelf -VW "$f" | grep -oE 'GLIBC_(ABI_[A-Z0-9_]+|[0-9.]+)' | sort -uV | tail -1)
  case $v in GLIBC_ABI_DT_RELR) v=;; GLIBC_ABI*) ;; *) [ "$(printf '%s\n' ${v#GLIBC_} ${AI_GLIBC:-2.39} | sort -V | tail -1)" != ${AI_GLIBC:-2.39} ] || v=;; esac
  [ -z "$v" ] || { echo "appimage: ${f#$A/} needs $v" >&2; bad=1; }
done < <(find $A/ahl/{bin,broker,own,venus} -type f)
[ $bad = 0 ] || exit 1

# which build it is (broker/ahl version): the same in every mount of this file, another in the next build's
(cd $A/ahl && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum | sed 's/ .*//; s/^/appimage /') > $WK/components.txt; mv $WK/components.txt $A/ahl/

# the image behind the runtime, the update address in its section of the runtime
I=$WK/ahl-$ARCH.AppImage; rm -f $I $I.zsync $WK/fs.sqfs
mksquashfs $A $WK/fs.sqfs -comp zstd -Xcompression-level ${AI_LEVEL:-19} -b 256K -root-owned -noappend -no-xattrs -no-progress -mkfs-time 0 > $WK/mksquashfs.txt
cat $SRC/$AI_RUNTIME $WK/fs.sqfs > $I; rm $WK/fs.sqfs; chmod 755 $I
if [ -n "$AI_UPDATE" ]; then
  read -r off size < <(readelf -SW $SRC/$AI_RUNTIME | sed -n 's/.*\.upd_info *PROGBITS *[0-9a-f]* \([0-9a-f]*\) \([0-9a-f]*\) .*/\1 \2/p')
  [ -n "$off" ] && [ ${#AI_UPDATE} -lt $((16#$size)) ] || { echo "appimage: no room for the update address" >&2; exit 1; }
  printf %s "$AI_UPDATE" | dd of=$I bs=1 seek=$((16#$off)) conv=notrunc status=none
  (cd $WK && flatpak build --unshare=network --filesystem=$WK $S /app/bin/zsyncmake -u ${AI_FILE_URL:-${I##*/}} -o $I.zsync $I)
fi
echo "appimage: $I, $(stat -c %s $I) bytes"
