# layout.sh: the one place that names the paths of AHL's data directory (sourced by ahl and box.sh). ahl_layout HOME exports:
#   AHL_HOME   HOME (ahl_home: in a Flatpak ~/.var/app/<id>/sandbox, natively $XDG_DATA_HOME/ahl)
#   AHL_REG    reg/       installed packages (Android's /data/app)
#   AHL_APPS   apps/PKG/  an app's data: ce/, de/, prof/, root/ (its /data); in a Flatpak the data is in root/ (box.sh appzygote) with
#                          links there; system and shared-uid packages live in a group directory (apps/sys/pkg/PKG, apps/uid-UID/PKG)
#   AHL_SYS    broker/    the Android world's /data (system/: the system services' state)
#   AHL_STORE  storage/   the shared storage of each user: storage/N is /storage/emulated/N
#   AHL_LOG    log/       broker.log, shell-CMD.log, PKG.log, system.log, native services' logs. broker.log and PKG.log begin anew
#                          with each broker (the run before: NAME.log.1), shell-CMD.log with each command; a log over 2 MB keeps its
#                          newer half, with verbose logs over 4 MB becomes NAME.log.1 as logcat keeps its buffers (D.logFile)
#   AHL_RUN    run/       only what lives while the broker runs (sockets, locks)
#   AHL_SHELL  shell/     the shell's /data (box.sh am)
#   AHL_VIEW   run-NAME   the sandboxes' views (box.sh), made anew while the broker runs
#   links/     a link to the menu entry of each app dragged to the desktop (ahl.DesktopEntries.link)
#   dalvik-cache/, keychain/, resource-cache/, shared_relro/ (AHL_SHARED): the world's /data entries that sandboxes read beside the broker
#   layout     the layout of the data directory (AHL_LAYOUT)
# A portal sub-sandbox gets a directory directly in ~/.var/app/<id>/sandbox by name (no descriptor: the session bus takes 16 per message),
# any other only as a descriptor, so the data directory is that directory.
# All in one file system: box.sh makes hard links of reg/'s files in apps/, the views have hard links of sockets.
ahl_layout() {   # HOME [RUN: tests name another one]
  export AHL_HOME=$1 AHL_REG=$1/reg AHL_APPS=$1/apps AHL_SYS=$1/broker AHL_STORE=$1/storage AHL_LOG=$1/log AHL_RUN=${2:-$1/run} \
    AHL_SHELL=$1/shell AHL_VIEW=$1/run-
}
# ahl_expose [-ro] PATH... (in a Flatpak): adds to the array fs the flatpak-spawn --sandbox options giving the sub-sandbox each PATH, by name where directly in the sandbox directory (told without a process), else by descriptor
ahl_expose() {
  local ro= p; [ "$1" = -ro ] && { ro=-ro; shift; }
  [ -n "$AHL_NAMES" ] || export AHL_NAMES=$(readlink -f "$(ahl_home)")
  for p; do
    [ ! -L $p ] && [ "${p%/*}" -ef "$AHL_NAMES" ] || p=$(readlink -f $p)
    if [ "${p%/*}" -ef "$AHL_NAMES" ]; then fs+=("--sandbox-expose$ro=${p##*/}"); else fs+=("--sandbox-expose-path$ro=$p"); fi
  done
}
# the default data directory: in a Flatpak the instance's sandbox directory, natively $XDG_DATA_HOME/ahl
ahl_home() {
  local l; if [ -f /.flatpak-info ]; then while read -r l; do [[ $l != instance-path=* ]] || echo "${l#*=}/sandbox"; done < /.flatpak-info; else echo ${XDG_DATA_HOME:-$HOME/.local/share}/ahl; fi
}
# The world's /data directories that sandboxes get beside the broker (global dalvik-cache, keychain, resource-cache, ...) are directly in the data directory, /data/X a link there; ahl_shared (no broker running) moves those of an earlier layout and makes the links.
AHL_SHARED="dalvik-cache misc/keychain resource-cache misc/shared_relro"
ahl_shared() {
  local x t d=() l=()
  for x in $AHL_SHARED; do t=$AHL_HOME/${x##*/}
    if [ -d $AHL_SYS/$x ] && [ ! -L $AHL_SYS/$x ]; then rmdir $t 2> /dev/null || true; mv -T $AHL_SYS/$x $t; fi
    d+=($t) l+=($t $AHL_SYS/$x)
  done
  mkdir -p "${d[@]}"; $AHL_TREE/broker/links "${l[@]}"
}
# ahl_clear_caches: the world's caches while no broker runs (AHL Settings' «Clear the cache»): compiled code, the package manager's parsed-package cache, apps' cache and code_cache; app data stays
ahl_clear_caches() {
  find $AHL_HOME/dalvik-cache $AHL_SYS/system/package_cache -mindepth 1 -maxdepth 1 -exec rm -r --one-file-system {} + 2> /dev/null || true
  find $AHL_REG -mindepth 2 -maxdepth 2 -name oat -type d -exec rm -r --one-file-system {} + 2> /dev/null || true
  # an app's ce and de may be box.sh's links into its root/: past those no link is followed, the app's own may lead anywhere
  local a c e l d; for a in $AHL_APPS/*/; do a=$(readlink -f "$a"); for e in ce de; do l=$(readlink "$a/$e" || echo $e); for c in cache code_cache; do
    d=$(realpath -ms "$a/$l/$c"); [ -d "$d" ] && [ "$(readlink -f "$d")" = "$d" ] || continue
    find "$d" -mindepth 1 -maxdepth 1 -exec rm -r --one-file-system {} + 2> /dev/null || true; done; done; done
  echo "ahl: the world's caches cleared" >> $AHL_LOG/broker.log
}

# a folder of the desktop's user
xdg_dir() {   # KEY: the folder XDG_KEY_DIR of the environment, else of user-dirs.dirs, as xdg-user-dir names it
  local n=XDG_$1_DIR v; v=${!n}
  [ -n "$v" ] || v=$(sed -n "s/^$n=\"\(.*\)\"\$/\1/p" "${XDG_CONFIG_HOME:-$HOME/.config}/user-dirs.dirs" 2> /dev/null | tail -1)
  v=${v/#\$HOME/$HOME}; [ "${v#/}" != "$v" ] || return 0
  v=$(readlink -e -- "$v") && [ -d "$v" ] && [ "$v" != "$(readlink -f -- "$HOME")" ] && [ "$v" != / ] && [[ "$v" != *[:$'\n']* ]] && echo "$v"; return 0
}

# FILE: keep it under 4 MB as logcat keeps its buffers: FILE -> FILE.1 -> FILE.2 (before a writer opens it anew)
ahl_rotate() {
  [ "$(stat -c %s "$1" 2>/dev/null || echo 0)" -gt 4194304 ] || return 0
  mv -f "$1.1" "$1.2" 2>/dev/null || true; mv -f "$1" "$1.1"
}
# A data directory of another layout is not this one's (before 0.9.9: own registry reg/packages.conf, links into its run directory that the world would neither read nor remake). ahl_settle HOME (no broker running) moves it aside whole to HOME.earlier-N and prints that path, deleting nothing; a directory of this layout, a new one, and one of 0.9.9 before the file layout get the file.
AHL_LAYOUT="AHL 0.9.9 device world"
ahl_settle() {
  local h=$1 n=1
  [ "$(cat $h/layout 2>/dev/null)" = "$AHL_LAYOUT" ] && return 0
  # (an empty file: the machine went down while it was written, the data are this layout's)
  if [ -s $h/layout ] || [ -e $h/reg/packages.conf ] || [[ "$(readlink $h/broker/dalvik-cache)$(readlink $h/broker/resource-cache)" == /run/* ]]; then
    while [ -e $h.earlier-$n ]; do n=$((n+1)); done
    mv $h $h.earlier-$n && echo $h.earlier-$n
  fi
  mkdir -p $h && echo "$AHL_LAYOUT" > $h/layout.new && sync $h/layout.new && mv -f $h/layout.new $h/layout
}
