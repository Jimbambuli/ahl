#!/bin/bash
# sign.sh V1 V2: (in the VM of the distribution a release is made on, its state clean) as who makes a release: make-ahl repositories for the packages in ~/in/packages/{V1,V2}, with a key made
# here, and V2 once more with a key nobody trusts; into ~/signed/{V1,V2,other}/{site,upload} (other: site)
cd ~; . in/distribution.sh; mkdir -p log signed; echo "$(. /etc/os-release; echo $PRETTY_NAME)"
unpack() { mkdir -p src/$1; tar -xf in/runtime.tar -C src/$1; echo $1 > src/$1/VERSION; }
for V; do unpack $V; done
bash src/$1/make-ahl repositories check > log/check 2>&1; p=$(sed -n 's/.*\(sudo\|doas\) [a-z]* \(install\|-S --needed\|add\) //p' log/check)
add $p > log/add 2>&1; r=$?; chk "the tools it names: $p" "[ $r = 0 ]"; [ $r = 0 ] || tail -5 log/add
rising() {   # NAME A B C: each older than the next, by CMP A B
  chk "$1: $2 < $3 < $4" "$CMP $2 $3 && $CMP $3 $4"
}
older_deb() { dpkg --compare-versions $1 lt $2; }; older_rpm() { [ "$(rpm --eval "%{lua: print(rpm.vercmp('$1', '$2'))}")" = -1 ]; }; older_arch() { [ "$(vercmp $1 $2)" = -1 ]; }
CMP=older_deb rising apt 1.0.0~beta.2-1~debian13 1.0.0~rc.1-1~debian13 1.0.0-1~debian13; CMP=older_rpm rising dnf 1.0.0~beta.2-1 1.0.0~rc.1-1 1.0.0-1
. src/$1/packaging/build.sh; CMP=older_arch rising pacman $(for v in 1.0.0-beta.2 1.0.0-rc.1 1.0.0; do echo $(arch_version $v)-1; done)
older_apk() { [ "$(apk version -t $1 $2)" = "<" ]; }; CMP=older_apk rising apk $(for v in 1.0.0-beta.2 1.0.0-rc.1 1.0.0; do echo $(alpine_version $v)-r0; done)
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
for V; do make $V ahl-test $V; done; make $2 other other; rm -r signed/other/upload   # (its directories are enough)
# apk's key is the same one; it stays nowhere, and one that apk cannot have is refused
n=$(gpg --list-packets --verbose ahl-test.asc 2> /dev/null | sed -n 's/^[[:space:]]*pkey\[0\]: //p' | head -1); m=$(openssl rsa -pubin -in signed/$2/site/apk/ahl.rsa.pub -noout -modulus | sed 's/.*=//')
chk "apk's key has the numbers of the OpenPGP key: ${n:0:16}..., $(( ${#n} * 4 )) bits" '[ ${#n} = 1024 ] && [ "$n" = "$m" ]'
chk "no private key in what is made, the log or left behind" '! grep -rqlE "PRIVATE KEY|\(private-key" base signed log && [ -z "$(find /tmp -name apk.pem 2> /dev/null)" ]'
refused() {   # NAME WORDS ALGORITHM PASSWORD
  local GNUPGHOME=$(mktemp -d); export GNUPGHOME; mkdir -p base/$1/out; ln -sfn ~/in/packages/$V2 base/$1/out/packages
  gpg --batch -q --pinentry-mode loopback --passphrase "$4" --quick-generate-key $1 $3 sign never 2> /dev/null; gpg --batch --pinentry-mode loopback --passphrase "$4" --armor --export-secret-keys > $1.asc
  known $V2 $(gpg --with-colons --list-keys | awk -F: '$1 == "fpr" {print tolower($10); exit}'); unset GNUPGHOME
  repositories $V2 $1 $1; r=$?; chk "a key with $1 is refused: $(grep -m1 "$2" log/repositories-$1)" "[ $r != 0 ] && grep -q '$2' log/repositories-$1 && [ ! -e base/$1/out/repositories/site/apk ]"
}
V2=$2; refused password "has a password" rsa4096 secret; refused ed25519 "not RSA" ed25519 ""
(cd signed; find . -type f -size -2000k | sort | sed 's/^/  /'; cat $2/site/packages.sha256)
exit $bad
