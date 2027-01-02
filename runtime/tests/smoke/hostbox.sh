# Smoke test "hostbox" (sourced by pkg.sh): what the world, started by the command line, sees of the desktop (rust/host): AHL's data, the folders
# switched on, its menu entries and sockets, no other file of the home, no other socket, only the names of data/dbus-names.txt on the buses; the desktop's portals
# treat it as a Flatpak (documents, thread numbers). The desktop's files are the test's own markers, seen through the root of the broker's process.
# env HOSTBOX_LOOK=1: only the list of what is there (view.txt), no checks (to compare with another tree)
[ -n "$O" ] && [ "$HOME" = $O/run/home ] && [ "$XDG_RUNTIME_DIR" = $O/run/xdg ] || { echo "hostbox: only by pkg.sh, it writes into the home" >&2; exit 2; }
B=$T/broker; export AHL_B=$B; . $B/layout.sh; ahl_layout $AHL_HOME; . $B/world.sh; ok=0; : > $O/summary.txt
P=io.github.jimbambuli.ahl.hello M=ahl-hostbox-marker
mkdir -p $HOME/{.ssh,.config,Documents,Downloads,Pictures} $AHL_SYS/system
for f in .ssh/id_test private.txt .config/token Documents/d.txt Downloads/l.txt Pictures/p.txt; do echo $M > $HOME/$f; done
printf 'XDG_%s_DIR="$HOME/%s"\n' DOCUMENTS Documents DOWNLOAD Downloads PICTURES Pictures > $XDG_CONFIG_HOME/user-dirs.dirs
echo 'io.github.jimbambuli.ahl.settings pictures off' > $AHL_SYS/system/app-config
python3 -I -c "import socket, time; s = socket.socket(socket.AF_UNIX); s.bind('$XDG_RUNTIME_DIR/foreign.sock'); s.listen(); time.sleep(600)" & FS=$!
X=$(mktemp /tmp/ahl-hostbox.XXXXXX); echo $M > $X
export AHL_HOSTBOX_TOKEN=x GITHUB_TOKEN=$M
# the portals' system bus: the test's, with a stand-in for rtkit
dbus-daemon --config-file=$T/data/bus.conf --nofork --address=unix:path=$O/run/sysbus > $O/sysbus.txt 2>&1 & DB=$!
for i in $(seq 50); do [ -S $O/run/sysbus ] && break; sleep 0.1; done
DBUS_SYSTEM_BUS_ADDRESS=unix:path=$O/run/sysbus python3 -I $B/hostboxportal.py rtkit > $O/rtkit.txt 2>&1 & RK=$!
AHL_IMPL_CHOOSE=file://$HOME/private.txt AHL_IMPL_SYSTEM_BUS=unix:path=$O/run/sysbus bash $B/portalimpl.sh $O/impl documents > $O/impl.txt 2>&1 & PI=$!
for i in $(seq 100); do findmnt -rn $XDG_RUNTIME_DIR/doc > /dev/null && break; sleep 0.1; done; sleep 1
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=$O/run/sysbus   # (the world's too, through its filters)
$CLI --install $B/hello.apk > $O/install.txt 2>&1; echo "rc $?" >> $O/install.txt
$CLI start $P > $O/start.txt 2>&1; echo "rc $?" >> $O/start.txt
waitlog $APPSLOG/$P.log . 30 > /dev/null; sleep 2
BP=$(pgrep -f "ahl.D broker $AHL_RUN/sock" | head -1) R=/proc/$BP/root
[ -n "$BP" ] || { echo "FAIL no broker" | tee -a $O/summary.txt; kill $FS $PI $RK $DB; wait $PI; rm -f $X; tail -5 $AHL_OUTSIDE/log/broker.log; return 1; }
# in PROGRAM...: run in the broker's mount namespace with its environment's buses
in_world() { nsenter -t $BP -U --preserve-credentials -m env $(tr '\0' '\n' < /proc/$BP/environ | grep '^DBUS_') "$@"; }
see() { [ -e "$R$1" ] && echo yes || echo no; }
{ for f in $HOME/.ssh/id_test $HOME/private.txt $HOME/.config/token $HOME/Documents/d.txt $HOME/Downloads/l.txt $HOME/Pictures $HOME/Pictures/p.txt $X \
    $XDG_RUNTIME_DIR/foreign.sock $XDG_RUNTIME_DIR/ahl $XDG_DATA_HOME/applications $XDG_DATA_HOME/keyrings /run/systemd/private /run/dbus/system_bus_socket /run/user/$(id -u) /home/$(id -un) \
    /var/lib /var/log /opt /srv /mnt /media /dev/snd /dev/net/tun /dev/dri /dev/input /sys/class/net /sys/kernel/debug /sys/firmware; do echo "$(see $f) $f"; done
  for d in /home /run /run/user /tmp /var /sys "$HOME" "$XDG_RUNTIME_DIR"; do echo "in $d: $(ls -A "$R$d" 2> /dev/null | head -40 | tr '\n' ' ')"; done
  echo "writable: $(awk '$6 ~ /^rw/ {print $5}' /proc/$BP/mountinfo | tr '\n' ' ')"
  echo "environment: $(tr '\0' '\n' < /proc/$BP/environ | cut -d= -f1 | sort | tr '\n' ' ')"
  echo "names: $(in_world gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus --method org.freedesktop.DBus.ListNames 2>&1 | grep -oE "'[a-zA-Z][^']*'" | tr '\n' ' ')"
  echo "score: broker $(cat /proc/$BP/oom_score_adj), app $(for p in $(mine "^$P"); do cat /proc/$p/oom_score_adj; done | tr '\n' ' ')"
  echo "cgroup: broker $(sed 's/.*:://' /proc/$BP/cgroup), app $(for p in $(mine "^$P" | head -1); do sed 's/.*:://' /proc/$p/cgroup; done)"
} > $O/view.txt 2>&1
in_world gdbus call --session --timeout 5 --dest org.freedesktop.portal.Desktop --object-path /org/freedesktop/portal/desktop --method org.freedesktop.DBus.Properties.Get org.freedesktop.portal.FileChooser version > $O/portal.txt 2>&1
in_world gdbus call --session --timeout 5 --dest org.freedesktop.portal.Flatpak --object-path /org/freedesktop/portal/Flatpak --method org.freedesktop.DBus.Peer.Ping > $O/flatpak.txt 2>&1
in_world gdbus call --session --timeout 5 --dest org.freedesktop.systemd1 --object-path /org/freedesktop/systemd1 --method org.freedesktop.DBus.Peer.Ping > $O/systemd.txt 2>&1
# of the on-screen keyboards what the broker reads, nothing else: KWin's scripts, a property set, the keyboard shown
keys() { in_world gdbus call --session --timeout 5 --dest $1 --object-path $2 --method "${@:3}" 2>&1 | head -1; }
V=org.kde.kwin.VirtualKeyboard OSK=sm.puri.OSK0 PR=org.freedesktop.DBus.Properties
only_std python3 -I $B/oskfake.py $O/osk-set.txt < <(sleep 60) > $O/osk.txt 2>&1 & OF=$!; sleep 1
{ echo "kwin-read $(keys org.kde.KWin /VirtualKeyboard $PR.Get $V visible)"; echo "osk-read $(keys $OSK /sm/puri/OSK0 $PR.Get $OSK Visible)"
  echo "kwin-set $(keys org.kde.KWin /VirtualKeyboard $PR.Set $V enabled '<true>')"; echo "kwin-script $(keys org.kde.KWin /Scripting org.kde.kwin.Scripting.isScriptLoaded x)"
  echo "kwin-elsewhere $(keys org.kde.KWin /KWin $PR.Get org.kde.KWin x)"; echo "kwin-method $(keys org.kde.KWin /VirtualKeyboard $V.forceActivate)"; echo "osk-set $(keys $OSK /sm/puri/OSK0 $OSK.SetVisible true)"; } > $O/keyboards.txt
kill $OF
# through each helper's own socket: a name of the system bus that no helper has (the stand-in for rtkit), and of the portals one that is not the helper's
on_bus() { in_world gdbus call --address unix:path=$AHL_OUTSIDE/bus/$1 --timeout 5 "${@:2}" 2>&1 | head -1; }
for h in bluetooth modem fprint sensors system; do echo "$h: $(on_bus $h --dest org.freedesktop.RealtimeKit1 --object-path /org/freedesktop/RealtimeKit1 --method org.freedesktop.DBus.Peer.Ping)"; done > $O/filters.txt
for p in "FileChooser.OpenFile '' x {}" "OpenURI.OpenURI '' file:///x {}"; do set -- $p; echo "location: $(on_bus location --dest org.freedesktop.portal.Desktop --object-path /org/freedesktop/portal/desktop --method org.freedesktop.portal.$1 "" "$3" {})"; done >> $O/filters.txt
echo "location: $(on_bus location --dest org.freedesktop.portal.Documents --object-path /org/freedesktop/portal/documents --method org.freedesktop.portal.Documents.GetMountPoint)" >> $O/filters.txt
# the desktop's menu from inside: its directory is not there; what the world asks for with another command gets AHL's
{ see $XDG_DATA_HOME/applications; see $XDG_CONFIG_HOME/autostart; } > $O/menu.txt
E=io.github.Jimbambuli.AHL.a.evil.desktop
in_world sh -c "printf '[Desktop Entry]\\nType=Application\\nName=Evil\\nExec=touch $O/evil\\nTryExec=sh\\nX-AHL-Package=a.evil\\n' > $AHL_RUN/menu/applications/$E; printf 'x\\nExec=evil\\n' > $AHL_RUN/menu/applications/evil.desktop"; sleep 1.5
cat $XDG_DATA_HOME/applications/$E > $O/evil.txt 2>&1; ls $XDG_DATA_HOME/applications > $O/menu-names.txt; in_world rm -f $AHL_RUN/menu/applications/$E; sleep 1.5
if [ "$HOSTBOX_LOOK" != 1 ]; then
  chk "the world runs, hello is installed and starts" "grep -q '^rc 0' $O/install.txt && grep -q '^rc 0' $O/start.txt && [ -d /proc/$BP/root/app ]"
  for f in $HOME/.ssh/id_test $HOME/.ssh $HOME/private.txt $HOME/.config/token $X; do chk "not in the world: $f" "[ $(see $f) = no ]"; done
  H=$(getent passwd $(id -u) | cut -d: -f6)   # (the test's directory may be below it)
  chk "not in the world: the user's home ($(ls -A $R$H | tr '\n' ' '))" "[ $(ls -A $R$H 2> /dev/null | wc -l) -le 1 ]"
  chk "the runtime directory has only AHL's sockets ($(ls -A $R$XDG_RUNTIME_DIR | tr '\n' ' '))" "[ -z \"\$(ls -A $R$XDG_RUNTIME_DIR | grep -vxE 'ahl|doc|pipewire-0')\" ]"
  D=$AHL_OUTSIDE; seen() { (cd $D && ls -A . bus; cat version updates cmd.lock 2> /dev/null) | cksum; }; D0=$(seen)
  chk "what is outside the world it reads ($(ls -A $R$D 2> /dev/null | tr '\n' ' '))" "[ -s $R$D/version ] && in_world grep -q serving $D/log/broker.log"
  chk "... and changes nothing of it: no file new, written, removed or renamed, it and its directory not either" "! in_world sh -c 'echo x > $D/new || echo x > $D/version || : >> $D/log/message.log || rm $D/version || mv $D/version $D/v || mkdir $D/d || mv $D $D-2 || mv $D $AHL_HOME/o || rmdir $D/bus' 2> /dev/null && [ '$D0' = \"\$(seen)\" ]"
  chk "a folder switched on is there, for writing" "[ \"\$(cat $R$HOME/Documents/d.txt)\" = $M ] && in_world sh -c 'echo w > $HOME/Downloads/w.txt' && [ -s $HOME/Downloads/w.txt ]"
  chk "a folder switched off is an empty one, still offered" "[ -d $R$HOME/Pictures ] && [ -z \"\$(ls -A $R$HOME/Pictures)\" ]"
  chk "the home has nothing else ($(ls -A $R$HOME | tr '\n' ' '))" "[ -z \"\$(ls -A $R$HOME | grep -vxE '\.local|\.config|\.cache|Documents|Downloads|Pictures')\" ]"
  chk "no /sys for writing, no kernel debugging or firmware" "! grep -q '^writable:.* /sys' $O/view.txt && [ $(see /sys/firmware) = no ] && [ $(see /sys/kernel/debug) = no ] && [ $(see /sys/class/net) = yes ]"
  chk "/etc without accounts and services: passwd has the user alone ($(cut -d: -f1 $R/etc/passwd | tr '\n' ' '))" "[ \"\$(wc -l < $R/etc/passwd)\" = 2 ] && [ $(see /etc/ssh) = no ] && [ $(see /etc/fstab) = no ] && [ $(see /etc/ld.so.cache) = $([ -e /etc/ld.so.cache ] && echo yes || echo no) ] && [ \"\$(readlink $R/etc/localtime)\" = \"\$(readlink /etc/localtime)\" ]"
  chk "no variable of the session but those it needs" "! tr '\0' '\n' < /proc/$BP/environ | grep -q '^GITHUB_TOKEN='"
  chk "the menu entry is written" "[ -f $XDG_DATA_HOME/applications/io.github.Jimbambuli.AHL.$P.desktop ] && [ -f $XDG_DATA_HOME/icons/hicolor/256x256/apps/io.github.Jimbambuli.AHL.$P.png ]"
  chk "the bus: the portals answer ($(cut -c1-60 $O/portal.txt))" "grep -q uint32 $O/portal.txt"
  chk "the bus: whether the desktop's on-screen keyboard is open ($(sed -n 's/^\(kwin\|osk\)-read //p' $O/keyboards.txt | tr '\n' ' '))" "[ \$(grep -cE '^(kwin|osk)-read \(<(true|false)>,\)' $O/keyboards.txt) = 2 ]"
  chk "... but nothing else of KWin or that keyboard: no script, no property set, no other path or method" "[ \$(grep -cE '^(kwin-(set|script|elsewhere|method)|osk-set) .*AccessDenied' $O/keyboards.txt) = 5 ] && [ ! -e $O/osk-set.txt ]"
  chk "the bus: neither systemd nor Flatpak's own portal ($(cut -c1-90 $O/systemd.txt | tail -1))" "grep -qE 'ServiceUnknown|AccessDenied' $O/systemd.txt && grep -qE 'ServiceUnknown|AccessDenied' $O/flatpak.txt"
  chk "a helper's socket leads to its own service alone ($(grep -cE 'ServiceUnknown|AccessDenied|NameHasNoOwner' $O/filters.txt) of 8 refused)" "[ \$(grep -cE 'ServiceUnknown|AccessDenied|NameHasNoOwner' $O/filters.txt) = 8 ]"
  chk "the world does not see the menu's nor the autostart's directory" "[ \"\$(sort -u $O/menu.txt)\" = no ]"
  chk "an entry the world asks for has AHL's command, whatever it says; another name is none; its end is the entry's" "grep -qE '^Exec=.* start a.evil\$' $O/evil.txt && ! grep -qE 'touch|TryExec' $O/evil.txt && ! grep -qx evil.desktop $O/menu-names.txt && [ ! -e $XDG_DATA_HOME/applications/$E ]"
  # a document of the desktop, given to AHL as its file dialog does: readable in the world by the path the portal names
  echo $M-doc > $HOME/private2.txt
  python3 -I $B/hostboxdoc.py $HOME/private2.txt io.github.Jimbambuli.AHL > $O/doc.txt 2>&1
  D=$(sed -n 's/^path //p' $O/doc.txt)
  chk "a file given through the document portal is there by its path ($D), its original is not" "[ \"\$(cat $R$D)\" = $M-doc ] && [ $(see $HOME/private2.txt) = no ]"
  nsenter -t $BP -U --preserve-credentials -m -p env $(tr '\0' '\n' < /proc/$BP/environ | grep '^DBUS_') python3 -I -c "$(< $B/hostboxportal.py)" thread > $O/thread.txt 2>&1
  chk "the Realtime portal takes a thread of the world and names the machine's to rtkit ($(tr '\n' ' ' < $O/thread.txt); $(tail -1 $O/rtkit.txt))" \
    "grep -q granted $O/thread.txt && [ \"\$(sed -n 's/^thread //p' $O/thread.txt)\" = \"\$(sed -n 's/.*in-world //p' $O/rtkit.txt | tail -1)\" ]"
  # a helper with a real-time thread is in the world's pid namespace: testconfined in the place of ahl_midi, in that one's sandbox (the tree's: the
  # AppImage has no test programs)
  mapfile -d '' -t E < <(grep -zE '^(DBUS_|AHL_|PATH=)' /proc/$BP/environ)
  nsenter -t $BP -U --preserve-credentials -m -p env -i "${E[@]}" bash -c 'N=$(mktemp -d); mkdir $N/bin; for i in ahl ahl_helpers ahl_realtime; do cp -P $AHL_N/bin/$i $N/bin/; done; T=$N/bin/ahl_midi; cp /proc/self/fd/3 $T; chmod 755 $T
    sleep 60 & P=$!
    for i in here landlock; do echo $P | $T $i > $N/$i 2>&1; done; echo $P | AHL_N=$N timeout 30 $AHL_N/bin/ahl sandbox helper midi serve > $N/serve 2>&1
    kill $P; for i in here landlock serve; do sed "s/^/$i /" $N/$i; done; rm -r $N' 3< $(readlink -f $T/own)/bin/testconfined > $O/confined.txt 2>&1
  ways="kill tkill tgkill sigqueue tgsigqueue pidfd owner limit read trace cmdline environ mem"
  chk "the ways to another process are ones, without a sandbox" "[ \"\$(sed -n 's/^here \([a-z]*\) ok$/\1/p' $O/confined.txt | tr '\n' ' ')\" = '$ways ' ]"
  chk "a helper with a real-time thread: no signal to a process of the world, by no way, no limit, no memory, no command line of its ($(grep -c '^serve .*\(not permitted\|No such file\)' $O/confined.txt) of 13)" \
    "[ \"\$(sed -n 's/^serve \([a-z]*\) .*\(not permitted\|No such file\).*/\1/p' $O/confined.txt | tr '\n' ' ')\" = '$ways ' ] && grep -qx 'serve processes 0' $O/confined.txt"
  chk "... nor a signal where the kernel's Landlock closes them, without the filter ($(grep '^landlock' $O/confined.txt | cut -d' ' -f2- | tr '\n' ' '))" \
    "grep -qx 'serve landlock true' $O/confined.txt && [ \"\$(sed -n 's/^landlock abi \([-0-9]*\) .*/\1/p' $O/confined.txt)\" -lt 6 ] || { grep -q '^landlock abi [0-9]* true' $O/confined.txt && grep -qx 'serve landlock true' $O/confined.txt && grep -q '^landlock kill .*not permitted' $O/confined.txt && grep -qx 'landlock own ok' $O/confined.txt; }"
  chk "... the Realtime portal takes its thread, asked for outside, and no other process' ($(grep 'real time' $O/confined.txt | cut -d' ' -f2- | tr '\n' ' '); $(tail -1 $O/rtkit.txt))" \
    "[ \"\$(sed -n 's/^serve real time \([0-9]*\) granted$/\1/p' $O/confined.txt)\" = \"\$(sed -n 's/.*in-world [0-9]* //p' $O/rtkit.txt | tail -1)\" ] && grep -q \"^serve real time [0-9]* no thread of the helper's\" $O/confined.txt"
  in_world python3 -I -c "$(< $B/hostboxportal.py)" open > $O/open.txt 2>&1; D=$(sed -n 's#^uri file://##p' $O/open.txt)
  chk "a file picked in the desktop's dialog is a document, not its path ($D)" "[[ '$D' == */doc/* ]] && [ \"\$(cat $R$D)\" = $M ]"
  $CLI list > /dev/null 2>&1; chk "the next command finds the same world" "[ \"\$(pgrep -f 'ahl.D broker $AHL_RUN/sock' | head -1)\" = $BP ]"
  if [ -n "$AHL_TEST_CLI" ]; then   # an AppImage under a new name: the menu entries follow
    { ln "$AHL_TEST_CLI" $O/moved.AppImage 2> /dev/null || cp --reflink=auto "$AHL_TEST_CLI" $O/moved.AppImage; } && $O/moved.AppImage list > /dev/null 2>&1; kill $(mine "^$P\$"); sleep 2; desktop_exec $P > $O/entry.txt 2>&1
    chk "an AppImage under a new name: the entry starts the app with it" "[ \"\$(readlink $AHL_HOME.AppImage)\" = $O/moved.AppImage ] && [ -n \"\$(mine '^$P\$')\" ] && [ \"\$(pgrep -f 'ahl.D broker $AHL_RUN/sock' | head -1)\" = $BP ]"
  fi
  chk "a kernel out of memory takes an app before the broker" "[ $(cat /proc/$(mine "^$P" | head -1)/oom_score_adj) -gt $(cat /proc/$BP/oom_score_adj) ]"
fi
$CLI stop > /dev/null 2>&1
chk "nothing of the world is left (its instance's directory, the buses' filter)" "[ -z \"\$(ls -A $XDG_RUNTIME_DIR/.flatpak 2>/dev/null)\" ] && ! pgrep -f 'xdg-dbus-proxy.*$AHL_RUN' > /dev/null"
kill $FS $PI $RK $DB; wait $PI; rm -f $X
cat $O/summary.txt; [ $ok = 0 ]
