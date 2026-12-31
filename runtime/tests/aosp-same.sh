#!/bin/bash
# aosp-same.sh X OLD NEW [PROJECT...]: do two patch series give the same AOSP tree? OLD and NEW are directories with a series file (aosp/patches of two checkouts), X is the repo checkout; all projects or those named.
# Each project of either series: a bare clone that shares X's objects, "HEAD + OLD" and "HEAD + NEW" as git trees (X itself is only read). For work on the patches that must not change what is built.
# Before OLD and NEW come the security fixes beside each (../security/YYYY-MM/series), after them the quirks (../../quirks), as in the build.
# NEW's patches must also apply one by one, each changing something. Output: a line per project, "same"/"DIFF"/"FAIL", with the tree's hash and the number of patches; rc 1 if any is not "same".
set -u
X=$(cd "$1" && pwd -P) OLD=$(cd "$2" && pwd -P) NEW=$(cd "$3" && pwd -P); shift 3
T=$(mktemp -d); trap 'rm -rf $T' EXIT
BAD=0
. $(dirname "$0")/../components/quirks.sh
patches() { local s; for s in $1/../security/*/series $1/series; do [ ! -f $s ] || awk -v p=$2 -v d=${s%/series} '$1 == p {print d "/" $2}' $s; done; (R=$1/../..; quirk_patches | awk -v p=$2 '$1 == p {print $2}'); }
# the tree of HEAD + the series DIR on stdout
tree() {   # DIR PROJECT
  local f prev now
  $G read-tree HEAD && prev=$($G write-tree) || return 1
  for f in $(patches $1 $2); do
    $G apply --cached $f 2> $T/err || { echo "$f does not apply: $(head -1 $T/err)" >&2; return 1; }
    now=$($G write-tree) || return 1
    [ "$now" != "$prev" ] || { echo "$f changes nothing" >&2; return 1; }
    prev=$now
  done
  echo $prev; }

for d in $OLD $NEW $(ls -d $NEW/../security/*/ 2> /dev/null); do   # every file is in its series, once
  diff <(awk '{print $2}' $d/series | sort) <(cd $d && ls | grep -v -x series | sort) > $T/files \
    || { echo "FAIL $d: series and files differ:"; cat $T/files; BAD=1; }
done
for p in ${@:-$(awk '{print $1}' $OLD/series $NEW/series <(R=$NEW/../..; quirk_patches) | sort -u)}; do
  r=$T/$(echo $p | tr / -).git
  git clone -q --shared --bare $X/$p $r || { echo "FAIL $p: no clone"; BAD=1; continue; }
  # the clone's HEAD is X's, on whatever branch or detached
  h=$(git -C $X/$p rev-parse HEAD); git -C $r update-ref --no-deref HEAD $h
  G="env GIT_INDEX_FILE=$r/idx git -C $r"
  n="$(patches $OLD $p | wc -l) -> $(patches $NEW $p | wc -l) patches"
  if ! a=$(tree $OLD $p) || ! b=$(tree $NEW $p); then echo "FAIL $p ($n)"; BAD=1; continue; fi
  if [ $a = $b ]; then echo "same $p $a ($n)"
  else echo "DIFF $p $a $b ($n)"; $G diff --stat $a $b | sed 's/^/     /'; BAD=1; fi
done
exit $BAD
