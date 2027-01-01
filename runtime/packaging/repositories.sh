# repositories.sh: (sourced by make-ahl) the package sources of apt, dnf, zypper, pacman and apk, each made with the distribution's own tool: signed directories for the update site, which name files
# at the releases on GitHub. The packages are those in out/packages, and of the parts that have not changed the released ones: the same files at the address they have. Results:
#   out/repositories/site         what make-ahl pages puts on the update site: ahl.asc, apt/, rpm/, arch/, apk/, parts-ARCH.txt, the lists packages.sha256 and directories.txt
#   out/repositories/upload/TAG   the files that are new at the release TAG, under the names they have there
#   out/released/TAG              the released files, kept for the next time; what is not there is fetched
# One package is for every distribution of its format; each has its directory nevertheless, as os-release names it (ID, VERSION_ID): SYSTEMS, a new release of one: one more here
# A part alone (ahl-webview, ahl-fonts): with VERSION as it is, so that its packages come to those of the last release.
# A build in development (make-ahl dev: AHL_CHANNEL=dev) has the same in out/dev, with the addresses of its channel: the directories below /dev of the update site, and what neither a release nor
# a build before has at the one release DEV_TAG.

SYSTEMS_DEB="debian13 ubuntu24.04 ubuntu26.04" SYSTEMS_RPM="fc45 tumbleweed" SYSTEMS_APK="alpine3.24"

repositories() {
  local version tag to=$O/${AHL_CHANNEL:-repositories} site up pool url=$(update_site) a f; site=$to/site up=$to/upload pool=$to/pool
  . $R/components/version.sh; version=$(ahl_version); tag=${AHL_TAG:-v$version}
  [[ $version != *-* ]] || [ -n "${AHL_CHANNEL:-}" ] || die "repositories: AHL $version is no release (AHL_RELEASE=1)"
  [ -n "$url" ] || die "repositories: the address of the update site: AHL_UPDATE_URL"
  [ -n "${AHL_KEYS:-}" ] || die "repositories: the keys they are signed with: --keys DIR or FILE"
  update_key; export GNUPGHOME=$GH
  fresh $to; mkdir -p $site $up/$tag $pool/$tag
  gpg --batch --armor --export $KEY > $site/ahl.asc
  declare -A WANTED NAMED AT SUM   # FILE: the PACKAGE ARCH it is of in this release; FORMAT PACKAGE ARCH: the file; FILE: the release it is at (its last one); TAG/FILE: its checksum
  released_list
  for a in x86_64 aarch64; do wanted $a; done
  shopt -s nullglob
  # (first, as it asks most of the key)
  [[ " ${!AT[*]} $(echo $O/packages/*)" != *.apk* ]] || apk_key
  pool_new; pool_released
  [ -n "$(ls $pool/$tag)" ] || die "repositories: no packages of $version in $O/packages"
  repositories_apk; repositories_apt; repositories_rpm; repositories_arch
  shopt -u nullglob
  (cd $pool; sha256sum */*) | sed "s|  |  $RELEASES/|" > $site/packages.sha256
  (cd $site; find . -name InRelease -o -name repomd.xml -o -name 'ahl*.conf' -o -name Packages.adb) | sed 's|^\./||' | sort > $site/directories.txt
  mkdir -p $O/released; cp -r --reflink=auto $up/$tag $O/released/
}

# (the functions below: with the variables of repositories)
# from_site FILE TO [ADDRESS]: what the last release has published; nothing: there was none yet
from_site() {
  local from=${3:-$url} code; code=$(curl -sSL --retry 3 -o $2 -w '%{http_code}' $from/$1) || die "repositories: $from/$1 is not to be had"
  case $code in 200) ;; 404) : > $2;; *) die "repositories: $from/$1: HTTP $code";; esac
}
released_list() {
  local sum address f list=$to/released
  if [ -n "${AHL_RELEASED_PACKAGES+set}" ]; then cat ${AHL_RELEASED_PACKAGES:-/dev/null} > $list; else
    from_site packages.sha256 $list ${AHL_UPDATE_URL%/}
    [ -z "${AHL_CHANNEL:-}" ] || { from_site packages.sha256 $list.channel; cat $list.channel >> $list; }
  fi
  while read -r sum address; do
    f=${address#$RELEASES/}; SUM[$f]=$sum
    [ "${AT[${f#*/}]:-}" = $tag ] || AT[${f#*/}]=${f%/*}
  done < $list
}
# the version each part has in this release, as make-ahl android has written it (or, of an architecture that is not built now, published)
wanted() {   # ARCH
  local list=$site/parts-$1.txt name part_version p core=$(part_name core)
  if [ -f $O/parts-$1.txt ]; then cp $O/parts-$1.txt $list; else from_site parts-$1.txt $list; fi
  [ -s $list ] || { rm $list; p=${1/x86_64/amd64}; ! ls $O/packages | grep -E "[-_.]($1|${p/aarch64/arm64})\." > /dev/null || die "repositories: packages of $1, but no $O/parts-$1.txt: make-ahl android --arch $1"; return 0; }
  while read -r _ name part_version _; do [ $name = $core ] || wants $name $part_version $1; done < <(grep '^part ' $list)
  for p in ahl ahl-linux $core; do wants $p $version $1; done
}
wants() { local f format; for format in $ALL_FORMATS; do f=$(package_file $format $1 $2 $3); WANTED[$f]="$1 $3" NAMED[$format $1 $3]=$f; done; }   # PACKAGE VERSION ARCH
# is_wanted FILE: of this release. NAME, ITS_ARCH; Debian's ahl-android without files (package_part) stays as it was released, the ones before it had all of Android in them
is_wanted() {
  if [[ $1 = ahl-android_*-1_*.deb ]]; then NAME=${1#*_} ITS_ARCH=; [ "$(printf '%s\n' $WHOLE ${NAME%-1_*} | sort -V | head -1)" = $WHOLE ] || return 1; NAME=ahl-android; return; fi
  read -r NAME ITS_ARCH <<< "${WANTED[$1]:-}"; [ -n "$NAME" ]
}
transitional() { local a; for a in x86_64 aarch64; do package_file deb ahl-android $version $a; done; }   # those of this version
# a released file is never made anew: another signature or compression would be another file under a name package managers have a checksum for
pool_new() {
  local f n
  for f in $O/packages/*; do n=${f##*/}
    [ -n "${AT[$n]:-}" ] || ! is_wanted $n || { [ $NAME = ahl-android ] && ! transitional | grep -xF $n > /dev/null; } || cp --reflink=auto $f $pool/$tag/
  done
  for f in $pool/$tag/*.pkg.tar.zst; do gpg --batch --detach-sign -u $KEY $f; done
  # (dnf's default asks for it: pkg_gpgcheck)
  f=($pool/$tag/*.rpm); [ ${#f[@]} = 0 ] || rpmsign --addsign --define "_openpgp_sign gpg" --define "_gpg_path $GH" --define "_gpg_name $KEY" "${f[@]}" > /dev/null
  f=($pool/$tag/*); [ ${#f[@]} = 0 ] || cp --reflink=auto "${f[@]}" $up/$tag/
}
# apk's directory has one rule for all addresses, and pacman's names files beside itself: theirs have to be at this release too, as the same files
pool_released() {
  local n t f to
  for n in "${!AT[@]}"; do
    is_wanted $n || continue
    [ $NAME != ahl-android ] || ! compgen -G "$pool/$tag/ahl-android_*_${n##*_}" > /dev/null || continue
    t=${AT[$n]}
    for f in $n $([[ $n != *.pkg.tar.zst ]] || echo $n.sig); do
      mkdir -p $O/released/$t $pool/$t; fetch $RELEASES/$t/$f $O/released/$t/$f ${SUM[$t/$f]}
      to=$t; case $n in *.apk|*.pkg.tar.zst) to=$tag;; esac
      cp --reflink=auto $O/released/$t/$f $pool/$to/
      [ $to = $t ] || cp --reflink=auto $O/released/$t/$f $up/$tag/
    done
  done
}
# whole FILE...: of each ahl-linux all that belongs to it is there
whole() {
  local f p name format
  for f; do
    is_wanted ${f##*/}; format=${f##*.}; format=${format/zst/arch}
    for p in ahl $(awk '$1 == "name" {print $3}' $R/data/parts.txt); do
      name=${NAMED[$format $p $ITS_ARCH]}
      set -- $pool/*/$name; [ $# != 0 ] || die "repositories: no $name for ${f##*/}, neither in $O/packages nor released"
    done
  done
}
sign_beside() { gpg --batch --yes --armor --detach-sign -u $KEY -o $1.asc $1; }

# apt takes addresses below the source's own only: a list of mirrors gives the packages another one
repositories_apt() {
  local release debs=($pool/*/ahl-linux_*.deb) dir=$site/apt
  [ ${#debs[@]} -gt 0 ] || return 0
  whole "${debs[@]}"
  mkdir -p $dir; printf '%s\t%s\n' $url/apt/ type:index $RELEASES/ type:deb > $dir/mirrors.txt
  (cd $pool; apt-ftparchive packages .) | sed 's|^Filename: \./|Filename: |' > $dir/all
  for release in $SYSTEMS_DEB; do
    mkdir $dir/$release; cp $dir/all $dir/$release/Packages
    apt-ftparchive -o APT::FTPArchive::Release::Origin=AHL -o APT::FTPArchive::Release::Label=AHL -o APT::FTPArchive::Release::Suite=$release release $dir/$release > $dir/Release
    gpg --batch --clearsign -u $KEY -o $dir/$release/InRelease $dir/Release
    { printf '%s\n' "Types: deb" "URIs: mirror+$url/apt/mirrors.txt" "Suites: $release/" Signed-By:; sed 's/^$/./; s/^/ /' $site/ahl.asc; } > $dir/$release/ahl.sources
  done
  rm $dir/all $dir/Release
}

repositories_rpm() {
  local f a dist rpms=($pool/*/ahl-linux-*.rpm)
  [ ${#rpms[@]} -gt 0 ] || return 0
  whole "${rpms[@]}"
  for f in "${rpms[@]}"; do
    a=${f%.rpm}; a=${a##*.}
    (cd $pool; ls */ahl*-1.$a.rpm) > $to/list
    for dist in $SYSTEMS_RPM; do
      mkdir -p $site/rpm/$dist/$a
      createrepo_c -q --pkglist $to/list --baseurl $RELEASES/ --outputdir $site/rpm/$dist/$a $pool
      sign_beside $site/rpm/$dist/$a/repodata/repomd.xml
      case $dist in fc*) repofile fedora "$url/rpm/fc\$releasever/\$basearch";; *) repofile $dist "$url/rpm/$dist/\$basearch"$'\n'"        $RELEASES";; esac
    done
  done
  rm $to/list
}

# repofile DISTRIBUTION ADDRESSES. zypper knows no other address for the packages than the source's own, but takes what the first lacks from the second. The key as a file of the system: from an address dnf -y would take whatever key lies there with a forged directory
repofile() {
  mkdir -p $site/rpm/$1
  printf '%s\n' '[ahl]' name=AHL "baseurl=$2" gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-ahl gpgcheck=1 repo_gpgcheck=1 skip_if_unavailable=1 > $site/rpm/$1/ahl.repo
}

# pacman's directory lies beside the packages in the release itself: GitHub's address of the latest release always gives a directory and the packages it names. One name for each architecture
repositories_arch() {
  local f a name pkgs=($pool/$tag/ahl-linux-*.pkg.tar.zst)
  [ ${#pkgs[@]} -gt 0 ] || return 0
  whole "${pkgs[@]}"
  mkdir -p $site/arch
  for f in "${pkgs[@]}"; do
    a=${f##*-1-}; a=${a%%.*} name=ahl; [ $a = x86_64 ] || name=ahl-$a
    repo-add -q --sign --key $KEY $pool/$tag/$name.db.tar.gz $pool/$tag/*-$a.pkg.tar.zst
    (cd $pool/$tag; rm $name.{db,files}{,.sig} $name.files.tar.gz*; mv $name.db.tar.gz $name.db; mv $name.db.tar.gz.sig $name.db.sig)   # (instead of links)
    cp $pool/$tag/$name.db{,.sig} $up/$tag/
    printf '%s\n' '' "[$name]" 'SigLevel = Required' "Server = $([ -n "${AHL_CHANNEL:-}" ] && echo $RELEASES/$tag || echo ${RELEASES%/download}/latest/download)" > $site/arch/$name.conf
  done
}

# The index says how the packages' addresses are made. apk knows no OpenPGP, but RSA: the same key in the form it reads
repositories_apk() {
  local f a release apks=($pool/$tag/ahl-linux-*.apk) dir
  [ ${#apks[@]} -gt 0 ] || return 0
  whole "${apks[@]}"
  mkdir -p $site/apk; openssl pkey -in $GH/apk.pem -pubout -out $site/apk/ahl.rsa.pub
  appimage_sources $ALPINE_ROOT; . $R/components/programs.sh
  (work=$PROGRAMS src=$TL/appimage; mkdir -p $work; programs_alpine) || die "repositories: no Alpine in $PROGRAMS/alpine, for its apk"
  for f in "${apks[@]}"; do for release in $SYSTEMS_APK; do
    a=${f%.apk}; a=${a##*.} dir=$site/apk/$release/$a; mkdir -p $dir
    alpine_root $PROGRAMS/alpine/root 0 --ro-bind $pool/$tag /pool --ro-bind $GH/apk.pem /key.pem --bind $dir /out -- sh -c 'apk mkndx --allow-untrusted --sign-key /key.pem --pkgname-spec "$1" -o /out/Packages.adb /pool/ahl*.$2.apk' - \
      "$RELEASES/$tag/\${name}-\${version}.\${arch}.apk" $a
  done; done
}
# GH/apk.pem: the key of the updates for apk, in the directory that ends with make-ahl
apk_key() { python3 -I $R/packaging/apk-key.py $AHL_KEYS/flatpak-repo/ahl-repo-private.asc $KEY $GH/apk.pem || die "repositories: apk's directories cannot be signed with this key"; }
