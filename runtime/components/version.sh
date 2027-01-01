# version.sh: (sourced with R set) which AHL is built here, and how each format writes it. Here alone: who needs another form asks here
#   a release         YEAR.MONTH.DAY, what VERSION says (AHL_RELEASE=1); the day's second .1 behind it, up to .59
#   in development    YEAR.MONTH.DAY-HHMM-COMMIT, the commit's time (UTC) and its first 7 digits: after all of the day before, before the day's release. With changes that are not
#                     committed, or from sources nobody can tell the commit of: -local behind it
# ahl_state: COMMIT SECONDS [local]: of the repository this lies in; without git of the archive git made of it (components/commit); without either a commit 0 of the day in VERSION
ahl_state() {
  local commit seconds d
  if git -C $R ls-files --error-unmatch build > /dev/null 2>&1; then
    read -r commit seconds <<< "$(git -C $R log -1 --format='%H %ct')"
    for d in $R ${AHL_SETTINGS:-$R/../settings}; do
      [ ! -d $d ] || [ -z "$(git --no-optional-locks -C $d status --porcelain 2>&1)" ] || { echo $commit $seconds local; return; }
    done
  else
    read -r commit seconds < $R/components/commit
    [[ $commit =~ ^[0-9a-f]{40}$ ]] || { echo 0000000000000000000000000000000000000000 $(date -u -d $(ahl_date $(cat $R/VERSION)) +%s) local; return; }
  fi
  echo $commit $seconds
}
ahl_commit() { local s=$(ahl_state); echo ${s:0:12}; }
# ahl_date VERSION: its YEAR-MONTH-DAY; nothing and 1: it is none
ahl_date() {
  local d=${1:0:10}; d=${d//./-}
  [[ $1 =~ ^20[0-9]{2}(\.[0-9]{2}){2}(\.([1-9]|[1-5][0-9])|-([01][0-9]|2[0-3])[0-5][0-9]-[0-9a-f]{7}(-local)?)?$ && $(date -d $d +%F 2> /dev/null) = "$d" ]] && echo $d
}
ahl_version() {
  local v=$(cat $R/VERSION) commit seconds own
  ahl_date $v > /dev/null && [[ $v != *-* ]] || { echo "VERSION: $v is not YEAR.MONTH.DAY, as 2027.01.08, or 2027.01.08.1 for the day's second" >&2; return 1; }
  read -r commit seconds own <<< "$(ahl_state)"
  if [ "${AHL_RELEASE:-}" != 1 ]; then echo $(date -u -d @$seconds +%Y.%m.%d-%H%M)-${commit:0:7}${own:+-local}; return; fi
  [[ ! $(ahl_date $v) < $(date -u -d @$seconds +%F) ]] \
    || { echo "VERSION: $v is before the day of its commit, $(date -u -d @$seconds +%F) (UTC), and so would be older than what was built in development on that day" >&2; return 1; }
  echo $v
}
# ahl_version_code VERSION: AHL Settings' versionCode, in the same order: 1500 for a day, the minute of a build in development, from 1440 on the releases. It begins above the last one of another
# kind (2026.12.31-0003 had 261231003), and 2^31 is some 3000 years away
ahl_version_code() {
  local day=$(ahl_date $1) n
  [ -n "$day" ] || return 1
  case $1 in *-*) n=${1#*-}; n=$((10#${n:0:2} * 60 + 10#${n:2:2}));; *) n=${1:11}; n=$((1440 + ${n:-0}));; esac
  echo $((261232000 + ($(date -u -d $day +%s) / 86400 - 20819) * 1500 + n))   # (20819: 2027-01-01)
}
# package_version FORMAT VERSION: as FORMAT (deb, rpm, arch, apk) writes AHL's version or that of a part (tools/parts.py): what has a - is before what has none
package_version() {
  local v=${2%%-*} dev=${2#*-}
  [[ $2 = *-* ]] || { echo $v; return; }
  case $1 in
    deb|rpm) echo $v~${dev//-/.};;
    arch) echo ${v}dev$(sed 's/-local$/.1local/; s/-/./' <<< $dev);;   # (to pacman letters alone behind it would be older)
    apk) echo ${v}_pre${dev%%-*}$([[ $dev != *-local ]] || echo _p);;   # (without the commit: it takes one only behind a ~, which no file of a release on GitHub has in its name; _p: it knows no other words)
  esac
}
