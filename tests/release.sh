#!/bin/bash
# release.sh: make-ahl's checks of a release and the update site, on a made-up tree, repository and OpenPGP key in a temporary directory: nothing is built or fetched.
# Needs flatpak, ostree, gpg, git, python3 with yaml. What stays between two releases: both architectures, the AppImages' addresses, the keys, the state.
R=$(cd "$(dirname "$0")/.." && pwd -P); W=$(mktemp -d); trap 'kill $WEB 2> /dev/null; rm -rf --one-file-system "$W"' EXIT
export HOME=$W/home GNUPGHOME=$W/gpg XDG_RUNTIME_DIR=$W/run GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.org GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.org; mkdir -p -m 700 $HOME $GNUPGHOME $XDG_RUNTIME_DIR
unset "${!AHL_@}"; ID=io.github.Jimbambuli.AHL O=$W/base/out T=$W/base/work/tree-x86_64 RT=$W/src/runtime SA=$W/src/settings FAILED=0
ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; FAILED=1; sed 's/^/     /' $W/out; }
passes() { local n=$1; shift; "$@" > $W/out 2>&1 && ok "$n" || bad "$n"; }
refuses() { local n=$1 w=$2; shift 2; if "$@" > $W/out 2>&1 || ! grep -q -- "$w" $W/out; then bad "$n"; else ok "$n"; fi; }   # NAME ITS-WORDS CMD...

mkdir -p $W/src $SA/app; (cd $R && tar -c make-ahl VERSION components/arch.sh components/webview.sh data tools flatpak/$ID.yml) | tar -x -C $W/src --one-top-level=runtime
echo x > $SA/app/x; git -C $W/src init -q; git -C $W/src add -A; git -C $W/src commit -qm t; C=$(git -C $W/src rev-parse --short=12 HEAD)
gpg --batch -q --passphrase '' --quick-generate-key a rsa2048 sign never > /dev/null 2>&1; gpg --armor --export-secret-keys a > $W/a.asc
FPR=$(gpg --batch --with-colons --list-keys a 2> /dev/null | awk -F: '$1 == "fpr" {print $10; exit}')
V=$(cat $R/VERSION); export AHL_BASE=$W/base AHL_REPO_KEY=$W/a.asc AHL_SETTINGS=$SA
mkdir -p $T/broker $T/data $O; echo $V > $T/data/version; echo "ro.ahl.build.runtime=$C" > $T/data/build.prop
app() {   # ARCH VERSION: the app of that architecture in out/repo
  local d=$W/app-$1; mkdir -p $d/files $d/export; echo $2 > $d/files/version
  printf '[Application]\nname=%s\nruntime=org.freedesktop.Platform/%s/26.08\nsdk=org.freedesktop.Sdk/%s/26.08\n' $ID $1 $1 > $d/metadata
  flatpak build-export --arch=$1 --gpg-sign=$FPR --gpg-homedir=$GNUPGHOME $O/repo $d stable > $W/export 2>&1 || { cat $W/export; exit 1; }
}
zs() { printf 'zsync: 0.6.2\nFilename: ahl-%s.AppImage\nURL: %s\n\nbinary' $1 "https://github.com/Jimbambuli/ahl/releases/download/$2/ahl-$1.AppImage" > $O/ahl-$1.AppImage.zsync; }
# a package's files as repo_files writes them
sed -n '/^repo_files() {/,/^}/p' $RT/make-ahl > $W/rf.sh
files() { ( FB_GPG_PUBLIC=$W/pub; gpg --export a > $FB_GPG_PUBLIC; FB_REPO_URL=https://example.net/ahl/repo BR=stable FLATHUB=https://dl.flathub.org/repo/flathub.flatpakrepo; . $W/rf.sh; repo_files ); }
sed -n '/^version_name() /p' $RT/make-ahl > $W/vn.sh
page_files() { python3 -I - $O/pages <<'PY'
import os, re, sys
d = sys.argv[1]; s = open(d + '/index.html').read()
used = re.findall(r'(?:src|srcset|poster)="([^"]+)"|url\("([^"]+)"\)|<link rel="icon" href="([^"]+)"', s); used = {x for t in used for x in t if x}
bad = [x for x in used if ':' in x or not os.path.isfile(d + '/' + x)]
bad += [f for f in os.listdir(d + '/img') if 'img/' + f not in used and f != 'social.jpg'] + [x for x in ('img/social.jpg', 'fonts/OFL-NationalPark.txt', 'fonts/OFL-RedHat.txt') if not os.path.isfile(d + '/' + x)]
size = sum(os.path.getsize(d + '/img/' + f) for f in os.listdir(d + '/img'))
sys.exit('missing, unused or from elsewhere: %s' % bad if bad else 'pictures: %d bytes, more than 6 MB' % size if size > 6e6 else 0)
PY
}
app x86_64 1; files; zs x86_64 v$V; zs aarch64 v$V
P="bash $RT/make-ahl pages"; site() { tar -tf $O/ahl-$V-pages.tar | sort; }

refuses "pages without arm64" "has no aarch64" $P
app aarch64 1; rm $O/ahl-aarch64.AppImage.zsync; refuses "pages without arm64's AppImage" "no .*ahl-aarch64.AppImage.zsync" $P
zs aarch64 v0.1; refuses "pages with the AppImage of another release" "not of the release v$V" $P
zs aarch64 v$V; echo $V-dev+1 > $T/data/version; refuses "pages of a development build" "no release" $P; echo $V > $T/data/version
passes "pages of both" $P
passes "... the site has both architectures and both AppImages" eval '[ $(site | grep -cE "^\./(repo/refs/heads/app/'$ID'/(x86_64|aarch64)/stable|ahl-(x86_64|aarch64)\.AppImage\.zsync)$") = 4 ]'
passes "... and names both to a reader" eval 'grep -q ahl-aarch64.flatpak $O/pages/index.html && ! grep -qE "@[A-Z]+@|pending" $O/pages/index.html'
passes "... with the version's name and the release's files" eval 'grep -q ">1.0 Beta 1, " <(sed "s/$(. $W/vn.sh; version_name $V), /1.0 Beta 1, /" $O/pages/index.html) && for a in x86_64 aarch64; do for f in flatpak AppImage; do grep -q "href=\"https://github.com/Jimbambuli/ahl/releases/download/v$V/ahl-$a.$f\"" $O/pages/index.html || exit 1; done; done'
passes "... every file the page names is there, and it loads nothing from elsewhere" page_files
passes "names of versions" eval '. $W/vn.sh; [ "$(for v in 1.0.0-beta.1 1.0.0-rc.2 1.0.0 1.0.1 1.10.0; do version_name $v; done | paste -sd,)" = "1.0 Beta 1,1.0 RC 2,1.0,1.0.1,1.10" ]'
old=$(cat $O/repo/refs/heads/app/$ID/aarch64/stable); app x86_64 2; passes "a second release of x86_64 alone" $P
passes "... leaves arm64 as it was" eval '[ "$(cat $O/pages/repo/refs/heads/app/$ID/aarch64/stable)" = '$old' ] && ostree --repo=$O/pages/repo fsck -q'

# the workflow's last look at what is published
python3 -I - $RT/tools/github-pages.yml > $W/look.sh <<'PY'
import sys, yaml
print(next(s['run'] for s in yaml.safe_load(open(sys.argv[1]))['jobs']['publish']['steps'] if s.get('name') == 'Nobody loses the updates'))
PY
mkdir -p $W/www $W/wf; cp -r $O/pages $W/www/ahl; cp -r $O/pages $W/wf/site
python3 -I -u -m http.server --bind 127.0.0.1 --directory $W/www 0 > $W/web 2> /dev/null & WEB=$!; for i in $(seq 50); do grep -q port $W/web && break; sleep 0.1; done
look() { (cd $W/wf && SITE_URL=http://127.0.0.1:$(sed -n 's/.* port \([0-9]*\) .*/\1/p' $W/web)/$1 bash -eo pipefail $W/look.sh); }
passes "the workflow: the same parts again" look ahl
passes "the workflow: the first time" look nothing
rm $W/wf/site/repo/refs/heads/app/$ID/aarch64/stable; refuses "the workflow: arm64 gone" "missing in the new site: .*aarch64" look ahl

# package: one state, the known keys
mkdir -p $W/keys $W/base/tools/android-sdk/build-tools/35.0.0; A=$W/base/tools/android-sdk/build-tools/35.0.0/aapt2
fake() { printf '#!/bin/bash\ncase "$*" in *badging*) echo "package: name='"'x' versionName='%s'"'";; *resources*) printf "    resource 0x7f130000 string/build_commit\\n      () \\"%s\\"\\n";; esac\n' "$1" "$2" > $A; chmod 755 $A; }
echo apk > $O/ahl-settings.apk; K="env AHL_RELEASE=1 AHL_RELEASE_PINNED=1 AHL_SIGN_KEYS=$W/keys bash $RT/make-ahl package"
fake $V $C; echo $V-dev+1 > $T/data/version; refuses "a release of a development build" "is AHL $V-dev+1" $K; echo $V > $T/data/version
echo ro.ahl.build.runtime=000000000000 > $T/data/build.prop; refuses "a release of another commit's tree" "built from 000000000000" $K; echo "ro.ahl.build.runtime=$C" > $T/data/build.prop
fake 0.1 $C; refuses "a release with AHL Settings of another version" "not of the version $V" $K
fake $V 000000000000; refuses "a release with AHL Settings of another commit" "built from 000000000000" $K
fake $V $C; echo y >> $SA/app/x; refuses "a release with uncommitted changes" "uncommitted" $K; git -C $W/src checkout -q -- .
refuses "one state: goes on to the next check" "the WebView in" $K
sed -n '/^repo_key() {/,/^}/p;/^repo_key_end() {/,/^}/p;/^die() /p;/^say() /p;/^KNOWN_KEYS=/p' $RT/make-ahl > $W/rk.sh
key() { ( set -e; R=$RT; . $W/rk.sh; AHL_RELEASE=1 AHL_REPO_URL=https://example.net/repo; repo_key ); }
refuses "a release with a repository key that is not named" "${FPR,,} repository" key
echo "${FPR,,} repository" >> $RT/data/release-keys.txt; passes "... with the one that is" key
exit $FAILED
