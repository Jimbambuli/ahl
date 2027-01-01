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
  if [ $ARCH = $(uname -m) ]; then programs_sdk "${@/#/--filesystem=}" strip --strip-unneeded $elf; else llvm-strip --strip-unneeded $elf; fi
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
