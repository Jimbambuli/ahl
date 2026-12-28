# update.sh: AHL's own updates (sourced by ahl). AppImageUpdate's appimageupdatetool (update/ in the AppImage) does them: it looks for one, loads only what differs and
# compares the signatures. Here is that no older AHL is taken, when it looks, that AHL's file stays as it is until the tool has accepted the new one, and what AHL Settings shows.
# Only a signed AppImage has update/key (appimage/build.sh) and updates: the tool takes any file as the update of an unsigned one.
#   $W/updates: for AHL Settings (ahl.AppConfig: updates), KEY VALUE a line: state idle|checking|current|found|loading|ready|failed|system (a package: the system updates it), why net|signature|older|write|space|gnupg,
#               checked (the last look that got an answer, in seconds), loaded and size (bytes of the differences), file (AHL's), old (the previous one), self (the file this is about)
#   $AHL_RUN/update.fifo: a line per request: check, load, cancel, due (look if the time has come). It is there while updates are possible
UPDATES=$W/updates UPDATE_FIFO=$AHL_RUN/update.fifo UPDATE_TOOL=$T/update/appimageupdatetool
UPDATE_STILL=300   # seconds without progress until the tool is ended: a dead connection
declare -A UP
up_read() { local k v; UP=(); [ ! -f $UPDATES ] || while read -r k v; do UP[$k]=$v; done < $UPDATES; }
up_state() {   # STATE [WHY]
  local k; UP[state]=$1 UP[why]=$2
  for k in "${!UP[@]}"; do [ -z "${UP[$k]}" ] || echo "$k ${UP[$k]}"; done > $UPDATES.new && mv -f $UPDATES.new $UPDATES
}
update_self() { stat -Lc '%i-%s-%Y' "$CLI" 2> /dev/null; }

# is a look due? AHL Settings' «Look for updates»; without it never. A time of the last look that is still to come: the clock was set back
update_due() {
  local d now=$(date +%s) last=${UP[checked]:-0}
  case $(sed -n "s/^$STARTER updates //p" $AHL_SYS/system/app-config 2> /dev/null) in daily) d=1;; weekly) d=7;; monthly) d=30;; *) return 1;; esac
  [ $last -gt $now ] || [ $((now - last)) -ge $((d * 86400)) ]
}

# [quiet]: a look that got no answer leaves things as they were
update_check() {
  local r=0 f; f=$(readlink -f "$CLI")
  [ -n "$1" ] || up_state checking
  timeout 120 $UPDATE_TOOL -j "$f" & UPDATE_PID=$!
  wait $UPDATE_PID || r=$?
  echo "looked for an update of $f: $r"
  case $r in 0|1) UP[checked]=$(date +%s); [ $r = 0 ] && up_state current || up_state found;; *) [ -n "$1" ] || up_state failed net;; esac
}

# AHL's version in an AppImage: FILE DIR (to unpack in). Out of the signed image, not by a name; the AppImage's own runtime reads it, a desktop may have no unsquashfs
update_version() {
  rm -rf --one-file-system "$2"; mkdir "$2" || return 1
  (cd "$2" && env -u TARGET_APPIMAGE timeout 60 "$1" --appimage-extract ahl/data/version < /dev/null > /dev/null 2>&1; cat squashfs-root/ahl/data/version 2> /dev/null)
}
# is version $1 before $2? 1.0.0-beta.2-dev+COMMIT < 1.0.0-beta.2 < 1.0.0-beta.10 < 1.0.0-rc.1 < 1.0.0; builds of one version (what is after the +) are equal
update_older() {
  local a=${1%%+*} b=${2%%+*}; a=${a//-/\~} b=${b//-/\~}
  [ "$a" != "$b" ] && [ "$(printf '%s\n' "$a" "$b" | LC_ALL=C sort -V | head -1)" = "$a" ]
}

hundredths() { local i=${1%%.*} f=; [[ $1 != *.* ]] || f=${1#*.}; f=${f}00; H=$((10#${i:-0} * 100 + 10#${f:0:2})); }
# the tool works on a second name of the file in a directory beside it; the finished one takes the file's place at once. The world that runs goes on with the old
# file, which stays under a name of its own. What a broken connection leaves (*.part) the tool uses the next time
update_load() {
  local f d n s old v w c r=0 log= base= last= moved=$SECONDS told= size need got
  f=$(readlink -f "$CLI") d=${f%/*} n=${f##*/}; s=$d/.$n.update old=$d/${n%.AppImage}-old.AppImage
  unset UP[loaded] UP[size]; UP[file]=$f
  command -v gpg > /dev/null || { up_state failed gnupg; return; }
  { [ -w "$d" ] && mkdir -p "$s"; } || { up_state failed write; return; }
  exec 4< "$s"; flock -n 4 || return 0   # another AHL_HOME of the same file
  find "$s" -mindepth 1 -maxdepth 1 ! -name '*.part' -exec rm -rf --one-file-system {} +
  [ $(($(df --output=avail -B1 "$d" | tail -1))) -gt $(stat -c %s "$f") ] || { up_state failed space; return; }
  up_state loading
  ln "$f" "$s/$n" 2> /dev/null || cp --reflink=auto -p "$f" "$s/$n" || { up_state failed write; return; }
  exec 5< <(exec env LC_ALL=C TMPDIR="$s" nice $UPDATE_TOOL -O "$s/$n" 2>&1); UPDATE_PID=$!
  while :; do
    IFS= read -r -t $UPDATE_STILL -d $'\r' c <&5 || r=$?
    if [[ $c =~ ([0-9.]+)%\ done(\ \([0-9.]+\ of\ ([0-9.]+))? ]]; then
      [ "${BASH_REMATCH[1]}" = "$last" ] || { last=${BASH_REMATCH[1]} moved=$SECONDS; }
      [ -z "${BASH_REMATCH[3]}" ] || size=${BASH_REMATCH[3]}
      if [ -n "$base" ] && [ -n "$size" ] && [ "$told" != "$last $SECONDS" ]; then told="$last $SECONDS"
        hundredths $size; size=$H; hundredths $last; got=$H   # (MiB and per cent, both of the whole file)
        need=$((size * 1048576 / 100 * (10000 - base) / 10000)) got=$((size * 1048576 / 100 * (got > base ? got - base : 0) / 10000)) size=
        [ "${UP[loaded]} ${UP[size]}" = "$got $need" ] || { UP[loaded]=$got UP[size]=$need; up_state loading; }
      fi
    fi
    [[ ! $c =~ from\ seed\ files:\ ([0-9.]+)% ]] || { hundredths ${BASH_REMATCH[1]}; base=$H; }
    [[ $c != *$'\n'* ]] || { log+=$c; echo "$c"; }
    if [ $r -gt 128 ] || [ $((SECONDS - moved)) -ge $UPDATE_STILL ]; then echo "no progress for $UPDATE_STILL s: ended"; kill -KILL $UPDATE_PID; break; fi
    [ $r = 0 ] || break
  done
  r=0; wait $UPDATE_PID || r=$?; exec 5<&-
  echo "appimageupdatetool: $r"
  if [ $r = 0 ] && [[ $log == *"New AppImage signature validation report"* ]]; then
    # an older AHL with a good signature is no update; who wants it back starts its file
    v=$(update_version "$f" "$s/v") w=$(update_version "$s/$n" "$s/v"); echo "AHL $v -> ${w:-no version}"
    if [ -z "$w" ] || update_older "$w" "$v"; then up_state failed older
    elif [ -f "$s/$n" ] && ! [ "$s/$n" -ef "$f" ] && { ln -fT "$f" "$old" || cp --reflink=auto -p "$f" "$old"; } && mv -fT "$s/$n" "$f"; then
      UP[old]=$old UP[self]=$(update_self); up_state ready
    else up_state failed write; fi
  elif [ $r = 0 ] && [[ $log == *"Update not required"* ]]; then up_state current
  elif [ $r = 0 ] || [[ $log == *"checksum matches OK"* ]]; then up_state failed signature
  elif [[ $log == *"No space left"* ]]; then up_state failed space
  else up_state failed net; return; fi
  rm -rf --one-file-system "$s"
}

update_stop() { [ -z "$UPDATE_JOB" ] || { kill $UPDATE_JOB; wait $UPDATE_JOB; } 2> /dev/null; UPDATE_JOB=; }
update_run() {   # one at a time; one that is ready waits for AHL's next start
  { [ -z "$UPDATE_JOB" ] || ! kill -0 $UPDATE_JOB 2> /dev/null; } || return 0
  up_read; [ "${UP[state]}" != ready ] || return 0
  ( exec 3>&-; UPDATE_PID=; trap '[ -z "$UPDATE_PID" ] || kill $UPDATE_PID; exit 0' TERM; "$@" ) & UPDATE_JOB=$!
}
# a package's files were replaced (another file has components.txt's name): the new version's command ends this world if no app is open, else tells the user (ahl current)
package_serve() {
  local v; v=$(version); exec 4< $T/components.txt
  while :; do
    read -r -t 10 <&3 || [ ! $T/components.txt -ef /proc/self/fd/4 ] || continue
    settled; [ -f $T/components.txt ] || continue
    exec 4< $T/components.txt; [ "$(version)" != "$v" ] || continue
    echo "AHL's package was updated"; $AHL_COMMAND boot
  done
}
# beside the broker as long as it runs
updates_serve() {
  local r=due s
  set +e; rm -f $UPDATE_FIFO
  [ -z "$AHL_COMMAND" ] || { up_read; up_state system; exec 3<> <(:); package_serve; }
  [ -n "$CLI" ] && [ -s $T/update/key ] || return 0
  UPDATE_JOB=; trap 'update_stop; rm -f $UPDATE_FIFO; exit 0' TERM
  # what was found is about the file it was found with; what was going on has ended
  up_read; s=$(update_self); [ "${UP[self]}" = "$s" ] && [[ ${UP[state]} == @(found|current) ]] || { UP[self]=$s; unset UP[loaded] UP[size]; up_state idle; }
  mkfifo -m 600 $UPDATE_FIFO && exec 3<> $UPDATE_FIFO || return 0
  while kill -0 $$ 2> /dev/null; do   # (ahl killed with SIGKILL sends no TERM)
    case $r in
      check) update_run update_check;;
      load) update_run update_load;;
      cancel) up_read; if [ "${UP[state]}" = loading ]; then update_stop; up_read
          [ "${UP[state]}" != loading ] || { s=$(readlink -f "$CLI"); rm -rf --one-file-system "${s%/*}/.${s##*/}.update"; unset UP[loaded] UP[size]; up_state found; }; fi;;
      due) up_read; ! update_due || update_run update_check quiet;;
    esac
    IFS= read -r -t 3600 r <&3 || r=due   # (a machine that sleeps is not woken by it)
  done
}
