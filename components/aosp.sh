# AOSP outputs for our own Java: the classes it is compiled against (framework and services with their hidden API, the
# public android.jar) and r8. Tree: $X (repo checkout, android16-qpr2-release) with the patches of aosp/patches/series and our
# modules in vendor/ahl (aosp/vendor/ahl); components/device.sh builds the device world in the same tree.
# Product: ahl_x86_64 (aosp/vendor/ahl/product), aosp_x86_64 without the device's 32-bit architecture.
DEPS=""
LUNCH=ahl_x86_64-bp4a-userdebug
PRODUCT_OUT=out/target/product/ahl_x86_64
# javac's class jars of framework-minus-apex and services, by their paths in the intermediates
FRAMEWORK_CLASSES=out/soong/.intermediates/frameworks/base/framework-minus-apex/android_common/combined/framework.jar
SERVICES_CLASSES=out/soong/.intermediates/frameworks/base/services/services/android_common/combined/services.jar
CONN_CLASSES=out/soong/.intermediates/packages/modules/Connectivity/framework/framework-connectivity.impl/android_common_apex31/combined/framework-connectivity.jar
CONNT_CLASSES=out/soong/.intermediates/packages/modules/Connectivity/framework-t/framework-connectivity-t.impl/android_common_apex31/jarjar/framework-connectivity-t.jar
WIFI_CLASSES=out/soong/.intermediates/packages/modules/Wifi/framework/framework-wifi.impl/android_common_apex31/jarjar/framework-wifi.jar
STORAGE_CLASSES=out/soong/.intermediates/vendor/ahl/storage/ahl.storage-V1-java/android_common/javac/ahl.storage-V1-java.jar
TARGETS="$FRAMEWORK_CLASSES $SERVICES_CLASSES $CONN_CLASSES $CONNT_CLASSES $WIFI_CLASSES $STORAGE_CLASSES"
# the jobs of an m: one per CPU, but no more than the free memory bears (about 3 GB a job: R8, metalava and javac take 3 to 4 GB
# each); the machine's other work (test worlds of other builds) keeps its memory, the kernel's OOM killer does not end the m
aosp_jobs() {
  local a; a=$(awk '/^MemAvailable:/ {print int($2 / 3145728)}' /proc/meminfo)
  [ "${a:-0}" -lt 2 ] && a=2; [ "$a" -gt "$(nproc)" ] && a=$(nproc); echo $a
}
# the environment of every m in the tree (FORCE_BUILD_LLVM_COMPONENTS: see build; CC_WRAPPER: ccache, if the machine has it)
aosp_env() {
  export HOME=$C/home XDG_CACHE_HOME=$C/home/.cache FORCE_BUILD_LLVM_COMPONENTS=true
  export CC_WRAPPER=$(command -v ccache || true) CCACHE_DIR=${AHL_AOSP_CCACHE:-$C/ccache-aosp} CCACHE_MAXSIZE=${AHL_AOSP_CCACHE_SIZE:-80G}
  # compiler check by content (clang is 3.6 MB, the rest in libclang-cpp): the cache serves other trees of the same sources too
  export CCACHE_COMPILERCHECK=content CCACHE_SLOPPINESS=time_macros,include_file_mtime,file_macro CCACHE_BASEDIR=/
}
keytext() {
  echo "lunch $LUNCH"; echo "targets $TARGETS"
  # pinned revision of every project; those of aosp/local_manifests are pinned there (hashfiles aosp below) and left out
  # here, so that the key is the same before and after sync_manifest
  (cd $X && HOME=$C/home $C/bin/repo manifest --no-local-manifests -r -o -) | grep -v -F -f <(local_projects | sed 's/ .*//; s/.*/ path="&"/')
  (cd $R && find aosp -type l -printf "%p %l\n" | LC_ALL=C sort)
  hashfiles aosp
}
# The projects of aosp/local_manifests: "PATH REVISION" each
local_projects() {
  cat $R/aosp/local_manifests/*.xml | tr '\n' ' ' | grep -oP '<project [^>]*>' | sed -E 's/.* path="([^"]+)".* revision="([0-9a-f]{40})".*/\1 \2/'
}
# The tree's projects that are not AOSP's: aosp/local_manifests is the tree's .repo/local_manifests, and a project that is
# not at its pinned revision is synced (the only step of a build that needs the network, once per revision)
sync_manifest() {
  local p rev todo=
  mkdir -p $X/.repo/local_manifests
  rsync -rc --delete $R/aosp/local_manifests/ $X/.repo/local_manifests/
  while read -r p rev; do
    [ "$(git -C $X/$p rev-parse HEAD 2> /dev/null)" = "$rev" ] || todo="$todo $p"
  done < <(local_projects)
  [ -z "$todo" ] && return 0
  echo "manifest: sync$todo"
  (cd $X && HOME=$C/home $C/bin/repo sync -c --no-tags --force-sync -j1 $todo) || return 1
  while read -r p rev; do
    [ "$(git -C $X/$p rev-parse HEAD)" = "$rev" ] || { echo "manifest: $p is not at $rev"; return 1; }
  done < <(local_projects)
}
# Bring the tree to "HEAD + our series" per project, rewriting only files that differ (keeps mtimes -> no needless rebuild).
# Projects another branch's series patched ($X-patched-projects, kept on the build machine) go back to HEAD.
# A file a patch adds is untracked in the tree: $X-series-added ("PROJECT<tab>BLOB<tab>PATH" each, kept on the build machine)
# holds those the last applied series wrote. One that has left the series (its patch or its whole project dropped) and is not
# in the project's HEAD either is removed while it is as the series wrote it, so a reused tree is the tree a fresh checkout
# gets; one changed by hand is a conflict: nothing is written, apply_series fails. Other untracked files are not ours and stay.
apply_series() {
  local p f blob path g idx diff added=$X-series-added new=$X-series-added.$$ conflict= gone=
  local -A IDX=()
  local projects=$(awk '{print $1}' $R/aosp/patches/series | sort -u)
  # the series into a temporary index per project; what it adds (not in HEAD) with its blob
  : > $new
  for p in $projects; do
    idx=$(mktemp) g="git -C $X/$p"; IDX[$p]=$idx
    GIT_INDEX_FILE=$idx $g read-tree HEAD \
      && GIT_INDEX_FILE=$idx $g apply --cached $(awk -v p=$p -v d=$R/aosp/patches '$1==p {print d "/" $2}' $R/aosp/patches/series) \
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
  { awk '{print $1}' $R/aosp/patches/series; cat $X-patched-projects 2>/dev/null || true; } | sort -u > $X-patched-projects.$$
  mv $X-patched-projects.$$ $X-patched-projects
  for p in $(comm -13 <(echo "$projects") $X-patched-projects); do
    if [ -n "$(git -C $X/$p status --porcelain --untracked-files=no)" ]; then echo "patch: reset $p"; git -C $X/$p checkout -- .; fi
  done
  for p in $projects; do
    idx=${IDX[$p]} g="git -C $X/$p"
    diff=$(GIT_INDEX_FILE=$idx $g diff --name-only)
    [ -n "$diff" ] && { echo "patch: rewrite $p: $diff"; GIT_INDEX_FILE=$idx $g checkout-index -f -- $diff; }
    rm -f $idx
  done
}
# Build check: no genrule of ours edits AOSP sources at build time (sed/awk/perl over them). Changes to AOSP sources are patches
# (aosp/patches), hooks live in aosp/vendor/ahl. Looks at our vendor Android.bp files and at the Android.bp lines our series added.
check_no_aosp_sed() {
  local bad p out re='(^|[^[:alnum:]_.-])(sed|awk|perl)([^[:alnum:]_-]|$)'
  bad=$(grep -rnE "$re" --include=Android.bp $R/aosp/vendor/ahl || true)$'\n'
  for p in $(awk '{print $1}' $R/aosp/patches/series | sort -u); do
    out=$(git -C $X/$p diff -U0 HEAD -- '*.bp' | grep -E "^\+[^+].*$re" | sed "s|^|$p: |" || true)
    bad+="$out"$'\n'
  done
  [ -z "${bad//$'\n'/}" ] || { echo "check_no_aosp_sed: a genrule edits AOSP sources at build time; make it a patch or a hook in aosp/vendor/ahl:"; echo "$bad" | head -20; return 1; }
}
# $X/vendor/ahl is exactly our aosp/vendor/ahl: a module directory removed here leaves the tree too
sync_vendor() {
  mkdir -p $X/vendor/ahl
  rsync -rlc --delete $R/aosp/vendor/ahl/ $X/vendor/ahl/
}
build() {
  # the AOSP tree is shared by every build of it: patches, vendor sync, m and the output copy under one lock
  [ -n "${TREELOCK:-}" ] || tree_lock   # build's queue has taken it
  sync_manifest || return 1
  apply_series
  check_no_aosp_sed || return 1
  sync_vendor
  # FORCE_BUILD_LLVM_COMPONENTS: AOSP's switch for the host's LLVM and clang from their sources instead of the SDK's prebuilt ones, which need
  # libncurses.so.5 (not on the build machine, not in the Flatpak runtime); llvm-rs-cc of CtsRenderscriptTestCases runs on them.
  # Every m in this tree sets it (build --cts too): another value makes Soong analyse everything again.
  # ccache for the C/C++ compiles (Soong's CC_WRAPPER, the settings of build/make/core/ccache.mk): a project that a series
  # change rewrites compiles from the cache when its content was built before. Own cache dir and size (not native's).
  # CC_WRAPPER is part of Soong's analysis: every m in this tree has to set the same value (build --cts too, aosp_env).
  (cd $X && aosp_env && source build/envsetup.sh >/dev/null && lunch $LUNCH >/dev/null \
    && nice -n 19 ionice -c3 m -j$(aosp_jobs) $TARGETS) > $LOG.m 2>&1 || { tail -30 $LOG.m | grep -E 'FAILED|error' | head; return 1; }
  local cp="cp -a --reflink=auto"
  # compile-time classes (incl. @hide) and tools for our Java components
  mkdir -p $OUT/sdk
  $cp $X/$FRAMEWORK_CLASSES $OUT/sdk/framework-classes.jar
  $cp $X/$SERVICES_CLASSES $OUT/sdk/services-classes.jar
  $cp $X/prebuilts/sdk/36/public/android.jar $X/prebuilts/r8/r8.jar $OUT/sdk/
  # the modules' framework jars with their hidden API as their APEXes have them (the broker: NetworkAgents, ahl.HostWifi), kept
  # with this build: the tree's out/ is shared and holds another build's jars later
  $cp $X/$CONN_CLASSES $OUT/sdk/framework-connectivity.jar
  $cp $X/$CONNT_CLASSES $OUT/sdk/framework-connectivity-t.jar
  $cp $X/$WIFI_CLASSES $OUT/sdk/framework-wifi.jar
  $cp $X/$STORAGE_CLASSES $OUT/sdk/ahl-storage.jar   # the broker's service ahl.storage, its stable AIDL's java backend
  lock_free $TREELOCK
}
