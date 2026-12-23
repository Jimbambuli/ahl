#!/bin/bash
# signing-keys.sh create DIR | check DIR: the release's signing keys (docs/signing.md), in a directory outside the repository.
#   create: makes those that are missing, never writes over one   check: all there, each certificate of its private key, none of AOSP's public test keys
# env: AVBTOOL (default: that of the AOSP tree $AHL_AOSP), AHL_KEY_CN (the certificates' name, default AHL)
set -eo pipefail
R=$(cd "$(dirname "$0")/.." && pwd -P)
AVBTOOL=${AVBTOOL:-${AHL_AOSP:-${AHL_WORK:-${AHL_BASE:-$HOME/ahl-build}/work}/aosp64}/external/avb/avbtool.py}
# APK keys by AOSP's names (build/make/target/product/security; releasekey is testkey's place), module: APKs of modules that have a test certificate of their own, apex: the APEX containers
KEYS="releasekey platform shared media networkstack bluetooth nfc sdk_sandbox module apex"
die() { echo "signing-keys: $*" >&2; exit 1; }
[ $# = 2 ] || { sed -n '2,4s/^# //p' $0; exit 2; }
D=$(readlink -m "$2"); case $D/ in $R/*) die "$D is inside the repository";; esac
umask 077
pub() { openssl pkey -in "$1" ${2:+-inform $2} -pubout 2> /dev/null; }
case $1 in
  create)
    [ -f "$AVBTOOL" ] || die "no avbtool at $AVBTOOL (AVBTOOL or AHL_AOSP)"
    mkdir -p "$D"
    for k in $KEYS; do
      [ ! -e "$D/$k.pk8" ] && [ ! -e "$D/$k.x509.pem" ] || { echo "there: $k"; continue; }
      bits=2048; [ $k != apex ] || bits=4096   # as AOSP's make_key; a module's APEX container has 4096
      openssl genrsa $bits 2> /dev/null | openssl pkcs8 -topk8 -outform DER -nocrypt -out "$D/$k.pk8"
      openssl req -new -x509 -sha256 -key "$D/$k.pk8" -keyform DER -out "$D/$k.x509.pem" -days 10000 -subj "/CN=${AHL_KEY_CN:-AHL} $k"
      echo "made:  $k (RSA $bits)"
    done
    if [ -e "$D/apex.pem" ]; then echo "there: apex payload"
    else openssl genrsa -out "$D/apex.pem" 4096 2> /dev/null; echo "made:  apex payload (RSA 4096)"; fi   # the APEXes' algorithm is SHA256_RSA4096
    [ -e "$D/apex.avbpubkey" ] || python3 "$AVBTOOL" extract_public_key --key "$D/apex.pem" --output "$D/apex.avbpubkey"
    bash "$0" check "$D";;
  check)
    [ -d "$D" ] || die "no directory $D"
    bad=
    for k in $KEYS; do
      for f in $k.pk8 $k.x509.pem; do [ -s "$D/$f" ] || bad+=" missing:$f"; done
      [ -s "$D/$k.pk8" ] && [ -s "$D/$k.x509.pem" ] || continue
      [ "$(pub "$D/$k.pk8" DER)" = "$(openssl x509 -in "$D/$k.x509.pem" -noout -pubkey)" ] || bad+=" not-a-pair:$k"
      h=$(openssl x509 -in "$D/$k.x509.pem" -outform DER | sha256sum | cut -d' ' -f1)
      ! grep -q "^$h " $R/data/aosp-test-keys.txt || bad+=" AOSP-test-key:$k"
    done
    for f in apex.pem apex.avbpubkey; do [ -s "$D/$f" ] || bad+=" missing:$f"; done
    [ -s "$D/apex.avbpubkey" ] && grep -q "^$(sha256sum < "$D/apex.avbpubkey" | cut -d' ' -f1) " $R/data/aosp-test-keys.txt && bad+=" AOSP-test-key:apex.pem"
    [ -z "$bad" ] || die "$D:$bad"
    echo "signing keys: complete";;
  *) die "create or check";;
esac
