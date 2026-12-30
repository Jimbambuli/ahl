#!/bin/bash
# source.sh V1 V2: (in the VM, its state clean) as a user: the package source of V1 set up with the commands of docs/packaging.md, AHL installed from it by the package manager alone, what is forged
# refused, updated to V2 with the system, removed. GitHub is github.py here, with what sign.sh made (~/in/signed). With the real packages AHL is started, stand-ins only say their version
V1=$1 V2=$2; cd ~; . in/distribution.sh; O=$HOME/log S=$HOME/in/signed W=$HOME/www; mkdir -p $O $W/{pages,releases}; FPR=$(cat $S/$V1/fpr)
echo "$(. /etc/os-release; echo $PRETTY_NAME), kernel $(uname -r)"
case $KIND in
  deb) DOC="Debian 13, Ubuntu"; LAST="apt install"; ca=/usr/local/share/ca-certificates/github.crt trust=update-ca-certificates EXT=deb
    look() { $SU apt-get update; }; get() { $SU env DEBIAN_FRONTEND=noninteractive apt-get install -y ahl; }; upgrade() { look && $SU env DEBIAN_FRONTEND=noninteractive apt-get upgrade -y; }; forget() { $SU sh -c 'rm -rf /var/lib/apt/lists/*jimbambuli* /var/cache/apt/archives/ahl*'; };;
  rpm) DOC="Fedora 45"; LAST="dnf install"; ca=/etc/pki/ca-trust/source/anchors/github.crt trust=update-ca-trust EXT=rpm
    look() { $SU dnf -y makecache --refresh --repo=ahl; }; get() { $SU dnf install -y ahl; }; upgrade() { $SU dnf upgrade -y --refresh; }; forget() { $SU sh -c 'rm -rf /var/cache/libdnf5/ahl-*'; };;
  zyp) DOC="openSUSE Tumbleweed"; LAST="zypper install"; ca=/etc/pki/trust/anchors/github.crt trust=update-ca-certificates EXT=rpm
    look() { $SU zypper -n refresh -f ahl; }; get() { $SU zypper -n install ahl; }; upgrade() { $SU zypper -n refresh -f ahl; $SU zypper -n dup; }; forget() { $SU sh -c 'rm -rf /var/cache/zypp/*/ahl'; };;
  apk) DOC="Alpine"; LAST="apk add"; ca=/usr/local/share/ca-certificates/github.crt trust=update-ca-certificates EXT=apk
    look() { $SU apk update; }; get() { $SU apk add ahl; }; upgrade() { $SU apk upgrade -U; }; forget() { $SU sh -c 'rm -rf /var/cache/apk/*'; };;
  pkg) DOC="Arch"; LAST="pacman -Syu"; ca=/etc/ca-certificates/trust-source/anchors/github.crt trust=update-ca-trust EXT=zst
    look() { $SU pacman -Syy; }; get() { $SU pacman -S --noconfirm ahl; }; upgrade() { $SU pacman -Syyu --noconfirm; }; forget() { $SU sh -c 'rm -f /var/lib/pacman/sync/ahl.* /var/cache/pacman/pkg/ahl*'; };;
esac
[ $KIND != deb ] || echo 'DPkg::Lock::Timeout "300";' | $SU tee /etc/apt/apt.conf.d/99wait > /dev/null   # (as apt at a terminal: the system's own updates may be at work)
add openssl $([ $KIND = pkg ] && echo python || echo python3) $([ $KIND != apk ] || echo ca-certificates) > $O/tools 2>&1

# GitHub: its hosts are this machine, with a certificate this machine trusts; what is uploaded gets the name GitHub gives it
hosts=(github.com release-assets.githubusercontent.com jimbambuli.github.io)
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=test -addext "subjectAltName=$(printf 'DNS:%s,' ${hosts[@]} | sed 's/,$//')" -keyout $O/key -out $O/crt 2> /dev/null; cat $O/key $O/crt > $O/pem
$SU mkdir -p ${ca%/*}; $SU cp $O/crt $ca; $SU $trust > /dev/null 2>&1; echo "127.0.0.1 ${hosts[*]}" | $SU tee -a /etc/hosts > /dev/null
$SU setsid python3 -I in/github.py $W $O/pem > $O/github 2>&1 < /dev/null &
for i in $(seq 30); do sleep 1; [ "$(for h in ${hosts[@]}; do getent ahosts $h; done | grep -vcE '^(127.0.0.1|::1) ')" != 0 ] || break; done   # (systemd-resolved reads /etc/hosts anew only now and then)
[ $i != 30 ] || { echo "FAIL the hosts of GitHub are not this machine"; exit 1; }
upload() { local f to; for f in $S/$1/upload/*/*.$EXT*; do to=$W/releases/$(basename $(dirname $f)); mkdir -p $to; to+=/$(basename $f | sed 's/[^A-Za-z0-9._+-]/./g'); [ -e $to ] || cp --reflink=auto $f $to; done; }
# publish V|other: its site, and as the latest release that of V with its pacman's directory; a release beside it of other files comes after it, as GitHub's pre-release
publish() {
  local v=$1 f; [ $v != other ] || v=$V2; rm -rf $W/pages; cp -r $S/$1/site $W/pages
  for f in $S/$1/upload/*/*.db*; do [ ! -e $f ] || cp $f $W/releases/v$v/; done; printf '%s\n' v$v "other-files pre-release" >> $W/published
}
have() { ahl --version 2> /dev/null | cut -d' ' -f2; }
is() { chk "$1: AHL $2" "[ '$(have)' = '$2' ]"; }

# set up as documented, only the last line (the installation) apart
upload $V1; publish $V1
awk -v h="^$DOC" '$0 ~ h {on = 1} on && /^```/ {n++; next} n == 1 {print} n == 2 {exit}' in/packaging.md | sed "s/e3c9f85d790483b65e6a921f13d2ca038cf2670c/$FPR/" > $O/commands
sed 's/^/  $ /' $O/commands; chk "the commands of the documentation end with the installation" "tail -1 $O/commands | grep -q '$LAST.* ahl$'"
bash -e <(sed '$d; s/^sudo apt update/sudo apt-get update/' $O/commands) > $O/setup 2>&1; r=$?; chk "set up" "[ $r = 0 ]"; [ $r = 0 ] || { tail -20 $O/setup; exit 1; }
look > $O/look 2>&1; r=$?; chk "the directory is read" "[ $r = 0 ]"; [ $r = 0 ] || tail $O/look

# what was read before a release still leads to its files after it
upload $V2; publish $V2
how="from the directory read before the next release"; if [ $KIND = rpm ] || [ $KIND = pkg ]; then publish $V1; how="from the source"; fi   # (dnf asks for a newer directory whenever it likes; pacman's packages are those of the latest release)
t=$(date +%s); get > $O/install 2>&1; r=$?; chk "installed $how: $(( $(date +%s) - t )) s" "[ $r = 0 ]"; [ $r = 0 ] || { tail -20 $O/install; exit 1; }
is installed $V1; publish $V2
if [ -x /usr/lib/ahl/own/bin/ahl ]; then REAL=1; gear || exit 1; fi
start() {
  [ -n "$REAL" ] || { echo "  (a stand-in: not started)"; return; }
  local T=$HOME/user; mkdir -p $T/xdg $T/home; chmod 700 $T/xdg
  env -u DBUS_SESSION_BUS_ADDRESS -u DISPLAY O=$O IN=$HOME/in HOME=$T/home XDG_RUNTIME_DIR=$T/xdg XDG_DATA_HOME=$T/home/.local/share XDG_CONFIG_HOME=$T/home/.config XDG_CACHE_HOME=$T/home/.cache AHL_SPLASH=0 \
    timeout 600 dbus-run-session -- bash in/start.sh 2>> $O/session || bad=1
}
start

# refused NAME WORDS: an update from what is published now; WORDS: what the package manager has to say about it
refused() {
  forget; upgrade > $O/refused 2>&1; local r=$?; cat $O/refused >> $O/refused.all
  chk "refused, $1: rc $r, $(grep -m1 -iE -- "$2" $O/refused | tr -s ' ' | cut -c1-150)" "[ '$(have)' = $V1 ] && grep -qiE -- '$2' $O/refused"; [ "$(have)" = $V1 ] && grep -qiE -- "$2" $O/refused || tail -12 $O/refused | cut -c1-250
}
byte() { local n=$(( $(stat -c %s $1) / 2 )) c; c=$(od -An -tu1 -j$n -N1 $1); printf "\\x$(printf %x $(( (c + 1) % 256 )))" | dd of=$1 bs=1 seek=$n conv=notrunc 2> /dev/null; }   # FILE: one of it changed
case $KIND in
  deb) index=$(cd $W/pages; echo apt/$(. /etc/os-release; echo $ID$VERSION_ID)/Packages) signed=${index%Packages}InRelease;;
  rpm|zyp) D=$([ $KIND = zyp ] && echo tumbleweed || echo 'fc*'); index=$(cd $W/pages; ls rpm/$D/x86_64/repodata/*primary*) signed=$(cd $W/pages; ls rpm/$D/x86_64/repodata/repomd.xml);;
  pkg) index=../releases/v$V2/ahl.db signed=$index;;
  apk) index=$(cd $W/pages; ls apk/alpine*/x86_64/Packages.adb) signed=$index;;
esac
publish other; refused "a directory signed with another key" "NO_PUBKEY|not signed|missing key|signature|unknown trust|key .* could not"
publish $V2; byte $W/pages/$index; refused "a changed directory" "hash|checksum|signature|unexpected size|invalid|block error"
if [ $signed != $index ]; then publish $V2; byte $W/pages/$signed; refused "a changed signed file" "signature|invalid|isn.t valid|checksum"; fi
publish $V2; forged=$(cd $S/$V2/upload; ls */*.$EXT); for f in $forged; do cp $W/releases/$f $W/releases/$f.good; byte $W/releases/$f; done; refused "changed packages" "hash|checksum|corrupt|signature|digest|mismatch|can.t provide|format is invalid|integrity error"
for f in $forged; do mv $W/releases/$f.good $W/releases/$f; done

publish $V2; forget; t=$(date +%s); upgrade > $O/upgrade 2>&1; r=$?; chk "the system's update: $(( $(date +%s) - t )) s" "[ $r = 0 ]"; [ $r = 0 ] || tail -20 $O/upgrade
is updated $V2; start
drop ahl ahl-android > $O/remove 2>&1; r=$?; chk "removed" "[ $r = 0 ] && ! command -v ahl > /dev/null && [ ! -e /usr/lib/ahl ]"; [ $r = 0 ] || tail $O/remove
echo "  what was asked for:"; awk '{print $1, $2, $3}' $W/log | sed "s|repodata/[0-9a-f]*-|repodata/*-|; s|asset/1/.*|asset/1/*|" | sort | uniq -c | sort -k3 | sed 's/^/  /' | head -40
echo "source: bad=$bad"; exit $bad
