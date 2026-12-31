# build.sh: (sourced by make-ahl) this distribution's packages: the recipes here filled in, and built with its own tool from archives in one directory, without the network.
# ahl-linux: the Linux half; ahl: no files, it brings all parts. With them the parts of the Android half (data/parts.txt has their names; part/): what is in the archive, as it is
# In a recipe: @VERSION@ (as the distribution writes it), @AHL_VERSION@, @STATE@ (which AHL it is: components/version.sh), @SOURCES@, @SUMS@, @WHOLE@, the dependencies @CORE@ (core's package) and
# @PARTS@ (the others'), from data/packages.txt @BUILD@, @RUN@, @WANTS@; in part/: @NAME@, @SUMMARY@, @LICENSE@, @ARCHIVE@, @DEPENDS@, @OLD@ (the whole package it takes the place of); for dpkg @SECTION@, @TEXT@

# Up to here there were two packages, ahl (now ahl-linux) and ahl-android (now the parts): the new ones take over their files, and ahl-android goes. Any version below the first of the parts
WHOLE=2026.12.31.0004

packages() {   # ARCHIVE...
  local archive name version sources=$C/packages/sources to=$O/packages; declare -A FILL
  local core=$(part_name core) system=$(part_name system)
  [ $# != 0 ] || die "packages: which archives of make-ahl android?"
  distribution
  [ -n "${DCOL:-}" ] || die "packages: no recipe for this distribution"
  mkdir -p $to
  for archive; do
    name=${archive##*/}
    [[ $name =~ ^(ahl-[a-z]+)-([0-9].*)-$ARCH\.tar\.zst$ ]] && [ -f "$archive" ] || die "packages: $archive is no archive of make-ahl android for $ARCH"
    name=${BASH_REMATCH[1]} version=${BASH_REMATCH[2]}
    [ $name != $core ] || (package_linux)
    (package_part)
  done
}

# (the functions below: with the variables of packages)
package_linux() {
  local work=$C/packages/ahl files own; . $R/components/version.sh; own=$(ahl_version)
  [ "$version" = "$own" ] || die "packages: ${archive##*/} is not of this version, $own"
  gather_sources
  fill_common
  case $DCOL in
    0) package_deb;;
    1|4) package_rpm $R/packaging/ahl.spec;;
    2) FILL[RUN]+=" $(WHAT='^pc:' names 2 ' ' both linux codecs | sed 's/ [^ ]*-\(protocols\|headers\|icd-loader\)//g')"   # makepkg finds no libraries: the packages they are built with, which there are the libraries' own
      FILL[WANTS]=$(sed "s/[^ ]*/'&'/g" <<< "${FILL[WANTS]}"); package_arch $R/packaging/PKGBUILD;;
    3) package_alpine $R/packaging/{APKBUILD,ahl-linux.post-install};;
  esac
}
package_part() {
  local work=$C/packages/$name
  fresh $work; mkdir -p $sources
  cp --reflink=auto "$archive" "$archive.sha256" $sources/
  (cd $sources && sha256sum -c --quiet ${archive##*/}.sha256) || die "packages: $archive is not what $archive.sha256 says"
  FILL[NAME]=$name FILL[VERSION]=$(package_version $version) FILL[ARCHIVE]=${archive##*/} FILL[AHL_VERSION]=$version FILL[WHOLE]=$WHOLE FILL[OLD]= FILL[DEPENDS]=
  FILL[SOURCES]=$RELEASES/${AHL_TAG:-v$(cat $R/VERSION)}/${archive##*/} FILL[SUMS]=$(cut -d' ' -f1 $archive.sha256)
  case $name in
    $core) FILL[SUMMARY]="Android apps on the Linux desktop: AHL's own part of the Android side" FILL[LICENSE]="GPL-3.0-or-later AND Apache-2.0 AND BSD-3-Clause AND MIT"
      FILL[DEPENDS]=$(depends "ahl-linux linux $version"$'\n'"$(needed)");;
    $system) FILL[SUMMARY]="Android apps on the Linux desktop: the system the apps run on" FILL[LICENSE]="GPL-3.0-or-later AND Apache-2.0 AND BSD-3-Clause AND MIT AND LGPL-2.1-or-later"; FILL[OLD]=ahl-android;;
    $(part_name webview)) FILL[SUMMARY]="Android apps on the Linux desktop: the WebView" FILL[LICENSE]="BSD-3-Clause AND LGPL-2.1-or-later AND MPL-2.0";;
    $(part_name fonts)) FILL[SUMMARY]="Android apps on the Linux desktop: the apps' fonts" FILL[LICENSE]="OFL-1.1 AND Apache-2.0";;
    *) die "packages: $name is no part in data/parts.txt";;
  esac
  case $DCOL in
    0) part_deb;;
    1|4) FILL[DEPENDS]=${FILL[DEPENDS]:+Requires: ${FILL[DEPENDS]}} FILL[OLD]=${FILL[OLD]:+Obsoletes: ${FILL[OLD]} < $WHOLE}; package_rpm $R/packaging/part/part.spec;;
    2) package_arch $R/packaging/part/PKGBUILD;;
    3) package_alpine $R/packaging/part/APKBUILD;;
  esac
}
# sources/: the archives of the Linux half and this repository, which is unpacked in work/ahl/runtime too
gather_sources() {
  local f
  fresh $work; mkdir -p $sources $work/ahl
  linux_sources; for f in $LINUX_SOURCES; do cp $LS/$f $sources/; done
  if git -C $R ls-files --error-unmatch build > /dev/null 2>&1; then mkdir $work/ahl/runtime; git -C $R archive HEAD | tar -x -C $work/ahl/runtime; else cp -r $R $work/ahl/runtime; fi
  tar -c -C $work ahl | xz -T0 > $sources/ahl-$version-source-ahl.tar.xz
}
# what is the same in every recipe, or differs by the names and the separator of the lists only
fill_common() {
  local f separator=', '
  files=("$RELEASES/${AHL_TAG:-v$version}/ahl-$version-source-ahl.tar.xz")
  for f in $LINUX_SOURCES; do files+=("${AI_URL[$f]}"); done
  FILL[AHL_VERSION]=$version FILL[VERSION]=$(package_version $version) FILL[WHOLE]=$WHOLE
  if [ "${AHL_RELEASE:-}" = 1 ]; then FILL[STATE]=AHL_RELEASE=1; else FILL[STATE]=AHL_RUNTIME_COMMIT=$(ahl_commit); fi
  FILL[SOURCES]=$(printf '%s\n' "${files[@]}")
  FILL[SUMS]=$(cd $sources; for f in "${files[@]##*/}"; do sha256sum $f | cut -d' ' -f1; done)
  FILL[CORE]=$(depends "$core = $version") FILL[PARTS]=$(depends "$(needed)")
  case $DCOL in 2|3) separator=' ';; esac
  FILL[BUILD]=$(names $DCOL "$separator" both linux codecs)
  FILL[RUN]=$(names $DCOL "$separator" run)
  FILL[WANTS]=$(names $DCOL "$separator" wants)
}
needed() { zstd -dc < $archive | tar -x -O lib/ahl/parts/needed && return; die "packages: ${archive##*/} does not say what it needs"; }
# depends LINES: "PACKAGE RELATION VERSION" each, as this distribution writes them. "=": of that version and the package's first number; "linux": of that version in each distribution, whose
# own is behind the number
depends() {
  local part relation v list=()
  while read -r part relation v _; do
    v=$(package_version $v)
    case $DCOL$relation in
      0=) list+=("$part (= $v-1)");;
      0linux) list+=("$part (>= $v-1), $part (<< $v-2)");;
      0*) list+=("$part ($relation $v)");;
      [14]*) list+=("$part ${relation/linux/=} $v");;
      2*) list+=("'$part${relation/linux/=}$v'");;
      3'>=') list+=("$part>=$v");;
      3*) list+=("$part=$v-r0");;
    esac
  done <<< "$1"
  case $DCOL in 2|3) echo "${list[*]}";; *) printf '%s, ' "${list[@]}" | sed 's/, $//';; esac
}
# package_version VERSION: as this distribution writes it. 2026.12.30-0002 is 2026.12.30.0002 in every one; a build in development comes before that
package_version() { local v=${1/-/.} dev='~dev+'; case $DCOL in 2) dev=dev+;; 3) dev=_pre~;; esac; echo ${v/-dev+/$dev}; }
# names COLUMN SEPARATOR USE...: the packages that data/packages.txt has for them (with WHAT: of its lines of that pattern); a|b: either
names() {
  local c=$1 s=$2; shift 2
  awk -v c=$((c + 3)) -v use=" $* " -v what="$WHAT" '$2 ~ what && index(use, " " $1 " ") && $c != "-" {print $c}' $R/data/packages.txt \
    | tr , '\n' | awk '!n[$0]++' | sed 's/|/ | /g' | paste -sd, | sed "s/,/$s/g"
}
# fill FILE...: in place
fill() {
  local k a=()
  for k in "${!FILL[@]}"; do a+=("@$k@" "${FILL[$k]}"); done
  python3 -Ic 'import sys
n, a = int(sys.argv[1]), sys.argv[2:]
for f in a[n:]:
    s = open(f).read()
    for k, v in zip(a[:n:2], a[1:n:2]): s = s.replace(k, v)
    open(f, "w").write(s)' ${#a[@]} "${a[@]}" "$@"
}

package_deb() {
  FILL[DATE]=$(date -R -d $(ahl_date ${version%-dev*})) FILL[WHOLE]=$WHOLE~ FILL[LICENSED]="$core and $system"
  cp -r $R/packaging/debian $work/ahl/runtime/; fill $work/ahl/runtime/debian/*
  cp -r --reflink=auto $sources $work/ahl/
  (cd $work/ahl/runtime && dpkg-buildpackage -b -us -uc)
  mv $work/ahl/*.deb $to/
}
part_deb() {
  local d=$work/$name old=${FILL[OLD]}; FILL[SECTION]=utils FILL[TEXT]="A part of AHL (package ahl), which runs Android apps on the Linux desktop." FILL[WHOLE]=$WHOLE~ FILL[DEB_ARCH]=$(dpkg --print-architecture)
  mkdir -p $d/usr; zstd -dc < $sources/${archive##*/} | tar -x -C $d/usr --no-same-owner
  deb_of $d
  [ -n "$old" ] || return 0
  # apt upgrade removes no package, so the old one gets a last version without files, which the system then counts as no longer needed
  . $R/components/version.sh
  FILL[DEPENDS]=$(depends "$name >= $version") FILL[VERSION]=$(package_version $(ahl_version)) FILL[NAME]=$old FILL[SUMMARY]="transitional package"
  FILL[SECTION]=oldlibs FILL[TEXT]="This is a transitional package without files, for $name. It can safely be removed."
  mkdir -p $work/$old/usr; deb_of $work/$old
}
deb_of() {   # DIRECTORY
  local d=$1 n=${FILL[NAME]}
  mkdir -p $d/DEBIAN $d/usr/share/doc/$n; FILL[SIZE]=$(du -sk --apparent-size $d/usr | cut -f1)
  cp $R/packaging/part/control $d/DEBIAN/; cp $R/packaging/part/copyright $d/usr/share/doc/$n/
  (FILL[DEPENDS]=${FILL[DEPENDS]:+Depends: ${FILL[DEPENDS]}}; fill $d/DEBIAN/control $d/usr/share/doc/$n/copyright)
  sed -i '/^$/d' $d/DEBIAN/control; [ $n != ahl-android ] || sed -i '/^\(Breaks\|Replaces\): /d' $d/DEBIAN/control
  dpkg-deb --root-owner-group -Zzstd -z${AHL_LEVEL:-19} --build $d $to/${n}_${FILL[VERSION]}-1_${FILL[DEB_ARCH]}.deb
}
package_rpm() {   # SPEC
  local dist= spec=$work/${1##*/}; ! grep -q '^ID=.*tumbleweed' /etc/os-release || dist=tumbleweed   # (openSUSE's rpm has no name for it)
  FILL[SOURCES]=$(awk '{print "Source" NR - 1 ": " $0}' <<< "${FILL[SOURCES]}")
  cp $1 $work/; fill $spec
  rpmbuild -bb --define "_topdir $work/rpm" --define "_sourcedir $sources" --define "_rpmdir $to" --define "_rpmfilename %%{NAME}-%%{VERSION}-%%{RELEASE}.%%{ARCH}.rpm" \
    ${dist:+--define "dist .$dist"} ${AHL_LEVEL:+--define "ahl_level $AHL_LEVEL"} $spec
}
package_arch() {   # PKGBUILD
  mkdir $work/arch; cp $1 $work/arch/; fill $work/arch/PKGBUILD
  (cd $work/arch && SRCDEST=$sources PKGDEST=$to PKGEXT=.pkg.tar.zst makepkg -f ${FILL[NAME]:+-d})   # (Arch Linux ARM's default is xz; -d: a part needs the others to run, not to be packed)
}
package_alpine() {   # APKBUILD FILE...
  mkdir $work/ahl-apk; cp "$@" $work/ahl-apk/; fill $work/ahl-apk/APKBUILD
  (cd $work/ahl-apk && export SRCDEST=$sources REPODEST=$work/apk && abuild checksum && abuild -d)
  # (named after the Alpine they are for, as the others' names say it by themselves)
  local f; for f in $(find $work/apk -name '*.apk'); do f=${f%.apk}; mv $f.apk $to/${f##*/}.alpine$(. /etc/os-release; echo ${VERSION_ID%.*}).$ARCH.apk; done
}
