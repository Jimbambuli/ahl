# layout.sh: the data directory of AHL and what is in it, the one place that names these paths (sourced by
# ahl and box.sh; the broker reads them from the environment). ahl_layout HOME exports:
#   AHL_HOME   HOME (ahl_home: in the Flatpak ~/.var/app/<id>/sandbox, natively $XDG_DATA_HOME/ahl)
#   AHL_REG    reg/       installed packages (Android's /data/app)
#   AHL_APPS   apps/PKG/  an app's data: ce/ and de/ (its /data/user/0/PKG, /data/user_de/0/PKG), prof/ (its /data/misc/profiles/cur/0/PKG), root/ (its /data).
#                          In a Flatpak the data is in the root of its sandbox (root/data/PKG ...: box.sh appzygote), ce/, de/
#                          and prof/ links there; the packages of the system's sandbox and of a shared user id are in a group's
#                          directory (apps/sys/pkg/PKG, apps/uid-UID/PKG), apps/PKG a link to it
#   AHL_SYS    broker/    the Android world's /data (system/: the system services' state)
#   AHL_STORE  storage/   the shared storage of each user: storage/N is user N's /storage/emulated/N (/data/media/N: Download,
#                          Android/data ...)
#   AHL_LOG    log/       broker.log, shell-CMD.log, PKG.log (an app's processes), system.log, the native services' logs.
#                          broker.log and PKG.log begin anew with each broker (ahl), the run before stays as NAME.log.1;
#                          shell-CMD.log with each command. During a run a log over 2 MB keeps its newer half; with
#                          verbose logs one over 4 MB becomes NAME.log.1, as logcat keeps its buffers (that one .2) (D.logFile)
#   AHL_RUN    run/       only what lives while the broker runs (sockets, locks): no data
#   AHL_SHELL  shell/     the shell's /data (box.sh am): the broker's socket for it, local/tmp
#   AHL_VIEW   run-NAME   the views of the sandboxes (box.sh: a process' sockets, the world's property area ...), made
#                          anew while the broker runs (device-world.sh removes those of the run before)
#   dalvik-cache/, keychain/, resource-cache/, shared_relro/: the world's /data/dalvik-cache, /data/misc/keychain,
#                          /data/resource-cache, /data/misc/shared_relro
#                          (AHL_SHARED), which sandboxes read beside the broker; the world's /data has links there
#   layout     the layout of the data directory (AHL_LAYOUT)
# A portal sub-sandbox (box.sh in a Flatpak) is given a directory directly in ~/.var/app/<id>/sandbox by its name, without a
# descriptor in the portal call (flatpak-spawn --sandbox-expose: the session bus takes 16 per message), any other only as a
# descriptor of its path: so the data directory is that directory, and what a sandbox is given is directly in it.
# All of them in one file system: box.sh makes hard links of reg/'s files in apps/, the views have hard links of sockets.
ahl_layout() {   # HOME [RUN: tests name another one]
  export AHL_HOME=$1 AHL_REG=$1/reg AHL_APPS=$1/apps AHL_SYS=$1/broker AHL_STORE=$1/storage AHL_LOG=$1/log AHL_RUN=${2:-$1/run} \
    AHL_SHELL=$1/shell AHL_VIEW=$1/run-
}
# ahl_expose [-ro] PATH (in a Flatpak): the option of flatpak-spawn --sandbox that gives the sub-sandbox the directory PATH
# (read only: -ro), by its name where it is directly in the instance's sandbox directory, else by a descriptor of its path
ahl_expose() {
  local ro= p; [ "$1" = -ro ] && { ro=-ro; shift; }; p=$(readlink -f $1)
  [ -n "$AHL_NAMES" ] || AHL_NAMES=$(readlink -f "$(sed -n 's/^instance-path=//p' /.flatpak-info)/sandbox")
  if [ "${p%/*}" = "$AHL_NAMES" ]; then echo "--sandbox-expose$ro=${p##*/}"; else echo "--sandbox-expose-path$ro=$p"; fi
}
# the default data directory: in a Flatpak the instance's sandbox directory (its instance-path, ~/.var/app/<id>), natively
# $XDG_DATA_HOME/ahl
ahl_home() {
  if [ -f /.flatpak-info ]; then echo "$(sed -n 's/^instance-path=//p' /.flatpak-info)/sandbox"; else echo ${XDG_DATA_HOME:-$HOME/.local/share}/ahl; fi
}
# The world's directories of /data that sandboxes get beside the broker (box.sh: every app reads the global dalvik-cache,
# keychain and resource-cache, idmap2d writes the last, artd all of them) are directly in the data directory, /data/X a
# link there. ahl_shared (no broker running) moves those of an earlier layout there and makes the links.
AHL_SHARED="dalvik-cache misc/keychain resource-cache misc/shared_relro"
ahl_shared() {
  local x t
  for x in $AHL_SHARED; do t=$AHL_HOME/${x##*/}
    if [ -d $AHL_SYS/$x ] && [ ! -L $AHL_SYS/$x ]; then rmdir $t 2> /dev/null || true; mv -T $AHL_SYS/$x $t; fi
    mkdir -p $t ${AHL_SYS%/}/$(dirname $x); [ "$(readlink $AHL_SYS/$x)" = $t ] || ln -sfn $t $AHL_SYS/$x
  done
}
# ahl_clear_caches: the world's caches, while no broker runs (AHL Settings' «Clear the cache», ahl): the compiled code (dalvik-cache, the apps' oat/),
# the package manager's cache of parsed packages, the apps' cache and code_cache directories; the apps' data stays
ahl_clear_caches() {
  find $AHL_HOME/dalvik-cache $AHL_SYS/system/package_cache -mindepth 1 -maxdepth 1 -exec rm -r --one-file-system {} + 2> /dev/null || true
  find $AHL_REG -mindepth 2 -maxdepth 2 -name oat -type d -exec rm -r --one-file-system {} + 2> /dev/null || true
  for d in $AHL_APPS/*/ce/cache $AHL_APPS/*/ce/code_cache $AHL_APPS/*/de/cache $AHL_APPS/*/de/code_cache; do
    [ -d "$d" ] && find "$d" -mindepth 1 -maxdepth 1 -exec rm -r --one-file-system {} + 2> /dev/null || true; done
  echo "ahl: the world's caches cleared" >> $AHL_LOG/broker.log
}

# FILE: keep it under 4 MB as logcat keeps its buffers: FILE -> FILE.1 -> FILE.2 (before a writer opens it anew)
ahl_rotate() {
  [ "$(stat -c %s "$1" 2>/dev/null || echo 0)" -gt 4194304 ] || return 0
  mv -f "$1.1" "$1.2" 2>/dev/null || true; mv -f "$1" "$1.1"
}
# The data directory of another layout is not this one's: a version before 0.9.9 had its own registry (reg/packages.conf) and
# links into its run directory (broker/dalvik-cache -> /run/ahl/boot, broker/resource-cache), the world would neither read
# its packages nor make its own directories over those links (those of this layout name its own directories). ahl_settle HOME (no broker running) moves such a directory
# aside whole, to HOME.earlier-N, and prints that path; nothing of it is deleted or taken over. A directory of this layout,
# a new one, and one of 0.9.9 before the file layout get the file.
AHL_LAYOUT="AHL 0.9.9 device world"
ahl_settle() {
  local h=$1 n=1
  [ "$(cat $h/layout 2>/dev/null)" = "$AHL_LAYOUT" ] && return 0
  if [ -f $h/layout ] || [ -e $h/reg/packages.conf ] || [[ "$(readlink $h/broker/dalvik-cache)$(readlink $h/broker/resource-cache)" == /run/* ]]; then
    while [ -e $h.earlier-$n ]; do n=$((n+1)); done
    mv $h $h.earlier-$n && echo $h.earlier-$n
  fi
  mkdir -p $h && echo "$AHL_LAYOUT" > $h/layout
}
