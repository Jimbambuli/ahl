# The workarounds for faults of others (quirks/README.md), one file each: found by their names, no list to keep. Sourced; $R: this directory.
quirk_files() { [ ! -d $R/quirks ] || find $R/quirks -maxdepth 1 -type f ! -name README.md ! -name Android.bp | LC_ALL=C sort; }
# FILE FIELD: its text on one line. The header is the first paragraph, in a source file as // comments; a line that begins with a space goes on
quirk_field() {
  awk -v field="$2" '
    {sub(/^\/\/ ?/, "")}
    !NF {if (begun) exit; next}
    {begun = 1}
    /^[^ ]/ {on = index($0, field ":") == 1; if (on) $0 = substr($0, length(field) + 2)}
    on {gsub(/^ +| +$/, ""); text = text (text == "" ? "" : " ") $0}
    END {print text}' "$1"
}
# every file says what is needed to judge it and to take it away
quirk_check() {
  local f n bad=0
  for f in $(quirk_files); do
    n="Description Bug Applied-Upstream Affects Test"; [[ $f != *.diff ]] || n+=" Applies-To"
    for n in $n; do [ -n "$(quirk_field $f $n)" ] || { echo "quirks/${f##*/}: no $n in its header (quirks/README.md)" >&2; bad=1; }; done
  done
  return $bad
}
# "PROJECT FILE" of the patches, applied after all others: AOSP's projects by their path, or (quirk_patches virglrenderer) that one's files alone
quirk_patches() {
  local f p
  for f in $(quirk_files); do
    [[ $f = *.diff ]] || continue
    p=$(quirk_field $f Applies-To)
    if [ -n "${1:-}" ]; then [ $p != $1 ] || echo $f; elif [ $p != virglrenderer ]; then echo $p $f; fi
  done
}
quirk_list() {
  local f
  for f in $(quirk_files); do
    printf '%s\n  affects:          %s\n  applied upstream: %s\n' "$(basename ${f%.*})" "$(quirk_field $f Affects)" "$(quirk_field $f Applied-Upstream)"
  done
}
