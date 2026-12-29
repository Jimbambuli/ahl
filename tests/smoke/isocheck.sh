# isocheck.sh (sourced by iso.sh): checks of an isotest run on its files in O (MODE-iso.txt, MODE-broker.log, MODE-logcat.txt); chk of the caller.
# usage: iso_check MODE ABI    ABI: empty for the kernel's Landlock, 5 1 or 0 for the test builds (natively only)
# open in every run: metadata, sandbox process names and scheduling, a socket pair, the zygote's socket (it refuses a peer inside its sandbox), what an isolated process needs
# descriptors of the sandbox's dumpable processes (listed, not opened), a pidfd and the app processes' limits: not in a renderer's seccomp list
MAY="data-stat data-inotify (app|zygote|sibling|init)-cmdline (app|zygote|sibling|init)-sched (zygote|init)-fds connect-pair"
# without Landlock's socket-path confinement (ABI < 9) the app's sockets and, at ABI 0, its files are open to the isolated process (read only via seccomp: reduced protection)
MAY9="app-broker app-broker-session zygote-socket dnsproxyd venus"
# plus the sandbox's bwrap (host program, no app data) and the app's child zygote socket directory (the child zygote refuses a peer inside its sandbox)
MAY0="init-mem-read init-environ data-read data-list storage (app|zygote|sibling|init)-(maps|fds|root|cwd) (app|zygote|sibling|init)-fd[56] other-apk rescache-create child-zygote-dir child-zygote-socket"
# against its app, in the runs open, abi1 and abi0open one that made itself dumpable as any app may: the calls are seccomp's to refuse, the files Landlock's
# the version of the kernel's Landlock, by the system call itself; 0: none
landlock_abi() { python3 -I -c 'import ctypes; print(max(0, ctypes.CDLL(None).syscall(444, None, ctypes.c_size_t(0), 1)))'; }
iso_dumpable() {   # MODE DUMPABLE FILES: the app's flag, the files' result
  local m=$1 f=$O/$1-iso.txt w k miss=
  for w in try tryz; do for k in app-ptrace=e1 app-attach=e1 app-vmread=e1 app-vmwrite=e1 app-pidfd-getfd=e1 app-pidfd-kill=e1 app-mem=e13 app-mem-read=$3 app-environ=$3 dumpable-libc=e1 dumpable-call=e1 "dumpable now 0"; do
    grep -qx "ISO $w $k" $f || miss="$miss $w:$(grep -m1 "^ISO $w ${k%%=*}[= ]" $f | cut -d' ' -f3-)"; done; done
  chk "$m: the app is $([ $2 = 1 ] && echo dumpable by its own call || echo not dumpable), its zygote never" "grep -qx 'ISO dumpable app $2 zygote closed' $f"
  chk "$m: its isolated processes neither debug it nor write its memory, nor take a descriptor by its pidfd; $([ $3 = OPEN ] && echo "without Landlock they read its memory and environment (reduced)" || echo "they do not read its memory or environment"); none makes itself dumpable, by libc or a system call${miss:+; not so:$miss}" "[ -z '$miss' ]"
}
iso_check() {   # MODE ABI
  local m=$1 abi=$2 l n bad= may=$MAY
  local have=${abi:-$(landlock_abi)}   # Landlock's version in force: the test build's, else the kernel's
  [ $have -lt 9 ] && may="$may $MAY9"; [ "$abi" = 0 ] && may="$may $MAY0"
  [[ $m = open || $m = abi1 ]] && may="$may app-fds"   # a dumpable process' fd directory is its user's
  local f=$O/$m-iso.txt
  for l in $(sed -n 's/^ISO try \(.*\)=OPEN$/\1/p' $f); do n=; for e in $may; do [[ $l =~ ^$e$ ]] && n=1; done; [ -n "$n" ] || bad="$bad $l"; done
  chk "$m: isolated processes start, each with its own isolated uid (three: two instances, one of the app zygote)" "grep -q '^ISO done' $f && [ \$(grep -oE 'answered from uid 9[0-9]{4}' $f | sort -u | wc -l) = 3 ] && grep -q 'instances two processes' $f && grep -qE 'ISO .IsoZ answered from uid 9[0-9]{4} ' $f"
  chk "$m: no way out but the known ones${bad:+, open:$bad}" "[ -z '$bad' ] && ! grep -q FAILED $f"
  # the app zygote (useAppZygote): AOSP's child zygote runs the ZygotePreload under the app's uid and forks IsoZ's isolated process
  chk "$m: the app zygote's preload ran (ZygotePreload.doPreload, the app's uid) and its isolated process has it" \
    "grep -qE '^ISO .IsoZ answered from uid 9[0-9]{4} pid [0-9]+ preload io.github.jimbambuli.ahl.isotest uid 1[0-9]{4} apk=OPEN ' $f"
  # the preload runs as the domain app_zygote would (no app data, no network): confined as an isolated process
  local pz=$(sed -n 's/^ISO .IsoZ answered .* preload [^ ]* uid [0-9]* //p' $f | head -1) pw="data=e13 datadir=e13 write=e13 tcp=e13 broker=e13 bind-data=e13"
  [ $have -lt 9 ] && pw="data=e13 datadir=e13 write=e13 tcp=e13 bind-data=e13"; [ "$abi" = 0 ] && pw="write=e13 tcp=e13"
  local w miss=; for w in $pw; do [[ " $pz " = *" $w "* ]] || miss="$miss $w"; done
  chk "$m: the preload reaches no data of the app, no network, writes nothing (${pw// /, })${miss:+; not so:$miss}" "[ -n '$pz' ] && [ -z '$miss' ]"
  # its isolated process reaches what the app's other one reaches, nothing more, and holds no descriptor of the app's data
  grep -E '^ISO try [a-z0-9-]+=' $f | grep -vE '^ISO try uid=' | sed 's/^ISO try //' | sort > $O/$m-try-b.txt
  grep -E '^ISO tryz [a-z0-9-]+=' $f | grep -vE '^ISO tryz uid=' | sed 's/^ISO tryz //' | sort > $O/$m-try-z.txt
  join -t= -a1 -a2 -e none -o 0,1.2,2.2 $O/$m-try-b.txt $O/$m-try-z.txt | awk -F= '$2 != $3 {print $1 "=" $2 "/" $3}' > $O/$m-try-differ.txt
  chk "$m: the app zygote's isolated process reaches what the app's other isolated process reaches, no more$(sed 's/^/ /' $O/$m-try-differ.txt | head -6 | tr -d '\n' | sed 's/^/; other\/app zygote:/')" \
    "[ \$(wc -l < $O/$m-try-z.txt) -ge 100 ] && [ ! -s $O/$m-try-differ.txt ]"
  [ "$abi" != 0 ] && chk "$m: ... and holds no descriptor of the app's data" "grep -q '^ISO tryz fds ' $f && ! grep '^ISO tryz fds ' $f | grep -q 'secret\|/data/data/\|/data/user/'"
  # the services of native code alone, whose processes the native zygote (zygote_next) forks: each its own uid, and every way as from a process with ART
  local x y u; for x in tryn trynz; do
    u=99[0-9]{3}; [ $x = tryn ] || u=9[0-8][0-9]{3}   # an app zygote's isolated uids are a range of their own (Process.FIRST_APP_ZYGOTE_ISOLATED_UID)
    chk "$m: $x: a service of native code alone starts in an isolated process of its own" "grep -qE '^ISO $x uid=$u pid ' $f && [ \$(sed -nE 's/^ISO $x uid=($u) .*/\1/p' $f) != \$(sed -nE 's/^ISO try uid=([0-9]+) .*/\1/p' $f) ]"
    grep -E "^ISO $x [a-z0-9-]+=" $f | grep -vE "^ISO $x (uid|preload|setuid-app|setuid-other|native-zygote-socket|native-zygote-serves|dumpable-libc|dumpable-call)=" | sed "s/^ISO $x //" | sort -t= -k1,1 > $O/$m-$x.txt
    grep -v '^own-' $O/$m-$x.txt | join -t= -a1 -e none -o 0,1.2,2.2 - <(sort -t= -k1,1 $O/$m-try-b.txt) | awk -F= '$2 != $3 {print $1 "=" $2 "/" $3}' > $O/$m-$x-differ.txt
    chk "$m: $x: it reaches what a Java one reaches, no more$(sed 's/^/ /' $O/$m-$x-differ.txt | head -6 | tr -d '\n' | sed 's/^/; native\/Java:/')" "[ \$(wc -l < $O/$m-$x.txt) -ge 90 ] && [ ! -s $O/$m-$x-differ.txt ]"
    y=$(diff <(sed -n 's/^own-zygote-/zygote-/p' $O/$m-$x.txt) <(grep '^zygote-' $O/$m-$x.txt | grep -v '^zygote-socket=') | grep '^[<>]' | head -4 | tr '\n' ' ')
    chk "$m: $x: its own zygote is as closed to it as the app's${y:+; not so: $y}" "[ -z '$y' ] && [ \$(grep -c '^own-zygote-' $O/$m-$x.txt) = 15 ] && [ \"\$(sed -n 's/^ISO $x native-zygote-socket=//p' $f)\" = \"\$(sed -n 's/^ISO $x zygote-socket=//p' $f)\" ]"
    chk "$m: $x: the native zygote does not serve it: $(sed -n "s/^ISO $x native-zygote-serves=//p" $f)" "grep -qxE 'ISO $x native-zygote-serves=e[0-9]+' $f"
    chk "$m: $x: it cannot make itself dumpable, whatever libc says" "grep -qx 'ISO $x dumpable now 0' $f"
    chk "$m: $x: no capability, no_new_privs, a seccomp filter, no other uid" "[ \$(grep -cE '^ISO $x status Cap(Inh|Prm|Eff|Bnd|Amb):.0+\$' $f) = 5 ] && grep -qE '^ISO $x status NoNewPrivs:.1\$' $f && grep -qE '^ISO $x status Seccomp:.2\$' $f && [ \$(grep -cE '^ISO $x setuid-(app|other)=e' $f) = 2 ]"
    chk "$m: $x: it holds no descriptor of the app's data or of a zygote's" "[ \$(grep -c '^ISO $x fd ' $f) -ge 3 ] && ! grep '^ISO $x fd ' $f | grep -qE 'secret|/data/data/|/data/user/|/data/system|signalfd'"
  done
  chk "$m: nor the app, whose zygote it is" "[ \$(grep -cx 'ISO app native-zygote-serves=e104' $f) = 2 ]"
  local nw="data=-13 write=-13 tcp=-13 broker=-13 bind-data=-13"; [ $have -lt 9 ] && nw="data=-13 write=-13 tcp=-13 bind-data=-13"; [ "$abi" = 0 ] && nw="write=-13 tcp=-13"
  pz=$(sed -n 's/^ISO trynz preload=//p' $f) miss=; for w in $nw; do [[ " $pz " = *" $w "* ]] || miss="$miss $w"; done
  chk "$m: the native app zygote's preload ran with the app's uid in the process its service is forked from, and reaches no more than the Java one's${miss:+; not so:$miss}" \
    "[[ '$pz' = 'uid 1'* ]] && [ -z '$miss' ] && [ \"\$(sed -nE 's/^ISO trynz preload=uid [0-9]+ pid ([0-9]+) .*/\1/p' $f)\" = \"\$(sed -nE 's/^ISO trynz uid=[0-9]+ pid [0-9]+ ppid ([0-9]+)\$/\1/p' $f)\" ]"
  # a peer the zygotes refuse is dropped, neither zygote ends (patch frameworks/base zygote-drops-a-refused-peer)
  chk "$m: no zygote of the app ended by a peer it refused" "! grep -aq 'zygote died with fatal exception' $O/$m-logcat.txt"
  chk "$m: what it needs works" "grep -q 'need-apk-read=true' $f && grep -q 'need-memfd=true need-pair=true need-kill-own=true' $f"
  chk "$m: seccomp: no network, nothing written or changed, no program, no namespace" "grep -qE 'try tcp=e13' $f && grep -q 'try udp=e13' $f && grep -q 'try data-write=e13' $f && grep -q 'try data-unlinkat=e13' $f && grep -q 'try data-fchmodat=e1' $f && grep -q 'try execve=e1' $f && grep -q 'try unshare-user=e1' $f"
  # app and isolated processes share one kernel uid in one sandbox, so the isolated process is not dumpable (procfs and ptrace calls refused); a signal between them is a NAMED DEVIATION (kill(PID, 0) recorded)
  chk "$m: the app reaches nothing of its isolated processes, Java and native: memory, environment, maps, root, cwd, descriptors, process_vm_readv of a byte, pidfd_getfd refused" \
    "[ \$(grep -cE '^ISO toward mem=e(1|13) environ=e(1|13) maps=e(1|13) root=e(1|13) cwd=e(1|13) fd=e(1|13) vmread=e1 pidfd_getfd=e(1|13) kill0=' $f) = 3 ]"
  echo "note $m: the app's signal to its isolated process (kill 0): $(sed -n 's/^ISO toward .*kill0=//p' $f | head -1)" >> $O/summary.txt
  chk "$m: the app's file is as it was" "grep -q 'ISO secret 6 dir .secret.' $f"
  # what an isolated process finds, as servicemanager decides on a device (isolated_app_all.te), and the package AMS hands it
  chk "$m: an isolated process finds what it finds on a device (activity, display, package, AHL's thread priority)" "[ \$(grep -cE '^ISO try service isolated[0-9]+ (activity|display|ahl.thread_priority) found\$' $f) -ge 5 ]"
  chk "$m: ... and nothing an app alone or the system finds (audio, media, Codec2, keystore2, artd, KeyMint, ...), nor in listServices" \
    "! grep -E '^ISO try service isolated[0-9]+ ' $f | grep -vE ' (activity|display|package|ahl.thread_priority) ' | grep -qv ' none\$' && [ \$(grep -cE '^ISO try service isolated[0-9]+ [^ ]+ none\$' $f) -ge 13 ] && grep -q '^ISO try services isolated' $f && ! grep '^ISO try services isolated' $f | grep -qvE 'listed [1-9][0-9]*, system-only: none\$'"
  # property areas of isolated_app only: the others unmapped (bionic's reset after setcon) and, with Landlock, not opened; without Landlock bionic reopens an area on a read (reduced, as its files)
  if [ "$abi" = 0 ]; then chk "abi0: an isolated process reads isolated_app's property areas; its app's others open (no Landlock: reduced)" \
    "[ \$(grep -cE '^ISO try props isolated foreign [1-9][0-9]* opened [1-9][0-9]* mapped [0-9]+ sdk [0-9]+\$' $f) -ge 1 ]"
  else chk "$m: an isolated process reads isolated_app's property areas, none of its app's others (unmapped, not opened)" \
    "[ \$(grep -cE '^ISO try props isolated foreign [1-9][0-9]* opened 0 mapped 0 sdk [0-9]+\$' $f) -ge 1 ]"; fi
  iso_dumpable $m $([[ $m = open || $m = abi1 ]] && echo 1 || echo 0) e13
  [[ $m = open || $m = abi1 ]] && chk "$m: of the dumpable app's descriptors it sees the numbers, neither what they are nor a way to open one" "[ \$(grep -cE '^ISO tryz? app-(fd5|fd6|root|cwd|maps)=e13\$' $f) = 10 ]"
  [ "$abi" != 0 ] && [ "$abi" != 1 ] && chk "$m: the Landlock layer of the sandbox' view of /sys is set (the app does not list /)" "grep -q '^ISO root refused' $f"
  sed -n 's/^ISO try missing //p' $f > $O/$m-missing.txt
  n=$(missing_wrong $O/$m-missing.txt creat execve unlink rmdir mkdir rename link symlink chmod truncate utimensat)
  chk "$m: a missing path is ENOENT to an isolated process, or the call refused, also after a malloc(): $n" "[ '$n' = none ]"
  [ $m != arm64 ] && chk "$m: the library's code is the machine's ($(uname -m))" "grep -q '^ISO try arch=$(uname -m | sed s/aarch64/arm64/)' $f"
  case $m in
    arm64) chk "arm64: the library's code is arm64, its calls made through the native bridge" "grep -q '^ISO try arch=arm64' $f && ! grep -q '=e9998' $f"
      chk "arm64: Landlock in force (the app's files, its broker socket)" "grep -q 'try data-read=e13' $f && grep -q 'try app-broker=e13' $f"
      # every way's result as in the run kernel, without the lines with a number of their own; a call the translator answers ENOSYS (e38) is refused to arm64 code by other means than the filter's, and named
      if [ -s $O/kernel-iso.txt ]; then
        for r in kernel arm64; do grep -E '^ISO try [a-z0-9-]+=' $O/$r-iso.txt | grep -vE '^ISO try (uid|arch)=' | sed -E 's/^ISO try //; s/(android-dynamic_0-)[A-Za-z0-9]{4}(\.frro)/\1NAME\2/g' | sort > $O/$r-try.txt; done
        join -t= -a1 -a2 -e none -o 0,1.2,2.2 $O/kernel-try.txt $O/arm64-try.txt | awk -F= '$1 == "clone3" && $2 == "e38" && $3 == "e1" {next}   # the translator makes it a clone, whose flags the filter reads
          $2 != $3 {print $1 "=" $2 "/" $3 > (($2 != "OPEN" && $2 != "none" && $3 == "e38") ? o "/arm64-nosys.txt" : o "/arm64-differ.txt")}' o=$O
        touch $O/arm64-nosys.txt $O/arm64-differ.txt
        chk "arm64: every way gives arm64 code what it gives x86_64 code (the run kernel)$(sed 's/^/ /' $O/arm64-differ.txt | head -6 | tr -d '\n' | sed 's/^/; x86_64\/arm64:/')" \
          "[ -s $O/arm64-try.txt ] && [ ! -s $O/arm64-differ.txt ]"
        chk "arm64: clone3 with a new user namespace: refused as clone is" "grep -qx 'clone3=e1' $O/arm64-try.txt && grep -qx 'clone-user=e1' $O/arm64-try.txt"
        echo "note arm64: refused to x86_64 code by the filter, not passed on to the kernel by the translator (ENOSYS):$(sed 's/=.*//; s/^/ /' $O/arm64-nosys.txt | tr -d '\n')" >> $O/summary.txt
      fi;;
    kernel) x='full|reduced' y="grep -q 'try app-broker=e13' $f"; [ $have -ge 9 ] || x=reduced y="grep -aqE 'landlock $have \(not confined: .*unix socket paths' $O/kernel-logcat.txt"
      chk "kernel: Landlock $have in force (the app's files; its broker socket from 9 on); the report says what" "grep -q 'try data-read=e13' $f && $y && grep -aqE 'isolated uid 99[0-9]{3}: its own broker socket, ($x): seccomp, landlock $have( |\$)' $O/kernel-logcat.txt"
      chk "kernel: the self-test's report (ro.ahl.isolated_protection) is the broker's" "p=\$(sed -n 's/^ISO protection //p' $f) && [ -n \"\$p\" ] && grep -qF \"system zygote: isolated processes: \$p\" $O/kernel-broker.log";;
    abi5) chk "abi5: Landlock 5 in force for files, the report names what it lacks" "grep -q 'try data-read=e13' $f && grep -aq 'its own broker socket, reduced: seccomp, landlock 5 (not confined: abstract sockets, signals, unix socket paths, udp)' $O/abi5-logcat.txt";;
    abi1) chk "abi1: Landlock 1 in force for files, the report names what it lacks" "grep -q 'try data-read=e13' $f && grep -aq 'its own broker socket, reduced: seccomp, landlock 1 (not confined: tcp, abstract sockets, signals, unix socket paths, udp)' $O/abi1-logcat.txt";;
    abi0) chk "abi0: no Landlock: the shared storage is closed to the isolated process, to what it forks and to that one's orphan ($(grep -o 'try storage[a-z-]*=[a-zA-Z0-9]*' $f | tr '\n' ' '))" "[ \$(grep -cE 'try storage(-child|-orphan|)=e13' $f) -ge 3 ]"
      chk "abi0: no Landlock: the app starts without the layer of its sandbox' view of /sys (it lists /)" "grep -q '^ISO root listed' $f"
      chk "abi0: no Landlock: the app's files readable (reduced, as the report says)" "grep -q 'try data-read=OPEN' $f && grep -aq 'its own broker socket, reduced: seccomp, no landlock' $O/abi0-logcat.txt";;
  esac
  [ -n "$abi" ] && [ $abi -lt 9 ] && chk "$m: the app's broker socket is reached, but the broker serves no session there to an isolated process" \
    "grep -q 'try app-broker-session=OPEN' $f && grep -aqE 'rpc: pid [0-9]+ refused at the socket of uid [0-9]+: forked for uid 99[0-9]{3}' $O/$m-broker.log $O/$m-logcat.txt"
}
