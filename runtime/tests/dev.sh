#!/bin/bash
# dev.sh: make-ahl dev without its builds: what it refuses, which files the channel keeps, and the upload, against a GitHub made up in a temporary directory: nothing is built or fetched, nothing leaves the machine.
# Needs git, curl, python3. The packages themselves: tests/packages/repositories.sh
R=$(cd "$(dirname "$0")/.." && pwd -P); W=$(mktemp -d); trap 'kill $WEB 2> /dev/null; rm -rf --one-file-system "$W"' EXIT
export HOME=$W/home XDG_RUNTIME_DIR=$W/run GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.org GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.org; mkdir -p -m 700 $HOME $XDG_RUNTIME_DIR
unset "${!AHL_@}"; O=$W/base/out RT=$W/src/runtime G=$W/gh FAILED=0 TAG=dev-builds; export AHL_BASE=$W/base AHL_SETTINGS=$W/none GH_DIR=$G
ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; FAILED=1; tail -20 $W/out | sed 's/^/     /'; }
passes() { local n=$1; shift; "$@" > $W/out 2>&1 && ok "$n" || bad "$n"; }
refuses() { local n=$1 w=$2; shift 2; if "$@" > $W/out 2>&1 || ! grep -q -- "$w" $W/out; then bad "$n"; else ok "$n"; fi; }   # NAME ITS-WORDS CMD...
mkdir -p $W/src $W/bin $W/www $G/$TAG $O; (cd $R && tar -c make-ahl build VERSION components data tools packaging appimage rust/Cargo.lock) | tar -x -C $W/src --one-top-level=runtime
git -C $W/src init -q; git -C $W/src add -A; git -C $W/src commit -qm t; M="bash $RT/make-ahl dev"
refuses "dev without keys" "which keys" $M
refuses "dev as a release" "is for a release" env AHL_RELEASE=1 $M
refuses "dev with some formats alone" "always all formats" $M --format deb
refuses "an upload of nothing" "make-ahl dev first" $M --upload

# gh, as far as the upload asks it: $G/TAG has the files; SLOW: the workflow does not publish
cat > $W/bin/gh <<'SH'
#!/bin/bash
echo "$*" >> $GH_DIR/log
case "$1 $2" in
  "api repos/Jimbambuli/ahl/commits/"*) [ -z "$UNPUSHED" ] || { echo "gh: No commit found" >&2; exit 1; };;
  *releases/latest) echo v2027.01.01;;
  *releases/tags/*) [ -d $GH_DIR/${2##*/} ] || exit 1; echo id-${2##*/};;
  "api --paginate") t=${3#*id-}; cd $GH_DIR/${t%%/*} && for f in *; do [ ! -f $f ] || echo "sha256:$(sha256sum < $f | cut -d' ' -f1) $f"; done;;
  "api -X") ;;
  "release create") mkdir $GH_DIR/$3;;
  "release upload") t=$3; shift 6; cp "$@" $GH_DIR/$t/;;
  "release delete-asset") rm $GH_DIR/$3/$4;;
  "workflow run") [ -n "$SLOW" ] || { rm -rf $GH_DIR/../www/dev; mkdir $GH_DIR/../www/dev; tar -xf $GH_DIR/dev-builds/ahl-dev-pages.tar -C $GH_DIR/../www/dev; };;
  *) exit 9;;
esac
SH
chmod 755 $W/bin/gh; export PATH=$W/bin:$PATH; rmdir $G/$TAG
python3 -I -u -m http.server --bind 127.0.0.1 --directory $W/www 0 > $W/web 2> /dev/null & WEB=$!; for i in $(seq 50); do grep -q port $W/web && break; sleep 0.1; done
export AHL_UPDATE_URL=http://127.0.0.1:$(sed -n 's/.* port \([0-9]*\) .*/\1/p' $W/web) AHL_DEV_WAIT=1
# build VERSION FILE...: what repositories and the AppImages' build leave, as dev_site puts it together; a name with a / is at that release already
build() {
  local v=$1 f a; shift; rm -rf $O/dev; mkdir -p $O/dev/{site,upload/$TAG} $W/base/work/dev; cp $W/www/dev/builds.txt $W/base/work/dev/ 2> /dev/null || : > $W/base/work/dev/builds.txt
  for f; do case $f in */*) echo "0  https://github.com/Jimbambuli/ahl/releases/download/$f";; *) echo $v > $O/dev/upload/$TAG/$f; echo "0  https://github.com/Jimbambuli/ahl/releases/download/$TAG/$f";; esac; done > $O/dev/site/packages.sha256
  for a in x86_64 aarch64; do for f in AppImage AppImage.asc AppImage.zsync; do echo $v $a > $O/ahl-$a.$f; done; done
  ( set -e; C=$W/base/work DEV_TAG=$TAG RELEASES=https://github.com/Jimbambuli/ahl/releases/download version=$v dev=$O/dev; dev_appimage() { echo ahl-$1-$2.AppImage; }; . $RT/packaging/dev.sh; dev_site ) || return
  echo $v > $O/dev/version; echo c0ffee > $O/dev/commit
}
there() { (cd $G/$TAG; ls | grep -v ^ahl-dev-pages); }; U="$M --upload"
passes "the first build: the release is made, the files and the site are there" eval 'build 1 core-1.deb system-1.apk ahl.db ahl.db.sig v9/fonts.deb && $U && there | grep -qx core-1.deb && grep -q "^1 core-1.deb" $W/www/dev/builds.txt'
passes "... a part that is at a release is none of its files" eval '! grep -q fonts $W/www/dev/builds.txt'
passes "... each AppImage under the name of its version, for both architectures" eval 'there | grep -qx ahl-1-x86_64.AppImage && there | grep -qx ahl-1-aarch64.AppImage.asc'
passes "... the packages are there before pacman's directory, that before the site" eval '[ "$(grep -nE "^release upload|^workflow" $G/log | sed "s/.*core-1.*/packages/; s/.*ahl.db .*/directory/; s/.*workflow.*/site/" | tr "\n" " ")" = "packages directory site " ]'
: > $G/log; passes "once more: nothing is sent" eval '$U && ! grep -q "^release upload" $G/log'
build 2 core-2.deb $TAG/system-1.apk ahl.db; refuses "the commit is not on GitHub" "push it first" env UNPUSHED=1 $U
refuses "the site does not get it" "nothing was removed" env SLOW=1 $U; passes "... and all of before is there" eval 'there | grep -qx core-1.deb'
passes "the second and the third build" eval '$U && build 3 core-3.deb $TAG/system-1.apk ahl.db && $U && there | grep -qx core-1.deb'
passes "the fourth: the first one's own files go" eval 'build 4 core-4.deb $TAG/system-1.apk ahl.db && $U && ! there | grep -qE "core-1|ahl-1-" && there | grep -qx core-2.deb'
passes "... what a later one names stays, and pacman's directory is the fourth's" eval 'there | grep -qx system-1.apk && [ "$(cat $G/$TAG/ahl.db)" = 4 ]'
passes "... three builds are named" eval '[ "$(cut -d" " -f1 $W/www/dev/builds.txt | uniq | tr "\n" " ")" = "2 3 4 " ]'
exit $FAILED
