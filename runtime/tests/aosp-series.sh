#!/bin/bash
# aosp-series.sh [RUNTIME]: apply_series of RUNTIME/components/aosp.sh (default: this checkout) on small git projects instead of the AOSP tree. A reused tree must equal a fresh checkout of the same series (files only a dropped patch or project added are gone), files not ours stay, a file of ours changed by hand is a conflict.
# Steps on one tree: A+B -> A -> A+B -> A+B without project two -> A+B, each compared with a fresh tree; then the conflict; then B's file in the project's new HEAD. Output: one line per check, "ok"/"FAIL"; rc 1 if any failed.
set -u
RT=$(cd "${1:-$(dirname "$0")/..}" && pwd -P)
T=$(mktemp -d); trap 'rm -rf $T' EXIT
FAILS=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; FAILS=$((FAILS + 1)); }
git() { command git -c user.name=t -c user.email=t@t -c init.defaultBranch=main "$@"; }

# the upstream projects: one/a and two/b, one commit each
for p in one two; do mkdir -p $T/up/$p; git -C $T/up/$p init -q; done
printf 'a1\na2\na3\n' > $T/up/one/a; git -C $T/up/one add a; git -C $T/up/one commit -qm a
printf 'b1\nb2\n' > $T/up/two/b; git -C $T/up/two add b; git -C $T/up/two commit -qm b
# the patches as diffs against HEAD: A changes one/a, B adds one/Extra.java, C changes two/b and adds two/sub/dir/New.java
mkdir -p $T/patches
mkpatch() {   # PROJECT NAME EDIT...
  local p=$1 n=$2 w=$T/mk; shift 2; rm -rf $w; git clone -q $T/up/$p $w; (cd $w && eval "$@" && git add -A && git diff --cached HEAD) > $T/patches/$n.diff; }
mkpatch one A "sed -i s/a2/a2-A/ a"
mkpatch one B "printf 'class Extra {}\n' > Extra.java"
mkpatch two C "sed -i s/b2/b2-C/ b; mkdir -p sub/dir; printf 'class New {}\n' > sub/dir/New.java"
runtime() {   # DIR SERIES-LINE...: a runtime checkout of DIR with this series
  mkdir -p $1/components $1/aosp/patches; cp $RT/components/{aosp,arch,quirks}.sh $1/components/; mkdir -p $1/quirks; cp $T/patches/*.diff $1/aosp/patches/
  local d=$1; shift; printf '%s\n' "$@" > $d/aosp/patches/series; }
runtime $T/AB "one A.diff" "one B.diff" "two C.diff"
runtime $T/A "one A.diff" "two C.diff"
runtime $T/ABno2 "one A.diff" "one B.diff"
tree() { mkdir -p $1; for p in one two; do git clone -q $T/up/$p $1/$p; done; }
apply() {   # TREE SERIES
  ( set -eo pipefail; R=$T/$2 X=$1 C=$T ARCH=x86_64; source $R/components/arch.sh; source $R/components/aosp.sh; apply_series ) > $T/apply.log 2>&1; }   # as build runs it
# the files of a tree outside .git with their content, files not ours (FOREIGN) left out
state() { (cd $1 && find . -path '*/.git' -prune -o -type f -print | grep -v -x -F -f <(printf '%s\n' ${FOREIGN:-/}) | LC_ALL=C sort | xargs sha1sum); }
# its directories, those holding a file not ours left out
dirs() { (cd $1 && find . -path '*/.git' -prune -o -type d -print | LC_ALL=C sort | grep -v -x -F -f <(for f in ${FOREIGN:-}; do d=${f%/*}; while [ "$d" != . ]; do echo $d; d=${d%/*}; done; done; echo /)); }
same_as_fresh() {   # SERIES STEP
  local f=$T/fresh-${2// /}; tree $f; apply $f $1
  if [ "$(state $T/w)" = "$(state $f)" ] && [ "$(dirs $T/w)" = "$(dirs $f)" ]; then ok "$2: the reused tree is the fresh tree of $1"
  else bad "$2: the reused tree differs from the fresh tree of $1:"; diff <(state $T/w; dirs $T/w) <(state $f; dirs $f) | sed 's/^/     /'; fi; }

# 1. the series' steps on one reused tree, with a file not ours in each project
tree $T/w
echo notes > $T/w/one/notes.txt; mkdir -p $T/w/two/sub; echo mine > $T/w/two/sub/mine.txt
FOREIGN="./one/notes.txt ./two/sub/mine.txt"
step=0
for s in AB A AB ABno2 AB; do
  step=$((step + 1))
  if apply $T/w $s; then same_as_fresh $s "step $step"; else bad "step $step: apply_series $s failed:"; sed 's/^/     /' $T/apply.log; fi
  [ "$(cat $T/w/one/notes.txt 2>/dev/null)" = notes ] && [ "$(cat $T/w/two/sub/mine.txt 2>/dev/null)" = mine ] \
    && ok "step $step: the files that are not ours are there" || bad "step $step: a file that is not ours is gone"
done

# 2. a file of ours changed by hand, then its patch leaves the series: conflict, the file and the files not ours stay
rm -rf $T/c; tree $T/c; echo notes > $T/c/one/notes.txt
apply $T/c AB; echo "// by hand" >> $T/c/one/Extra.java
if apply $T/c A; then bad "a file of ours changed by hand: apply_series did not report a conflict"
else grep -q 'conflict' $T/apply.log && ok "a file of ours changed by hand: conflict reported ($(grep -m1 conflict $T/apply.log))" \
  || bad "a file of ours changed by hand: apply_series failed without naming a conflict: $(head -3 $T/apply.log)"; fi
grep -q 'by hand' $T/c/one/Extra.java 2>/dev/null && ok "the changed file is kept" || bad "the changed file is gone"
[ "$(cat $T/c/one/notes.txt 2>/dev/null)" = notes ] && ok "the file that is not ours is kept" || bad "the file that is not ours is gone"
# and the same for a project that leaves the series as a whole
rm -rf $T/c; tree $T/c; apply $T/c AB; echo "// by hand" >> $T/c/two/sub/dir/New.java
if apply $T/c ABno2; then bad "a project leaves the series with a file of ours changed by hand: no conflict"
else grep -q conflict $T/apply.log && ok "a project leaves the series with a file of ours changed by hand: conflict" \
  || bad "a project leaves the series, changed file: failed without naming a conflict: $(head -3 $T/apply.log)"; fi
grep -q 'by hand' $T/c/two/sub/dir/New.java 2>/dev/null && ok "its changed file is kept" || bad "its changed file is gone"

# 3. B's file comes into project one's HEAD (another content): series A keeps HEAD's file, it is not removed
printf 'class Extra { int upstream; }\n' > $T/up/one/Extra.java; git -C $T/up/one add Extra.java; git -C $T/up/one commit -qm upstream
git -C $T/w/one fetch -q; git -C $T/w/one reset -q FETCH_HEAD   # the project moves to the new revision, its files as they were
apply $T/w A && [ "$(cat $T/w/one/Extra.java 2>/dev/null)" = "class Extra { int upstream; }" ] \
  && ok "B's file in the new HEAD: series A leaves HEAD's file" || { bad "B's file in the new HEAD: series A did not leave HEAD's file"; sed 's/^/     /' $T/apply.log; }

# 4. a security fix comes before our patches, one deletes a file: deleted with it, there again without it
mkpatch one S "sed -i s/a1/a1-S/ a"; mkpatch one E "sed -i s/a1/a1-S/ a; git commit -qam s; sed -i s/a2/a2-E/ a"; mkpatch two D "git rm -q b"
runtime $T/SA "one E.diff"
mkdir -p $T/SA/aosp/security/2026-01; cp $T/patches/[SD].diff $T/SA/aosp/security/2026-01/; printf 'one S.diff\ntwo D.diff\n' > $T/SA/aosp/security/2026-01/series
rm -rf $T/s; tree $T/s
apply $T/s SA && [ "$(cat $T/s/one/a | tr '\n' ' ')" = "a1-S a2-E a3 " ] && [ ! -e $T/s/two/b ] \
  && ok "a security fix before our patch for the same lines, a file deleted" || { bad "security fixes"; sed 's/^/     /' $T/apply.log; }
apply $T/s A && [ "$(cat $T/s/one/a | tr '\n' ' ')" = "a1 a2-A a3 " ] && [ "$(head -1 $T/s/two/b)" = b1 ] \
  && ok "without the security fixes: the deleted file is back" || { bad "back from the security fixes"; sed 's/^/     /' $T/apply.log; }

# 5. a quirk comes after our patches, for the project its header names; its file gone, only its change is gone
runtime $T/Q "one A.diff" "two C.diff"
mkpatch one Q "sed -i s/a2/a2-A/ a; git commit -qam a; sed -i s/a2-A/a2-Q/ a"
{ printf 'Description: q\n more\nApplies-To: one\n\n'; cat $T/patches/Q.diff; } > $T/Q/quirks/q.diff
rm -rf $T/q; tree $T/q
apply $T/q Q && [ "$(sed -n 2p $T/q/one/a)" = a2-Q ] && grep -q b2-C $T/q/two/b && ok "a quirk after our patch for the same line" || { bad "a quirk"; sed 's/^/     /' $T/apply.log; }
rm $T/Q/quirks/q.diff
apply $T/q Q && [ "$(sed -n 2p $T/q/one/a)" = a2-A ] && grep -q b2-C $T/q/two/b && ok "without its file: our patches alone" || { bad "without the quirk"; sed 's/^/     /' $T/apply.log; }

echo "$FAILS failed"
[ $FAILS = 0 ]
