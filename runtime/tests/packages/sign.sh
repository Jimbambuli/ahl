#!/bin/bash
# sign.sh V0 V1 V2: (in the VM of the distribution a release is made on, its state clean) as who makes a release: make-ahl repositories, with a key made here, for one release after the other:
#   V0        the last one of two packages: ~/in/packages/V0, made with its own scripts (~/in/old.tar)
#   V1        the first of the parts: ~/in/packages/V1, all of them, ~/in/parts-V1.txt
#   V2        AHL's own packages alone; the other parts as they are released
#   webview   a newer WebView alone, at the release V2
# and V1 once more with a key nobody trusts; into ~/signed/{V0,V1,V2,webview,other}/{site,upload} (other: the directories)
cd ~; . in/distribution.sh; mkdir -p log signed; echo "$(. /etc/os-release; echo $PRETTY_NAME)"
unpack() { mkdir -p src/$1; tar -xf in/runtime.tar -C src/$1; echo $1 > src/$1/VERSION; }
V0=$1 V1=$2 V2=$3; mkdir -p src/$V0; tar -xf in/old.tar -C src/$V0; echo $V0 > src/$V0/VERSION; unpack $V1; unpack $V2; shift
bash src/$1/make-ahl repositories check > log/check 2>&1; p=$(sed -n 's/.*\(sudo\|doas\) [a-z]* \(install\|-S --needed\|add\) //p' log/check)
add $p > log/add 2>&1; r=$?; chk "the tools it names: $p" "[ $r = 0 ]"; [ $r = 0 ] || tail -5 log/add
# every version before the next, as each package manager has it: AHL's, those of the first Beta's kind and then by date, and those of its parts
. src/$1/packaging/build.sh
AHLS="2026.12.30-0001-dev+0a 2026.12.30-0001 2026.12.30-0002-dev+ff 2026.12.30-0002 2026.12.30-0010 2026.12.31-0001 2027.01.02-0001 2027.10.01-0001"
SYSTEMS="17.2026.12.01 17.2026.12.01.2 17.2026.12.01.10 17.2026.12.05 17.2027.01.05 17.2027.10.01 18.2027.09.05" WEBVIEWS="160.0.8195.60 160.0.8195.60.2 160.0.8195.70 160.0.8195.100 164.0.8300.5" FONTS="17.1 17.2 17.10 18.1"
rising() {   # NAME CMP FORMAT SUFFIX FIRST: CMP A B, is A older; FORMAT: deb, rpm, arch, apk (package_version); FIRST: how it wrote 1.0.0-beta.1
  local name=$1 cmp=$2 format=$3 end=$4 first=$5 a b bad= n=0 list
  for list in "$AHLS" "$SYSTEMS" "$WEBVIEWS" "$FONTS"; do
    a=; [ "$list" != "$AHLS" ] || a=$first$end
    for b in $list; do b=$(package_version $format $b)$end; [ -z "$a" ] || { $cmp $a $b && ! $cmp $b $a; } || bad+=" $a,$b"; a=$b n=$((n + 1)); done
  done
  chk "$name: each of $n versions is older than the next one$bad" '[ -z "$bad" ]'
}
older_deb() { dpkg --compare-versions $1 lt $2; }; older_rpm() { [ "$(rpm --eval "%{lua: print(rpm.vercmp('$1', '$2'))}")" = -1 ]; }; older_arch() { [ "$(vercmp $1 $2)" = -1 ]; }; older_apk() { [ "$(apk version -t $1 $2)" = "<" ]; }
rising apt older_deb deb -1 1.0.0~beta.1; rising "dnf, zypper" older_rpm rpm -1 1.0.0~beta.1; rising pacman older_arch arch -1 1.0.0beta.1; rising apk older_apk apk -r0 1.0.0_beta1
chk "the packages for one release of Debian or Fedora, as they were, are older than the next version's" 'older_deb 2026.12.31.0003-1.ubuntu26.04 2027.01.02.0001-1 && older_rpm 2026.12.31.0003-1.fc45 2027.01.02.0001-1'
bash src/$1/make-ahl keys ~/keys > log/keys 2>&1   # (its key of the updates is changed below, the others are not asked for)
key() { GNUPGHOME=$(mktemp -d); export GNUPGHOME; gpg --batch -q --passphrase '' --quick-generate-key "$1" rsa4096 sign never 2> /dev/null; gpg --armor --export-secret-keys > $1.asc; gpg --with-colons --list-keys | awk -F: '$1 == "fpr" {print tolower($10); exit}'; }
key ahl-test > log/fpr; key other > log/other; unset GNUPGHOME
known() { sed -i '/ updates$/d' src/$1/data/release-keys.txt; echo "$2 updates" >> src/$1/data/release-keys.txt; }   # VERSION FINGERPRINT
# (of no network: the last release's lists and files are named, or lie where make-ahl keeps them)
repositories() {   # VERSION KEY TO [FROM]
  mkdir -p released; cp $2.asc keys/flatpak-repo/ahl-repo-private.asc; [ -z "${4:-}" ] || cp signed/$4/site/packages.sha256 log/released-$3
  AHL_RELEASED_PACKAGES=${4:+$HOME/log/released-$3} AHL_RELEASE=1 AHL_BASE=~/base/$3 AHL_KEYS=~/keys AHL_UPDATE_URL=https://jimbambuli.github.io/ahl bash src/$1/make-ahl repositories > log/repositories-$3 2>&1
}
into() { mkdir -p base/$2/out released; ln -sfn ~/in/packages/$1 base/$2/out/packages; ln -sfn ~/released base/$2/out/released; [ ! -f in/parts-$1.txt ] || cp in/parts-$1.txt base/$2/out/parts-x86_64.txt; }   # PACKAGES TO
make() {   # VERSION KEY TO PACKAGES [FROM]
  local t=$(date +%s) r; into $4 $3
  known $1 $(cat log/$([ $2 = other ] && echo other || echo fpr)); repositories $1 $2 $3 ${5:-}; r=$?
  chk "make-ahl repositories $1, key $2, packages $4: $(( $(date +%s) - t )) s" "[ $r = 0 ]"; [ $r = 0 ] || { tail -20 log/repositories-$3; exit 1; }
  mv base/$3/out/repositories signed/$3; rm -rf signed/$3/pool; cp log/fpr signed/$3/
}
new() { (cd signed/$1/upload/*; ls | grep -vE '\.(sig|db)$' | sed 's/[-_][0-9].*//' | sort | uniq -c | awk '{print $2 "*" $1}' | tr '\n' ' '); }
rpmsign --delsign in/packages/{$V0,$V1}/*.rpm > log/delsign 2>&1   # (released files are signed with the real key)
make $V0 ahl-test $V0 $V0; mkdir -p released; cp -r signed/$V0/upload/* released/
make $V1 other other $V1 $V0; find signed/other/upload -type f ! -name '*.db*' -delete; rm -rf released/v$V1   # (its directories are enough, pacman's lies there)
make $V1 ahl-test $V1 $V1 $V0; echo "  new at v$V1: $(new $V1)"
make $V2 ahl-test $V2 $V2 $V1; echo "  new at v$V2: $(new $V2)"
make $V2 ahl-test webview webview $V2; echo "  new with the WebView alone: $(new webview)"
# the files of the parts that have not changed: one content each, whatever release names them
n=$(cat signed/{$V1,$V2,webview}/site/packages.sha256 | grep -vE '\.db(\.sig)?$' | sed 's|  .*/|  |' | sort -u | awk '{print $2}' | sort | uniq -d); chk "no released file is ever another one$n" '[ -z "$n" ]'
chk "the directories of $V2 name every file, the parts of deb and rpm still at v$V1" "grep -q '/v$V1/ahl-webview.*deb' signed/$V2/site/packages.sha256 && grep -q '/v$V1/ahl-webview.*rpm' signed/$V2/site/packages.sha256 && ! grep -E '\.(deb|rpm)$' signed/$V2/site/packages.sha256 | grep -q '/v$V2/ahl-\(webview\|fonts\|system\)'"
if ls in/packages/$V1/*.{apk,zst} > /dev/null 2>&1; then chk "... of apk and pacman at v$V2 too" "grep -q '/v$V2/ahl-webview.*apk' signed/$V2/site/packages.sha256 && grep -q '/v$V2/ahl-webview.*zst' signed/$V2/site/packages.sha256"; fi
chk "with the WebView alone nothing else is new" '! new webview | grep -qE "ahl(-linux|-core|-system|-fonts)?\*"'
mkdir -p base/none/out; into $V2 none; rm base/none/out/released; repositories $V2 ahl-test none; r=$?; chk "without the released parts it ends: $(grep -m1 'repositories: no ' log/repositories-none)" "[ $r != 0 ] && grep -q 'repositories: no .*ahl-.* for ' log/repositories-none"
(cd signed; find . -type f -size -2000k | sort | sed 's/^/  /'; cat $2/site/packages.sha256)
if ! ls in/packages/$V1/*.apk > /dev/null 2>&1; then echo "  (no packages of Alpine: nothing of its key to look at)"; exit $bad; fi
# apk's key is the same one; it stays nowhere, and one that apk cannot have is refused
n=$(gpg --list-packets --verbose ahl-test.asc 2> /dev/null | sed -n 's/^[[:space:]]*pkey\[0\]: //p' | head -1); m=$(openssl rsa -pubin -in signed/$2/site/apk/ahl.rsa.pub -noout -modulus | sed 's/.*=//')
chk "apk's key has the numbers of the OpenPGP key: ${n:0:16}..., $(( ${#n} * 4 )) bits" '[ ${#n} = 1024 ] && [ "$n" = "$m" ]'
chk "no private key in what is made, the log or left behind" '! grep -rqlE "BEGIN [A-Z ]*PRIVATE KEY|\(private-key \(" base signed log && [ -z "$(find /tmp -name apk.pem 2> /dev/null)" ]'
refused() {   # NAME WORDS ALGORITHM PASSWORD
  local GNUPGHOME=$(mktemp -d); export GNUPGHOME; into $V1 $1
  gpg --batch -q --pinentry-mode loopback --passphrase "$4" --quick-generate-key $1 $3 sign never 2> /dev/null; gpg --batch --pinentry-mode loopback --passphrase "$4" --armor --export-secret-keys > $1.asc
  known $V1 $(gpg --with-colons --list-keys | awk -F: '$1 == "fpr" {print tolower($10); exit}'); unset GNUPGHOME
  repositories $V1 $1 $1; r=$?; chk "a key with $1 is refused: $(grep -m1 "$2" log/repositories-$1)" "[ $r != 0 ] && grep -q '$2' log/repositories-$1 && [ ! -e base/$1/out/repositories/site/apk ]"
}
refused password "has a password" rsa4096 secret; refused ed25519 "not RSA" ed25519 ""
exit $bad
