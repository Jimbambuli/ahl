#!/bin/bash
# test-pcscd.sh DIR: what the smoke part nfc needs, from their sources into DIR, nothing installed: pcsc-lite's daemon and client library
# (no USB and no other reader of the machine: its only drivers are named at its start) and vsmartcard's driver of virtual readers (vpcd)
set -e; D=$(mkdir -p $1 && readlink -f $1); S=$D/src; mkdir -p $S; cd $S
[ -d pcsc ] || git clone -q --depth 1 -b 2.5.5 https://github.com/LudovicRousseau/PCSC.git pcsc
[ -d vsmartcard ] || git clone -q --depth 1 https://github.com/frankmorgner/vsmartcard.git vsmartcard
rm -rf b; meson setup b pcsc --prefix=$D --libdir=lib -Dlibsystemd=true -Dlibudev=false -Dlibusb=false -Dusb=false -Dserial=true -Dpolkit=false \
  -Dserialconfdir=$D/conf -Dusbdropdir=$D/drivers -Dipcdir=$D/ipc -Dsystemdunit=user > setup.log; ninja -C b > ninja.log
mkdir -p $D/sbin $D/lib $D/conf $D/ipc $D/drivers; cp b/pcscd $D/sbin/; cp -P b/libpcsclite.so.1* b/libpcsclite_real.so.1* $D/lib/ 2> /dev/null || [ -e $D/lib/libpcsclite_real.so.1 ]
V=vsmartcard/virtualsmartcard/src
# one library per reader: the driver keeps its connection in a global of its slot
for n in 0 1; do gcc -O2 -shared -fPIC -w -Ipcsc/src/PCSC -Ib/src/PCSC -Ib/src -Ib -I$V/vpcd -D_GNU_SOURCE -DHAVE_DECL_MSG_NOSIGNAL=1 -DHAVE_ARPA_INET_H=1 -DVPCDSLOTS=1 -DVICC_MAX_SLOTS=1 \
  -o $D/lib/libifdvpcd$n.so $V/ifd-vpcd/ifd-vpcd.c $V/vpcd/vpcd.c $V/vpcd/lock.c -lpthread; done
echo "test-pcscd: $D"
