# version.sh: (sourced with R set) which AHL is built here
# ahl_commit: the runtime's commit (AHL_RUNTIME_COMMIT, else git)
ahl_commit() { echo ${AHL_RUNTIME_COMMIT:-$(git -C $R ls-files --error-unmatch build > /dev/null 2>&1 && git -C $R rev-parse --short=12 HEAD || echo unknown)}; }
# ahl_date VERSION: YEAR-MONTH-DAY of YEAR.MONTH.DAY-NUMBER, the number that of the day's builds, from 0001 on; nothing and 1: it is none
ahl_date() {
  local d=${1%-*}; d=${d//./-}
  [[ $1 =~ ^20[0-9]{2}(\.[0-9]{2}){2}-[0-9]{4}$ && $1 != *-0000 && $(date -d $d +%F 2> /dev/null) = "$d" ]] && echo $d
}
# ahl_version: VERSION in a release (AHL_RELEASE=1), else VERSION-dev+COMMIT, which is before it; the Android half and the Linux half run together only when it is the same
ahl_version() {
  local v=$(cat $R/VERSION) c=$(ahl_commit)
  ahl_date $v > /dev/null || { echo "VERSION: $v is not YEAR.MONTH.DAY-NUMBER, as 2026.12.30-0001" >&2; return 1; }
  [ "${AHL_RELEASE:-}" = 1 ] || v=$v-dev+${c:0:8}; echo $v
}
