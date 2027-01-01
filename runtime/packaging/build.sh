# build.sh: (sourced by make-ahl) the packages of all distributions, made on this machine whatever it is, without root and without any of theirs: pack.py writes each format.
# One package for all that take a format: what differs between distributions is FFmpeg's version alone, and ahl-linux has the video codecs' program for each (components/packaged.sh).
#   deb: Debian 13, Ubuntu 24.04 and 26.04; rpm: Fedora, openSUSE Tumbleweed; arch: Arch Linux, Arch Linux ARM; apk: Alpine, whose C library is musl
# ahl-linux: the Linux half; ahl: no files, it brings all parts; the parts of the Android half (data/parts.txt has their names): what is in the archive, as it is

# Up to here there were two packages, ahl (now ahl-linux) and ahl-android (now the parts): the new ones take over their files, and ahl-android goes. Any version below the first of the parts
WHOLE=2026.12.31.0004
ALL_FORMATS="deb rpm arch apk" FORMATS=${FORMATS:-deb rpm arch apk}

# package_file FORMAT NAME VERSION ARCH: what its file is called (packaging/pack.py)
package_file() {
  local v=$(package_version $1 $3) a=$4; v=${v//\~/.}
  case $1 in
    deb) a=${a/x86_64/amd64}; echo $2_$v-1_${a/aarch64/arm64}.deb;;
    rpm) echo $2-$v-1.$a.rpm;;
    arch) echo $2-$v-1-$a.pkg.tar.zst;;
    apk) echo $2-$v-r0.$a.apk;;
  esac
}

packages() {   # [ARCHIVE...]: default: those in out/. Each package is packed beside the others
  local from scripts f a=${ARCH/x86_64/amd64} archive archives=("$@") name version to=$O/packages work=$C/packages-$ARCH core=$(part_name core) system=$(part_name system) tree f
  local programs=$PROGRAMS/packaged
  [ $# != 0 ] || { shopt -s nullglob; archives=($O/ahl-*-$ARCH.tar.zst); shopt -u nullglob; }
  [ ${#archives[@]} != 0 ] || die "packages: which archives of make-ahl android? There are none in $O"
  for archive in "${archives[@]}"; do
    [[ ${archive##*/} =~ ^(ahl-[a-z]+)-([0-9].*)-$ARCH\.tar\.zst$ ]] && [ -f "$archive" ] || die "packages: $archive is no archive of make-ahl android for $ARCH"
    grep -q "^name .* ${BASH_REMATCH[1]}$" $R/data/parts.txt || die "packages: ${BASH_REMATCH[1]} is no part in data/parts.txt"
    (cd "$(dirname "$archive")" && sha256sum -c --quiet "${archive##*/}.sha256") || die "packages: $archive is not what $archive.sha256 says"
  done
  . $R/components/version.sh; . $R/components/programs.sh
  appimage_sources $ALPINE_ROOT
  (work=$PROGRAMS src=$TL/appimage; mkdir -p $work; programs_alpine) || die "packages: no Alpine in $PROGRAMS/alpine"
  fresh $work; mkdir -p $to; scripts=$(cat $R/packaging/{pack.py,apk.sh,build.sh} $R/components/version.sh | sha256sum)
  for archive in "${archives[@]}"; do
    name=${archive##*/}; [[ $name =~ ^(ahl-[a-z]+)-([0-9].*)-$ARCH\.tar\.zst$ ]]; name=${BASH_REMATCH[1]} version=${BASH_REMATCH[2]}
    for f in $name $([ $name != $core ] || echo ahl ahl-linux) $([ $name != $system ] || echo ahl-android); do
      find $to -maxdepth 1 -type f -name "$f[-_][0-9]*" '(' -name "*[-.]$ARCH.*" -o -name "*_${a/aarch64/arm64}.deb" ')' -delete   # (of an earlier build)
    done
    [ $name != $core ] || package_linux
    package_part
  done
  joined || die "packages: not all were packed"
}

# (the functions below: with the variables of packages)
package_linux() {
  local own format half date needs from=; own=$(ahl_version)
  [ "$version" = "$own" ] || die "packages: ${archive##*/} is not of this version, $own"
  packaged_command
  date=$(date -u -d $(ahl_date $version) +%s)
  for half in gnu musl; do
    tree=$work/ahl-linux-$half; mkdir -p $work/$half $tree
    cp -a --reflink=auto $programs/$half $work/$half/out; linux_components $work/$half/out
    (LX=$work/$half DESTDIR=$tree PREFIX=/usr APPARMOR=; install_ahl linux)
  done
  for format in $FORMATS; do
    half=gnu; [ $format != apk ] || half=musl; tree=$work/ahl-linux-$format; cp -al $work/ahl-linux-$half $tree
    needs=$(links $format $tree)   # (by itself: a library without a package ends it)
    local a=(time=$date summary="Android apps on the Linux desktop: AHL's programs of the desktop's side" text="AHL's own programs, for the package ahl." license="GPL-3.0-or-later AND LGPL-2.0-or-later AND MIT"
      depends="$(depends $format "$core = $version"; names $format run; echo "$needs")" recommends="$(names $format wants)")
    case $format in
      deb) (DESTDIR=$tree prefix=/usr; install_apparmor); a+=(keep=/etc/apparmor.d/ahl-package after=$R/packaging/deb-after.sh removed=$R/packaging/deb-removed.sh breaks="ahl (<< $WHOLE~)" replaces="ahl (<< $WHOLE~)");;
      rpm) a+=(conflicts="ahl < $WHOLE");;
      apk) install -Dm644 /dev/stdin $tree/usr/lib/modules-load.d/ahl.conf <<< fuse; a+=(after=$R/packaging/alpine-after.sh replaces="ahl<$WHOLE");;
    esac
    pack $format ahl-linux $version "${a[@]}"
    tree=$work/ahl; mkdir -p $tree
    pack $format ahl $version time=$date summary="Android apps on the Linux desktop" license=GPL-3.0-or-later links=no depends="$(depends $format "ahl-linux = $version"$'\n'"$core = $version"$'\n'"$(needed)")" \
      text="AHL runs AOSP's own services and apps without a virtual machine and without"$'\n'"root rights, each app in a sandbox and a window of its own."$'\n\n'"This package brings its parts and has no files itself."
  done
}
package_part() {
  local summary license format a from; tree=$work/$name from=$(sha256sum < "$archive")
  case $name in
    $core) summary="AHL's own part of the Android side" license="GPL-3.0-or-later AND Apache-2.0 AND BSD-3-Clause AND MIT";;
    $system) summary="the system the apps run on" license="GPL-3.0-or-later AND Apache-2.0 AND BSD-3-Clause AND MIT AND LGPL-2.1-or-later";;
    $(part_name webview)) summary="the WebView" license="BSD-3-Clause AND LGPL-2.1-or-later AND MPL-2.0";;
    $(part_name fonts)) summary="the apps' fonts" license="OFL-1.1 AND Apache-2.0";;
    *) die "packages: no description of the part $name";;
  esac
  for format in $FORMATS; do
    a=(summary="Android apps on the Linux desktop: $summary" text="A part of AHL, which runs Android apps on the Linux desktop, for the package ahl." license="$license" links=no time=0)
    [ $name != $core ] || a+=(depends="$(depends $format "ahl-linux = $version"$'\n'"$(needed)")")
    case $format in
      deb) a+=(breaks="ahl-android (<< $WHOLE~)" replaces="ahl-android (<< $WHOLE~)");;
      rpm) a+=(conflicts="ahl-android < $WHOLE"); [ $name != $system ] || a+=(replaces="ahl-android < $WHOLE");;
      arch) [ $name != $system ] || a+=(conflicts=ahl-android replaces=ahl-android);;
      apk) a+=(replaces="ahl-android<$WHOLE");;
    esac
    pack $format $name $version "${a[@]}"
  done
  [ $name = $system ] || return 0
  # apt upgrade removes no package, so the old one gets a last version without files, which the system then counts as no longer needed
  tree=$work/ahl-android from=; mkdir -p $tree
  pack deb ahl-android $(ahl_version) section=oldlibs summary="transitional package" text="This is a transitional package without files, for $name. It can safely be removed." license=GPL-3.0-or-later time=0 depends="$(depends deb "$name >= $version")"
}
# pack FORMAT NAME VERSION NAME=VALUE...: tree, as FORMAT's package; of a part (from: its archive's checksum) the one made before of the same things, if there is one
pack() {
  local format=$1 n=$2 v=$3 file key= one; file=$to/$(package_file $1 $2 $3 $ARCH); shift 3
  if [ -n "$from" ]; then
    key=$(printf '%s\n' "$from" "$scripts" "$format $n $v $ARCH ${AHL_LEVEL:-}" "$@" | sha256sum); ! made $file "$key" || return 0
    [ -d $tree ] || { mkdir -p $tree/usr; zstd -dc < "$archive" | tar -x -C $tree/usr --no-same-owner; }
  fi
  one=$work/$n.$format; cp -al $tree $one
  beside pack_tree $one "$@"
}
# (beside the others, with the variables of pack; TREE is this package's own, its files are those of the others too)
pack_tree() {   # TREE NAME=VALUE...
  local tree=$1 doc=$1/usr/share/doc out=$1.out; shift; mkdir $out   # (nothing half done in out/packages)
  if [ $format = deb ]; then
    mkdir -p $doc/$n; printf '%s\n' 'Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/' 'Upstream-Name: AHL' 'Source: https://github.com/Jimbambuli/ahl' 'Comment: The licences of all parts of AHL are in' \
      " /usr/share/licenses/io.github.Jimbambuli.AHL and below /usr/lib/ahl." '' 'Files: *' 'Copyright: Jimbambuli and the authors named there' "$(printf '%s\n' "$@" | sed -n 's/^license=/License: /p')" > $doc/$n/copyright
  fi
  find $tree -exec touch -h -d @$(printf '%s\n' "$@" | sed -n 's/^time=//p') {} +
  chmod -R u=rwX,go=rX $tree   # (a file is root's, and for all to read)
  python3 -I $R/packaging/pack.py $format $tree $out name=$n version=$(package_version $format $v) arch=$ARCH level=${AHL_LEVEL:-} apk="bash $R/packaging/apk.sh $PROGRAMS/alpine/root $tree $out" "$@" > /dev/null \
    || die "packages: $n as $format"
  mv $out/${file##*/} $file || die "packages: $n as $format is not ${file##*/}"
  [ -z "$key" ] || kept $file "$key"
}
needed() { zstd -dc < $archive | tar -x -O lib/ahl/parts/needed && return; die "packages: ${archive##*/} does not say what it needs"; }
# depends FORMAT LINES: "PACKAGE RELATION VERSION" each, as FORMAT writes them
depends() {
  local part relation v format=$1
  while read -r part relation v _; do
    v=$(package_version $format $v)
    case $format$relation in
      deb=) echo "$part (= $v-1)";;
      deb*) echo "$part ($relation $v)";;
      rpm*) echo "$part $relation $v";;
      arch*) echo "$part$relation$v";;
      apk=) echo "$part=$v-r0";;
      apk*) echo "$part$relation$v";;
    esac
  done <<< "$2"
}
# names FORMAT USE: the packages of data/packages.txt, one a line; a|b: either. One rpm is for Fedora and openSUSE: a library by its own name, what is only recommended by the names of both
names() {
  local columns what row c
  case $1 in deb) columns=3;; rpm) columns="4 7";; arch) columns=5;; apk) columns=6;; esac
  while read -r -a row; do
    [ "${row[0]}" = $2 ] || continue
    what=${row[1]}
    if [ $1 = rpm ] && [[ $what = lib:* ]]; then echo "${what#lib:}()(64bit)"; continue; fi
    for c in $columns; do [ "${row[c - 1]}" = - ] || tr , '\n' <<< "${row[c - 1]}"; done
  done < $R/data/packages.txt | spelled | awk '!n[$0]++'
}
spelled() { sed 's/|/ | /g; s/(\([<>=]*\)\([^)]*[0-9]\))/ (\1 \2)/'; }
# links FORMAT TREE: the libraries the programs in TREE link, as FORMAT names them; FFmpeg: any version there is a program for
links() {
  local library row name av c
  case $1 in deb) c=3;; arch) c=5;; apk) c=6;; esac
  av=$(ls $2/usr/lib/ahl/own/bin | sed -n 's/^ahl_vaapi_codec-//p')
  if [ $1 = rpm ]; then echo "($(printf 'libavcodec.so.%s()(64bit) or ' $av | sed 's/ or $//'))"; return; fi   # (rpmbuild finds the others)
  for library in $(find $2 -type f -perm -u+x -exec readelf -d {} + 2> /dev/null | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' | sed 's/^\(libav.*\.so\)\..*/\1/' | sort -u); do
    case $library in libvirglrenderer.so.1|ld-linux-*) continue;; libc.musl-*) echo so:$library; continue;; esac
    name=$(awk -v l=$library -v c=$c '$1 == "links" && $2 == l {print $c}' $R/data/packages.txt)
    if [ $1 = apk ] && [ "$name" = - ]; then name=so:$library; fi
    [ -n "$name" ] && [ "$name" != - ] || die "packages: a program links $library, which data/packages.txt has no package of for $1"
    spelled <<< "$name"
  done | awk '!n[$0]++'
}
