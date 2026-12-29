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

# AHL's command (rust/ahl), built where it is not there: AHL_PROGRAM names one
P=${AHL_PROGRAM:-$R/rust/target/release/ahl}; [ -n "$AHL_PROGRAM" ] || (cd $R/rust && ${AHL_CARGO:-cargo} build -q --release --locked -p ahl) || exit 1
# paths with a space are refused before anything is made; no session bus
ahl() { env -i PATH=$W/bin:$PATH HOME=$W/home DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent AHL_TREE=$R "$@"; }
mkdir -p $W/bin $W/tmp $W/home "$W/a b"; ln -s $R "$W/a b/tree"
chk "a data directory with a space" '! ahl XDG_DATA_HOME="$W/a b/data" $P list 2> $W/e && grep -q "path with a space" $W/e && [ ! -e "$W/a b/data" ] && [ ! -e $W/a ]'
chk "a tree with a space (an AppImage of such a name)" '! ahl AHL_TREE="$W/a b/tree" AHL_CLI="/x/My AHL.AppImage" $P list 2> $W/e && grep -q "without one: My AHL.AppImage" $W/e'
# --setup-auth: root gets a file it may read
printf '#!/bin/bash\n[ "$1 $2 $3" = "install -m 644" ] || exit 9\n[[ $4 != %s/* ]] || exit 8\n[ $5 = /etc/polkit-1/actions/io.github.Jimbambuli.AHL.policy ] || exit 7\ncp "$4" %s/installed\n' "$R" $W > $W/bin/pkexec; chmod 755 $W/bin/pkexec
chk "--setup-auth: root is given a copy, not the file in the AppImage, which goes" 'ahl TMPDIR=$W/tmp $P --setup-auth < /dev/null && cmp $W/installed $R/data/io.github.Jimbambuli.AHL.policy && [ -z "$(ls $W/tmp)" ]'

# AHL's own menu entry, and what --uninstall removes: a tree as in the AppImage, no broker
ID=io.github.Jimbambuli.AHL M=$W/home/.local/share; mkdir -p $W/app/ahl; ln -s $R/data $W/app/ahl/; mkdir -p $W/app/ahl/own $W/app/ahl/broker/icons/hicolor/symbolic/apps; ln -s $R/broker/* $W/app/ahl/broker/; cp $R/data/desktop/$ID-symbolic.svg $W/app/ahl/broker/icons/hicolor/symbolic/apps/; printf '#!/bin/bash\nexit 1\n' > $W/bin/pkexec; chmod 755 $W/bin/pkexec; cp $R/data/desktop/$ID.desktop $R/data/desktop/$ID.svg $W/app/; : > $W/AHL.AppImage
image() { local n=$1; shift; ahl AHL_TREE=$W/app/ahl AHL_CLI=$n $P "$@" < /dev/null; }
E=$M/applications/$ID.desktop
chk "the AppImage's first command writes AHL's menu entry and icon, by the link beside the data" 'image $W/AHL.AppImage --version && grep -qx "Exec=$M/ahl.AppImage --uri %u io.github.jimbambuli.ahl.settings" $E && grep -q "^MimeType=.*package-archive" $E && [ -s $M/icons/hicolor/scalable/apps/$ID.svg ] && [ -s $M/icons/hicolor/symbolic/apps/$ID-symbolic.svg ] && [ "$(readlink $M/ahl.AppImage)" = $W/AHL.AppImage ]'
chk "... a changed file under a new name: the link follows, the entry stays" 'mv $W/AHL.AppImage $W/new.AppImage && cp $E $W/entry && image $W/new.AppImage --version && [ "$(readlink $M/ahl.AppImage)" = $W/new.AppImage ] && cmp $E $W/entry'
chk "... not for a data directory named by AHL_HOME, nor without a directory for entries" 'rm $E && AH=$W/other && (export AHL_HOME=$AH; ahl AHL_HOME=$AH AHL_TREE=$W/app/ahl AHL_CLI=$W/new.AppImage $P --version) && ahl AHL_DESKTOP_DATA= AHL_TREE=$W/app/ahl AHL_CLI=$W/new.AppImage $P --version && [ ! -e $E ]'
mine() { image $W/new.AppImage --version > /dev/null; mkdir -p $M/icons/hicolor/256x256/apps $W/home/.config/autostart; printf '[Desktop Entry]\nExec=%s start a.b\n' $M/ahl.AppImage > $M/applications/$ID.a.b.desktop; : > $M/icons/hicolor/256x256/apps/$ID.a.b.png
  printf '[Desktop Entry]\nExec=/usr/bin/other start c.d\n' > $M/applications/$ID.c.d.desktop; printf '[Desktop Entry]\nExec=%s boot\n' $M/ahl.AppImage > $W/home/.config/autostart/$ID.desktop; mkdir -p $M/ahl/broker/system; printf 'a.b offered 1\na.b menu off\n' > $M/ahl/broker/system/app-config; mkdir -p $M/ahl/apps/a.b/root/cache; : > $M/ahl/apps/a.b/root/cache/f; chmod 0555 $M/ahl/apps/a.b/root/cache; }
gone() { [ ! -e $E ] && [ ! -e $M/applications/$ID.a.b.desktop ] && [ ! -e $M/icons/hicolor/256x256/apps/$ID.a.b.png ] && [ ! -e $W/home/.config/autostart/$ID.desktop ] && [ ! -L $M/ahl.AppImage ] && [ -z "$(find $M/icons -type f)" ] && [ -e $M/applications/$ID.c.d.desktop ] && [ -e $W/new.AppImage ]; }
mine; chk "--uninstall: AHL's entries, icons, autostart and link go, another program's entry, the file and the data stay" 'image $W/new.AppImage --uninstall && grep -q "still in $M/ahl.*delete the file $W/new.AppImage" $W/out && gone && [ -e $M/ahl/apps/a.b/root/cache/f ] && grep -qx "a.b menu off" $M/ahl/broker/system/app-config && ! grep -q offered $M/ahl/broker/system/app-config'
old() { mine; : > $W/new-old.AppImage; printf 'state idle\nold %s\n' "$1" > $M/ahl/updates; }
old $W/entry; chk "... the AppImage an update replaced: not another file" 'image $W/new.AppImage --uninstall && gone && [ -e $W/entry ] && [ -e $W/new-old.AppImage ]'
old $W/new-old.AppImage; chk "... nor the one that runs" 'image $W/new-old.AppImage --uninstall && [ -e $W/new-old.AppImage ] && [ -e $W/new.AppImage ]'
old $W/new-old.AppImage; chk "--uninstall --purge: the AppImage an update replaced goes" 'image $W/new.AppImage --uninstall --purge && gone && [ ! -e $W/new-old.AppImage ]'
mine; echo other > $M/ahl/layout.x; chk "--uninstall --purge: the data too, also what an app may not change" 'image $W/new.AppImage --uninstall --purge && gone && [ ! -e $M/ahl ]'
# a system that lacks something: what it is, in words for the terminal, and the status (each a case of rust/host/src/need.rs)
lacks() {   # BWRAP OPTIONS...: `ahl list` in a system like this one but for them
  bwrap --ro-bind / / --bind $W $W --dev /dev --proc /proc "$@" --clearenv --setenv HOME $W/lacks --setenv PATH /usr/bin:/bin --setenv AHL_TREE $R $P list < /dev/null; }
mkdir -p $W/lacks; fuse="--dev-bind /dev/null /dev/fuse"
ours() { echo "--ro-bind $W/ourbwrap /usr/bin/bwrap"; }; printf '#!/bin/sh\necho --allow-new-privs\n' > $W/ourbwrap; chmod 755 $W/ourbwrap
chk "no /dev/fuse: what to do, status 71" 'lacks $(ours); [ $? = 71 ] && grep -q "FUSE.*sudo modprobe fuse" $W/out'
chk "no Vulkan driver" 'lacks $(ours) $fuse $(for d in /usr/share/vulkan /usr/local/share/vulkan /etc/vulkan; do [ ! -d $d ] || echo --tmpfs $d; done); [ $? = 1 ] && grep -q "no Vulkan driver" $W/out'
chk "a missing program" 'lacks $(ours) $fuse --ro-bind /dev/null /usr/bin/xdg-dbus-proxy; [ $? = 1 ] && grep -q "not installed: xdg-dbus-proxy" $W/out'
chk "a bubblewrap that is not AHL's" 'lacks $fuse; [ $? = 1 ] && grep -q "needs its own bubblewrap" $W/out'

# ahl check: a line per point whatever is there, before anything is made
chk "ahl check: each point once, 1 where something is missing (no Wayland session), nothing made" 'ahl XDG_DATA_HOME=$W/none AHL_TREE=$R $P check > $W/check; [ $? = 1 ] && [ $(grep -cE "^(good|limited|missing) " $W/check) = 14 ] && grep -q "^missing  Windows" $W/check && [ ! -e $W/none ]'
chk "... Landlock is complete from the version the sandboxes use" '[ "$(sed -n "s/^CHECK_LANDLOCK=\([0-9]*\).*/\1/p" $R/broker/check.sh)" = "$(sed -n "s/^#define SEAL_LANDLOCK_FULL \([0-9]*\).*/\1/p" $R/broker/jni/seal.h)" ]'
one() { ( W=$W/none AHL_RUN=$W AHL_N=$W VERSION=1; . $R/broker/host.sh; . $R/broker/check.sh; eval "$1"; POINT=$2 KERNEL=$3; check_$2 ); }
chk "... what is told: a processor that draws, an old compositor, no portal, an old Landlock, FUSE closed" 'one "ask() { echo cpu llvmpipe; }; need_vulkan() { :; }" vulkan | grep -q "^limited.vulkan.cpu.llvmpipe" && one "ask() { echo global wl_shm; }" wayland | grep -q "^missing.wayland.lacks.wl_compositor" && one "ask() { echo global wl_shm; }" wayland | grep -q "lacks.*zwp_linux_dmabuf_v1" && ! one "CPU=1; ask() { echo global wl_shm; }" wayland | grep -q "lacks.*zwp_linux_dmabuf_v1" && one "timeout() { return 1; }" portals | grep -q "^limited.portals.none" && one : landlock "landlock 7" | grep -q "^limited.landlock.less.7" && one : landlock "landlock 5" | grep -q "^limited.landlock.open.5.*separated from the desktop less well" && one : landlock "" | grep -q "^limited.landlock.open.0" && one "fuse_closed() { :; }" fuse | grep -q "^missing.fuse.*modprobe fuse"'

closed='need_vulkan() { :; }; gpu_devices() { echo /dev/dri; }; gpu_device() { :; }; ask() { if [ $1 = vulkan ]; then echo "gpu Card (Vendor), Vulkan 1.4"; else printf "device %s\n" /dev/urandom /dev/dri/renderD128 /dev/vendor0 /dev/vendor0 /dev/vendor1; fi; }; '
chk "ahl check: a card only outside the sandbox: missing, with its device files; inside too: good; the processor inside: missing; no sandbox to ask in: as outside" 'one "$closed gpu_inside() { :; }" vulkan | grep -q "^missing.vulkan.closed./dev/vendor0, /dev/vendor1.The driver" && one "$closed gpu_inside() { echo cpu llvmpipe; }" vulkan | grep -q "^missing.vulkan.closed" && one "$closed gpu_inside() { ask vulkan; }" vulkan | grep -q "^good.vulkan.good.Card" && one "$closed gpu_inside() { :; }; NOBOX=1" vulkan | grep -q "^good"'
chk "... which one is not known: still said; no card outside either: the driver's" 'one "$closed gpu_device() { return 1; }; gpu_inside() { :; }" vulkan | grep -q "^missing.vulkan.closed./dev/…" && one "$closed ask() { :; }" vulkan | grep -q "^missing.vulkan.dead"'
chk "... lines without effect: a point of its own, only then" 'one "gpu_file() { echo \"3 (/dev/video0)\"; }" devices | grep -q "^limited.devices.ignored.3 (/dev/video0)" && [ -z "$(one "gpu_file() { :; }" devices)" ]'

# ahl backup: what is refused before anything is written
bak() { ( set +e; W=$W/bak AHL_RUN=$W/bak/run AHL_SYS=$W/bak/broker AHL_APPS=$W/bak/apps STARTER=s AHL_LAYOUT=x VERSION=1.0; T=$R; ahl_app_caches() { :; }; . $R/broker/backup.sh; backup_tar() { shift; echo "Total bytes written: $SIZE"; }; eval "$1"; backup_run $W/out.tar yes; echo "rc $?"; cat $W/backup; ls $W/out.tar* 2> /dev/null ); }
mkdir -p $W/bak/{run,broker,reg,apps}
chk "ahl backup: too little space, a FAT drive and 4 GB, no GNU tar: said, no file" 'SIZE=5000 bak "backup_free() { echo 100; }" > $W/b1; SIZE=5000000000 bak "backup_free() { echo 9000000000; }; stat() { echo msdos; }" > $W/b2; SIZE=1 bak "tar() { echo busybox; }" > $W/b3; grep -q "^why space" $W/b1 && grep -q "^why fat" $W/b2 && grep -q "^why write" $W/b3 && [ $(cat $W/b? | grep -c "rc 1") = 3 ] && ! grep -q out.tar$ <(ls $W/bak)'

chk "--setup-sandbox: nothing closed: no root call, nothing written" 'ahl $P --setup-sandbox < /dev/null && grep -q "already in place" $W/out'

# make-ahl: what is missing, by the distribution's names; the two halves, which run together only in the same version
lack() { ( eval "$(sed -n '/^distribution() {/,/^}/p; /^lacking() {/,/^}/p' $R/make-ahl)"; R=$W/lack; mkdir -p $R/data; printf '#\nlinux ahl-none a-dev b-devel,b2 c d -\nrun ahl-none2 x x x x x\n' > $R/data/packages.txt; . () { ID=$DISTRO; }; lacking linux; echo "$LACKS|$GET" ); }
chk "make-ahl linux check: the missing programs and the distribution's command" '[ "$(DISTRO=debian lack)" = " ahl-none|sudo apt install a-dev" ] && [ "$(DISTRO=fedora lack)" = " ahl-none|sudo dnf install b-devel b2" ] && [ "$(DISTRO=opensuse-tumbleweed lack)" = " ahl-none|" ] && [ "$(DISTRO=other lack)" = " ahl-none| a-dev" ]'
chk "every line of data/packages.txt has a name for each of the five" '! grep -v "^#" $R/data/packages.txt | awk "NF != 7 {print; bad = 1} END {exit !bad}"'
half() { mkdir -p $W/half/data; ln -sfn $R/broker $W/half/broker; echo "linux $1 x" > $W/half/components.txt; echo $2 > $W/half/data/version; ahl AHL_TREE=$W/half AHL_COMMAND=/usr/bin/ahl $P --version; }
chk "an AHL of two versions does not start, and says which" '! half 1.0 1.1 2> $W/e && grep -q "Linux part 1.0, the Android part 1.1" $W/e && half 1.1 1.1'
printf '#!/bin/sh\necho "$@" > %s/upd/called\n' $W > $W/bin/newahl; chmod 755 $W/bin/newahl
chk "a package's updates come with the system; its files replaced below a running AHL: once they are settled the new command is called" '(set +e; W=$W/upd; mkdir -p $W; echo "linux 1" > $W/components.txt
  AHL_RUN=$W T=$W CLI= AHL_COMMAND=${W%/upd}/bin/newahl; . ${W%/upd}/settled.sh; . $R/broker/update.sh; updates_serve & p=$!; sleep 2; grep -qx "state system" $W/updates && [ ! -e $W/update.fifo ] && [ ! -e $W/called ] || exit 1
  echo "linux 2" > $W/c; mv $W/c $W/components.txt; for i in $(seq 30); do [ ! -e $W/called ] || break; sleep 1; done; kill $p; [ "$(cat $W/called)" = boot ])'

exit $FAILED
