#!/bin/bash
# build.sh TREE WORK [BRANCH]: io.github.Jimbambuli.AHL from a build tree (parts may be links into build's store), installed into the user installation as BRANCH (default master), and a bundle WORK/ahl-ARCH.flatpak (not with FP_NO_BUNDLE=1). The tree is copied to WORK/tree with only its own links resolved: the device world inside keeps its absolute links into /system and /apex, which `tar -ch` would lose.
#   env FB_ARCH: the tree's architecture (default: this machine's); another one's SDK runs with qemu-user (binfmt_misc)
#   FB_STARTER: the starter app's APK (the manifest's starter/, else the tree's); FB_OPTS: extra flatpak-builder options (LXC: --disable-rofiles-fuse);
#   FB_STATE, FB_REPO: flatpak-builder's state dir and OSTree repo outside WORK, kept between builds (default WORK/state, WORK/repo); FB_NO_INSTALL=1: only the repo, not the user installation
#   FB_GPG_KEY, FB_GPG_HOME: the repository signed with this key of this GnuPG home (docs/signing.md); FB_REPO_URL, FB_GPG_PUBLIC: the address of the repository and its public key, which the bundle names for updates
#   FB_TRACES=stop|warn, FB_TRACE_PATHS: paths and names of this machine looked for in the finished Flatpak (tools/buildpaths.py); stop: a finding ends the build before anything is signed or bundled
set -e
ARCH=${FB_ARCH:-$(uname -m)}
T=$(readlink -f $1); WK=$(mkdir -p $2 && readlink -f $2); BR=${3:-master}; F=$(cd $(dirname $0) && pwd -P); ID=io.github.Jimbambuli.AHL
for d in broker own data device venus; do [ -d $T/$d ] || { echo "tree: $d missing"; exit 2; }; done
[ -s $T/data/version ] || { echo "tree: data/version missing (build writes it)"; exit 2; }
C=$WK/tree; [ "$T" != "$C" ] || { echo "tree: not WORK/tree itself"; exit 2; }; rm -rf $C; mkdir -p $C
for e in $T/*; do n=${e##*/}; if [ -d $e ]; then mkdir -p $C/$n && cp -a --reflink=auto $(readlink -f $e)/. $C/$n/; else cp -L $e $C/$n; fi; done
[ -n "$FB_STARTER" ] && mkdir -p $C/starter && cp $FB_STARTER $C/starter/ahl-settings.apk
INST=--install; [ -n "$FB_NO_INSTALL" ] && INST=
S=$WK/stage; mkdir -p $S/src; ST=${FB_STATE:-$WK/state}; RP=${FB_REPO:-$WK/repo}; mkdir -p $ST
cp $F/$ID.yml $F/$ID.metainfo.xml $F/$ID.desktop $F/$ID.svg $F/$ID-symbolic.svg $S/; cp $F/src/hostlibs.sh $F/src/ahl.sh $F/src/ahl-box.sh $S/src/
mkdir -p $S/licenses; cp $F/../tools/licenses.py $F/../data/licenses.txt $F/../aosp/vendor/ahl/LICENSE $S/licenses/; cp $F/licenses-README $S/licenses/README
sed -i "s|@VERSION@|$(cat $C/data/version)|" $S/$ID.metainfo.xml   # the tree's version (build: VERSION)
ln -sfn $C $S/tree
# flatpak-builder from the distribution, else Flathub's org.flatpak.Builder (flatpak install --user flathub org.flatpak.Builder); the Builder app has its own XDG_DATA_HOME, so it is pointed to the user's installation, where the Sdk and the Platform are
FPB=(flatpak-builder); command -v flatpak-builder > /dev/null || FPB=(flatpak run --env=FLATPAK_USER_DIR=${XDG_DATA_HOME:-$HOME/.local/share}/flatpak org.flatpak.Builder)
t=$(date +%s)
"${FPB[@]}" --arch=$ARCH --user --force-clean $FB_OPTS --default-branch=$BR --repo=$RP $INST --state-dir=$ST $WK/build $S/$ID.yml
python3 -I $F/../tools/abis.py $WK/build/files --arch $ARCH || { echo "build.sh: code that is not 64-bit" >&2; exit 1; }   # with AHL Settings
if [ -n "$FB_TRACES" ]; then
  python3 -I $F/../tools/buildpaths.py $WK/build/files $WK/build/export $WK/build/metadata $(printf ' --path %s' $FB_TRACE_PATHS) || [ $FB_TRACES = warn ] || { echo "build.sh: traces of the build machine: not a release" >&2; exit 1; }
fi
# signed by the host's flatpak: org.flatpak.Builder does not see a GnuPG home in /tmp
if [ -n "$FB_GPG_KEY" ]; then
  GPG=(--gpg-sign=$FB_GPG_KEY --gpg-homedir=$FB_GPG_HOME)
  for r in $(cd $RP/refs/heads && find app runtime -type f -path "*/$BR" 2> /dev/null); do
    IFS=/ read -r k n a _ <<< "$r"; K=; [ $k = app ] || K=--runtime
    # a head that is the same as in the last run is signed already
    o=$(flatpak build-sign $K --arch=$a "${GPG[@]}" $RP $n $BR 2>&1) || [[ $o == *already*signed* ]] || { echo "$o" >&2; exit 1; }
  done
  flatpak build-update-repo --title=AHL --default-branch=$BR "${GPG[@]}" $RP
fi
b=$(date +%s)
[ -n "$FP_NO_BUNDLE" ] && { echo "build $((b-t)) s"; exit 0; }
flatpak build-bundle --arch=$ARCH ${FB_REPO_URL:+--repo-url=$FB_REPO_URL --runtime-repo=https://dl.flathub.org/repo/flathub.flatpakrepo} ${FB_GPG_PUBLIC:+--gpg-keys=$FB_GPG_PUBLIC} $RP $WK/ahl-$ARCH.flatpak $ID $BR
e=$(date +%s); echo "build $((b-t)) s, bundle $((e-b)) s, $(stat -c %s $WK/ahl-$ARCH.flatpak) bytes"
