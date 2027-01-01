#!/bin/bash
# release.sh: make-ahl's checks of a release and the update site, on a made-up tree and OpenPGP key in a temporary directory: nothing is built or fetched.
# Needs gpg, git, python3 with yaml. What stays between two releases: both architectures, the AppImages' addresses, the keys, the state.
R=$(cd "$(dirname "$0")/.." && pwd -P); W=$(mktemp -d); trap 'kill $WEB 2> /dev/null; rm -rf --one-file-system "$W"' EXIT
export HOME=$W/home GNUPGHOME=$W/gpg XDG_RUNTIME_DIR=$W/run GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.org GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.org; mkdir -p -m 700 $HOME $GNUPGHOME $XDG_RUNTIME_DIR
unset "${!AHL_@}"; O=$W/base/out T=$W/base/work/tree-x86_64 RT=$W/src/runtime SA=$W/src/settings FAILED=0
ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; FAILED=1; sed 's/^/     /' $W/out; }
passes() { local n=$1; shift; "$@" > $W/out 2>&1 && ok "$n" || bad "$n"; }
refuses() { local n=$1 w=$2; shift 2; if "$@" > $W/out 2>&1 || ! grep -q -- "$w" $W/out; then bad "$n"; else ok "$n"; fi; }   # NAME ITS-WORDS CMD...

mkdir -p $W/src $SA/app; (cd $R && tar -c make-ahl VERSION components/arch.sh components/webview.sh components/version.sh components/commit data tools build packaging appimage/sources.sh) | tar -x -C $W/src --one-top-level=runtime
echo x > $SA/app/x; git -C $W/src init -q; git -C $W/src add -A; git -C $W/src commit -qm t; C=$(git -C $W/src rev-parse --short=12 HEAD)
gpg --batch -q --passphrase '' --quick-generate-key a rsa2048 sign never > /dev/null 2>&1; mkdir -p -m 700 $W/keys $W/keys/flatpak-repo; gpg --armor --export-secret-keys a > $W/keys/flatpak-repo/ahl-repo-private.asc
FPR=$(gpg --batch --with-colons --list-keys a 2> /dev/null | awk -F: '$1 == "fpr" {print $10; exit}')
V=$(cat $W/src/runtime/VERSION) DEV=2027.01.01-0943-a67ae30; export AHL_BASE=$W/base AHL_UPDATE_URL=https://example.net/ahl AHL_SETTINGS=$SA
mkdir -p $T/broker $T/data $O; echo $V > $T/data/version; echo "ro.ahl.build.runtime=$C" > $T/data/build.prop
zs() { printf 'zsync: 0.6.2\nFilename: ahl-%s.AppImage\nURL: %s\n\nbinary' $1 "https://github.com/Jimbambuli/ahl/releases/download/$2/ahl-$1.AppImage" > $O/ahl-$1.AppImage.zsync; }
page_files() { python3 -I - $O/pages <<'PY'
import os, re, sys
d = sys.argv[1]; s = open(d + '/index.html').read()
used = re.findall(r'(?:src|srcset|poster)="([^"]+)"|url\("([^"]+)"\)|<link rel="icon" href="([^"]+)"', s); used = {x for t in used for x in t if x and not re.fullmatch(r'video/[\w.-]+\.mp4', x)}   # (the workflow adds the videos)
bad = [x for x in used if ':' in x or not os.path.isfile(d + '/' + x)]
bad += [f for f in os.listdir(d + '/img') if 'img/' + f not in used and f != 'social.jpg'] + [x for x in ('img/social.jpg', 'fonts/OFL-NationalPark.txt', 'fonts/OFL-RedHat.txt') if not os.path.isfile(d + '/' + x)]
bad += ['a conflict of a merge'] if re.search(r'^(<<<<<<<|=======$|>>>>>>>)', s, re.M) else []
size = sum(os.path.getsize(d + '/img/' + f) for f in os.listdir(d + '/img'))
sys.exit('missing, unused or from elsewhere: %s' % bad if bad else 'pictures: %d bytes, more than 6 MB' % size if size > 6e6 else 0)
PY
}
zs x86_64 v$V
P="bash $RT/make-ahl pages"; site() { tar -tf $O/ahl-$V-pages.tar | sort; }

refuses "pages without arm64" "no .*ahl-aarch64.AppImage.zsync" $P
zs aarch64 v0.1; refuses "pages with the AppImage of another release" "not of the release v$V" $P
zs aarch64 v$V; echo $DEV > $T/data/version; refuses "pages of a development build" "no release" env AHL_RELEASE=1 $P; echo $V > $T/data/version
passes "pages of both" $P
passes "... the site has both architectures and both AppImages" eval '[ $(site | grep -cE "^\./ahl-(x86_64|aarch64)\.AppImage\.zsync$") = 2 ]'
passes "... and names both to a reader" eval 'grep -q ahl-aarch64.AppImage $O/pages/index.html && ! grep -qE "@[A-Z]+@|pending" $O/pages/index.html'
passes "... with the version and the files of the latest release" eval 'grep -q ">Version $V, " $O/pages/index.html && for a in x86_64 aarch64; do grep -q "href=\"https://github.com/Jimbambuli/ahl/releases/latest/download/ahl-$a.AppImage\"" $O/pages/index.html || exit 1; done'
passes "... every file the page names is there, and it loads nothing from elsewhere" page_files
version() { ( . $R/components/version.sh; R=$W/v; mkdir -p $R; echo $1 > $R/VERSION; AHL_RELEASE=1 ahl_version ); }
passes "a version by date, and the day's second" eval 'version 2028.02.29 && version 2028.02.29.1'
for x in 2026.13.01 2026.02.30 2026.12.30-0001 2026.12.30.0 2026.12.30.60 2026.12.30-0943-a67ae30 1.0.0-beta.2; do refuses "no version: $x" "is not YEAR.MONTH.DAY" version $x; done
# in development: of the commit alone, whatever VERSION says
at() { ( . $R/components/version.sh; R=$1; ahl_version ); }; commit() { GIT_COMMITTER_DATE="$1" git -C $W/v commit -q --allow-empty -m "$1"; }
mkdir -p $W/v/r/components; cp $R/components/commit $W/v/r/components/; cp $R/.gitattributes $W/v/r/; echo 2027.01.08 > $W/v/r/VERSION; : > $W/v/r/build; git -C $W/v init -q; git -C $W/v add -A; commit "2027-01-09 00:30 +0100"
s=2027.01.08-2330-$(git -C $W/v rev-parse HEAD | cut -c1-7)
passes "in development: the commit's time in UTC, and the commit" eval '[ "$(at $W/v/r)" = $s ]'
git -C $W/v archive HEAD r | tar -x -C $W --one-top-level=archive; passes "... from an archive of git's too" eval '[ "$(at $W/archive/r)" = $s ]'
echo x > $W/v/new; passes "... with a change that is not committed" eval '[ "$(at $W/v/r)" = $s-local ]'; rm $W/v/new
cp -r $W/v/r $W/copy; passes "... from sources without git" eval '[ "$(at $W/copy)" = 2027.01.08-0000-0000000-local ]'
commit "2027-01-09 01:30 +0100"; refuses "a release of a day before its commit's" "before the day of its commit, 2027-01-09" env AHL_RELEASE=1 bash -c ". $R/components/version.sh; R=$W/v/r; ahl_version"
# and every form of it in the same order: the last one of the kind before, then day by day
rising() {   # WHAT CMP FORM: CMP A B: is A older
  local a= b bad=; for b in 2026.12.31-0003 2027.01.01-0000-ffffff0 2027.01.01-0943-a67ae30 2027.01.01-2359-0000001 2027.01.01 2027.01.01.1 2027.01.01.2 2027.01.01.10 2027.01.02-0000-0a0b0c0 2027.01.02-0700-1234567 2027.02.01 2028.01.01; do
    b=$($3 $b); [ -z "$a" ] || { $2 $a $b && ! $2 $b $a; } || bad+=" $a,$b"; a=$b; done; echo "$bad"; [ -z "$bad" ]; }
. $R/components/version.sh; code() { [ $1 = 2026.12.31-0003 ] && echo 261231003 || ahl_version_code $1; }; fewer() { [ $1 -lt $2 ]; }; before() { [ $1 != $2 ] && [ "$(printf '%s\n' $1 $2 | sort -V | head -1)" = $1 ]; }
debian() { [ $1 = 2026.12.31-0003 ] && echo 2026.12.31.0003 || package_version deb $1; }
passes "each versionCode is higher than the one before" rising x fewer code
passes "each package's version is later, as sort -V has it" rising x before debian
passes "... a build with changes is later than its commit's" before $(debian $DEV) $(debian $DEV-local)
passes "the versionCode of a far day is below 2^31" eval '[ $(ahl_version_code 2099.12.31.59) -lt 2147483647 ]'

# the package sources go with the site, of this release only
mkdir -p $O/repositories/site/apt; echo "0  https://github.com/Jimbambuli/ahl/releases/download/v$V/a.deb" > $O/repositories/site/packages.sha256
passes "pages with the package sources" $P; passes "... they are in the site" eval 'site | grep -qx ./packages.sha256'
sed -i "s|/v$V/|/v0.1/|" $O/repositories/site/packages.sha256; refuses "pages with the package sources of another release" "not of the release v$V" $P
rm -r $O/repositories; passes "pages without package sources" $P

# the workflow's last look at what is published
cat > $W/step.py <<'PY'
import sys, yaml
print(next(s['run'] for s in yaml.safe_load(open(sys.argv[1]))['jobs']['publish']['steps'] if s.get('name') == sys.argv[2]))
PY
step() { python3 -I $W/step.py $RT/tools/github-pages.yml "$1"; }; step 'Nobody loses the updates' > $W/look.sh; step 'Every package the directories name is there' > $W/there.sh
mkdir -p $W/www $W/wf; cp -r $O/pages $W/www/ahl; cp -r $O/pages $W/wf/site
python3 -I -u -m http.server --bind 127.0.0.1 --directory $W/www 0 > $W/web 2> /dev/null & WEB=$!; for i in $(seq 50); do grep -q port $W/web && break; sleep 0.1; done
look() { (cd $W/wf && SITE_URL=http://127.0.0.1:$(sed -n 's/.* port \([0-9]*\) .*/\1/p' $W/web)/$1 bash -eo pipefail $W/look.sh); }
passes "the workflow: the same parts again" look ahl
passes "the workflow: the first time" look nothing
mkdir -p $W/www/ahl/apt/debian13; echo apt/debian13/InRelease > $W/www/ahl/directories.txt; refuses "the workflow: a package source gone" "missing in the new site: apt/debian13" look ahl
mkdir -p $W/wf/site/apt/debian13; echo x > $W/wf/site/apt/debian13/InRelease; passes "the workflow: the package source again" look ahl
mkdir -p $W/www/ahl/dev; echo rpm/fc45/repomd.xml > $W/www/ahl/dev/directories.txt; refuses "the workflow: the builds in development gone" "missing in the new site: dev/rpm/fc45" look ahl
mkdir -p $W/wf/site/dev/rpm/fc45; echo x > $W/wf/site/dev/rpm/fc45/repomd.xml; passes "the workflow: with them" look ahl
# GitHub's API: $W/gh/TAG has a line "STATE sha256:SUM NAME" for each file of the release
mkdir -p $W/bin $W/gh; cat > $W/bin/gh <<'SH'
#!/bin/bash
[ "$1" = api ] || exit 9; shift; [ "$1" != --paginate ] || shift; cd "$GH_FILES"
case $1 in
  repos/x/y/releases/tags/*) [ -f "${1##*/}" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }; echo "id-${1##*/}";;
  repos/x/y/releases/id-*/assets*) t=${1#*/id-}; awk '{printf "%s{\"state\":\"%s\",\"digest\":\"%s\",\"name\":\"%s\"}", (NR > 1 ? "," : "["), $1, $2, $3} END {print "]"}' "${t%%/*}" | jq -r "$3";;
  *) exit 9;;
esac
SH
chmod 755 $W/bin/gh; there() { (cd $W/wf && rm -f there there.sorted && PATH=$W/bin:$PATH GH_FILES=$W/gh GITHUB_REPOSITORY=x/y bash -eo pipefail $W/there.sh); }
passes "the workflow: a site without package sources" there
sum() { printf '%064d' $1; }; at() { echo "$(sum $1)  https://github.com/x/y/releases/download/$2"; }
{ at 1 v1/ahl-system.deb; at 2 v2/ahl-core.deb; at 3 v2/ahl.db; } > $W/wf/site/packages.sha256
echo "uploaded sha256:$(sum 1) ahl-system.deb" > $W/gh/v1; printf '%s\n' "uploaded sha256:$(sum 2) ahl-core.deb" "uploaded sha256:$(sum 3) ahl.db" "uploaded null old" > $W/gh/v2
passes "the workflow: the packages are there, one still at the release before" there
sed -i 's/0002 ahl-core/0009 ahl-core/' $W/gh/v2; refuses "the workflow: another package at the address" "v2/ahl-core.deb" there
sed -i '/ahl-core/d' $W/gh/v2; refuses "the workflow: a package not uploaded" "v2/ahl-core.deb" there
echo "starter sha256:$(sum 2) ahl-core.deb" >> $W/gh/v2; refuses "the workflow: a package half uploaded" "v2/ahl-core.deb" there
sed -i '/ahl-core/d' $W/gh/v2; echo "uploaded sha256:$(sum 2) ahl-core.deb" >> $W/gh/v2; at 4 dev-builds/ahl-core.rpm > $W/wf/site/dev/packages.sha256; echo "uploaded sha256:$(sum 5) ahl-core.rpm" > $W/gh/dev-builds
refuses "the workflow: another package of a build in development" "dev-builds/ahl-core.rpm" there; echo "uploaded sha256:$(sum 4) ahl-core.rpm" > $W/gh/dev-builds; passes "the workflow: the packages of both" there
rm $W/gh/v1; refuses "the workflow: a release that is a draft or gone" "no published release v1" there; rm $W/wf/site/packages.sha256
rm $W/wf/site/ahl-aarch64.AppImage.zsync; refuses "the workflow: arm64 gone" "missing in the new site: .*aarch64" look ahl

# package: one state, the known keys
bash $RT/make-ahl keys $W/keys > $W/made 2>&1   # (the rest of them)
mkdir -p $W/base/tools/android-sdk/build-tools/35.0.0; A=$W/base/tools/android-sdk/build-tools/35.0.0/aapt2
fake() { printf '#!/bin/bash\ncase "$*" in *badging*) echo "package: name='"'x' versionName='%s'"'";; *resources*) printf "    resource 0x7f130000 string/build_commit\\n      () \\"%s\\"\\n";; esac\n' "$1" "$2" > $A; chmod 755 $A; }
echo apk > $O/ahl-settings.apk; K="env AHL_RELEASE=1 AHL_RELEASE_PINNED=1 bash $RT/make-ahl package --keys $W/keys"
fake $V $C; echo $DEV > $T/data/version; refuses "a release of a development build" "is AHL $DEV" $K; echo $V > $T/data/version
echo ro.ahl.build.runtime=000000000000 > $T/data/build.prop; refuses "a release of another commit's tree" "built from 000000000000" $K; echo "ro.ahl.build.runtime=$C" > $T/data/build.prop
fake 0.1 $C; refuses "a release with AHL Settings of another version" "not of the version $V" $K
fake $V 000000000000; refuses "a release with AHL Settings of another commit" "built from 000000000000" $K
fake $V $C; echo y >> $SA/app/x; refuses "a release with uncommitted changes" "uncommitted" $K; git -C $W/src checkout -q -- .
refuses "one state: goes on to the next check" "the WebView in" $K
sed -n '/^update_key() {/,/^}/p;/^ended() {/,/^}/p;/^ends() /p;/^gnupg_end() /p;/^die() /p;/^say() /p;/^KNOWN_KEYS=/p' $RT/make-ahl > $W/rk.sh
key() { ( set -e; R=$RT; . $W/rk.sh; AHL_RELEASE=1 AHL_KEYS=$W/keys; update_key ); }
refuses "a release with an update key that is not named" "${FPR,,} updates" key
echo "${FPR,,} updates" >> $RT/data/release-keys.txt; passes "... with the one that is" key

# the keys: one directory or file, asked for before anything is built, nothing of them left
Z="bash $RT/make-ahl repositories"; pass="--keys-password-file $W/pass"; echo secret-of-the-test > $W/pass; memory() { ls -d $XDG_RUNTIME_DIR/ahl-keys* /dev/shm/ahl-keys* 2> /dev/null; }
passes "the keys are made once, each" eval '[ "$(grep -c ^made: $W/made)" = 12 ] && sha256sum $(find $W/keys -type f) > $W/sums && bash $RT/make-ahl keys $W/keys && sha256sum -c --quiet $W/sums'
passes "packed in one file, encrypted" eval 'bash $RT/make-ahl keys $W/keys --pack $W/keys.gpg $pass && [ "$(stat -c %a $W/keys.gpg)" = 600 ] && ! grep -aq PRIVATE $W/keys.gpg'
passes "... and not over another one" eval '! bash $RT/make-ahl keys $W/keys --pack $W/keys.gpg $pass'
refuses "... used by it: goes on to the next check" "uncommitted changes" ${K%/keys}/keys.gpg $pass
passes "... and nothing of it is left" eval '[ -z "$(memory)" ]'
echo other > $W/pass2; refuses "another password" "another password" $Z --keys $W/keys.gpg --keys-password-file $W/pass2
refuses "no directory" "there is no $W/none" $Z --keys $W/none
chmod 755 $W/keys; refuses "keys that others may read" "its owner alone" $Z --keys $W/keys; chmod 700 $W/keys
mv $W/keys/settings/ahl-settings.p12 $W/; refuses "a missing key, before the build" "missing:settings/ahl-settings.p12" bash $RT/make-ahl build --keys $W/keys; mv $W/ahl-settings.p12 $W/keys/settings/
refuses "signing without keys" "which keys" bash $RT/make-ahl sign
passes "nothing is left after a refusal either" eval '[ -z "$(memory)" ]'
# ended while the keys lie in memory
mkdir -p $W/slow; printf '#!/bin/bash\nls -d %s/ahl-keys*/keys/world /dev/shm/ahl-keys*/keys/world > %s/seen 2> /dev/null\nsleep 20\n' $XDG_RUNTIME_DIR $W > $W/slow/python3; chmod 755 $W/slow/python3
cut_off() { local p; PATH=$W/slow:$PATH timeout -s INT 6 bash $RT/make-ahl check --keys $W/keys.gpg $pass; sleep 0.3; [ -s $W/seen ] && [ -z "$(memory)" ]; }
passes "... nor after it was ended" cut_off
exit $FAILED
