# AOSP outputs for our own Java: the classes it is compiled against (framework and services with hidden API, public android.jar) and r8.
# Tree: $X (repo checkout, android-17.0.0_r2) with the security fixes of aosp/security, then the patches of aosp/patches/series and of quirks/, and our modules in
# vendor/ahl; components/device.sh builds the device world in the same tree.
# Product: ahl_x86_64 or ahl_arm64 (components/arch.sh; aosp/vendor/ahl/product), aosp_x86_64 and aosp_arm64 without the device's 32-bit architecture.
DEPS=""
. $R/components/quirks.sh
LUNCH=$A_PRODUCT-cp4a-${AHL_BUILD_VARIANT:-user}   # the one place of the build type (user, as devices ship; a developer: AHL_BUILD_VARIANT=userdebug); device.sh and build take it from here
PRODUCT_OUT=$A_OUT/target/product/$A_PRODUCT
# javac's class jars of framework-minus-apex and services, by their paths in the intermediates
FRAMEWORK_CLASSES=$A_OUT/soong/.intermediates/frameworks/base/framework-minus-apex/android_common/combined/framework.jar
SERVICES_CLASSES=$A_OUT/soong/.intermediates/frameworks/base/services/services/android_common/combined/services.jar
CONN_CLASSES=$A_OUT/soong/.intermediates/packages/modules/Connectivity/framework/framework-connectivity.impl/android_common_apex31/combined/framework-connectivity.jar
CONNT_CLASSES=$A_OUT/soong/.intermediates/packages/modules/Connectivity/framework-t/framework-connectivity-t.impl/android_common_apex31/jarjar/framework-connectivity-t.jar
WIFI_CLASSES=$A_OUT/soong/.intermediates/packages/modules/Wifi/framework/framework-wifi.impl/android_common_apex31/jarjar/framework-wifi.jar
TARGETS="$FRAMEWORK_CLASSES $SERVICES_CLASSES $CONN_CLASSES $CONNT_CLASSES $WIFI_CLASSES"
# jobs of an m: one per CPU but no more than the free memory bears (about 3 GB a job, 10 GB for ninja itself), so the kernel's OOM killer does not end
# the m. Free is what the machine has without AHL_KEEP_GB (for the rest of it, default 0), or less where a cgroup of this process has a limit
aosp_jobs() {   # AHL_AOSP_JOBS: this many
  [ -z "${AHL_AOSP_JOBS:-}" ] || { echo $AHL_AOSP_JOBS; return; }
  local free c max used a
  free=$(awk -v k=${AHL_KEEP_GB:-0} '/^MemAvailable:/ {print int($2 / 1024 - k * 1024)}' /proc/meminfo)   # MB
  c=/sys/fs/cgroup$(sed -n 's/^0:://p' /proc/self/cgroup)
  while [ "$c" != /sys/fs/cgroup ] && [ "$c" != / ] && [ -n "$c" ]; do
    max=$(cat $c/memory.max 2> /dev/null || echo max)
    if [ "$max" != max ]; then   # the page cache of files makes room
      used=$(awk '$1 == "file" {f = $2} $1 == "shmem" {f -= $2} FILENAME ~ /current$/ {u = $1} END {print int(u - f)}' $c/memory.stat $c/memory.current)
      a=$(((max - used) / 1048576)); [ $a -ge $free ] || free=$a
    fi
    c=${c%/*}
  done
  a=$(((free / 1024 - 10) / 3)); [ $a -ge 2 ] || a=2; [ $a -le "$(nproc)" ] || a=$(nproc); echo $a
}
# the environment of every m in the tree (FORCE_BUILD_LLVM_COMPONENTS: see build; CC_WRAPPER: ccache, if present)
aosp_env() {
  export OUT_DIR=$A_OUT HOME=$C/home XDG_CACHE_HOME=$C/home/.cache FORCE_BUILD_LLVM_COMPONENTS=true
  # ninja instead of siso, which asks a server for its packages; the analysis with less memory: no store for a faster second one, a stricter garbage
  # collector (build/soong gogc-reaches-the-analysis)
  export SOONG_NINJA=ninja SOONG_SISO_RACING=false SOONG_INCREMENTAL_ANALYSIS=false GOGC=${AHL_SOONG_GOGC:-30}
  export BUILD_USERNAME=ahl BUILD_HOSTNAME=ahl   # ro.build.user, ro.build.host and the build number (eng.USER): not this machine's
  # ro.build.date and those of every partition: the month of the patch level, not the time of this build, so that what has not changed is the same file in the next one
  export BUILD_DATETIME; BUILD_DATETIME=$(date -u -d "$(sed -n 's/^month //p' $R/aosp/security/STATE)-01" +%s) || return 1
  export CC_WRAPPER=$(command -v ccache || true) CCACHE_DIR=${AHL_AOSP_CCACHE:-$C/ccache-aosp} CCACHE_MAXSIZE=${AHL_AOSP_CCACHE_SIZE:-80G}
  # compiler check by content (clang is 3.6 MB, the rest in libclang-cpp): the cache serves other trees of the same sources too
  export CCACHE_COMPILERCHECK=content CCACHE_SLOPPINESS=time_macros,include_file_mtime,file_macro CCACHE_BASEDIR=/
}
keytext() {
  echo "lunch $LUNCH"; echo "targets $TARGETS"
  # pinned revision of every project; those of aosp/local_manifests are left out so the key is the same before and after sync_manifest
  (cd $X && HOME=$C/home $C/bin/repo manifest --no-local-manifests -r -o -) | grep -v -F -f <(local_projects | sed 's/ .*//; s/.*/ path="&"/')
  (cd $R && find aosp -type l -printf "%p %l\n" | LC_ALL=C sort)
  hashfiles aosp; hashfiles quirks -maxdepth 1 "(" -name "*.diff" -o -name "*.cpp" -o -name Android.bp ")"
}
# The projects of aosp/local_manifests: "PATH REVISION" each
local_projects() {
  cat $R/aosp/local_manifests/*.xml | tr '\n' ' ' | grep -oP '<project [^>]*>' | sed -E 's/.* path="([^"]+)".* revision="([0-9a-f]{40})".*/\1 \2/'
}
# The tree's non-AOSP projects: aosp/local_manifests is the tree's .repo/local_manifests; a project not at its pinned revision is synced (the build's
# only network step)
# A project the last series patched back to its HEAD, else repo refuses another revision; of the files a patch added those nobody changed since
# (apply_series refuses the others)
unpatch() {
  local p blob path
  grep -q -x -F "$1" $X-patched-projects 2> /dev/null && [ -e $X/$1/.git ] || return 0
  echo "patch: reset $1"; git -C $X/$1 checkout -q HEAD -- .
  while IFS=$'\t' read -r p blob path; do
    [ "$p" != "$1" ] || [ ! -f "$X/$p/$path" ] || [ "$(git -C $X/$p hash-object -- "$path")" != "$blob" ] || rm -f -- "$X/$p/$path"
  done < <(cat $X-series-added 2> /dev/null || true)
}
sync_manifest() {
  local p rev todo=
  mkdir -p $X/.repo/local_manifests
  rsync -rc --delete $R/aosp/local_manifests/ $X/.repo/local_manifests/
  while read -r p rev; do
    [ "$(git -C $X/$p rev-parse HEAD 2> /dev/null)" = "$rev" ] || todo="$todo $p"
  done < <(local_projects)
  [ -z "$todo" ] && return 0
  for p in $todo; do unpatch $p; done
  echo "manifest: sync$todo"
  (cd $X && HOME=$C/home $C/bin/repo sync -c --no-tags --force-sync -j1 $todo) || return 1
  while read -r p rev; do
    [ "$(git -C $X/$p rev-parse HEAD)" = "$rev" ] || { echo "manifest: $p is not at $rev"; return 1; }
  done < <(local_projects)
}
# The patches in the order they are applied, "PROJECT FILE" each: the security fixes month by month (aosp/security/YYYY-MM/series), ours, the quirks
all_series() {
  local s
  for s in $R/aosp/security/*/series $R/aosp/patches/series; do [ ! -f $s ] || awk -v d=${s%/series} 'NF {print $1, d "/" $2}' $s; done
  quirk_patches
}
# Bring the tree to "HEAD + our series" per project, rewriting only differing files (keeps mtimes). Projects another branch's series patched
# ($X-patched-projects) go back to HEAD.
# Files a patch added are untracked: $X-series-added ("PROJECT<tab>BLOB<tab>PATH") lists those the last series wrote; one that left the series and is
# not in HEAD is removed if unchanged, a hand-changed one is a conflict (nothing written, apply_series fails). Other untracked files stay.
apply_series() {
  local p f blob path g idx diff added=$X-series-added new=$X-series-added.$$ conflict= gone=
  local -A IDX=()
  local projects=$(all_series | awk '{print $1}' | sort -u)
  # the series into a temporary index per project; what it adds (not in HEAD) with its blob
  : > $new
  for p in $projects; do
    idx=$(mktemp) g="git -C $X/$p"; IDX[$p]=$idx
    GIT_INDEX_FILE=$idx $g read-tree HEAD \
      && GIT_INDEX_FILE=$idx $g apply --cached $(all_series | awk -v p=$p '$1==p {print $2}') \
      || { echo "patch: the series does not apply to $p"; rm -f ${IDX[@]} $new; return 1; }
    GIT_INDEX_FILE=$idx $g -c core.quotePath=false diff-index --cached --no-renames --diff-filter=A HEAD \
      | awk -F'\t' -v p=$p '{split($1, m, " "); print p "\t" m[4] "\t" $2}' >> $new
  done
  # the files of the last series that are not in this one
  while IFS=$'\t' read -r p blob path; do
    grep -q -x -F "$p"$'\t'"$blob"$'\t'"$path" $new && continue                        # still added, the same
    cut -f1,3 $new | grep -q -x -F "$p"$'\t'"$path" && continue                         # still added, another content: rewritten below
    [ -f "$X/$p/$path" ] || continue
    git -C $X/$p cat-file -e "HEAD:$path" 2> /dev/null && continue                     # in HEAD now: HEAD's file (below, or the reset)
    if [ "$(git -C $X/$p hash-object -- "$path")" = "$blob" ]; then gone+="$p"$'\t'"$path"$'\n'
    else conflict+="  $p/$path"$'\n'; fi
  done < <(cat $added 2> /dev/null || true)
  if [ -n "$conflict" ]; then
    echo "patch: conflict: files of a former series changed by hand (their patch is no longer in the series; keep or remove them by hand):"
    printf '%s' "$conflict"; rm -f ${IDX[@]} $new; return 1
  fi
  while IFS=$'\t' read -r p path; do
    [ -n "$p" ] || continue
    echo "patch: remove $p: $path (no longer in the series)"; rm -f -- "$X/$p/$path"
    [ "${path%/*}" = "$path" ] || (cd $X/$p && rmdir -p --ignore-fail-on-non-empty -- "${path%/*}")
  done <<< "$gone"
  mv $new $added
  { echo "$projects"; cat $X-patched-projects 2>/dev/null || true; } | sort -u > $X-patched-projects.$$
  mv $X-patched-projects.$$ $X-patched-projects
  for p in $(comm -13 <(echo "$projects") $X-patched-projects); do
    if [ -n "$(git -C $X/$p status --porcelain --untracked-files=no)" ]; then echo "patch: reset $p"; git -C $X/$p checkout -- .; fi
  done
  for p in $projects; do
    idx=${IDX[$p]} g="git -C $X/$p"
    diff=$(GIT_INDEX_FILE=$idx $g diff --name-only)
    [ -n "$diff" ] && { echo "patch: rewrite $p: $diff"; GIT_INDEX_FILE=$idx $g checkout-index -f -- $diff; }
    # files a patch deletes: in HEAD, not in the index
    GIT_INDEX_FILE=$idx $g diff-index --cached --no-renames --diff-filter=D --name-only -z HEAD | (cd $X/$p && xargs -0 -r rm -f --)
    rm -f $idx
  done
}
# Build check: no genrule of ours edits AOSP sources at build time (sed/awk/perl); changes to AOSP sources are patches (aosp/patches), hooks live in
# aosp/vendor/ahl
check_no_aosp_sed() {
  local bad p out re='(^|[^[:alnum:]_.-])(sed|awk|perl)([^[:alnum:]_-]|$)'
  bad=$(grep -rnE "$re" --include=Android.bp $R/aosp/vendor/ahl || true)$'\n'
  for p in $({ cat $R/aosp/patches/series; quirk_patches; } | awk '{print $1}' | sort -u); do   # ours alone
    out=$(git -C $X/$p diff -U0 HEAD -- '*.bp' | grep -E "^\+[^+].*$re" | sed "s|^|$p: |" || true)
    bad+="$out"$'\n'
  done
  [ -z "${bad//$'\n'/}" ] \
    || { echo "check_no_aosp_sed: a genrule edits AOSP sources at build time; make it a patch or a hook in aosp/vendor/ahl:"; echo "$bad" | head -20; return 1; }
}
# $X/vendor/ahl is exactly our aosp/vendor/ahl, and in it the quirks' sources: a module directory removed here leaves the tree too
sync_vendor() {
  mkdir -p $X/vendor/ahl
  rsync -rlc --delete --exclude=/webview/webview-*.apk --exclude=/quirks $R/aosp/vendor/ahl/ $X/vendor/ahl/
  rsync -rc --delete --delete-excluded --include='*.cpp' --include=Android.bp --exclude='*' $R/quirks/ $X/vendor/ahl/quirks/
  ( source $R/components/webview.sh; webview_apk $A_ISA )
}
build() {
  # the AOSP tree is shared by every build: patches, vendor sync, m and the output copy under one lock
  [ -n "${TREELOCK:-}" ] || tree_lock   # build's queue has taken it
  sync_manifest || return 1
  apply_series
  check_no_aosp_sed || return 1
  sync_vendor
  # FORCE_BUILD_LLVM_COMPONENTS builds the host's LLVM and clang from source since the prebuilts need libncurses.so.5 (llvm-rs-cc of
  # CtsRenderscriptTestCases runs on them). CC_WRAPPER (ccache, own cache dir and size) is part of Soong's analysis: every m in this tree must set the
  # same values (build --cts too, aosp_env).
  (cd $X && aosp_env && source build/envsetup.sh >/dev/null && lunch $LUNCH >/dev/null \
    && nice -n 19 ionice -c3 m -j$(aosp_jobs) $TARGETS) > $LOG.m 2>&1 || { tail -30 $LOG.m | grep -E 'FAILED|error' | head; return 1; }
  local cp="cp -a --reflink=auto"
  # compile-time classes (incl. @hide) and tools for our Java components
  mkdir -p $OUT/sdk
  $cp $X/$FRAMEWORK_CLASSES $OUT/sdk/framework-classes.jar
  $cp $X/$SERVICES_CLASSES $OUT/sdk/services-classes.jar
  $cp $X/prebuilts/sdk/37.2/public/android.jar $X/prebuilts/r8/r8.jar $OUT/sdk/
  # the modules' framework jars with their hidden API as their APEXes have them, kept with this build (the tree's shared out/ later holds another build's jars)
  $cp $X/$CONN_CLASSES $OUT/sdk/framework-connectivity.jar
  $cp $X/$CONNT_CLASSES $OUT/sdk/framework-connectivity-t.jar
  $cp $X/$WIFI_CLASSES $OUT/sdk/framework-wifi.jar
  lock_free $TREELOCK
}
