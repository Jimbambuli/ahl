# backup.sh: all of AHL in one file, and back (sourced by ahl). Only while no world runs: `ahl backup`, `ahl restore`, or between two worlds for AHL Settings (backup_asked).
# The file is a plain tar (apps are compressed already). Its first member, ahl-backup, says what it is, KEY VALUE a line: format, ahl (the version), arch, layout,
#   date (seconds), data yes|no, parts, size (bytes). Then the parts of the data directory by their names; links into it start with /AHL-HOME/.
#   With the data all apps' own (keystore2's keys are in broker/misc/keystore) and the shared storage; without them only what is installed, AHL's settings, permissions
#   and notification settings. Never caches, compiled code (made again at the next start), logs
# A restore unpacks beside the data ($W/restore) and takes only what AHL itself writes (restore_own: the file may be anybody's), then the parts change places: what was there stays
#   in $W/earlier-N until the user deletes it.
#   $W/backup: the outcome for AHL Settings (ahl.AppConfig: backup), KEY VALUE a line: what backup|restore, state done|cancelled|failed, why space|write|fat|file|newer|format|arch, file, size, earlier, time
#   $AHL_RUN/backup: its request, a line each: backup|restore, data yes|no, the file
BACKUP_FORMAT=1 BACKUP_BASE="broker reg keychain" BACKUP_DATA="apps storage"
BACKUP_CANCELLED=130

# never in a backup, nor taken from one (tar's patterns): caches, logs, and compiled code, which ART trusts and makes anew
BACKUP_NEVER='reg/*/oat
broker/system/package_cache/*
broker/cache/*
broker/anr/*
broker/tombstones/*
broker/system/dropbox/*
broker/app-staging/*
broker/misc/apexdata/com.android.art/*
broker/dalvik-cache/*
apps/*/gpu'

backup_box() {   # -|TARGET CMD...: in a sandbox that may write TARGET alone. As its root: an app's files may be closed to their owner too
  local b=(); [ "$1" = - ] || b=(--bind "$1" "$1"); shift
  LC_ALL=C bwrap --unshare-user --unshare-pid --unshare-net --die-with-parent --uid 0 --gid 0 --cap-add CAP_DAC_OVERRIDE --cap-add CAP_FOWNER --cap-add CAP_FSETID \
    --ro-bind / / --dev /dev "${b[@]}" "$@"
}
backup_tar() { local t=$1; shift; backup_box "$t" tar "$@"; }
# backup_work STATUS FILE_DESCRIPTOR BYTES CMD...: CMD, whose place in FILE_DESCRIPTOR says how far it is; in a window with a button to cancel, or at the terminal (Ctrl+C)
backup_work() {
  local s=$1 fd=$2 n=$3 p w= at last= r=0 cancelled=; shift 3
  [ $n -gt 0 ] || n=1
  if ! [ -t 2 ]; then echo "$s" > $AHL_RUN/work
    if [ "${AHL_SPLASH:-1}" != 0 ] && [ -n "$WAYLAND_DISPLAY$DISPLAY" ]; then $AHL_N/bin/ahl_splash $AHL_RUN/work $VERSION < $AHL_RUN/work > /dev/null 2>&1 7>&- 8>&- & w=$!; fi; fi
  trap 'cancelled=1' INT
  # (a shell without job control starts it deaf to Ctrl+C, which comes to this one alone)
  "$@" & p=$!
  while kill -0 $p 2> /dev/null; do
    at=$(sed -n 's/^pos:[[:space:]]*//p' /proc/$BASHPID/fdinfo/$fd); at=$((at * 100 / n)); [ $at -le 99 ] || at=99
    if [ "$at" != "$last" ]; then last=$at; if [ -t 2 ]; then printf '\rahl: %s %%' $at >&2; else echo "percent $at" >> $AHL_RUN/work; fi; fi
    if [ -n "$w" ] && ! kill -0 $w 2> /dev/null; then r=0; wait $w || r=$?; w=; [ $r != 10 ] || cancelled=1; fi   # 10: its button
    [ -z "$cancelled$ENDED" ] || { cancelled=1; kill $p 2> /dev/null; break; }
    sleep 0.2
  done
  r=0; wait $p || r=$?
  trap - INT
  [ ! -t 2 ] || printf '\r            \r' >&2
  [ -z "$w" ] || { kill $w; wait $w; } 2> /dev/null || true
  rm -f $AHL_RUN/work
  [ -z "$cancelled" ] || return $BACKUP_CANCELLED
  return $r
}
backup_free() { df --output=avail -B1 "$1" 2> /dev/null | tail -1 | tr -d ' '; }
backup_ended() {   # WHAT STATE FILE [KEY VALUE]...: for AHL Settings
  { echo "what $1"; echo "state $2"; echo "file ${3##*/}"; shift 3; while [ $# -gt 0 ]; do echo "$1 $2"; shift 2; done; echo "time $(date +%s)"; } > $W/backup.new && mv -f $W/backup.new $W/backup
}
backup_failed() { backup_ended $1 failed "$2" why $3; echo "ahl: $4" >&2; return 1; }   # WHAT FILE WHY TEXT

# Android's screen lock has its key in this desktop's keyring (ahl.DesktopKey): on another computer the recovery code opens it
backup_locked() { [ -f $AHL_SYS/system/ahl_desktop_key ]; }
# backup_run FILE yes|no: 0, 1 (failed), 130 (cancelled)
backup_run() {
  local f=$1 data=$2 t=$AHL_RUN/backup-list x parts=() args n r=0 out
  [[ $(tar --version 2> /dev/null) = *"GNU tar"* ]] || { backup_failed backup "$f" write "GNU tar is not installed"; return; }
  rm -rf --one-file-system $t; mkdir -p $t
  for x in $BACKUP_BASE $([ $data = no ] || echo $BACKUP_DATA); do [ ! -d $W/$x ] || parts+=($x); done
  # AHL Settings' own data are settings
  [ $data = yes ] || for x in $AHL_APPS/$STARTER; do [ ! -d $x ] || parts+=(${x#$W/}); done
  echo "$BACKUP_NEVER" > $t/patterns
  ahl_app_caches | sed "s|^$(readlink -f $W)/||; s|^$W/||; s|\$|/|" | sed 's|[][*?\\]|\\&|g; s|$|*|' >> $t/patterns
  args=(--format=pax --pax-option=delete=atime,delete=ctime --sparse --owner=0 --group=0 --numeric-owner --anchored --wildcards -X $t/patterns
    --transform "s|^$(readlink -f $W)/|/AHL-HOME/|RHs" --transform "s|^$W/|/AHL-HOME/|RHs" -C $t ahl-backup -C $W "${parts[@]}")
  about() { printf '%s\n' "format $BACKUP_FORMAT" "ahl $VERSION" "arch $(uname -m)" "layout $AHL_LAYOUT" "date $(date +%s)" "data $data" "parts ${parts[*]}" "size $1" > $t/ahl-backup; }
  about 0; n=$(backup_tar - -c -f /dev/null --totals "${args[@]}" 2>&1 | sed -n 's/^Total bytes written: \([0-9]*\).*/\1/p')
  [ -n "$n" ] || { backup_failed backup "$f" write "the data of AHL cannot be read"; return; }
  about $n
  [ $(backup_free "${f%/*}") -gt $((n + 1048576)) ] 2> /dev/null || { backup_failed backup "$f" space "not enough space for $f: $((n / 1048576)) MB are needed"; return; }
  case $(stat -f -c %T "${f%/*}") in msdos|vfat) [ $n -lt 4294967296 ] || { backup_failed backup "$f" fat "this drive (FAT) takes no file of 4 GB or more"; return; };; esac
  # private data: for this user alone; the file takes its name only once it is whole
  { (umask 077; rm -f "$f.part"; : > "$f.part") && exec {out}> "$f.part"; } 2> /dev/null || { backup_failed backup "$f" write "$f cannot be written"; return; }
  backup_work backup $out $n backup_pack || r=$?
  exec {out}>&-
  if [ $r = 0 ] && sync "$f.part" && mv -f "$f.part" "$f"; then backup_ended backup "done" "$f" size $(stat -c %s "$f")
  else rm -f "$f.part"
    if [ $r = $BACKUP_CANCELLED ]; then backup_ended backup cancelled "$f"; else backup_failed backup "$f" write "the backup was not written: $(head -1 $t/errors)"; r=1; fi
  fi
  rm -rf --one-file-system $t; return $r
}
backup_pack() { backup_tar - -c -f - "${args[@]}" >&$out 2> $t/errors; }

# backup_about FILE: its ahl-backup in ABOUT; 1: not a backup
declare -gA ABOUT
backup_about() {
  local k v; ABOUT=()
  while read -r k v; do [[ ! $k =~ ^[a-z]+$ ]] || ABOUT[$k]=$v; done < <(head -c 65536 "$1" 2> /dev/null | LC_ALL=C tar -xO --occurrence=1 -f - ahl-backup 2> /dev/null | head -c 4096)
  [ -n "${ABOUT[format]}" ] && [[ ${ABOUT[size]} =~ ^[0-9]{1,15}$ ]] || return 1
  for v in ${ABOUT[parts]}; do [[ " $BACKUP_BASE $BACKUP_DATA apps/$STARTER " = *" $v "* ]] || return 1; done
}
restore_unpack() {
  backup_tar $d -x -f - --anchored --wildcards "${never[@]}" --preserve-permissions --no-same-owner --delay-directory-restore --transform "s|^/AHL-HOME/|$(readlink -f $W)/|RHs" \
    -C $d ${ABOUT[parts]} <&$in > $AHL_LOG/restore.log 2>&1
}
# restore_own: of what is unpacked in $d only what AHL writes stays. An app's files are the app's, whose sandbox alone follows their links; everywhere else AHL opens and binds paths, so
# a link there is one that AHL makes (device-world.sh, ahl sandbox, ahl.StandIns) or it goes, as devices do; no program is set-user-id, and a file with another name in another app's directory
# or in AHL's own becomes two. LEFT: how many entries that were. 1: not done
restore_own() {
  local h=$(readlink -f $W) f=$AHL_RUN/restore-found kind i p to x own go=() twice=() app='^apps/[^/]+/(ce|de|prof)/.'
  local -A zone; LEFT=0
  for x in ${ABOUT[parts]}; do [ -d $d/${x%%/*} ] && [ ! -L $d/${x%%/*} ] || { echo "$x is no directory" > $AHL_LOG/restore.log; return 1; }; done
  { backup_box $d find $d -xdev -type f -perm /6000 -exec chmod ug-s {} + &&
    backup_box - find $d -xdev \( -type f -links +1 -printf 'file\0%i\0%P\0\0' -o ! -type f ! -type d -printf 'link\0%i\0%P\0%l\0' \) > $f; } 2> $AHL_LOG/restore.log || return 1
  while IFS= read -r -d '' kind && IFS= read -r -d '' i && IFS= read -r -d '' p && IFS= read -r -d '' to; do
    if [ $kind = file ]; then x=$p; [[ ! $p =~ ^apps/[^/]+/ ]] || x=${BASH_REMATCH[0]}
      [ "${zone[$i]:=$x}" = "$x" ] || twice+=("$d/$p"); continue; fi
    [[ ! $p =~ $app ]] || continue
    x=${p##*/} own=
    case $p in
      broker/app) own=$h/reg;; broker/media) own=$h/storage;; broker/user/0) own=../data;;
      broker/dalvik-cache|broker/misc/keychain|broker/resource-cache|broker/misc/shared_relro) own=$h/$x;;
      broker/data/"$x") own=$h/apps/$x/ce;; broker/user_de/0/"$x") own=$h/apps/$x/de;; broker/misc/profiles/cur/0/"$x") own=$h/apps/$x/prof;;
      storage/0/Download|storage/0/Documents|storage/0/Pictures|storage/0/Music|storage/0/Movies) own=$to;;   # (the desktop's folder: made anew, or removed, before anything reads it)
      storage/0/Android/data/"$x"|storage/0/Android/media/"$x"|storage/0/Android/obb/"$x") [[ ! $to =~ ^\.\./\.uid-[0-9]+/ ]] || own=${BASH_REMATCH[0]}${p#storage/0/Android/};;
      apps/*/root/user/0) own=/data/data;;
    esac
    [ -n "$to" ] && [ "$to" = "$own" ] || go+=("$d/$p")
  done < $f; rm -f $f
  LEFT=$((${#go[@]} + ${#twice[@]})); [ $LEFT != 0 ] || return 0
  printf 'left out: %q\n' "${go[@]#$d/}" "${twice[@]#$d/}" > $AHL_LOG/restore.log
  [ ${#go[@]} = 0 ] || printf '%s\0' "${go[@]}" | backup_box $d xargs -0 rm -f -- || return 1
  [ ${#twice[@]} = 0 ] || printf '%s\0' "${twice[@]}" | backup_box $d xargs -0 -n 1 sh -c 'cp -p --sparse=always -- "$1" "$1.ahl-new" && mv -f -- "$1.ahl-new" "$1"' sh || return 1
}
# backup_fits FILE: may this AHL take it? Else WHY and TEXT
backup_fits() {
  . $AHL_B/update.sh   # (update_older)
  if ! backup_about "$1"; then WHY=file TEXT="$1 is no backup of AHL"
  elif [ "${ABOUT[format]}" != $BACKUP_FORMAT ] || [ "${ABOUT[layout]}" != "$AHL_LAYOUT" ]; then WHY=format TEXT="$1 has a format this AHL does not know"
  elif update_older "$VERSION" "${ABOUT[ahl]}"; then WHY=newer TEXT="$1 was made by AHL ${ABOUT[ahl]}, this is $VERSION: update AHL first"
  elif [ "${ABOUT[arch]}" != "$(uname -m)" ]; then WHY=arch TEXT="$1 was made on a computer with another processor (${ABOUT[arch]}): its apps do not run here"
  elif [ $(backup_free $W) -le $((ABOUT[size] + 104857600)) ]; then WHY=space TEXT="not enough space in $W: $((ABOUT[size] / 1048576 + 100)) MB are needed"
  else return 0; fi
  return 1
}
# restore_run FILE
restore_run() {
  local f=$1 r=0 d=$W/restore in x k p e n=1 names never=() LEFT=0
  backup_fits "$f" || { backup_failed restore "$f" $WHY "$TEXT"; return; }
  restore_clean; mkdir $d
  while read -r x; do never+=("--exclude=$x"); done <<< "$BACKUP_NEVER"
  exec {in}< "$f" || { backup_failed restore "$f" file "$f cannot be read"; return; }
  backup_work restore $in ${ABOUT[size]} restore_unpack || r=$?
  exec {in}<&-
  [ $r != 0 ] || { [[ " ${ABOUT[parts]} " = *" broker "* && " ${ABOUT[parts]} " = *" reg "* ]] && restore_own; } || r=1
  if [ $r != 0 ]; then
    x=$(head -1 $AHL_LOG/restore.log 2> /dev/null); restore_clean
    [ $r = $BACKUP_CANCELLED ] || { backup_failed restore "$f" file "$f is damaged, nothing was changed: $x"; return; }
    backup_ended restore cancelled "$f"; return $r
  fi
  # the menu entries: those of apps that are not in it go, the others are offered anew
  names=$(cut -d' ' -f1 $d/broker/system/packages.list 2> /dev/null)
  for e in "$MENU/applications/$AHL_ID".*.desktop; do own_exec "$e" || continue
    k=${e##*/$AHL_ID.}; k=${k%.desktop}; for p in $names; do [[ $k != "$p" && $k != "$p".* ]] || continue 2; done; entry_gone "$e"; done
  menu_changed
  [ ! -f $d/broker/system/app-config ] || sed -i '/^[^ ]* offered /d' $d/broker/system/app-config
  while [ -e $W/earlier-$n ]; do n=$((n + 1)); done
  sync -f $d; echo $W/earlier-$n > $d/ready.new; sync $d/ready.new; mv $d/ready.new $d/ready
  [ $LEFT = 0 ] || echo "ahl: $LEFT entries of $f are not what AHL writes and were left out (they are named in $AHL_LOG/restore.log): somebody may have changed this file" >&2
  restore_settle && backup_ended restore "done" "$f" size ${ABOUT[size]} data ${ABOUT[data]} earlier earlier-$n
}
restore_clean() { [ ! -e $W/restore ] || backup_delete restore; }
# restore_settle: the parts change places, by renaming; a start after an interrupted one goes on where it was (ahl)
restore_settle() {
  local d=$W/restore x e
  [ -d $d ] || return 0
  if [ -f $d/ready ]; then e=$W/earlier-$(sed 's/.*earlier-//' $d/ready); mkdir -p $e
    for x in $BACKUP_BASE $BACKUP_DATA; do [ -e $e/$x ] || [ ! -e $W/$x ] || mv -T $W/$x $e/$x; done
    sync -f $W; mv $d/ready $d/moved
  fi
  [ ! -f $d/moved ] || for x in $BACKUP_BASE $BACKUP_DATA; do [ ! -e $d/$x ] || mv -T $d/$x $W/$x; done
  sync -f $W; restore_clean   # (neither: an unfinished one, nothing was changed)
}
# backup_delete restore|earlier-N: that directory; an app's files may be closed to their owner
backup_delete() {
  [[ $1 =~ ^(restore|earlier-[0-9]+)$ ]] && [ -d $W/$1 ] && [ ! -L $W/$1 ] || return 1
  find $W/$1 -xdev -type d ! -perm -700 -exec chmod u+rwx {} \; 2> /dev/null || true
  rm -rf --one-file-system $W/$1
}
# between two worlds: what AHL Settings asked for
backup_asked() {
  local what data f; { read -r what; read -r data; IFS= read -r f; } < $AHL_RUN/backup || true
  case $what in
    backup) backup_run "$f" $data;;
    restore) restore_run "$f";;
  esac || true
  rm -f $AHL_RUN/backup
}
