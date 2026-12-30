# repositories.sh: (sourced by make-ahl) the package sources of apt, dnf, zypper, pacman and apk for the packages in out/packages, each made with the distribution's own tool: signed directories
# for the update site, which name files at the releases on GitHub. Two results:
#   out/repositories/site         what make-ahl pages puts on the update site: ahl.asc, apt/, rpm/, arch/, apk/, the lists packages.sha256 and directories.txt
#   out/repositories/upload/TAG   the files that belong at the release TAG, under the names they have there

repositories() {
  local version tag from=$O/packages site=$O/repositories/site up=$O/repositories/upload url=${AHL_UPDATE_URL%/} deb arch
  . $R/components/version.sh; version=$(ahl_version); tag=${AHL_TAG:-v$version} deb=${version//-/\~} arch=$(arch_version $version)
  [[ $version != *-dev* ]] || die "repositories: AHL $version is no release (AHL_RELEASE=1)"
  [ -n "$url" ] || die "repositories: the address of the update site: AHL_UPDATE_URL"
  [ -n "${AHL_UPDATE_KEY:-}" ] || die "repositories: the key they are signed with: AHL_UPDATE_KEY"
  update_key; export GNUPGHOME=$GH
  fresh $O/repositories; mkdir -p $site
  gpg --batch --armor --export $KEY > $site/ahl.asc
  shopt -s nullglob
  repositories_apt; repositories_rpm; repositories_arch; repositories_apk
  shopt -u nullglob
  [ -d $up ] || die "repositories: no packages of $version in $from"
  (cd $up; sha256sum */*) | sed "s|  |  $RELEASES/|" > $site/packages.sha256
  (cd $site; find . -name InRelease -o -name repomd.xml -o -name ahl.db -o -name Packages.adb) | sed 's|^\./||' | sort > $site/directories.txt
}

# (the functions below: with the variables of repositories)
# at_release TAG FILE...: copies in upload/TAG; GitHub turns the ~ in a name into a dot, so they have that name before a directory names them
at_release() {
  local to=$up/$1 f; shift; mkdir -p $to
  for f; do cp --reflink=auto $f $to/$(basename $f | tr '~' .); done
}
android_half() { [ -f "$1" ] || die "repositories: no $1"; }   # FILE
sign_beside() { gpg --batch --yes --armor --detach-sign -u $KEY -o $1.asc $1; }

# One directory for each release of a distribution, by os-release's ID and VERSION_ID. apt takes addresses below the source's own only: a list of mirrors gives the packages another one
repositories_apt() {
  local f a release releases=() debs=($from/ahl_$deb-1~*.deb) dir=$site/apt
  [ ${#debs[@]} -gt 0 ] || return 0
  for f in "${debs[@]}"; do
    a=${f##*_}; android_half $from/ahl-android_$deb-1_$a
    release=${f##*-1~}; release=${release%_*}; [[ " ${releases[*]} " = *" $release "* ]] || releases+=($release)
  done
  at_release $tag "${debs[@]}" $from/ahl-android_$deb-1_*.deb
  mkdir -p $dir; printf '%s\t%s\n' $url/apt/ type:index $RELEASES/ type:deb > $dir/mirrors.txt
  (cd $up; apt-ftparchive packages $tag) > $dir/all
  for release in ${releases[@]}; do
    mkdir $dir/$release
    awk -v RS= -v ORS='\n\n' -v v="~$release\n" '/^Package: ahl-android\n/ || index($0, v)' $dir/all > $dir/$release/Packages
    apt-ftparchive -o APT::FTPArchive::Release::Origin=AHL -o APT::FTPArchive::Release::Label=AHL -o APT::FTPArchive::Release::Suite=$release release $dir/$release > $dir/Release
    gpg --batch --clearsign -u $KEY -o $dir/$release/InRelease $dir/Release
    { printf '%s\n' "Types: deb" "URIs: mirror+$url/apt/mirrors.txt" "Suites: $release/" Signed-By:; sed 's/^$/./; s/^/ /' $site/ahl.asc; } > $dir/$release/ahl.sources
  done
  rm $dir/all $dir/Release
}

# One for each Fedora, for openSUSE Tumbleweed, and each architecture; ahl-android is the same for all
repositories_rpm() {
  local f a dist rpms=($from/ahl-$deb-1.*.*.rpm)
  [ ${#rpms[@]} -gt 0 ] || return 0
  for f in "${rpms[@]}"; do a=${f%.rpm}; a=${a##*.}; android_half $from/ahl-android-$deb-1.$a.rpm; done
  at_release $tag "${rpms[@]}" $from/ahl-android-$deb-1.*.rpm
  rpmsign --addsign --define "_openpgp_sign gpg" --define "_gpg_path $GH" --define "_gpg_name $KEY" $up/$tag/*.rpm > /dev/null   # (dnf's default asks for it: pkg_gpgcheck)
  for f in "${rpms[@]}"; do
    a=${f%.rpm}; dist=${a%.*}; dist=${dist##*.} a=${a##*.}
    (cd $up/$tag; ls ahl-[0-9]*.$dist.$a.rpm ahl-android-*.$a.rpm) > $O/repositories/list
    mkdir -p $site/rpm/$dist/$a
    createrepo_c -q --pkglist $O/repositories/list --baseurl $RELEASES/ --location-prefix $tag/ --outputdir $site/rpm/$dist/$a $up/$tag
    sign_beside $site/rpm/$dist/$a/repodata/repomd.xml
    case $dist in fc*) repofile fedora "$url/rpm/fc\$releasever/\$basearch";; *) repofile $dist "$url/rpm/$dist/\$basearch"$'\n'"        $RELEASES";; esac
  done
  rm $O/repositories/list
}

# repofile DISTRIBUTION ADDRESSES. zypper knows no other address for the packages than the source's own, but takes what the first lacks from the second. The key as a file of the system: from an address dnf -y would take whatever key lies there with a forged directory
repofile() {
  mkdir -p $site/rpm/$1
  printf '%s\n' '[ahl]' name=AHL "baseurl=$2" gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-ahl gpgcheck=1 repo_gpgcheck=1 skip_if_unavailable=1 > $site/rpm/$1/ahl.repo
}

# pacman knows an address for the packages beside the directory's (CacheServer), but none that changes with the version: they are all at the one release named arch
repositories_arch() {
  local f a dir pkgs=($from/ahl-$arch-1-*.pkg.tar.zst)
  [ ${#pkgs[@]} -gt 0 ] || return 0
  for f in "${pkgs[@]}"; do
    a=${f##*-1-}; android_half $from/ahl-android-$arch-1-$a
    at_release arch $f $from/ahl-android-$arch-1-$a
    a=${a%%.*} dir=$site/arch/${a%%.*}; mkdir -p $dir
    for f in $up/arch/*-$a.pkg.tar.zst; do gpg --batch --detach-sign -u $KEY $f; done   # (pacman loads them from beside the packages)
    repo-add -q --sign --key $KEY $dir/ahl.db.tar.gz $up/arch/*-$a.pkg.tar.zst
    rm $dir/ahl.{db,files}{,.sig} $dir/ahl.files.tar.gz*   # (links, which a site has none of)
    mv $dir/ahl.db.tar.gz $dir/ahl.db; mv $dir/ahl.db.tar.gz.sig $dir/ahl.db.sig
  done
  printf '%s\n' '' '[ahl]' 'SigLevel = Required' "CacheServer = $RELEASES/arch" "Server = $url/arch/\$arch" > $site/arch/ahl.conf
}

# One for each Alpine and architecture; the index says how the packages' addresses are made. apk knows no OpenPGP: a key of its own
repositories_apk() {
  local f a release sum apks=($from/ahl-[0-9]*.alpine*.apk) v dir
  [ ${#apks[@]} -gt 0 ] || return 0
  [ -f "${AHL_APK_KEY:-}" ] || die "repositories: the RSA key apk's directories are signed with: AHL_APK_KEY"
  mkdir -p $site/apk; openssl pkey -in $AHL_APK_KEY -pubout -out $site/apk/ahl.rsa.pub
  sum=$(sha256sum < $site/apk/ahl.rsa.pub | cut -d' ' -f1)
  [ "${AHL_RELEASE:-}" != 1 ] || grep -qixE "$sum +apk" $KNOWN_KEYS || die "not a release: AHL_APK_KEY is not the key named in $KNOWN_KEYS; it is: $sum apk"
  for f in "${apks[@]}"; do
    a=${f##*/ahl-}; v=${a%%.alpine*}; [ $v = $(alpine_version $version)-r0 ] || die "repositories: $f is not of $version"
    release=alpine${a#*.alpine}; release=${release%.apk}; a=${release##*.} release=${release%.*} dir=$site/apk/$release/$a
    android_half $from/ahl-android-$v.$release.$a.apk
    at_release $tag $f $from/ahl-android-$v.$release.$a.apk
    mkdir -p $dir
    apk mkndx --allow-untrusted --sign-key $AHL_APK_KEY --pkgname-spec "$RELEASES/$tag/\${name}-\${version}.$release.\${arch}.apk" -o $dir/Packages.adb $up/$tag/ahl-{,android-}$v.$release.$a.apk
  done
}
