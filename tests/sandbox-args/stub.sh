#!/bin/bash
# stub.sh: stands for the programs of case.sh's tree, by the name it is called by. What it is started with goes to a file of /out;
# then it does what the scripts wait for, or goes on with the command it was given.
N=${0##*/} A=("$@")
case :$PATH: in *:/usr/bin:*) ;; *) PATH=$PATH:/usr/bin;; esac   # (the device's programs get /system/bin alone)

# the namespace's last process number, which is how many there were (roles.sh)
last_pid() { local a; read -r -a a < /proc/loadavg; echo "${a[4]}"; }

# TARGET: what descriptor N is, by its target: numbers may differ
target() { TARGET=$(readlink /proc/$$/fd/$1) || TARGET=closed; case $TARGET in pipe:*) TARGET=pipe;; socket:*) TARGET=socket;; esac; }

# record ARG...: the call, an option of bwrap a line, a descriptor as what it is and has
record() {
  local f n=0 a o= l= i p=$PWD fds=() std=() state
  for i in 0 1 2; do target $i; std+=("$TARGET"); done
  # a directory by its descriptor is the one its path names
  local all=() b=; for a; do case $b in *-bind-fd) target $a; a=$TARGET; all[-1]=${b%-fd}-try;; esac; all+=("$a"); b=$a; done; set -- "${all[@]}"
  # (above 2: what it inherits, but this script and the directories it is to mount, which bwrap closes)
  for i in /proc/$$/fd/*; do i=${i##*/}; [[ " ${A[*]} " != *"-bind-fd $i "* ]] || continue; [ $i -le 2 ] || [ $i = 255 ] || { target $i; [ "$TARGET" = closed ] || fds+=("$TARGET"); }; done
  state=$(grep -E '^(Umask|SigIgn|NoNewPrivs|CapBnd)' /proc/$$/status | tr '\n\t' '  '
    echo "nofile $(ulimit -Sn) core $(ulimit -Sc) oom $(< /proc/$$/oom_score_adj)")
  while ! { set -C; : > "/out/${S_ROLE:-world}.$N.$n"; } 2> /dev/null; do n=$((n + 1)); done
  set +C; f=/out/${S_ROLE:-world}.$N.$n
  {
    printf '== %s: %s' "${S_ROLE:-world}" "$N"
    for a; do
      # (a file is opened anew, so that who reads it next has it whole)
      case $o in
        --ro-bind-data|--bind-data|--file) target $a; a="{$TARGET: $(cat -v /proc/$$/fd/$a)}";;
        --seccomp|--add-seccomp-fd) [ $N != bwrap ] || { target $a; a="{$TARGET: $(sha256sum < /proc/$$/fd/$a)}"; };;   # (a helper is given the command of a later one)
        --info-fd|--json-status-fd|--sync-fd|--block-fd|--userns-block-fd|--args) target $a; a="{$TARGET}";;
        *) [ "$l" != AHL_STORE_FD ] || { target $a; a="{$TARGET}"; };;
      esac
      case $a in --*) o=$a; printf '\n  %q' "$a";; *) o=; printf ' %q' "$a";; esac
      l=$a
    done
    printf '\n%s cwd %s\n' "$state" "$p"
    for i in 0 1 2; do echo "  fd $i: ${std[i]}"; done
    [ ${#fds[@]} = 0 ] || printf '  inherits: %s\n' "${fds[@]}" | sort
    # its environment, where it is not cleared
    case " $* " in *" --clearenv "*) ;; *) sort -z /proc/$$/environ | tr '\n\0' ' \n' | grep -vE '^(_|SHLVL|PWD|S_ROLE|OLDPWD)=' | sed 's/^/  env /';; esac
  } > "$f"
}

# after ARG: the command that begins with ARG, in A
after() { while [ ${#A[@]} -gt 0 ] && [ "${A[0]##*/}" != "$1" ]; do A=("${A[@]:1}"); done; }

case $N in
  # not recorded: what the scripts ask or wait with
  sleep) echo . >> /out/sleeps; exec /usr/bin/sleep "$@";;   # (each a process, and how many is chance)
  od) [ "$1" = -An ] && [ "${!#}" = /dev/urandom ] && { echo 4242; exit; }; exec /usr/bin/od "$@";;
  uname) [ "$1" = -m ] || exec /usr/bin/uname "$@"
    case $(< /case) in aarch64) echo aarch64;; *) echo x86_64;; esac; exit;;
  sed) # the cgroup of the scope (busctl)
    [ "${!#}" = /proc/self/cgroup ] && [ -e /scope ] && { cat /scope; exit; }; exec /usr/bin/sed "$@";;
  links) while [ $# -gt 0 ]; do mkdir -p "${2%/*}"; e=$(ln -sfnT "$1" "$2" 2>&1) || { echo "links: $2: $e"; exit 1; }; shift 2; done; exit;;
  busctl) [ "$(< /case)" != bare ] || exit 1
    for a; do case $a in app-*.scope) mkdir -p /sys/fs/cgroup/app.slice/$a; echo /app.slice/$a > /scope;; esac; done; exit;;
  getprop) exit;;
  grep) # whether a program of the device's has names of anonymous mappings, as this kernel says it
    exec python3 -I -c 'import ctypes, mmap, sys; m = mmap.mmap(-1, 4096); a = ctypes.addressof(ctypes.c_char.from_buffer(m)); sys.exit(ctypes.CDLL(None).prctl(0x53564d41, 0, ctypes.c_ulong(a), ctypes.c_ulong(4096), b"x") != 0)';;
  setprop) echo "$1=$2" >> /out/set; exit;;
  discard) mkdir -p /dev/socket; ln -f /sock $1; shift; exec "$@";;   # (the world's program has the socket itself)
  ahl_desktop) [ "$1" = ask ] || exit
    case $3 in
      scope) [ "$(< /case)" != bare ] || exit 1; mkdir -p /sys/fs/cgroup/app.slice/$4; echo /app.slice/$4 > /scope;;
      documents) [ "$(< /case)" = bare ] && exit 1; echo /run/user/1000/doc;;
      usb) echo a;;
      portal) [ "$(< /case)" = bare ] && exit 1; for a in "${@:4}"; do echo "$a 3"; done;;
    esac; exit;;
  gdbus) case $* in
      *GetMountPoint*) [ "$(< /case)" = bare ] || echo "(b'/run/user/1000/doc\\x00',)";;
      *EnumerateDevices*) echo "([('a', {})],)";;
      *) [ "$(< /case)" = bare ] || echo "(<uint32 3>,)";;
    esac; exit;;
esac

[ "$N" != bwrap ] || [ -z "$S_ROLE" ] || [ -e /out/forks.$S_ROLE ] || [[ " $* " = *" --socket-path=vtest "* ]] || last_pid > /out/forks.$S_ROLE
if [ -e /quiet ]; then [ $N != app_process64 ] || last_pid > /out/forks.world
else   # (what a program starts is recorded there)
  C=(); case $N in setpriv) ;; ahl_vaapi) C=("$1");; *) for a; do [ "$N" != bwrap ] && [ "$a" = bwrap ] && break; C+=("$a"); done;; esac
  # (setpriv sets no_new_privs, which everything here has: tests/smoke/newprivs.sh looks; the helper's command for its codec process is run below)
  [ $N = setpriv ] || record "${C[@]}"
fi

case $N in
  bwrap)
    case " $* " in
      *" --socket-path=vtest "*)   # a render server
        [ "$1" != --info-fd ] || echo '{ "child-pid": 13 }' >&$2
        while [ "$1" != --chdir ]; do shift; done; ln -f /sock $2/vtest; exec /usr/bin/sleep 80;;
      *" /proxy "*)   # the buses' filter
        for a; do case $a in */run/bus/*|*.outside/bus/*) ln -f /sock $a;; esac; done; exec /usr/bin/sleep 80;;
      *"/own/bin/ahl_camera ") after ahl_camera; exec "${A[@]}";;   # the camera helper asked in its sandbox: the world's features and profiles follow
      *"/device-world.sh "*|*" /app/ahl/own/bin/ahl world "*)   # the world: its environment and its paths, then its init in this sandbox
        for ((i = 0; i < $#; i++)); do case ${A[i]} in --unsetenv) unset "${A[i+1]}";; --setenv) export "${A[i+1]}=${A[i+2]}";; env|/app/ahl/own/bin/ahl) break;; esac; done
        mkdir -p /run/ahl; ln -s /sys/fs/cgroup$(cat /scope 2> /dev/null) /run/ahl/cgroup
        mkdir -p /app/ahl; for ((n = 2; n < i; n++)); do [[ ${A[n-2]} != --ro-bind || ${A[n]} != /app/ahl/* ]] || ln -sfn "${A[n-1]}" "${A[n]}"; done
        # (bwrap closes the descriptors its options name)
        for ((n = 1; n < i; n++)); do case ${A[n-1]} in --ro-bind-data|--info-fd) eval "exec ${A[n]}>&-";; esac; done
        exec "${A[@]:i}" 8>&- 11<&- 12<&-;;
    esac;;
  ahl_vaapi) [ "$1" = 9 ] || { echo vaapi; exit; }
    C=(); while [ "$2" != -- ]; do C+=("$2"); shift; done; S_ROLE=$S_ROLE-codec "${C[@]}" < /dev/null; shift 2; exec "$@";;
  setpriv) exec "${A[@]:1}";;
  storagemount) [[ " $* " != *" --into "* ]] || exit 0   # (what a sandbox that is there gets)
    [ "$1" != neutral ] || { shift 2; exec "$@"; }
    mkdir -p $3/0; while [ "$1" != -- ]; do shift; done; shift; exec "$@";;
  ahl_audio_pulse) [ "$1" != --server ] || { echo "pulseaudio 17"; exit; }; after bwrap; exec "${A[@]}";;
  ahl_*) case $N in
      ahl_property_area) : > "/dev/__properties__/u:object_r:odsign_prop:s0"; : > $2/untrusted_app/x
        exec python3 -I /src/test/propd.py >> /out/set;;
      ahl_proc_view) shift 2; for a; do mkdir -p /appviews/$a; printf '%s\n' --ro-bind /appviews/$a/none /proc/for-$a > /appviews/$a/args; done; exit;;
      ahl_vulkan_features) printf 'level 1\nversion 4206592\n'; exit;;
      ahl_gles_version) printf 'version 196610\naep 1\n'; exit;;
    esac
    [ "$1" = 9 ] || { echo "${N#ahl_}"; [ $N != ahl_camera ] || echo "size 1280x720"; exit; }   # a helper asked what the desktop has
    after bwrap; exec "${A[@]}";;
  logd) ln -f /sock /dev/socket/logdw; ln -f /sock /dev/socket/logd; exec /usr/bin/sleep 80;;
  derive_classpath) printf 'export BOOTCLASSPATH /apex/a.jar\nexport DEX2OATBOOTCLASSPATH /apex/a.jar\n' > $1;;
  relocate_boot_image) echo $1/x86_64/boot.art;;
  app_process64) unset LD_PRELOAD; bash /src/test/roles.sh
    # what the scripts made in the data directory, with what the small files have (not: logs, which have times; old-*, on its way out)
    cd $AHL_HOME; find . \( -path ./log -o -name 'old-*' \) -prune -o -printf '%y %m %p -> %l\n' | LC_ALL=C sort > /out/tree
    find run* storage broker/system -type f -size -64k ! -name '*.log' ! -name props.txt ! -name profiles.xml -exec sha256sum {} + | LC_ALL=C sort -k2 >> /out/tree
    sed 's/^/props.txt: /' run/device/props.txt >> /out/tree
    : > /out/end;;
esac
exit 0
