#!/bin/bash
# check.sh V1 V2: (in the VM, its state clean) as a user: the packages of V1 from ~/in/out installed by the package manager alone, AHL started at a headless Weston, updated to V2 (once ended, once while
# it runs), an AppImage beside it, removed
V1=$1 V2=$2; cd ~; . in/distribution.sh; O=$HOME/log; mkdir -p $O; cd in/out
pkgs() { (cd $1; for f in *; do echo $1/$f; done); }
sizes() { ls -l $1 | awk 'NF > 8 {print "  " $5, $9}'; }
echo "$(. /etc/os-release; echo $PRETTY_NAME), kernel $(uname -r)"; sizes $1
$SU sh -c 'find / -xdev ! -path "/home/*" ! -path "/proc/*" ! -path "/sys/*" ! -path "/tmp/*" ! -path "/var/*" | sort' > $O/before
installed > $O/p0; t=$(date +%s); add_files $(pkgs $1) > $O/install 2>&1; r=$?; chk "installed in $(( $(date +%s) - t )) s" "[ $r = 0 ]"; [ $r = 0 ] || { tail -20 $O/install; exit 1; }
installed > $O/p1; echo "  $(comm -13 $O/p0 $O/p1 | wc -l) new packages, of them ours: $(comm -13 $O/p0 $O/p1 | grep '^ahl' | tr '\n' ' ')"
L=/usr/lib/ahl; v=$(ahl --version); chk "$v" '[[ $v = "ahl $V1 "* ]]'
n=$(find $L/own/bin $L/bin/bwrap $L/venus -type f -perm /1 | while read -r f; do LD_LIBRARY_PATH=$L/venus/lib ldd $f 2>&1 | grep -E 'not found|Error' | sed "s|^|${f##*/}: |"; done); chk "every library its programs link is there" '[ -z "$n" ]'; echo -n "$n"
n=; for p in bash unzip setpriv flock getent gdbus xdg-dbus-proxy find awk sha512sum fc-match; do command -v $p > /dev/null || n+=" $p"; done; chk "every program it calls is there" '[ -z "$n" ]'; echo -n "$n"
chk "root's files, no setuid, none others may write" '! find $L /usr/bin/ahl ! -user root -o -perm /6000 -o ! -type l -perm /0002 | grep -q .'
ls $L/own/bin | tr '\n' ' '; echo; ls -l /etc/apparmor.d/ahl-package /usr/lib/udev/rules.d/70-ahl.rules 2> /dev/null
ls /usr/share/vulkan/icd.d 2> /dev/null | tr '\n' ' '; echo
# beside the packages only for the test: a compositor, a session at the seat (a login at tty1), a Vulkan driver where the package only names it
case $KIND in deb) g="weston dbus-user-session fonts-dejavu-core";; rpm) g="weston dbus-daemon dejavu-sans-fonts";; pkg) g="weston ttf-dejavu vulkan-swrast";; apk) g="weston weston-backend-headless weston-shell-desktop dbus font-dejavu mesa-vulkan-swrast";; esac
add $g > $O/gear 2>&1 || { echo "FAIL the compositor"; tail -5 $O/gear; exit 1; }
if command -v systemctl > /dev/null; then
  $SU mkdir -p /etc/systemd/system/getty@tty1.service.d; printf '[Service]\nExecStart=\nExecStart=-/sbin/agetty --autologin claude --noclear tty1 linux\n' | $SU tee /etc/systemd/system/getty@tty1.service.d/a.conf > /dev/null
  $SU systemctl daemon-reload; $SU systemctl restart getty@tty1; sleep 4
fi
ls -l /dev/udmabuf; getfacl -cp /dev/udmabuf 2> /dev/null | grep user:c; [ -w /dev/udmabuf ] || { echo "NOTE /dev/udmabuf is closed to the user, opened by the test"; $SU chmod 666 /dev/udmabuf; }
T=$HOME/user; mkdir -p $T/xdg $T/home; chmod 700 $T/xdg
export O HOME=$T/home XDG_RUNTIME_DIR=$T/xdg XDG_DATA_HOME=$T/home/.local/share XDG_CONFIG_HOME=$T/home/.config XDG_CACHE_HOME=$T/home/.cache AHL_SPLASH=0 V1 V2 IN=$OLDPWD/in
unset DBUS_SESSION_BUS_ADDRESS DISPLAY
timeout 900 dbus-run-session -- bash $IN/session.sh 2> $O/session || bad=1
grep -hE '^(bwrap|error|device-world|render server|ahl:)|denied' $XDG_DATA_HOME/ahl/log/broker.log 2> /dev/null | head -6 | cut -c1-250
$SU ausearch -m avc -ts boot 2> /dev/null | grep -i ahl | head -3 | cut -c1-250; $SU dmesg 2> /dev/null | grep -i 'apparmor="DENIED"' | grep -i -E 'ahl|bwrap' | head -3 | cut -c1-250
drop ahl ahl-android > $O/remove 2>&1; r=$?; chk "removed" "[ $r = 0 ]"; [ $r = 0 ] || tail $O/remove
installed > $O/p2; echo "  left of ours: $(grep '^ahl' $O/p2 | tr '\n' ' ')"
n=$($SU find / -xdev ! -path "/home/*" ! -path "/proc/*" ! -path "/sys/*" ! -path "/tmp/*" '(' -name 'ahl*' -o -name '*ahl.rules' -o -iname '*jimbambuli*' ')' ! -path '*/dpkg/info/*' | grep -vxFf $O/before); chk "no file of it is left" '[ -z "$n" ]'; echo "$n" | head
chk "the user's data are left" '[ -d $XDG_DATA_HOME/ahl/apps ]'
mkdir -p $O/keep; cp $XDG_DATA_HOME/ahl/log/*.log* $O/keep/ 2> /dev/null
echo "check: bad=$bad"; exit $bad
