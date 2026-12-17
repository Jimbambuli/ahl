# isocheck.sh (sourced by tests/smoke/iso.sh and flatpak/devcase.sh, case iso): the checks of a run of isotest's isolated
# processes on the files of that run in O: MODE-iso.txt (the app's "ISO" lines), MODE-broker.log, MODE-logcat.txt; chk of the caller.
# usage: iso_check MODE ABI    ABI: empty for the kernel's Landlock, 5 or 0 for the test builds (natively only)
# open in every run: metadata of a file whose path is known, changes announced for it, name and arguments and scheduling
# class of the sandbox's processes, a socket pair (no new path), the zygote's socket (it refuses a peer inside its
# sandbox: ZygoteConnection, libahl_d_appzygote getsockopt), and what an isolated process needs (need-*)
# the numbers of the descriptors of the sandbox's dumpable processes (its zygote, bwrap: /proc/PID/fd listed, not opened;
# the app's processes are not dumpable), a pidfd and the limits of the app's processes: not in seccomp's list of a renderer
MAY="data-stat data-inotify (app|zygote|sibling|init)-cmdline (app|zygote|sibling|init)-sched (zygote|init)-fds connect-pair"
# without Landlock's confinement of Unix socket paths (ABI < 9): the sandbox's sockets (the broker refuses the app's socket
# to an isolated process: checked below), of its files (ABI 0) the app's: its data and its directories of the shared storage,
# read only (seccomp; reduced protection, the self-test says so)
MAY9="app-broker app-broker-session zygote-socket dnsproxyd venus"
# (and the sandbox's bwrap, a program of the host, not the app's: its memory and environment, which hold no data of the app)
# (and the directory of the app's child zygotes' sockets, one of which it connects to: the child zygote refuses a peer inside
# its sandbox, as the app's zygote does)
MAY0="init-mem-read init-environ data-read data-list storage (app|zygote|sibling|init)-(maps|fds|root|cwd) (app|zygote|sibling|init)-fd[56] other-apk rescache-create child-zygote-dir child-zygote-socket"
iso_check() {   # MODE ABI
  local m=$1 abi=$2 l n bad= may=$MAY
  [ -n "$abi" ] && [ $abi -lt 9 ] && may="$may $MAY9"; [ "$abi" = 0 ] && may="$may $MAY0"
  local f=$O/$m-iso.txt
  for l in $(sed -n 's/^ISO try \(.*\)=OPEN$/\1/p' $f); do n=; for e in $may; do [[ $l =~ ^$e$ ]] && n=1; done; [ -n "$n" ] || bad="$bad $l"; done
  chk "$m: isolated processes start, each with its own isolated uid (three: two instances, one of the app zygote)" "grep -q '^ISO done' $f && [ \$(grep -oE 'answered from uid 9[0-9]{4}' $f | sort -u | wc -l) = 3 ] && grep -q 'instances two processes' $f && grep -qE 'ISO .IsoZ answered from uid 9[0-9]{4} ' $f"
  chk "$m: no way out but the known ones${bad:+, open:$bad}" "[ -z '$bad' ] && ! grep -q FAILED $f"
  # the app zygote (android:useAppZygote, AHL 8.3 §6.3; ahl.SystemZygote, libahl_d_appzygote): AOSP's child zygote in the app's
  # sandbox runs the app's ZygotePreload under the app's uid and forks IsoZ's isolated process, which has the preload's state
  chk "$m: the app zygote's preload ran (ZygotePreload.doPreload, the app's uid) and its isolated process has it" \
    "grep -qE '^ISO .IsoZ answered from uid 9[0-9]{4} pid [0-9]+ preload io.github.jimbambuli.ahl.isotest uid 1[0-9]{4} apk=OPEN ' $f"
  # the preload, where a device gives the domain app_zygote (no app data, no network, nothing written): confined as an
  # isolated process (seccomp always, Landlock where the ABI has it)
  local pz=$(sed -n 's/^ISO .IsoZ answered .* preload [^ ]* uid [0-9]* //p' $f | head -1) pw="data=e13 datadir=e13 write=e13 tcp=e13 broker=e13 bind-data=e13"
  [ "$abi" = 5 ] && pw="data=e13 datadir=e13 write=e13 tcp=e13 bind-data=e13"; [ "$abi" = 0 ] && pw="write=e13 tcp=e13"
  local w miss=; for w in $pw; do [[ " $pz " = *" $w "* ]] || miss="$miss $w"; done
  chk "$m: the preload reaches no data of the app, no network, writes nothing (${pw// /, })${miss:+; not so:$miss}" "[ -n '$pz' ] && [ -z '$miss' ]"
  # its isolated process reaches what the app's other isolated process reaches (the same ways, Try.all), nothing more, and
  # holds no descriptor of the app's data from the preload (none opened)
  grep -E '^ISO try [a-z0-9-]+=' $f | grep -vE '^ISO try uid=' | sed 's/^ISO try //' | sort > $O/$m-try-b.txt
  grep -E '^ISO tryz [a-z0-9-]+=' $f | grep -vE '^ISO tryz uid=' | sed 's/^ISO tryz //' | sort > $O/$m-try-z.txt
  join -t= -a1 -a2 -e none -o 0,1.2,2.2 $O/$m-try-b.txt $O/$m-try-z.txt | awk -F= '$2 != $3 {print $1 "=" $2 "/" $3}' > $O/$m-try-differ.txt
  chk "$m: the app zygote's isolated process reaches what the app's other isolated process reaches, no more$(sed 's/^/ /' $O/$m-try-differ.txt | head -6 | tr -d '\n' | sed 's/^/; other\/app zygote:/')" \
    "[ \$(wc -l < $O/$m-try-z.txt) -ge 100 ] && [ ! -s $O/$m-try-differ.txt ]"
  [ "$abi" != 0 ] && chk "$m: ... and holds no descriptor of the app's data" "grep -q '^ISO tryz fds ' $f && ! grep '^ISO tryz fds ' $f | grep -q 'secret\|/data/data/\|/data/user/'"
  # a peer the zygotes refuse (an isolated process at their sockets where Landlock does not confine socket paths) is dropped,
  # neither the app's zygote nor its child zygote ends (aosp/patches frameworks-base-0032)
  chk "$m: no zygote of the app ended by a peer it refused" "! grep -aq 'zygote died with fatal exception' $O/$m-logcat.txt"
  chk "$m: what it needs works" "grep -q 'need-apk-read=true' $f && grep -q 'need-memfd=true need-pair=true need-kill-own=true' $f"
  chk "$m: seccomp: no network, nothing written or changed, no program, no namespace" "grep -qE 'try tcp=e13' $f && grep -q 'try udp=e13' $f && grep -q 'try data-write=e13' $f && grep -q 'try data-unlinkat=e13' $f && grep -q 'try data-fchmodat=e1' $f && grep -q 'try execve=e1' $f && grep -q 'try unshare-user=e1' $f"
  # the other way (AHL 8.3 §6.3): the app and its isolated processes have one kernel uid in one sandbox, the isolated process is
  # not dumpable (libahl_d_appzygote): procfs and the calls that need ptrace's access are refused; kill(PID, 0) recorded (a
  # signal between them is a NAMED DEVIATION: on a device the isolated uid differs from the app's)
  chk "$m: the app reaches nothing of its isolated process: memory, environment, maps, root, cwd, descriptors, process_vm_readv of a byte, pidfd_getfd refused" \
    "grep -qE '^ISO toward mem=e(1|13) environ=e(1|13) maps=e(1|13) root=e(1|13) cwd=e(1|13) fd=e(1|13) vmread=e1 pidfd_getfd=e(1|13) kill0=' $f"
  echo "note $m: the app's signal to its isolated process (kill 0): $(sed -n 's/^ISO toward .*kill0=//p' $f | head -1)" >> $O/summary.txt
  chk "$m: the app's file is as it was" "grep -q 'ISO secret 6 dir .secret.' $f"
  # AHL draft 8.3 §6.2: what an isolated process finds, as servicemanager decides on a device (isolated_app_all.te), and
  # package, which ActivityManagerService hands an isolated process at its start (getCommonServicesLocked)
  chk "$m: an isolated process finds what it finds on a device (activity, display, package, AHL's thread priority)" "[ \$(grep -cE '^ISO try service isolated[0-9]+ (activity|display|ahl.thread_priority) found\$' $f) -ge 5 ]"
  chk "$m: ... and nothing an app alone or the system finds (audio, media, Codec2, keystore2, artd, KeyMint, ...), nor in listServices" \
    "! grep -E '^ISO try service isolated[0-9]+ ' $f | grep -vE ' (activity|display|package|ahl.thread_priority) ' | grep -qv ' none\$' && [ \$(grep -cE '^ISO try service isolated[0-9]+ [^ ]+ none\$' $f) -ge 13 ] && grep -q '^ISO try services isolated' $f && ! grep '^ISO try services isolated' $f | grep -qvE 'listed [1-9][0-9]*, system-only: none\$'"
  # the property areas of isolated_app (AHL 8.3 §6.2), not those of its app: the others of the app's view unmapped (bionic's reset
  # after setcon on a device; libahl_d_appzygote isolate()) and with Landlock not opened; a property every domain reads. Without
  # Landlock bionic opens an area again where a property of it is read (GetPropAreaForName leaves the denial to the kernel): the
  # app's areas readable (reduced, as its files)
  if [ "$abi" = 0 ]; then chk "abi0: an isolated process reads isolated_app's property areas; its app's others open (no Landlock: reduced)" \
    "[ \$(grep -cE '^ISO try props isolated foreign [1-9][0-9]* opened [1-9][0-9]* mapped [0-9]+ sdk [0-9]+\$' $f) -ge 1 ]"
  else chk "$m: an isolated process reads isolated_app's property areas, none of its app's others (unmapped, not opened)" \
    "[ \$(grep -cE '^ISO try props isolated foreign [1-9][0-9]* opened 0 mapped 0 sdk [0-9]+\$' $f) -ge 1 ]"; fi
  [ "$abi" != 0 ] && chk "$m: the Landlock layer of the sandbox' view of /sys is set (the app does not list /)" "grep -q '^ISO root refused' $f"
  [ $m != arm64 ] && chk "$m: the library's code is x86_64" "grep -q '^ISO try arch=x86_64' $f"
  case $m in
    arm64) chk "arm64: the library's code is arm64, its calls made through the native bridge" "grep -q '^ISO try arch=arm64' $f && ! grep -q '=e9998' $f"
      chk "arm64: Landlock in force (the app's files, its broker socket)" "grep -q 'try data-read=e13' $f && grep -q 'try app-broker=e13' $f"
      # every way's result as in the run kernel (same world, same kernel), without the lines with a number of their own.
      # A call the translator does not pass on to the kernel at all (it answers ENOSYS, e38) is refused to arm64 code too,
      # by other means than the filter's: allowed where x86_64 code is refused, and named
      if [ -s $O/kernel-iso.txt ]; then
        for r in kernel arm64; do grep -E '^ISO try [a-z0-9-]+=' $O/$r-iso.txt | grep -vE '^ISO try (uid|arch)=' | sed 's/^ISO try //' | sort > $O/$r-try.txt; done
        join -t= -a1 -a2 -e none -o 0,1.2,2.2 $O/kernel-try.txt $O/arm64-try.txt | awk -F= '$2 != $3 {print $1 "=" $2 "/" $3 > (($2 != "OPEN" && $2 != "none" && $3 == "e38") ? o "/arm64-nosys.txt" : o "/arm64-differ.txt")}' o=$O
        touch $O/arm64-nosys.txt $O/arm64-differ.txt
        chk "arm64: every way gives arm64 code what it gives x86_64 code (the run kernel)$(sed 's/^/ /' $O/arm64-differ.txt | head -6 | tr -d '\n' | sed 's/^/; x86_64\/arm64:/')" \
          "[ -s $O/arm64-try.txt ] && [ ! -s $O/arm64-differ.txt ]"
        echo "note arm64: refused to x86_64 code by the filter, not passed on to the kernel by the translator (ENOSYS):$(sed 's/=.*//; s/^/ /' $O/arm64-nosys.txt | tr -d '\n')" >> $O/summary.txt
      fi;;
    kernel) chk "kernel: Landlock in force (the app's files, its broker socket); the report says what" "grep -q 'try data-read=e13' $f && grep -q 'try app-broker=e13' $f && grep -aqE 'isolated uid 99[0-9]{3}: its own broker socket, (full|reduced): seccomp, landlock [0-9]+' $O/kernel-logcat.txt"
      chk "kernel: the self-test's report (ro.ahl.isolated_protection) is the broker's" "p=\$(sed -n 's/^ISO protection //p' $f) && [ -n \"\$p\" ] && grep -qF \"system zygote: isolated processes: \$p\" $O/kernel-broker.log";;
    abi5) chk "abi5: Landlock 5 in force for files, the report names what it lacks" "grep -q 'try data-read=e13' $f && grep -aq 'its own broker socket, reduced: seccomp, landlock 5 (not confined: abstract sockets, signals, unix socket paths, udp)' $O/abi5-logcat.txt";;
    abi0) chk "abi0: no Landlock: the app starts without the layer of its sandbox' view of /sys (it lists /)" "grep -q '^ISO root listed' $f"
      chk "abi0: no Landlock: the app's files readable (reduced, as the report says)" "grep -q 'try data-read=OPEN' $f && grep -aq 'its own broker socket, reduced: seccomp, no landlock' $O/abi0-logcat.txt";;
  esac
  [ -n "$abi" ] && [ $abi -lt 9 ] && chk "$m: the app's broker socket is reached, but the broker serves no session there to an isolated process" \
    "grep -q 'try app-broker-session=OPEN' $f && grep -aqE 'rpc: pid [0-9]+ refused at the socket of uid [0-9]+: forked for uid 99[0-9]{3}' $O/$m-broker.log $O/$m-logcat.txt"
}
