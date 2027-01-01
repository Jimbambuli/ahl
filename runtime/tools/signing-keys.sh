#!/bin/bash
# signing-keys.sh create DIR | check DIR: all keys of a release (docs/signing.md), in one directory outside the repository (make-ahl keys, --keys):
#   world/         Android's: the APKs, the APEXes   settings/   AHL Settings'   flatpak-repo/   the OpenPGP key of the updates and the package sources
#   create: makes those that are missing, never writes over one   check: all there, each certificate of its private key, none of AOSP's public test keys, for their owner alone
# env: AHL_KEY_CN (the certificates' name, default AHL)
set -eo pipefail
R=$(cd "$(dirname "$0")/.." && pwd -P)
# APK keys by AOSP's names (build/make/target/product/security; releasekey is testkey's place), module: APKs of modules that have a test certificate of their own, apex: the APEX containers
KEYS="releasekey platform shared media networkstack bluetooth nfc sdk_sandbox module apex"
die() { echo "signing-keys: $*" >&2; exit 1; }
[ $# = 2 ] || { sed -n '2,5s/^# //p' $0; exit 2; }
for n in openssl gpg python3; do command -v $n > /dev/null || die "$n is missing"; done
D=$(readlink -m "$2"); case $D/ in $R/*) die "$D is inside the repository";; esac
W=$D/world S=$D/settings/ahl-settings U=$D/flatpak-repo/ahl-repo-private.asc
umask 077
pub() { openssl pkey -in "$1" ${2:+-inform $2} -pubout 2> /dev/null; }
made() { echo "made:  $*"; }
# the public half as AVB has it (avbtool extract_public_key): bits, -1/n mod 2^32, n, 2^(2*bits) mod n
avb_public() { openssl rsa -in "$1" -noout -modulus 2> /dev/null | python3 -Ic 'import sys; n = int(sys.stdin.read().split("=")[1], 16); b = n.bit_length(); i = lambda x, l: x.to_bytes(l, "big")
sys.stdout.buffer.write(i(b, 4) + i(-pow(n, -1, 1 << 32) % (1 << 32), 4) + i(n, b // 8) + i(pow(2, 2 * b, n), b // 8))'; }
case $1 in
  create)
    mkdir -p "$W" "${S%/*}" "${U%/*}"
    for k in $KEYS; do
      [ ! -e "$W/$k.pk8" ] && [ ! -e "$W/$k.x509.pem" ] || { echo "there: $k"; continue; }
      openssl genrsa 4096 2> /dev/null | openssl pkcs8 -topk8 -outform DER -nocrypt -out "$W/$k.pk8"
      openssl req -new -x509 -sha256 -key "$W/$k.pk8" -keyform DER -out "$W/$k.x509.pem" -days 10000 -subj "/CN=${AHL_KEY_CN:-AHL} $k"
      made "$k (RSA 4096)"
    done
    if [ -e "$W/apex.pem" ]; then echo "there: apex payload"
    else openssl genrsa -out "$W/apex.pem" 4096 2> /dev/null; made "apex payload (RSA 4096)"; fi   # the APEXes' algorithm is SHA256_RSA4096
    [ -e "$W/apex.avbpubkey" ] || { avb_public "$W/apex.pem" > "$W/apex.avbpubkey.new"; mv "$W/apex.avbpubkey.new" "$W/apex.avbpubkey"; }
    if [ -e "$S.p12" ]; then echo "there: AHL Settings"
    else
      [ -e "$S.pass" ] || head -c 24 /dev/urandom | base64 | tr -d '/+=' > "$S.pass"
      openssl genrsa -out "$S.key" 4096 2> /dev/null
      openssl req -new -x509 -sha256 -key "$S.key" -days 10000 -subj "/CN=${AHL_KEY_CN:-AHL} Settings" >> "$S.key"
      openssl pkcs12 -export -name ahl-settings -in "$S.key" -passout "file:$S.pass" -out "$S.p12"
      rm "$S.key"; made "AHL Settings (RSA 4096)"
    fi
    if [ -e "$U" ]; then echo "there: updates and package sources"
    else
      GNUPGHOME=$(mktemp -d); export GNUPGHOME; trap 'gpgconf --kill all; rm -rf "$GNUPGHOME"' EXIT
      gpg --batch -q --passphrase '' --quick-generate-key "${AHL_KEY_CN:-AHL} updates" rsa4096 sign never 2> /dev/null; gpg --batch --armor --export-secret-keys > "$U.new"; mv "$U.new" "$U"
      made "updates and package sources (OpenPGP, RSA 4096)"
    fi
    bash "$0" check "$D";;
  check)
    [ -d "$D" ] || die "no directory $D"
    [ "$(stat -c %a "$D")" = 700 ] || die "$D has to be for its owner alone: chmod 700 $D"
    bad=
    for k in $KEYS; do
      for f in $k.pk8 $k.x509.pem; do [ -s "$W/$f" ] || bad+=" missing:world/$f"; done
      [ -s "$W/$k.pk8" ] && [ -s "$W/$k.x509.pem" ] || continue
      [ "$(pub "$W/$k.pk8" DER)" = "$(openssl x509 -in "$W/$k.x509.pem" -noout -pubkey)" ] || bad+=" not-a-pair:$k"
      h=$(openssl x509 -in "$W/$k.x509.pem" -outform DER | sha256sum | cut -d' ' -f1)
      ! grep -q "^$h " $R/data/aosp-test-keys.txt || bad+=" AOSP-test-key:$k"
    done
    for f in world/apex.pem world/apex.avbpubkey settings/ahl-settings.{p12,pass} flatpak-repo/ahl-repo-private.asc; do [ -s "$D/$f" ] || bad+=" missing:$f"; done
    [ -s "$W/apex.avbpubkey" ] && grep -q "^$(sha256sum < "$W/apex.avbpubkey" | cut -d' ' -f1) " $R/data/aosp-test-keys.txt && bad+=" AOSP-test-key:apex.pem"
    [ -z "$bad" ] || die "$D:$bad (make-ahl keys $D makes what is missing)"
    echo "signing keys: complete";;
  *) die "create or check";;
esac
