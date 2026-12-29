#!/bin/bash
# components/webview/build.sh: the WebView AHL delivers, built from Chromium's sources and the patches beside this script. By hand, about once a month (docs/webview.md); AHL's
# own build takes the finished APK (components/webview.sh) and needs none of this.
#   build.sh check           what the build needs of the machine: commands, space, memory
#   build.sh fetch VERSION   the sources at the tag VERSION, without history, and what its DEPS name for Android. In a tree that is there only what changed is written
#   build.sh gen [ARCH]      out/ARCH/args.gn (args.gn beside this script and the architecture's lines) and GN. ARCH: x86_64 (default) or arm64, each with
#                            its own outputs from the same sources
#   build.sh compile [ARCH]  system_webview_64_apk; ended at any time, it goes on where it was. Exit 75: not finished after AHL_WEBVIEW_SECONDS
#   build.sh pack [ARCH]     symbols/: the library with its functions' names, by its build id (docs/webview.md, A crash); release/: the APK, args.gn and SHA256SUMS; the lines for components/webview.sh and data/webview-sources.txt on stdout
# env: AHL_WEBVIEW_DIR (all of it: sources, outputs, caches, temporary files; 67 GB with one architecture built, never emptied here), AHL_WEBVIEW_KEEP_GB (memory left to
# the machine, default 16), AHL_WEBVIEW_MEM_GB (the build's limit, default 24; it starts when that and the rest are available), AHL_WEBVIEW_JOBS (default: one per 2 GB of the limit),
# AHL_WEBVIEW_CPUS (a list as taskset takes it, default: the first ones, one per job), AHL_WEBVIEW_SECONDS (default 6600)
set -eo pipefail
H=$(dirname "$(readlink -f "$0")"); R=$(readlink -f "$H/../.."); W=${AHL_WEBVIEW_DIR:?the directory of the Chromium tree}; S=$W/src
A=${2:-x86_64}; [[ ${1:-} != @(fetch|check) ]] || A=x86_64
# 64-bit code alone: the target is; for x64 GN need not write the rules of 32 bits either (arm64 without them has a check that names their targets)
case $A in x86_64) CPU='"x64"\nenable_android_secondary_abi = false';; arm64) CPU='"arm64"';; *) echo "webview: architecture $A? x86_64 or arm64" >&2; exit 2;; esac
O=$S/out/$A
KEEP=${AHL_WEBVIEW_KEEP_GB:-16} MEM=${AHL_WEBVIEW_MEM_GB:-24} T0=$(date +%s)
say() { echo "webview: $* ($(( $(date +%s) - T0 )) s, $(df --output=avail -BG $W | tail -1 | tr -dc 0-9) GB free)"; }
die() { echo "webview: $*" >&2; exit 1; }
# Chromium's tree with (TREE of patched) or without (HEAD) the patches in patches/: only the files that differ are written, a change by hand ends it
patched() (
  export GIT_INDEX_FILE=$W/tmp/index; rm -f $GIT_INDEX_FILE; cd $S && git read-tree HEAD
  for p in $H/patches/*.diff; do git apply --cached $p || die "$p does not apply"; done
  git write-tree
)
tree() { git -C $S update-index -q --refresh || true; git -C $S read-tree -u -m "$(git -C $S write-tree)" "$1" || die "$S has changes"; }
avail() { awk '/^MemAvailable:/ {print int($2 / 1048576)}' /proc/meminfo; }
mkdir -p $W/home $W/tmp
# what depot_tools, cipd and vpython keep is here and not in the user's home; no reports to Google, no update on their own
export HOME=$W/home XDG_CACHE_HOME=$W/home/.cache TMPDIR=$W/tmp DEPOT_TOOLS_METRICS=0 DEPOT_TOOLS_UPDATE=0 VPYTHON_VIRTUALENV_ROOT=$W/home/vpython CIPD_CACHE_DIR=$W/home/cipd
export PATH=$W/depot_tools:$PATH

check() {
  local n miss= g
  for n in git curl python3 xz taskset ionice systemd-run; do command -v $n > /dev/null || miss="$miss $n"; done
  [ -z "$miss" ] || die "missing:$miss"
  systemd-run --user --scope -q true 2> /dev/null || die "systemd-run --user does not work here: the build's memory limit needs the user's systemd"
  g=$(df --output=avail -BG $W | tail -1 | tr -dc 0-9)
  if [ -d $S/.git ]; then [ $g -ge 10 ] || die "$g GB free at $W, 10 GB are needed to go on"
  else [ $g -ge 75 ] || die "$g GB free at $W, the first build needs 75 GB"; fi
  [ $(avail) -ge $(( KEEP + MEM )) ] || die "$(avail) GB of memory are free, needed are $(( KEEP + MEM )): $MEM for the build (AHL_WEBVIEW_MEM_GB) and $KEEP for the rest of the machine (AHL_WEBVIEW_KEEP_GB)"
  say "the machine has what it needs"
}

fetch() {
  local v=$1 have
  [ -d $W/depot_tools ] || git clone -q --depth 1 https://chromium.googlesource.com/chromium/tools/depot_tools.git $W/depot_tools
  [ -f $W/depot_tools/python3_bin_reldir.txt ] || $W/depot_tools/ensure_bootstrap
  cat > $W/.gclient <<'EOF'
solutions = [{
  "name": "src",
  "url": "https://chromium.googlesource.com/chromium/src.git",
  "managed": False,
  "custom_deps": {},
  "custom_vars": {"checkout_pgo_profiles": True},
}]
target_os = ["android"]
EOF
  [ -d $S/.git ] || { git init -q $S; git -C $S remote add origin https://chromium.googlesource.com/chromium/src.git; }
  have=$(git -C $S describe --tags --exact-match HEAD 2> /dev/null || true)
  if [ "$have" != "$v" ]; then
    git -C $S fetch -q --depth 1 origin "refs/tags/$v:refs/tags/$v"
    [ -z "$have" ] || tree HEAD
    git -C $S checkout -q "$v"   # writes the files that differ and no other
  fi
  say "src is $v"
  # no --revision: src is not managed by gclient, which would fetch every branch of it
  (cd $W && gclient sync --nohooks --no-history --shallow -D -j 4)
  say "the DEPS are there"
  (cd $W && gclient runhooks -j 2)
  # the optimizer's profiles: the tag has their names, which have their checksums
  (cd $S/chrome/build && for f in $(cat *.pgo.txt); do [ ! -f pgo_profiles/$f ] || echo "$(echo $f | sed 's/.*-\([0-9a-f]\{40\}\)-[0-9a-f]\{40\}\.profdata$/\1/')  pgo_profiles/$f"; done | sha1sum -c --quiet) || die "a profile is not the one the tag names"
  say "fetched $v, $(git -C $S rev-parse HEAD)"
}

gen() {
  local t; t=$(patched); tree $t
  mkdir -p $O; { cat $H/args.gn; printf "target_cpu = $CPU\n"; } > $W/tmp/args-$A.gn
  cmp -s $W/tmp/args-$A.gn $O/args.gn || cp $W/tmp/args-$A.gn $O/args.gn
  (cd $S && buildtools/linux64/gn gen out/$A)
  say "generated"
}

compile() {
  local end=$(( T0 + ${AHL_WEBVIEW_SECONDS:-6600} )) m=$MEM j p low r peak=0 g x
  j=${AHL_WEBVIEW_JOBS:-$(( m / 2 ))}; [ $j -le $(nproc) ] || j=$(nproc)
  while :; do
    # the memory the machine needs stays free: a limit no process of the build can pass, and the build ends when others need more, to go on later
    while [ $(avail) -lt $(( KEEP + m )) ]; do
      [ $(date +%s) -lt $end ] || { say "no memory for the build"; return 75; }
      sleep 30
    done
    say "compile: $j jobs, at most $m GB"
    # as many CPUs as jobs: the linker's code generation takes a thread per CPU it may use
    (cd $S && exec systemd-run --user --scope -q -p MemoryMax=${m}G -p MemorySwapMax=0 -p CPUWeight=10 -p IOWeight=10 \
      nice -n 19 ionice -c3 taskset -c ${AHL_WEBVIEW_CPUS:-0-$((j - 1))} third_party/siso/cipd/siso ninja --offline --batch --local_jobs=$j -C out/$A system_webview_64_apk) &
    p=$! low=0 r=
    # Siso ends with this script: it gets a terminal's Ctrl-C itself (a second one would abort it), else it is told
    trap 'trap "" INT; wait $p || true; say "stopped"; exit 130' INT
    trap 'trap "" INT TERM HUP; kill -INT $p 2> /dev/null || true; wait $p || true; say "stopped"; exit 143' TERM HUP
    while kill -0 $p 2> /dev/null; do
      sleep 5
      g=/sys/fs/cgroup$(cut -d: -f3 /proc/$p/cgroup 2> /dev/null || true)/memory.peak; x=$(cat $g 2> /dev/null || echo 0); [ $x -le $peak ] || peak=$x
      if [ $(avail) -lt $KEEP ]; then low=$((low + 1)); else low=0; fi
      if [ $low -ge 3 ]; then r="the machine needs memory"; elif [ $(date +%s) -ge $end ]; then r="time"; else continue; fi
      say "stopped: $r"; kill -INT $p; break
    done
    trap - INT TERM HUP
    say "the most memory: $(( peak / 1048576 )) MB"
    wait $p && { say "compiled"; return 0; }
    [ "$r" != time ] || return 75
    [ -n "$r" ] || { say "failed"; return 1; }
  done
}

pack() {
  source $R/components/webview.sh
  local v a g f to url c lic path tree n u=$O/lib.unstripped/libwebviewchromium.so; v=$(git -C $S describe --tags --exact-match HEAD); [ $v = $WV_VERSION ] || die "the tree is $v, data/webview-sources.txt names $WV_VERSION"; a=ahl-webview-$WV_NAME-$A.apk g=ahl-webview-$WV_NAME-$A-args.gn
  [ "$(patched)" = "$(git -C $S write-tree)" ] && git -C $S diff --quiet || die "$S has other changes than components/webview/patches: gen, compile"
  [ $A != arm64 ] || u=$O/android_clang_arm64_webview/lib.unstripped/libwebviewchromium.so   # there Chromium has a toolchain for the WebView's own profile
  mkdir -p $W/release; cp $O/apks/SystemWebView64.apk $W/release/$a; cp $O/args.gn $W/release/$g
  n=$($S/third_party/llvm-build/Release+Asserts/bin/llvm-readelf -n $u | sed -n 's/.*Build ID: //p')
  [ -n "$n" ] && mkdir -p $W/symbols && { [ -f $W/symbols/$n.so.xz ] || { xz -T4 -c $u > $W/symbols/$n.so.xz.part && mv $W/symbols/$n.so.xz.part $W/symbols/$n.so.xz; }; } || die "no symbols kept"
  echo "$n  $a" >> $W/symbols/index.txt; sort -u -o $W/symbols/index.txt $W/symbols/index.txt
  (cd $W/release && sha256sum $a $g > ahl-webview-$WV_NAME-$A-SHA256SUMS)
  echo "components/webview.sh:"
  echo "WV_SHA256_$A=$(sha256sum < $W/release/$a | cut -d' ' -f1)"
  echo; echo "data/webview-sources.txt:"; echo "version $v DAY   # the day Chrome for Android got it"
  grep '^chromium/' $R/data/webview-sources.txt | while read -r to url c lic path tree; do
    f=$S; case $to in chromium/third_party/ffmpeg|chromium/third_party/eigen3/src) f=$S/${to#chromium/};; esac
    c=$(git -C $f rev-parse HEAD); if [ $path = . ]; then n=$(git -C $f rev-parse 'HEAD^{tree}'); else n=$(git -C $f rev-parse HEAD:$path); fi
    echo "$to  $url  $c  $lic  $path  $n"
  done
}

case ${1:-} in
  fetch) [ -n "${2:-}" ] || die "which version? https://chromiumdash.appspot.com/releases?platform=Android"; fetch "$2";;
  check|gen|compile|pack) $1;;
  *) sed -n '2,/^set -eo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 2;;
esac
