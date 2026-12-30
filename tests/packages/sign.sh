#!/bin/bash
# sign.sh V1 V2: (in the VM of the distribution a release is made on, its state clean) as who makes a release: make-ahl repositories for the packages in ~/in/packages/{V1,V2}, with a key made
# here, and V2 once more with a key nobody trusts; into ~/signed/{V1,V2,other}/{site,upload} (other: the directories)
cd ~; . in/distribution.sh; mkdir -p log signed; echo "$(. /etc/os-release; echo $PRETTY_NAME)"
unpack() { mkdir -p src/$1; tar -xf in/runtime.tar -C src/$1; echo $1 > src/$1/VERSION; }
for V; do unpack $V; done
bash src/$1/make-ahl repositories check > log/check 2>&1; p=$(sed -n 's/.*\(sudo\|doas\) [a-z]* \(install\|-S --needed\|add\) //p' log/check)
add $p > log/add 2>&1; r=$?; chk "the tools it names: $p" "[ $r = 0 ]"; [ $r = 0 ] || tail -5 log/add
# every version before the next, as each package manager has it: those of the first Beta's kind, then by date
. src/$1/packaging/build.sh
rising() {   # NAME CMP OLD DEV SUFFIX: CMP A B, is A older; OLD: how it wrote 1.0.0-beta.1
  local name=$1 cmp=$2 a=$3$5 b bad=; for b in 2026.12.30-0001-dev+0a 2026.12.30-0001 2026.12.30-0002-dev+ff 2026.12.30-0002 2026.12.30-0010 2026.12.31-0001 2027.01.02-0001 2027.10.01-0001; do
    b=$(package_version $b $4)$5; { $cmp $a $b && ! $cmp $b $a; } || bad+=" $a,$b"; a=$b; done
  chk "$name: every version is older than the next one, up to $b$bad" '[ -z "$bad" ]'
}
older_deb() { dpkg --compare-versions $1 lt $2; }; older_rpm() { [ "$(rpm --eval "%{lua: print(rpm.vercmp('$1', '$2'))}")" = -1 ]; }; older_arch() { [ "$(vercmp $1 $2)" = -1 ]; }; older_apk() { [ "$(apk version -t $1 $2)" = "<" ]; }
rising apt older_deb 1.0.0~beta.1 '~dev+' -1.debian13; rising "dnf, zypper" older_rpm 1.0.0~beta.1 '~dev+' -1; rising pacman older_arch 1.0.0beta.1 dev+ -1; rising apk older_apk 1.0.0_beta1 _pre~ -r0
key() { GNUPGHOME=$(mktemp -d); export GNUPGHOME; gpg --batch -q --passphrase '' --quick-generate-key "$1" rsa4096 sign never 2> /dev/null; gpg --armor --export-secret-keys > $1.asc; gpg --with-colons --list-keys | awk -F: '$1 == "fpr" {print tolower($10); exit}'; }
key ahl-test > log/fpr; key other > log/other; unset GNUPGHOME
known() { sed -i '/ updates$/d' src/$1/data/release-keys.txt; echo "$2 updates" >> src/$1/data/release-keys.txt; }   # VERSION FINGERPRINT
repositories() { AHL_RELEASE=1 AHL_BASE=~/base/$3 AHL_UPDATE_KEY=~/$2.asc AHL_UPDATE_URL=https://jimbambuli.github.io/ahl bash src/$1/make-ahl repositories > log/repositories-$3 2>&1; }   # VERSION KEY TO
make() {   # VERSION KEY TO
  local t=$(date +%s) r; mkdir -p base/$3/out; ln -sfn ~/in/packages/$1 base/$3/out/packages
  known $1 $(cat log/$([ $2 = other ] && echo other || echo fpr)); repositories $1 $2 $3; r=$?
  chk "make-ahl repositories $1, key $2: $(( $(date +%s) - t )) s" "[ $r = 0 ]"; [ $r = 0 ] || { tail -20 log/repositories-$3; exit 1; }
  mv base/$3/out/repositories signed/$3; cp log/fpr signed/$3/
}
for V; do make $V ahl-test $V; done; make $2 other other; find signed/other/upload -type f ! -name '*.db*' -delete   # (its directories are enough, pacman's lies there)
(cd signed; find . -type f -size -2000k | sort | sed 's/^/  /'; cat $2/site/packages.sha256)
if ! ls in/packages/$2/*.apk > /dev/null 2>&1; then echo "  (no packages of Alpine: nothing of its key to look at)"; exit $bad; fi
# apk's key is the same one; it stays nowhere, and one that apk cannot have is refused
n=$(gpg --list-packets --verbose ahl-test.asc 2> /dev/null | sed -n 's/^[[:space:]]*pkey\[0\]: //p' | head -1); m=$(openssl rsa -pubin -in signed/$2/site/apk/ahl.rsa.pub -noout -modulus | sed 's/.*=//')
chk "apk's key has the numbers of the OpenPGP key: ${n:0:16}..., $(( ${#n} * 4 )) bits" '[ ${#n} = 1024 ] && [ "$n" = "$m" ]'
chk "no private key in what is made, the log or left behind" '! grep -rqlE "BEGIN [A-Z ]*PRIVATE KEY|\(private-key \(" base signed log && [ -z "$(find /tmp -name apk.pem 2> /dev/null)" ]'
refused() {   # NAME WORDS ALGORITHM PASSWORD
  local GNUPGHOME=$(mktemp -d); export GNUPGHOME; mkdir -p base/$1/out; ln -sfn ~/in/packages/$V2 base/$1/out/packages
  gpg --batch -q --pinentry-mode loopback --passphrase "$4" --quick-generate-key $1 $3 sign never 2> /dev/null; gpg --batch --pinentry-mode loopback --passphrase "$4" --armor --export-secret-keys > $1.asc
  known $V2 $(gpg --with-colons --list-keys | awk -F: '$1 == "fpr" {print tolower($10); exit}'); unset GNUPGHOME
  repositories $V2 $1 $1; r=$?; chk "a key with $1 is refused: $(grep -m1 "$2" log/repositories-$1)" "[ $r != 0 ] && grep -q '$2' log/repositories-$1 && [ ! -e base/$1/out/repositories/site/apk ]"
}
V2=$2; refused password "has a password" rsa4096 secret; refused ed25519 "not RSA" ed25519 ""
exit $bad
