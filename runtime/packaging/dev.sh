# dev.sh: (sourced by make-ahl) make-ahl dev: a build in development for those who try it, from a commit. Its files are at one release on GitHub, DEV_TAG, a pre-release that stays and whose files come and go; what
# finds them, the directories of the package managers and the AppImages' .zsync, lies below /dev of the update site. Everything is signed with the keys of a release. Results, in out/dev:
#   upload/DEV_TAG    the files that are new; a part that is as it was keeps its file and address, be it at a release or of a build before (packaging/repositories.sh)
#   ahl-dev-pages.tar the site's directory dev, which the workflow "Publish updates" puts into the site (tools/github-pages.yml); in it builds.txt: "VERSION FILE", which files the last three builds name

dev_command() {   # [--upload]
  local dev=$O/dev version a
  case $1 in --upload) dev_upload; return;; "") ;; *) die "dev [--upload]";; esac
  [ "${AHL_RELEASE:-}" != 1 ] || die "dev: AHL_RELEASE=1 is for a release"
  [ -z "${FORMATS:-}" ] || die "dev: always all formats, who tries it has any of them"
  [ -n "${AHL_KEYS:-}" ] || die "dev: which keys? --keys DIR or FILE (docs/signing.md)"
  [ $(uname -m) = x86_64 ] || die "dev: both architectures are built on an x86_64 machine"
  all_there packages repositories || exit 1
  export AHL_UPDATE_URL=${AHL_UPDATE_URL:-$PAGES} AHL_TAG=$DEV_TAG AHL_CHANNEL=dev
  . $R/packaging/build.sh; . $R/packaging/repositories.sh; . $R/components/version.sh
  version=$(ahl_version) || exit 1
  [[ $version != *-local ]] || die "dev: changes that are in no commit, here or in AHL Settings: nobody could tell what was tried"
  mkdir -p $C/dev; from_site builds.txt $C/dev/builds.txt $(update_site)
  ! grep -q "^$version " $C/dev/builds.txt || die "dev: $version is published already"
  dev_build
  dev_pack
  repositories
  dev_site
  git -C $R rev-parse HEAD > $dev/commit; echo $version > $dev/version
  BUILT=": AHL $version, $(du -shc $dev/upload/$DEV_TAG | tail -1 | cut -f1) to upload: make-ahl dev --upload"
}
# (the functions below: with the variables of dev_command)
dev_says() { local a=$1; shift; "$@" 2>&1 | sed -u "s/^/$a: /"; }   # ARCH COMMAND...
# AHL starts without a desktop or a graphics card and runs an app: on any machine that builds it. arm64's only builds
dev_build() {
  local a
  for a in x86_64 aarch64; do
    apart dev_says $a env AHL_LOG=${AHL_LOG:-$C/log/build}/$a bash $R/build --arch $a $([ $a = $(uname -m) ] && echo --parts headless || echo --no-smoke)
  done
  joined || die "dev: not built, or it does not start"
  settings_app
}
dev_pack() {
  local a
  for a in x86_64 aarch64; do apart dev_says $a dev_packages $a; apart dev_says $a bash $R/make-ahl --arch $a package; done
  joined || die "dev: not packed"
}
dev_packages() { bash $R/make-ahl --arch $1 android && bash $R/make-ahl --arch $1 packages; }
dev_site() {
  local a f site=$dev/site up=$dev/upload/$DEV_TAG before
  for a in x86_64 aarch64; do
    f=$(dev_appimage $version $a); cp --reflink=auto $O/ahl-$a.AppImage $up/$f; cp $O/ahl-$a.AppImage.asc $up/$f.asc; cp $O/ahl-$a.AppImage.zsync $site/
    (cd $up; sha256sum $f $f.asc) | sed "s|  |  $RELEASES/$DEV_TAG/|" >> $site/packages.sha256
  done
  # a directory somebody read before this build finds its files still: those of the last three builds stay (pacman's directory lies beside them and is always the newest)
  before=" $(cut -d' ' -f1 $C/dev/builds.txt | uniq | tail -n 2 | tr '\n' ' ')"
  { while read -r a f; do [[ $before != *" $a "* ]] || echo "$a $f"; done < $C/dev/builds.txt
    sed -n "s|.*  $RELEASES/$DEV_TAG/||p" $site/packages.sha256 | grep -vE '\.db(\.sig)?$' | sed "s/^/$version /"; } > $site/builds.txt
  for f in $O/released/$DEV_TAG/*; do grep -qF " ${f##*/}" $site/builds.txt || rm -f $f; done
  tar -C $site --sort=name --owner=0 --group=0 --numeric-owner --mode=u=rwX,go=rX -cf $dev/ahl-dev-pages.tar .
  (cd $dev && sha256sum ahl-dev-pages.tar > ahl-dev-pages.tar.sha256)
}

# --- upload, in this order: the files, pacman's directory beside them, the site; what no directory names any more goes last. It can be run again: what is there is not sent once more
dev_upload() {
  local dev=$O/dev repo=${RELEASES#*://*/} version commit f n there= new=() last=() i site
  repo=${repo%/releases/download} site=${AHL_UPDATE_URL:-$PAGES}; site=${site%/}/dev
  command -v gh > /dev/null || die "dev: gh, the command of GitHub, is missing"
  [ -f $dev/version ] || die "dev: nothing in $dev: make-ahl dev first"
  read -r version < $dev/version; read -r commit < $dev/commit
  gh api "repos/$repo/commits/$commit" --jq .sha > /dev/null || die "dev: GitHub does not have the commit $commit: push it first, what is published needs its source"
  gh api "repos/$repo/releases/tags/$DEV_TAG" --jq .id > /dev/null 2>&1 \
    || gh release create $DEV_TAG --repo $repo --prerelease --latest=false --target $commit --title "Builds in development" --notes "For those who try AHL before a release: docs/testing.md"
  there=$(dev_there)
  for f in $dev/upload/$DEV_TAG/* $dev/ahl-dev-pages.tar{,.sha256}; do
    [[ $there$'\n' != *"sha256:$(sha256sum < $f | cut -d' ' -f1) ${f##*/}"$'\n'* ]] || continue
    case $f in *.db|*.db.sig|*/ahl-dev-pages.tar*) last+=($f);; *) new+=($f);; esac
  done
  [ ${#new[@]} = 0 ] || gh release upload $DEV_TAG --repo $repo --clobber "${new[@]}" || die "dev: not uploaded: again"
  [ ${#last[@]} = 0 ] || gh release upload $DEV_TAG --repo $repo --clobber "${last[@]}" || die "dev: not uploaded: again"
  gh api -X PATCH "repos/$repo/git/refs/tags/$DEV_TAG" -f sha=$commit -F force=true > /dev/null || die "dev: the tag $DEV_TAG is not at $commit"
  gh workflow run pages.yml --repo $repo -f tag=$(gh api "repos/$repo/releases/latest" --jq .tag_name) || die "dev: the workflow \"Publish updates\" did not start"
  say "dev: uploaded, waiting for $site"
  for ((i = 0; i < ${AHL_DEV_WAIT:-90}; i++)); do
    ! curl -sfL "$site/builds.txt?$version-$i" | grep "^$version " > /dev/null || break; sleep 10
  done
  [ $i -lt ${AHL_DEV_WAIT:-90} ] || die "dev: $site does not have $version yet: look at the workflow on GitHub, then make-ahl dev --upload again; nothing was removed"
  for n in $(dev_there | cut -d' ' -f2); do
    case $n in *.db|*.db.sig|ahl-dev-pages.tar*) continue;; esac
    grep -q " ${n//./\\.}$" $dev/site/builds.txt || gh release delete-asset $DEV_TAG $n --repo $repo --yes || die "dev: $n is still there"
  done
  BUILT=": $version is at $site"
}
# the files at the release: "sha256:SUM NAME" each (with the variables of dev_upload)
dev_there() {
  local id; id=$(gh api "repos/$repo/releases/tags/$DEV_TAG" --jq .id) || die "dev: no release $DEV_TAG"
  gh api --paginate "repos/$repo/releases/$id/assets?per_page=100" --jq '.[] | select(.state == "uploaded") | "\(.digest) \(.name)"' || die "dev: what is at $DEV_TAG?"
}
