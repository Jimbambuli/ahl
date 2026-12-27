#!/bin/bash
# sign.sh FILE GNUPGHOME KEY: signs an AppImage in itself, as the AppImage specification and AppImageUpdate have it: an armored OpenPGP signature of the
# file's SHA-256 (in hex, both sections empty) in the runtime's section .sha256_sig, the public key in .sig_key. Before the .zsync is made
set -e
I=$1 KH=$2 KEY=$3; W=$(mktemp -d); trap 'rm -r "$W"' EXIT
die() { echo "sign: $1" >&2; exit 1; }
section() { readelf -SW "$I" 2> /dev/null | sed -n "s/.*\\$1 *PROGBITS *[0-9a-f]* \\([0-9a-f]*\\) \\([0-9a-f]*\\) .*/\\1 \\2/p"; }
put() {   # SECTION FILE: one byte stays 0, the section's text ends there
  local off size n; read -r off size < <(section $1) || die "the runtime has no section $1"
  n=$(stat -c %s $2); [ $n -gt 0 ] && [ $n -lt $((16#$size)) ] || die "$1 has no room for $n bytes"
  dd if=$2 of="$I" bs=1 seek=$((16#$off)) conv=notrunc status=none
}
for s in .sha256_sig .sig_key; do
  read -r off size < <(section $s) || die "the runtime has no section $s"
  [ "$(tail -c +$((16#$off + 1)) "$I" | head -c $((16#$size)) | tr -d '\0' | wc -c)" = 0 ] || die "$I is signed already"
done
sha256sum "$I" | cut -c1-64 | tr -d '\n' > $W/digest
gpg --homedir "$KH" --batch --yes --armor --detach-sign -u "$KEY" -o $W/sig $W/digest
gpg --homedir "$KH" --batch --yes --armor --export-options export-minimal --export "$KEY" > $W/key
put .sha256_sig $W/sig; put .sig_key $W/key
