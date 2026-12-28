# build.sh: (sourced by make-ahl) the packages ahl and ahl-android of this distribution: its recipe here filled in, and built with its own tool from archives in one directory, without the network.
# In a recipe: @VERSION@ (as the distribution writes it), @AHL_VERSION@, @STATE@ (which AHL it is: components/version.sh), @SOURCES@, @SUMS@, and from data/packages.txt @BUILD@, @RUN@, @WANTS@
# names COLUMN SEPARATOR USE...: the packages that data/packages.txt has for them (with WHAT: of its lines of that pattern); a|b: either
names() {
  local c=$1 s=$2; shift 2
  awk -v c=$((c + 3)) -v use=" $* " -v what="$WHAT" '$2 ~ what && index(use, " " $1 " ") && $c != "-" {print $c}' $R/data/packages.txt | tr , '\n' | awk '!n[$0]++' | sed 's/|/ | /g' | paste -sd, | sed "s/,/$s/g"
}
# fill FILE...: in place
fill() { local k a=(); for k in "${!FILL[@]}"; do a+=("@$k@" "${FILL[$k]}"); done; python3 -Ic 'import sys
n, a = int(sys.argv[1]), sys.argv[2:]
for f in a[n:]:
    s = open(f).read()
    for k, v in zip(a[:n:2], a[1:n:2]): s = s.replace(k, v)
    open(f, "w").write(s)' ${#a[@]} "${a[@]}" "$@"; }
packages() {   # ARCHIVE of the Android half
  local a=$1 V B=$C/packages S=$C/packages/sources P=$O/packages f col=0 s=', ' u; declare -A FILL
  . $R/components/version.sh; V=$(ahl_version)
  [ -f "$a" ] && [ "${a##*/}" = ahl-android-$V-$ARCH.tar.zst ] || die "packages: the Android half of this version: make-ahl packages ahl-android-$V-$ARCH.tar.zst"
  [ ! -e $B ] || rm -rf --one-file-system $B; mkdir -p $S $P $B/ahl
  linux_sources; for f in $LINUX_SOURCES; do cp ${AHL_LINUX_SOURCES:-$TL/linux}/$f $S/; done
  cp --reflink=auto "$a" "$a.sha256" $S/
  if git -C $R ls-files --error-unmatch build > /dev/null 2>&1; then mkdir $B/ahl/runtime; git -C $R archive HEAD | tar -x -C $B/ahl/runtime; else cp -r $R $B/ahl/runtime; fi
  tar -c -C $B ahl | xz -T0 > $S/ahl-$V-source-ahl.tar.xz
  [ "${AHL_RELEASE:-}" = 1 ] && FILL[STATE]=AHL_RELEASE=1 || FILL[STATE]=AHL_RUNTIME_COMMIT=$(ahl_commit)
  FILL[AHL_VERSION]=$V; u=$RELEASES/${AHL_TAG:-v$V}
  f=("$u/ahl-$V-source-ahl.tar.xz" "$u/ahl-android-$V-$ARCH.tar.zst" "$u/ahl-android-$V-$ARCH.tar.zst.sha256"); for V in $LINUX_SOURCES; do f+=("${AI_URL[$V]}"); done; V=${FILL[AHL_VERSION]}
  FILL[SOURCES]=$(printf '%s\n' "${f[@]}"); FILL[SUMS]=$(cd $S; for f in "${f[@]##*/}"; do sha256sum $f | cut -d' ' -f1; done)
  distribution; col=$DCOL; case $col in 2|3) s=' ';; esac
  FILL[BUILD]=$(names $col "$s" both linux codecs) FILL[RUN]=$(names $col "$s" run) FILL[WANTS]=$(names $col "$s" wants)
  FILL[VERSION]=${V//-/\~}
  case $col in
    0) FILL[DATE]=$(date -R -d "$(sed -n 's/.*<release .*date="\([^"]*\)".*/\1/p' $R/data/desktop/*.metainfo.xml)")
       cp -r $R/packaging/debian $B/ahl/runtime/; fill $B/ahl/runtime/debian/*; mv $S $B/ahl/
       (cd $B/ahl/runtime && dpkg-buildpackage -b -us -uc); mv $B/ahl/*.deb $P/;;
    1|4) FILL[SOURCES]=$(awk '{print "Source" NR - 1 ": " $0}' <<< "${FILL[SOURCES]}")
       cp $R/packaging/ahl.spec $B/; fill $B/ahl.spec
       rpmbuild -bb --define "_topdir $B/rpm" --define "_sourcedir $S" --define "_rpmdir $P" --define "_rpmfilename %%{NAME}-%%{VERSION}-%%{RELEASE}.%%{ARCH}.rpm" ${AHL_LEVEL:+--define "ahl_level $AHL_LEVEL"} $B/ahl.spec;;
    2) # makepkg finds no libraries: the packages they are built with, which there are the libraries' own
       FILL[RUN]+=" $(WHAT='^pc:' names 2 ' ' both linux codecs | sed 's/ [^ ]*-\(protocols\|headers\|icd-loader\)//g')"
       FILL[VERSION]=$(sed 's/-beta/beta/; s/-rc/rc/; s/-/./g' <<< $V) FILL[WANTS]=$(sed "s/[^ ]*/'&'/g" <<< "${FILL[WANTS]}")
       mkdir $B/arch; cp $R/packaging/PKGBUILD $B/arch/; fill $B/arch/PKGBUILD
       (cd $B/arch && SRCDEST=$S PKGDEST=$P makepkg -f);;
    3) FILL[VERSION]=$(sed 's/-beta\./_beta/; s/-rc\./_rc/; s/-dev+/~/' <<< $V)
       mkdir $B/ahl-apk; cp $R/packaging/{APKBUILD,ahl.post-install} $B/ahl-apk/; fill $B/ahl-apk/APKBUILD
       (cd $B/ahl-apk && export SRCDEST=$S REPODEST=$P && abuild checksum && abuild -d);;
    *) die "packages: no recipe for this distribution";;
  esac
}
