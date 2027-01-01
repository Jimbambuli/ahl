# programs.sh: (sourced with ARCH and R set, after arch.sh and appimage/sources.sh, under set -e) the Linux half's programs for any desktop with glibc 2.39 or later, of this machine's architecture
# or another's, without AOSP, the tree or an AppImage: make-ahl programs, appimage/build.sh. What links a library is built with those of org.freedesktop.Sdk (AI_SDK).
# (Venus' render server, the rest of the Linux half, is a component of build: venus.sh)
#   programs WORK SRC: WORK/out, from the sources in SRC (make-ahl fetches them):
#     own/        AHL's own programs (rust/), FFmpeg in the video codecs' one; ahl and ahl_desktop are static
#     bin/, lib/  those of others: bwrap, xdg-dbus-proxy, appimageupdatetool, zsyncmake; libraries that not every desktop has with this soname
#     licenses/   their texts
#   What others wrote is built once for each state of its sources, recipes and the SDK, AHL's own after each change of theirs. For another architecture AHL's own are
#   built with clang and lld against its SDK, as build does (cross/ARCH.ini); only what others wrote runs its SDK's compiler, with qemu-user (binfmt_misc), for half an hour
programs() {
  local work=$1 src=$2 n
  [ $ARCH = $(uname -m) ] || for n in clang ld.lld llvm-strip; do command -v $n > /dev/null || { echo "programs: for $ARCH $n is missing (Fedora: clang lld llvm, Debian: clang lld llvm)" >&2; return 1; }; done
  mkdir -p $work; work=$(readlink -f $work) src=$(readlink -f $src)
  PROGRAMS_SDK=$work/others
  programs_of_others
  programs_own
  programs_out
}
# programs_sdk OPTION... COMMAND...: in the SDK with the programs of others in /app, without the network; after programs
programs_sdk() {
  local o=(); while [[ $1 = --* ]]; do o+=("$1"); shift; done
  flatpak build --unshare=network "${o[@]}" $PROGRAMS_SDK "$@"
}
# programs_strip DIR...: (absolute) with a strip that knows the architecture
programs_strip() {
  local elf; elf=$(find "$@" -type f -exec sh -c '[ "$(head -c4 "$1" | tail -c3)" != ELF ] || echo "$1"' - {} \;)
  if [ $ARCH = $(uname -m) ] && [ -n "${PROGRAMS_SDK:-}" ]; then programs_sdk "${@/#/--filesystem=}" strip --strip-unneeded $elf; else llvm-strip --strip-unneeded $elf; fi
}

programs_info() { flatpak info $1 --arch=$ARCH org.freedesktop.Sdk//$AI_SDK; }   # --show-commit, --show-location
programs_init() { flatpak build-init --arch=$ARCH $1 io.github.Jimbambuli.AHL.Build org.freedesktop.Sdk org.freedesktop.Platform $AI_SDK; }   # DIR
programs_sums() { local f; for f in "$@"; do echo "${AI_SHA[$f]}  $f"; done; }
programs_log() { local log=$1; shift; "$@" > $log 2>&1 || { tail -20 $log >&2; echo "programs: the build failed ($log)" >&2; return 1; }; }   # LOG COMMAND...
bwrap_recipe() { (. $R/components/linux.sh; declare -f linux_bwrap linux_source linux_build); }

programs_of_others() {   # work/others (appimage/sdk.sh)
  local s k d=$work/others a=$R/appimage
  k=$({ programs_info --show-commit; programs_sums $AI_PROGRAMS; bwrap_recipe; (cd $a; sha256sum sdk.sh updatetool.sh *.diff); } | sha256sum)
  [ "$(cat $d/done 2> /dev/null)" != "$k" ] || return 0
  [ ! -e $d ] || rm -rf --one-file-system $d
  echo "programs: those of others, once"
  programs_init $d
  flatpak build $d true 2> /dev/null || { echo "programs: programs of $ARCH do not run here: qemu-user in binfmt_misc is missing (Fedora: qemu-user-static, Debian: qemu-user-binfmt)" >&2; return 1; }
  mkdir $d/files/appimage; cp $a/*.diff $d/files/appimage/; cp $a/{sdk,updatetool}.sh $a/*.diff $d/files/; bwrap_recipe > $d/files/bwrap.sh
  for s in $AI_PROGRAMS; do cp $src/$s $d/files/; done
  programs_log $d/build.log flatpak build --unshare=network $d bash /app/sdk.sh
  echo "$k" > $d/done
}
programs_own() {   # work/own (own.sh). The directory stays, and with it the crates that Cargo has compiled
  local s k d=$work/own cross= parts="components/arch.sh components/linux.sh data/logo.txt data/dbus-names.txt rust quirks broker/jni aosp/vendor/ahl/hal"
  local app=$d/files
  [ $ARCH = $(uname -m) ] || cross=$d/sysroot
  k=$({ cat $work/others/done; programs_sums $AI_RUST $AI_CRATES; [ -z "$cross" ] || { clang --version | head -1; ld.lld --version; }
    cd $R; cat components/own.sh appimage/musl-COPYRIGHT; find $parts -type f | LC_ALL=C sort | xargs sha256sum; } | sha256sum)
  [ "$(cat $d/done 2> /dev/null)" != "$k" ] || return 0
  rm -f $d/done
  [ -n "$cross" ] || [ -f $d/metadata ] || { [ ! -e $d ] || rm -rf --one-file-system $d; programs_init $d; }
  for s in ahl ff crates rust-archives; do rm -rf --one-file-system $app/$s; mkdir -p $app/$s; done
  cp $R/components/own.sh $R/appimage/musl-COPYRIGHT $app/; cp -r $work/others/files/ff/. $app/ff/; (cd $R && cp -r --parents $parts $app/ahl/)
  for s in $AI_CRATES; do cp $src/$s $app/crates/; done
  for s in $AI_RUST; do cp $src/$s $app/rust-archives/; done
  if [ -n "$cross" ]; then
    mkdir -p $cross; ln -sfn $(programs_info --show-location)/files $cross/usr; ln -sfn usr/lib $cross/lib; ln -sfn ../files $cross/app
    programs_log $d/build.log bash $app/own.sh $app $ARCH $cross
  else programs_log $d/build.log flatpak build --unshare=network $d bash /app/own.sh /app $ARCH; fi
  echo "$k" > $d/done
}
programs_out() {
  local o=$work/out b=$work/others/files
  [ ! -e $o ] || rm -rf --one-file-system $o; mkdir -p $o/lib
  cp -rP $work/own/files/own/bin $o/own; cp -r $b/bin $o/bin; cp $b/lib/lib{turbojpeg.so.0,pcsclite.so.1,pcsclite_real.so.1} $o/lib/
  cp -r $b/licenses $o/; cp -r $work/own/files/licenses/. $o/licenses/
  programs_strip $o/{own,bin,lib}
}

# programs_packaged WORK SRC: the Linux half of the distributions' packages (packaged.sh): WORK/packaged/{gnu,musl}, from the sources in SRC. It takes neither the programs above nor qemu-user
programs_packaged() {
  local work=$1 src=$2 k libc b parts="components/arch.sh components/linux.sh components/packaged.sh components/quirks.sh components/venus appimage data/logo.txt data/dbus-names.txt rust quirks broker/jni aosp/vendor/ahl/hal"
  mkdir -p $work; work=$(readlink -f $work) src=$(readlink -f $src) b=$work/packaged
  programs_alpine
  k=$({ programs_info --show-commit; cat $work/alpine/done; clang --version | head -1; ld.lld --version; programs_sums $AI_RUST $LINUX_SOURCES $PACKAGES_FFMPEG
    cd $R; find $parts -type f | LC_ALL=C sort | xargs sha256sum; } | sha256sum)
  [ "$(cat $b/done 2> /dev/null)" != "$k" ] || return 0
  [ ! -e $b ] || rm -rf --one-file-system $b
  mkdir -p $b $work/build/app $work/build/sdk; rm -rf --one-file-system $work/build/app/ahl; mkdir $work/build/app/ahl; (cd $R && cp -r --parents $parts $work/build/app/ahl/)
  ln -sfn $(programs_info --show-location)/files $work/build/sdk/usr; ln -sfn usr/lib $work/build/sdk/lib; ln -sfn usr/lib64 $work/build/sdk/lib64
  for libc in gnu musl; do   # (beside each other: make-ahl)
    apart programs_log $work/build/$libc.log bash $R/components/packaged.sh $work/build/app $ARCH $libc $([ $libc = gnu ] && echo $work/build/sdk || echo $work/alpine/$ARCH) $src $b/$libc
  done
  joined || return 1
  programs_strip $b/{gnu,musl}
  programs_glibc $b/gnu || return 1
  echo "$k" > $b/done
}
# programs_alpine: WORK/alpine/root, Alpine's root file system for this machine (apk runs in it: alpine_root), and WORK/alpine/ARCH, its libraries for ARCH with what links them
programs_alpine() {
  local d=$work/alpine p="gcc musl-dev linux-headers libcap-dev libdrm-dev vulkan-loader-dev vulkan-headers libva-dev" k
  k="$ALPINE_ROOT ${AI_SHA[$ALPINE_ROOT]} $ALPINE $ARCH $p"
  [ "$(head -1 $d/done 2> /dev/null)" != "$k" ] || return 0
  [ ! -e $d ] || { chmod -R u+w $d; rm -rf --one-file-system $d; }; mkdir -p $d/root $d/$ARCH
  tar -xzf $src/$ALPINE_ROOT -C $d/root --no-same-owner
  programs_log $d/apk.log alpine_root $d/root 1000 --share-net --ro-bind /etc/resolv.conf /etc/resolv.conf --bind $d/$ARCH /out -- apk add --root /out --initdb --usermode --no-scripts --arch $ARCH \
    --keys-dir /usr/share/apk/keys/$ARCH -X $ALPINE_URL/main -X $ALPINE_URL/community $p || return 1
  { echo "$k"; find $d/$ARCH -path '*lib/apk/db/installed' -exec sha256sum {} +; } > $d/done
}
# alpine_root ROOT UID OPTION... -- COMMAND...: in Alpine, without the network
alpine_root() {
  local root=$1 uid=$2; shift 2
  bwrap --unshare-all --die-with-parent --uid $uid --gid $uid --bind $root / --proc /proc --dev /dev --clearenv --setenv PATH /usr/sbin:/usr/bin:/sbin:/bin "$@"
}
# programs_glibc DIR...: every program and library for the system's glibc runs on the oldest one named (AI_GLIBC, 2.39)
programs_glibc() {
  local f v oldest=${AI_GLIBC:-2.39} bad=0
  while read -r f; do
    readelf -d "$f" 2> /dev/null | grep -q 'NEEDED.*libc\.so\.6' || continue
    v=$(readelf -VW "$f" | grep -oE 'GLIBC_(ABI_[A-Z0-9_]+|[0-9.]+)' | sort -uV | tail -1)
    case $v in
      GLIBC_ABI_DT_RELR) v=;;
      GLIBC_ABI*) ;;
      *) [ "$(printf '%s\n' ${v#GLIBC_} $oldest | sort -V | tail -1)" != $oldest ] || v=;;
    esac
    [ -z "$v" ] || { echo "$f needs $v" >&2; bad=1; }
  done < <(find "$@" -type f)
  return $bad
}
