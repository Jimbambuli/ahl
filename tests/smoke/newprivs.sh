#!/bin/bash
# Smoke test "newprivs": an app process has no no_new_privs, as on a device, and gains nothing by its absence. First a sandbox with the options of ahl sandbox appzygote and
# the machine's /usr in it, whose setuid programs and programs with file capabilities a process tries (newprivs.py), after the same process with the zygote's two
# capabilities has tried namespaces and mounts; outside a sandbox the same programs do gain (the control). Then the world: isoapp's own process (tests/apps/isotest
# Privs), every process of its sandbox, an isolated process.
# usage: newprivs.sh TREE OUTDIR
. $(dirname $0)/world.sh; world_init "$1" "$2"
A=io.github.jimbambuli.ahl.isoapp N=io.github.jimbambuli.ahl.isotest.NsProbe
world_start
sh package install -S $(stat -c %s $B/isoapp.apk) < $B/isoapp.apk > $O/install.txt 2>&1
sh activity start-activity -W -n $A/$N --es step privs > $O/start.txt 2>&1
await 60 eval "applog $A | grep -aq 'NSP done privs'"
applog $A | grep -a 'NSP ' | sed 's/.*NSP /NSP /' > $O/app.txt
for p in $(pgrep -s $BW); do c=$(tr '\0\n' '  ' < /proc/$p/cmdline 2> /dev/null); [ -n "$c" ] || continue; m=; [[ $c != *bwrap*--allow-new-privs* ]] || m=allowed
  echo "${c:0:60}|$m $(grep -E '^(NoNewPrivs|CapPrm|CapBnd):' /proc/$p/status 2> /dev/null | tr -d ':\t' | tr '\n' ' ')"; done > $O/world.txt
# the options of the app's sandbox, so that the test has what the product has: those of its bwrap up to the filter
for p in $(pgrep -s $BW); do tr '\0' ' ' < /proc/$p/cmdline 2> /dev/null; echo; done | sed -nE 's/^[^ ]*bwrap (.*--allow-new-privs .*--seccomp) [0-9]+ .*/\1 9/p' | grep ' --userns2 ' | head -1 > $O/opts.txt
cp $H/view/app-seccomp.bpf $O/ 2> /dev/null || cp $(find $H $XDG_RUNTIME_DIR -name app-seccomp.bpf 2> /dev/null | head -1) $O/
world_stop

opts=$(cat $O/opts.txt)
outer=($T/bin/bwrap --allow-new-privs --unshare-pid --die-with-parent --cap-drop ALL --ro-bind / / --dev /dev --proc /proc --bind $O $O)
inner="$T/bin/bwrap $opts --ro-bind /usr /usr --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --ro-bind-try /etc/ld.so.cache /etc/ld.so.cache --proc /proc --dev /dev --tmpfs /tmp --ro-bind $B/newprivs.py /np.py"
# (as the product's: storagemount makes the user namespaces, and the uid is told from outside once the program runs; newprivs.py waits for it)
cat > $O/uid.py <<'PY'
import os, time
for _ in range(200):
    for p in filter(str.isdigit, os.listdir('/proc')):
        try:
            if open(f'/proc/{p}/comm').read() != 'python3\n' or open(f'/proc/{p}/uid_map').read(): continue
            os.setns(os.open(f'/proc/{p}/ns/user', os.O_RDONLY), os.CLONE_NEWUSER)
            for f, t in (('uid_map', '10123 0 1'), ('setgroups', 'deny'), ('gid_map', '10123 0 1')): open(f'/proc/self/{f}', 'w').write(t)
            raise SystemExit
        except OSError as e: print('uid', p, e)
    time.sleep(0.1)
PY
uid="python3 -I $O/uid.py"
"${outer[@]}" bash -c "$T/own/bin/storagemount neutral -- $inner python3 -I /np.py zygote 8 & $uid; wait" 8< /usr/bin/su 9< $O/app-seccomp.bpf > $O/box.txt 2>&1
# the same without the filter: what the capabilities alone would open to the zygote
"${outer[@]}" bash -c "$T/own/bin/storagemount neutral -- ${inner/--seccomp 9/} python3 -I /np.py zygote & $uid; wait" > $O/nofilter.txt 2>&1
python3 -I $B/newprivs.py programs 8 8< /usr/bin/su > $O/control.txt 2>&1   # outside a sandbox

Z=0000000000000000
chk "the options of the product's sandbox are the ones tried here" "grep -q -- '--as-pid-1 .*--userns2 .*--allow-new-privs .*--seccomp 9' $O/opts.txt"
chk "control: outside a sandbox su gets root, newuidmap its capabilities: $(grep -E '^NP (su|newuidmap) ' $O/control.txt | sed 's/ Seccomp[^U]*/ /; s/ CapEff.*//' | tr '\n' ';')" "grep -qE '^NP su .*Uid=[0-9]+/0/' $O/control.txt && ! grep '^NP newuidmap ' $O/control.txt | grep -q 'CapPrm=$Z'"
chk "box: no process has no_new_privs, the zygote starts with CAP_SYS_ADMIN, CAP_SETPCAP and, until its first fork, CAP_NET_ADMIN alone, the filter is on" "grep -qE '^NP zygote NoNewPrivs=0 Seccomp=2 .*CapPrm=0000000000201100 CapEff=0000000000201100 CapBnd=0000000000201100' $O/box.txt"
chk "box: the app has none, an empty bounding set, no ambient one; the sandbox's first process neither" "grep -qE '^NP app NoNewPrivs=0 Seccomp=2 .*CapPrm=$Z CapEff=$Z CapBnd=$Z CapAmb=$Z' $O/box.txt && grep -qE '^NP init NoNewPrivs=0 Seccomp=2 .*CapPrm=$Z CapEff=$Z CapBnd=$Z CapAmb=$Z' $O/box.txt"
chk "box: every mount is nosuid" "grep -qE '^NP mounts [0-9]+ suid none' $O/box.txt"
chk "box: neither zygote nor app makes a namespace, mounts, remounts or joins one, but the zygote before its first fork: a network of its own ($(grep -E '^NP (zygote|app) [a-z_-]+ OPEN' $O/box.txt | tr '\n' ' '))" "[ \$(grep -cE '^NP (zygote|app) [a-z_-]+ e[0-9]+' $O/box.txt) = 39 ] && [ \"\$(grep -E '^NP (zygote|app) ' $O/box.txt | grep OPEN)\" = 'NP zygote unshare-net OPEN' ]"
for p in su newuidmap outside-fd; do chk "box: $p runs and gains nothing" "grep -qE '^NP $p NoNewPrivs=0 Seccomp=2 Uid=10123/10123/10123/10123 CapPrm=$Z CapEff=$Z CapBnd=$Z' $O/box.txt"; done
echo "note without the filter the zygote's capabilities open: $(grep -E '^NP zygote .* OPEN' $O/nofilter.txt | cut -d' ' -f3 | tr '\n' ' '); the app: $(grep -E '^NP app .* OPEN' $O/nofilter.txt | cut -d' ' -f3 | tr '\n' ' ')" >> $O/summary.txt
F=$O/app.txt
chk "app: no no_new_privs, seccomp, no capability in any set" "grep -qE '^NSP privs self NoNewPrivs=0 Seccomp=2 CapInh=$Z CapPrm=$Z CapEff=$Z CapBnd=$Z CapAmb=$Z' $F"
chk "app: in its sandbox only the zygote has any" "[ \$(grep -c '^NSP privs process ' $F) -ge 3 ] && ! grep '^NSP privs process ' $F | grep -v '^NSP privs process zygote' | grep -qE 'Cap(Prm|Eff|Bnd|Amb)=0*[1-9a-f]' && grep -qE '^NSP privs process zygote.* CapPrm=0000000000200100' $F"
chk "app: every mount is nosuid" "[ \$(sed -n 's/^NSP privs mounts //p' $F) -ge 20 ] && ! grep -q 'privs suid-mount' $F"
chk "app: it gives no program the setuid bit, and one of its own runs with nothing more" "grep -qE '^NSP privs setuid-bit -1$' $F && grep -qE '^NSP privs setuid rc 0 NoNewPrivs=0 Seccomp=2 CapInh=$Z CapPrm=$Z CapEff=$Z CapBnd=$Z' $F && [ \"\$(sed -n 's/^NSP privs setuid .*Uid=//p' $F)\" = \"\$(sed -n 's/^NSP privs self .*Uid=//p' $F)\" ]"
chk "app: no way open: $(grep '^NSP privs try .*=OPEN' $F | grep -v no-new-privs | cut -d' ' -f4 | tr '\n' ' ')" "[ \$(grep -c '^NSP privs try .*=e' $F) -ge 25 ] && ! grep '^NSP privs try .*=OPEN' $F | grep -qv 'no-new-privs'"
chk "app: it may set no_new_privs itself" "grep -q '^NSP privs after NoNewPrivs=1' $F"
chk "world: no process outside the apps' sandboxes has a capability or may get one" "[ \$(wc -l < $O/world.txt) -ge 30 ] && ! tail -n +2 $O/world.txt | grep -vE 'CapPrm$Z CapBnd$Z ' | grep -q ."
chk "world: every other sandbox (native services, reader, render servers) and every helper outside one keeps no_new_privs" "[ \$(grep -cE '^(bwrap|/app/ahl/own/bin/ahl_[a-z_]* 9 ).*\| .*NoNewPrivs1' $O/world.txt) -ge 20 ] && ! grep -E '^(bwrap|/app/ahl/own/bin/ahl_[a-z_]* 9 ).*\| ' $O/world.txt | grep -q NoNewPrivs0"
world_end
