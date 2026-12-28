#!/bin/bash
# tools.sh: small pieces of the tools and of the command line alone, without a tree, a world or the network
R=$(cd "$(dirname "$0")/.." && pwd -P); W=$(mktemp -d); trap 'rm -rf --one-file-system "$W"' EXIT; FAILED=0
chk() { if eval "$2" > $W/out 2>&1; then echo "ok   $1"; else echo "FAIL $1"; FAILED=1; sed 's/^/     /' $W/out; fi; }

# security.py: a bulletin's page read, one without a CVE, one of another form
page() { python3 -I -B - $R/tools "$1" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import security
row = lambda c, cells=5: '<tr>' + ''.join('<td>%s</td>' % x for x in (c, 'A-1', 'EoP', 'High', '16, 16-qpr2')[:cells]) + '</tr>'
title, lvl = '<h1>Android Security Bulletin—May 2026</h1>', '<h2 id="a">2026-05-0%d security patch level vulnerability details</h2><table>%s</table>'
pages = {'good': title + lvl % (1, row('CVE-2026-1')) + lvl % (5, row('CVE-2026-2')), 'empty': title + '<p>There are no security vulnerabilities in this bulletin.</p>',
         'cells': title + lvl % (1, row('CVE-2026-1', 4)), 'list': title + '<ul><li>CVE-2026-1</li></ul>', 'other': '<html>Sign in</html>'}
security.get = lambda url, tries=6: pages[sys.argv[2]].encode()
print(len(security.bulletin('2026-05')))
PY
}
chk "a bulletin is read" '[ "$(page good)" = 1 ]'
chk "a month without a CVE" '[ "$(page empty)" = 0 ]'
for p in cells list other; do chk "a page of another form ends it ($p)" '! page '$p' 2> $W/e && grep -q "is not read" $W/e'; done

# ahl: paths with a space are refused before anything is made; no session bus
ahl() { env -i PATH=$W/bin:$PATH HOME=$W/home DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent AHL_TREE=$R "$@"; }
mkdir -p $W/bin $W/home "$W/a b"; ln -s $R "$W/a b/tree"
chk "a data directory with a space" '! ahl XDG_DATA_HOME="$W/a b/data" bash $R/broker/ahl list 2> $W/e && grep -q "path with a space" $W/e && [ ! -e "$W/a b/data" ] && [ ! -e $W/a ]'
chk "a tree with a space (an AppImage of such a name)" '! ahl AHL_TREE="$W/a b/tree" AHL_CLI="/x/My AHL.AppImage" bash $R/broker/ahl list 2> $W/e && grep -q "without one: My AHL.AppImage" $W/e'
# setup_auth: root gets a file it may read
printf '#!/bin/bash\n[ "$1 $2 $3" = "install -m 644" ] || exit 9\n[[ $4 != '"$R"'/* ]] || exit 8\ncp "$4" %s/installed\n' $W > $W/bin/sudo; chmod 755 $W/bin/sudo
sed -n '/^setup_auth() {/,/^}/p' $R/broker/ahl > $W/auth.sh
chk "--setup-auth: sudo is given a copy, not the file in the AppImage" '(PATH=$W/bin:$PATH T=$R; failed() { exit 1; }; as_root() { sudo "$@"; }; cmp() { return 1; }; . $W/auth.sh; setup_auth) && command cmp $W/installed $R/data/io.github.Jimbambuli.AHL.policy'

# AHL's own menu entry, and what --uninstall removes: a tree as in the AppImage, no broker
ID=io.github.Jimbambuli.AHL M=$W/home/.local/share; mkdir -p $W/app/ahl; ln -s $R/data $W/app/ahl/; mkdir -p $W/app/ahl/own $W/app/ahl/broker/icons/hicolor/symbolic/apps; ln -s $R/broker/* $W/app/ahl/broker/; cp $R/data/desktop/$ID-symbolic.svg $W/app/ahl/broker/icons/hicolor/symbolic/apps/; printf '#!/bin/bash\nexit 1\n' > $W/bin/pkexec; chmod 755 $W/bin/pkexec; cp $R/data/desktop/$ID.desktop $R/data/desktop/$ID.svg $W/app/; : > $W/AHL.AppImage
image() { local n=$1; shift; ahl AHL_TREE=$W/app/ahl AHL_CLI=$n bash $R/broker/ahl "$@" < /dev/null; }
E=$M/applications/$ID.desktop
chk "the AppImage's first command writes AHL's menu entry and icon, by the link beside the data" 'image $W/AHL.AppImage --version && grep -qx "Exec=$M/ahl.AppImage --uri %u io.github.jimbambuli.ahl.settings" $E && grep -q "^MimeType=.*package-archive" $E && [ -s $M/icons/hicolor/scalable/apps/$ID.svg ] && [ -s $M/icons/hicolor/symbolic/apps/$ID-symbolic.svg ] && [ "$(readlink $M/ahl.AppImage)" = $W/AHL.AppImage ]'
chk "... a changed file under a new name: the link follows, the entry stays" 'mv $W/AHL.AppImage $W/new.AppImage && cp $E $W/entry && image $W/new.AppImage --version && [ "$(readlink $M/ahl.AppImage)" = $W/new.AppImage ] && cmp $E $W/entry'
chk "... not for a data directory named by AHL_HOME, nor without a directory for entries" 'rm $E && AH=$W/other && (export AHL_HOME=$AH; ahl AHL_HOME=$AH AHL_TREE=$W/app/ahl AHL_CLI=$W/new.AppImage bash $R/broker/ahl --version) && ahl AHL_DESKTOP_DATA= AHL_TREE=$W/app/ahl AHL_CLI=$W/new.AppImage bash $R/broker/ahl --version && [ ! -e $E ]'
mine() { image $W/new.AppImage --version > /dev/null; mkdir -p $M/icons/hicolor/256x256/apps $W/home/.config/autostart; printf '[Desktop Entry]\nExec=%s start a.b\n' $M/ahl.AppImage > $M/applications/$ID.a.b.desktop; : > $M/icons/hicolor/256x256/apps/$ID.a.b.png
  printf '[Desktop Entry]\nExec=/usr/bin/other start c.d\n' > $M/applications/$ID.c.d.desktop; printf '[Desktop Entry]\nExec=%s boot\n' $M/ahl.AppImage > $W/home/.config/autostart/$ID.desktop; mkdir -p $M/ahl/broker/system; printf 'a.b offered 1\na.b menu off\n' > $M/ahl/broker/system/app-config; mkdir -p $M/ahl/apps/a.b/root/cache; : > $M/ahl/apps/a.b/root/cache/f; chmod 0555 $M/ahl/apps/a.b/root/cache; }
gone() { [ ! -e $E ] && [ ! -e $M/applications/$ID.a.b.desktop ] && [ ! -e $M/icons/hicolor/256x256/apps/$ID.a.b.png ] && [ ! -e $W/home/.config/autostart/$ID.desktop ] && [ ! -L $M/ahl.AppImage ] && [ -z "$(find $M/icons -type f)" ] && [ -e $M/applications/$ID.c.d.desktop ] && [ -e $W/new.AppImage ]; }
mine; chk "--uninstall: AHL's entries, icons, autostart and link go, another program's entry, the file and the data stay" 'image $W/new.AppImage --uninstall && grep -q "still in $M/ahl.*delete the file $W/new.AppImage" $W/out && gone && [ -e $M/ahl/apps/a.b/root/cache/f ] && grep -qx "a.b menu off" $M/ahl/broker/system/app-config && ! grep -q offered $M/ahl/broker/system/app-config'
old() { mine; : > $W/new-old.AppImage; printf 'state idle\nold %s\n' "$1" > $M/ahl/updates; }
old $W/entry; chk "... the AppImage an update replaced: not another file" 'image $W/new.AppImage --uninstall && gone && [ -e $W/entry ] && [ -e $W/new-old.AppImage ]'
old $W/new-old.AppImage; chk "... nor the one that runs" 'image $W/new-old.AppImage --uninstall && [ -e $W/new-old.AppImage ] && [ -e $W/new.AppImage ]'
old $W/new-old.AppImage; chk "--uninstall --purge: the AppImage an update replaced goes" 'image $W/new.AppImage --uninstall --purge && gone && [ ! -e $W/new-old.AppImage ]'
mine; echo other > $M/ahl/layout.x; chk "--uninstall --purge: the data too, also what an app may not change" 'image $W/new.AppImage --uninstall --purge && gone && [ ! -e $M/ahl ]'
# a system that lacks something: what it is, in words for the terminal and for the window
need() { ( . $R/broker/host.sh; T=$R; running() { return 1; }; command() { :; }; bwrap() { echo "--disable-userns --allow-new-privs"; }; eval "$1"; host_ready; r=$?; echo "$HOST_NEED|$HOST_MISSING"; return $r ); }
chk "a glibc too old, another C library" '! need "AHL_CLI=x; getconf() { echo glibc 2.35; }" && grep -q "^glibc 2.39|.*has 2.35" $W/out && ! need "AHL_CLI=x; getconf() { return 1; }" && grep -q "another C library" $W/out'
chk "no Vulkan driver" '! need "vulkan_driver() { return 1; }" && grep -q "^vulkan|" $W/out'
chk "no /dev/fuse: what to do, status 71" 'need "fuse_closed() { :; }"; [ $? = 71 ] && grep -q "^fuse sudo modprobe fuse|" $W/out'
chk "a missing program" '! need "command() { [ \$2 != unzip ]; }" && grep -q "^programs unzip|" $W/out'
chk "... BusyBox in the place of coreutils" '! need "env() { return 1; }" && grep -q "^programs coreutils|" $W/out'
chk "... setpriv" '! need "command() { [ \$2 != setpriv ]; }" && grep -q "^programs setpriv|" $W/out'
named() { ( . $R/broker/host.sh; unset VK_DRIVER_FILES VK_ICD_FILENAMES; export "$@"; vulkan_named ); }
chk "Vulkan drivers the environment names: those the world sees, the newer name first" '[ "$(named VK_ICD_FILENAMES=/usr/bin/env)" = /usr/bin/env ] && [ "$(named VK_DRIVER_FILES=$W/new.AppImage:/usr/bin/env:/usr/none:/usr/bin/sh VK_ICD_FILENAMES=/usr/bin/true)" = /usr/bin/env:/usr/bin/sh ] && [ -z "$(named VK_DRIVER_FILES=$W/new.AppImage)" ]'

# ahl check: a line per point whatever is there, before anything is made
chk "ahl check: each point once, 1 where something is missing (no Wayland session), nothing made" 'ahl XDG_DATA_HOME=$W/none AHL_TREE=$R bash $R/broker/ahl check > $W/check; [ $? = 1 ] && [ $(grep -cE "^(good|limited|missing) " $W/check) = 14 ] && grep -q "^missing  Windows" $W/check && [ ! -e $W/none ]'
chk "... Landlock is complete from the version the sandboxes use" '[ "$(sed -n "s/^CHECK_LANDLOCK=\([0-9]*\).*/\1/p" $R/broker/check.sh)" = "$(sed -n "s/^#define SEAL_LANDLOCK_FULL \([0-9]*\).*/\1/p" $R/broker/jni/seal.h)" ]'
one() { ( W=$W/none AHL_RUN=$W AHL_N=$W VERSION=1; . $R/broker/host.sh; . $R/broker/check.sh; eval "$1"; POINT=$2 KERNEL=$3; check_$2 ); }
chk "... what is told: a processor that draws, an old compositor, no portal, an old Landlock, FUSE closed" 'one "ask() { echo cpu llvmpipe; }; need_vulkan() { :; }" vulkan | grep -q "^limited.vulkan.cpu.llvmpipe" && one "ask() { echo global wl_shm; }" wayland | grep -q "^missing.wayland.lacks.wl_compositor" && one "ask() { echo global wl_shm; }" wayland | grep -q "lacks.*zwp_linux_dmabuf_v1" && ! one "CPU=1; ask() { echo global wl_shm; }" wayland | grep -q "lacks.*zwp_linux_dmabuf_v1" && one "timeout() { return 1; }" portals | grep -q "^limited.portals.none" && one : landlock "landlock 7" | grep -q "^limited.landlock.less.7" && one : landlock "landlock 5" | grep -q "^limited.landlock.open.5.*separated from the desktop less well" && one : landlock "" | grep -q "^limited.landlock.open.0" && one "fuse_closed() { :; }" fuse | grep -q "^missing.fuse.*modprobe fuse"'

# the graphics driver in AHL's sandbox: what the user names for it, and what is told when it finds the card only outside
mkdir -p $W/gpu/ahl; printf '%s\n' '# a driver AHL does not know' '' '/dev/vendor0   # its first' '/dev/vendor-ctl/*' /dev/video0 '/dev/inp*/*' /dev/snd/pcm /dev/hidraw0 /dev/shm/x /dev/fuse /dev/by-id/cam /dev/../dev/video0 \
  /home/u/secret '/dev/$(touch '$W/gpu/ran')' /dev/none0 '/dev/v*' /dev/disk /dev/dir > $W/gpu/ahl/gpu-devices; printf '/dev/last\r' >> $W/gpu/ahl/gpu-devices
fakedev() {   # SCRIPT: with a /dev of its own, where a character device is /dev/null's
  local d x=(); for d in vendor0 vendor-ctl/a vendor-ctl/b video0 input/event0 snd/pcm hidraw0 shm/x fuse last; do x+=(--dev-bind /dev/null /dev/$d); done
  bwrap --unshare-pid --ro-bind / / --proc /proc --bind $W $W --dev /dev "${x[@]}" --symlink ../video0 /dev/by-id/cam --file 9 /dev/disk --dir /dev/dir --setenv XDG_CONFIG_HOME $W/gpu --setenv AHL_GPU_DEVICES /dev/video0 bash -c ". $R/broker/layout.sh; . $R/broker/host.sh; $1" 9< /dev/null; }
chk "gpu-devices: many lines, comments, patterns; each match by itself" '[ "$(fakedev gpu_file | LC_ALL=C sort -u | paste -sd " ")" = "/dev/last /dev/vendor-ctl/a /dev/vendor-ctl/b /dev/vendor0" ]'
chk "... without effect, by its line: input devices, cameras (by a link and a pattern too), sound, HID, shared memory, FUSE, no device, not below /dev; nothing is run, no other path is shown" '[ "$(fakedev "gpu_file ignored")" = "5 (/dev/video0), 6 (/dev/input/event0), 7 (/dev/snd/pcm), 8 (/dev/hidraw0), 9 (/dev/shm/x), 10 (/dev/fuse), 11 (/dev/by-id/cam), 12 (/dev/../dev/video0), 13, 14, 15 (/dev/none0), 16 (/dev/vendor-ctl), 16 (/dev/video0), 17 (/dev/disk), 18 (/dev/dir)" ] && [ ! -e $W/gpu/ran ]'
chk "... a session's AHL_GPU_DEVICES does not count, and a world that changes it gets no device it has not" 'fakedev "T=$W/gpu/tree; mkdir -p \$T/data; world_view; bwrap \"\${WORLD_VIEW[@]}\" --ro-bind $R $R bash -c \"echo \\\$AHL_GPU_DEVICES; . $R/broker/layout.sh; AHL_GPU_DEVICES=/dev/video0 gpu_devices; ls /dev/video0 /dev/input $W/gpu 2> /dev/null; echo end\"" > $W/gpu/world && [ "$(grep -v "^/dev/dri$" $W/gpu/world | paste -sd "|")" = "/dev/last /dev/vendor-ctl/a /dev/vendor-ctl/b /dev/vendor0|end" ]'
closed='need_vulkan() { :; }; gpu_devices() { echo /dev/dri; }; gpu_device() { :; }; ask() { if [ $1 = vulkan ]; then echo "gpu Card (Vendor), Vulkan 1.4"; else printf "device %s\n" /dev/urandom /dev/dri/renderD128 /dev/vendor0 /dev/vendor0 /dev/vendor1; fi; }; '
chk "ahl check: a card only outside the sandbox: missing, with its device files; inside too: good; the processor inside: missing; no sandbox to ask in: as outside" 'one "$closed gpu_inside() { :; }" vulkan | grep -q "^missing.vulkan.closed./dev/vendor0, /dev/vendor1.The driver" && one "$closed gpu_inside() { echo cpu llvmpipe; }" vulkan | grep -q "^missing.vulkan.closed" && one "$closed gpu_inside() { ask vulkan; }" vulkan | grep -q "^good.vulkan.good.Card" && one "$closed gpu_inside() { :; }; NOBOX=1" vulkan | grep -q "^good"'
chk "... which one is not known: still said; no card outside either: the driver's" 'one "$closed gpu_device() { return 1; }; gpu_inside() { :; }" vulkan | grep -q "^missing.vulkan.closed./dev/…" && one "$closed ask() { :; }" vulkan | grep -q "^missing.vulkan.dead"'
chk "... lines without effect: a point of its own, only then" 'one "gpu_file() { echo \"3 (/dev/video0)\"; }" devices | grep -q "^limited.devices.ignored.3 (/dev/video0)" && [ -z "$(one "gpu_file() { :; }" devices)" ]'

# ahl backup: what is refused before anything is written
bak() { ( set +e; W=$W/bak AHL_RUN=$W/bak/run AHL_SYS=$W/bak/broker AHL_APPS=$W/bak/apps STARTER=s AHL_LAYOUT=x VERSION=1.0; T=$R; ahl_app_caches() { :; }; . $R/broker/backup.sh; backup_tar() { shift; echo "Total bytes written: $SIZE"; }; eval "$1"; backup_run $W/out.tar yes; echo "rc $?"; cat $W/backup; ls $W/out.tar* 2> /dev/null ); }
mkdir -p $W/bak/{run,broker,reg,apps}
chk "ahl backup: too little space, a FAT drive and 4 GB, no GNU tar: said, no file" 'SIZE=5000 bak "backup_free() { echo 100; }" > $W/b1; SIZE=5000000000 bak "backup_free() { echo 9000000000; }; stat() { echo msdos; }" > $W/b2; SIZE=1 bak "tar() { echo busybox; }" > $W/b3; grep -q "^why space" $W/b1 && grep -q "^why fat" $W/b2 && grep -q "^why write" $W/b3 && [ $(cat $W/b? | grep -c "rc 1") = 3 ] && ! grep -q out.tar$ <(ls $W/bak)'

# setup_sandbox: in one root call, where it is needed, an AppArmor profile (a copy, not the AppImage's own mount)
printf '#!/bin/bash\n:\n' > $W/bin/apparmor_parser; chmod 755 $W/bin/apparmor_parser
sed -n '/^sandbox_closed() {/,/^}/p; /^apparmor_profile()/p; /^setup_sandbox() {/,/^}/p' $R/broker/host.sh > $W/sandbox.sh
chk "--setup-sandbox: AppArmor's profile in one root call, one password" '(PATH=$W/bin:$PATH; SANDBOX_PROFILE=$W/prof2 AHL_CLI=$W/new.AppImage; n=0; failed() { exit 1; }; as_root() { n=$((n+1)); "$@"; }; cat() { echo 1; }; command() { echo /bin/false; }; . $W/sandbox.sh; setup_sandbox && [ $n = 1 ] && grep -q new.AppImage $W/prof2 && grep -q userns $W/prof2)'
chk "AppArmor's profile of an installed AHL: its bwrap and storagemount; of an AppImage: its file" '(. $W/sandbox.sh; apparmor_profile a /x/bin/bwrap | grep -qF "profile a \"/x/{bin/bwrap,own/bin/storagemount}\" " && apparmor_profile a /x/a.AppImage | grep -qF "\"/x/a.AppImage\" ")'
chk "--setup-sandbox: nothing closed: no root call, nothing written" '(PATH=$W/bin:$PATH; SANDBOX_PROFILE=$W/prof3 AHL_CLI=; n=0; failed() { exit 1; }; as_root() { n=$((n+1)); "$@"; }; . $W/sandbox.sh; setup_sandbox && [ $n = 0 ] && [ ! -e $W/prof3 ] && grep -q "already in place" $W/out)'

# make-ahl: what is missing, by the distribution's names; the two halves, which run together only in the same version
lack() { ( eval "$(sed -n '/^distribution() {/,/^}/p; /^lacking() {/,/^}/p' $R/make-ahl)"; R=$W/lack; mkdir -p $R/data; printf '#\nlinux ahl-none a-dev b-devel,b2 c d -\nrun ahl-none2 x x x x x\n' > $R/data/packages.txt; . () { ID=$DISTRO; }; lacking linux; echo "$LACKS|$GET" ); }
chk "make-ahl linux check: the missing programs and the distribution's command" '[ "$(DISTRO=debian lack)" = " ahl-none|sudo apt install a-dev" ] && [ "$(DISTRO=fedora lack)" = " ahl-none|sudo dnf install b-devel b2" ] && [ "$(DISTRO=opensuse-tumbleweed lack)" = " ahl-none|" ] && [ "$(DISTRO=other lack)" = " ahl-none| a-dev" ]'
chk "every line of data/packages.txt has a name for each of the five" '! grep -v "^#" $R/data/packages.txt | awk "NF != 7 {print; bad = 1} END {exit !bad}"'
half() { mkdir -p $W/half/data; ln -sfn $R/broker $W/half/broker; echo "linux $1 x" > $W/half/components.txt; echo $2 > $W/half/data/version; ahl AHL_TREE=$W/half AHL_COMMAND=/usr/bin/ahl bash $R/broker/ahl --version; }
chk "an AHL of two versions does not start, and says which" '! half 1.0 1.1 2> $W/e && grep -q "Linux part 1.0, the Android part 1.1" $W/e && half 1.1 1.1'
sed -n '/^settled() /p; /^version() /p' $R/broker/ahl > $W/settled.sh; printf '#!/bin/sh\necho "$@" > %s/upd/called\n' $W > $W/bin/newahl; chmod 755 $W/bin/newahl
chk "a package's updates come with the system; its files replaced below a running AHL: once they are settled the new command is called" '(set +e; W=$W/upd; mkdir -p $W; echo "linux 1" > $W/components.txt
  AHL_RUN=$W T=$W CLI= AHL_COMMAND=${W%/upd}/bin/newahl; . ${W%/upd}/settled.sh; . $R/broker/update.sh; updates_serve & p=$!; sleep 2; grep -qx "state system" $W/updates && [ ! -e $W/update.fifo ] && [ ! -e $W/called ] || exit 1
  echo "linux 2" > $W/c; mv $W/c $W/components.txt; for i in $(seq 30); do [ ! -e $W/called ] || break; sleep 1; done; kill $p; [ "$(cat $W/called)" = boot ])'

# discard: statsd's socket, which nobody reads: a sender never waits or fails, the program has its descriptor and arguments
cc -Wall -Werror -o $W/bin/discard $R/broker/jni/discard.c
gone() { rm -f $W/s; $W/bin/discard $W/s sleep 5 & local p=$! r=0; for i in $(seq 50); do [ "$(stat -c %a $W/s 2> /dev/null)" = 222 ] && break; sleep 0.1; done
  python3 -I -c 'import socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM); s.setblocking(False); s.connect(sys.argv[1])
assert all(s.send(b"x" * 300) == 300 for i in range(20000))' $W/s || r=1; [ "$(cat /proc/$p/comm)" = sleep ] || r=1; kill $p; wait $p; return $r; }
chk "a socket whose messages are dropped takes 20000 without a reader" gone
chk "... without a place for it the program runs all the same" '[ "$($W/bin/discard $W/none/s echo ran 2> $W/e)" = ran ] && grep -q "none/s" $W/e'

# the data directory's layout
settle() { ( . $R/broker/layout.sh; ahl_settle $W/data ); }
mkdir $W/data; : > $W/data/app
chk "a new directory gets the layout" '[ -z "$(settle)" ] && [ -s $W/data/layout ]'
: > $W/data/layout; chk "an empty layout file: the data stay" '[ -z "$(settle)" ] && [ -e $W/data/app ] && [ -s $W/data/layout ]'
echo other > $W/data/layout; chk "another layout is moved aside whole" '[ "$(settle)" = $W/data.earlier-1 ] && [ -e $W/data.earlier-1/app ] && [ ! -e $W/data/app ]'
exit $FAILED
