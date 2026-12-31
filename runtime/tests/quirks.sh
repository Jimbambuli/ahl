#!/bin/bash
# quirks.sh: the headers of quirks/ (its README.md): each has its fields and names a test that is there; one without a field is refused. rc 1 if any check failed.
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd -P) R=$HERE T=$(mktemp -d) BAD=0; trap 'rm -rf $T' EXIT
. $R/components/quirks.sh
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; BAD=1; fi; }
chk "every quirk has its fields" quirk_check
for f in $(quirk_files); do
  t=$(quirk_field $f Test)
  chk "${f##*/}: its test ($t)" '[ -e "$R/$t" ] || [[ $t = "none of its own;"* ]]'
done
mkdir $T/quirks; R=$T
fields() { printf 'Description: one\n more\nBug: none\nApplied-Upstream: 2\nAffects: x\nTest: y\nApplies-To: p/q\n\nBug: not the header\n'; }
fields > $T/quirks/a.diff; fields | sed 's,^.,// &,; s,^//  ,//  ,' > $T/quirks/b.rs
chk "a text of two lines, in a patch and in a source file" '[ "$(quirk_field $T/quirks/a.diff Description)|$(quirk_field $T/quirks/b.rs Description)" = "one more|one more" ]'
chk "a patch and its project" '[ "$(quirk_patches)" = "p/q $T/quirks/a.diff" ]'
for n in Description Bug Applied-Upstream Affects Test Applies-To; do
  fields | sed "s/^$n: .*/$n:/; /^ more/d" > $T/quirks/a.diff
  chk "without $n: refused" '! quirk_check 2> $T/err && grep -q "a.diff: no $n" $T/err'
done
exit $BAD
