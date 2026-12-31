# build.sh: (sourced by make-ahl) the packages ahl and ahl-android of this distribution: its recipe here filled in, and built with its own tool from archives in one directory, without the network.
# In a recipe: @VERSION@ (as the distribution writes it), @AHL_VERSION@, @STATE@ (which AHL it is: components/version.sh), @SOURCES@, @SUMS@, and from data/packages.txt @BUILD@, @RUN@, @WANTS@

packages() {   # ARCHIVE of the Android half
  local half=$1 version work=$C/packages from=$C/packages/sources to=$O/packages files; declare -A FILL
  . $R/components/version.sh; version=$(ahl_version)
  [ -f "$half" ] && [ "${half##*/}" = ahl-android-$version-$ARCH.tar.zst ] || die "packages: the Android half of this version: make-ahl packages ahl-android-$version-$ARCH.tar.zst"
  gather_sources
  distribution
  fill_common
  case $DCOL in
    0) package_deb;;
    1|4) package_rpm;;
    2) package_arch;;
    3) package_alpine;;
    *) die "packages: no recipe for this distribution";;
  esac
}

# (the functions below: with the variables of packages)
# sources/: the two halves' archives and this repository, which is unpacked in ahl/runtime too
gather_sources() {
  local f
  fresh $work; mkdir -p $from $to $work/ahl
  linux_sources; for f in $LINUX_SOURCES; do cp $LS/$f $from/; done
  cp --reflink=auto "$half" "$half.sha256" $from/
  if git -C $R ls-files --error-unmatch build > /dev/null 2>&1; then mkdir $work/ahl/runtime; git -C $R archive HEAD | tar -x -C $work/ahl/runtime; else cp -r $R $work/ahl/runtime; fi
  tar -c -C $work ahl | xz -T0 > $from/ahl-$version-source-ahl.tar.xz
}
# what is the same in every recipe, or differs by the names and the separator of the lists only
fill_common() {
  local f release=$RELEASES/${AHL_TAG:-v$version} separator=', '
  files=("$release/ahl-$version-source-ahl.tar.xz" "$release/ahl-android-$version-$ARCH.tar.zst" "$release/ahl-android-$version-$ARCH.tar.zst.sha256")
  for f in $LINUX_SOURCES; do files+=("${AI_URL[$f]}"); done
  FILL[AHL_VERSION]=$version FILL[VERSION]=$(package_version $version '~dev+')
  if [ "${AHL_RELEASE:-}" = 1 ]; then FILL[STATE]=AHL_RELEASE=1; else FILL[STATE]=AHL_RUNTIME_COMMIT=$(ahl_commit); fi
  FILL[SOURCES]=$(printf '%s\n' "${files[@]}")
  FILL[SUMS]=$(cd $from; for f in "${files[@]##*/}"; do sha256sum $f | cut -d' ' -f1; done)
  case $DCOL in 2|3) separator=' ';; esac
  FILL[BUILD]=$(names "${DCOL:-0}" "$separator" both linux codecs)
  FILL[RUN]=$(names "${DCOL:-0}" "$separator" run)
  FILL[WANTS]=$(names "${DCOL:-0}" "$separator" wants)
}
# package_version VERSION DEV: 2026.12.30-0002 is 2026.12.30.0002 in every distribution; DEV: what it writes for the -dev+ of a build that comes before that
package_version() { local v=${1/-/.}; echo ${v/-dev+/$2}; }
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
  FILL[DATE]=$(date -R -d $(ahl_date ${version%-dev*}))
  cp -r $R/packaging/debian $work/ahl/runtime/; fill $work/ahl/runtime/debian/*
  mv $from $work/ahl/
  (cd $work/ahl/runtime && dpkg-buildpackage -b -us -uc)
  mv $work/ahl/*.deb $to/
}
package_rpm() {
  local dist=; ! grep -q '^ID=.*tumbleweed' /etc/os-release || dist=tumbleweed   # (openSUSE's rpm has no name for it)
  FILL[SOURCES]=$(awk '{print "Source" NR - 1 ": " $0}' <<< "${FILL[SOURCES]}")
  cp $R/packaging/ahl.spec $work/; fill $work/ahl.spec
  rpmbuild -bb --define "_topdir $work/rpm" --define "_sourcedir $from" --define "_rpmdir $to" --define "_rpmfilename %%{NAME}-%%{VERSION}-%%{RELEASE}.%%{ARCH}.rpm" \
    ${dist:+--define "dist .$dist"} ${AHL_LEVEL:+--define "ahl_level $AHL_LEVEL"} $work/ahl.spec
}
package_arch() {
  # makepkg finds no libraries: the packages they are built with, which there are the libraries' own
  FILL[RUN]+=" $(WHAT='^pc:' names 2 ' ' both linux codecs | sed 's/ [^ ]*-\(protocols\|headers\|icd-loader\)//g')"
  FILL[VERSION]=$(package_version $version dev+) FILL[WANTS]=$(sed "s/[^ ]*/'&'/g" <<< "${FILL[WANTS]}")
  mkdir $work/arch; cp $R/packaging/PKGBUILD $work/arch/; fill $work/arch/PKGBUILD
  (cd $work/arch && SRCDEST=$from PKGDEST=$to PKGEXT=.pkg.tar.zst makepkg -f)   # (Arch Linux ARM's default is xz)
}
package_alpine() {
  FILL[VERSION]=$(package_version $version _pre~)
  mkdir $work/ahl-apk; cp $R/packaging/{APKBUILD,ahl.post-install} $work/ahl-apk/; fill $work/ahl-apk/APKBUILD
  (cd $work/ahl-apk && export SRCDEST=$from REPODEST=$work/apk && abuild checksum && abuild -d)
  # (named after the Alpine they are for, as the others' names say it by themselves)
  local f; for f in $(find $work/apk -name '*.apk'); do f=${f%.apk}; mv $f.apk $to/${f##*/}.alpine$(. /etc/os-release; echo ${VERSION_ID%.*}).$ARCH.apk; done
}
