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
for k in ahl-test other; do openssl genrsa -out $k.pem 4096 2> /dev/null; done
make() {   # VERSION KEY TO
  local t=$(date +%s) r; mkdir -p base/$3/out; ln -sfn ~/in/packages/$1 base/$3/out/packages
  sed -i '/ \(updates\|apk\)$/d' src/$1/data/release-keys.txt; echo "$(openssl pkey -in $2.pem -pubout | sha256sum | cut -d' ' -f1) apk" >> src/$1/data/release-keys.txt; echo "$(cat log/$([ $2 = other ] && echo other || echo fpr)) updates" >> src/$1/data/release-keys.txt
  AHL_RELEASE=1 AHL_BASE=~/base/$3 AHL_UPDATE_KEY=~/$2.asc AHL_APK_KEY=~/$2.pem AHL_UPDATE_URL=https://jimbambuli.github.io/ahl bash src/$1/make-ahl repositories > log/repositories-$3 2>&1; r=$?
  chk "make-ahl repositories $1, key $2: $(( $(date +%s) - t )) s" "[ $r = 0 ]"; [ $r = 0 ] || { tail -20 log/repositories-$3; exit 1; }
  mv base/$3/out/repositories signed/$3; cp log/fpr signed/$3/
}
for V; do make $V ahl-test $V; done; make $2 other other; rm -r signed/other/upload   # (its directories are enough)
(cd signed; find . -type f -size -2000k | sort | sed 's/^/  /'; cat $2/site/packages.sha256)
exit $bad
