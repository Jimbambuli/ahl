#!/bin/bash
# Smoke test "buffers": graphic buffers whose handles an app made up (ndktest's part buffers: AHardwareBuffer_recvHandleFromUnixSocket, gralloc's import as in SurfaceFlinger and the codecs). A buffer whose memory is smaller than its handle says, or can still be cut, is refused: whoever maps it would end with SIGBUS.
# usage: buffers.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" -- "$@"
P=io.github.jimbambuli.ahl.ndktest
world_start
sh package install --abi x86_64 -S $(stat -c %s $B/ndktest.apk) < $B/ndktest.apk > $O/install.txt 2>&1
sh activity start-activity -W -n $P/.Main --es url buffers > $O/start.txt 2>&1
waitfor 'NDKT works buffers: ' 60
world_stop
R=$(grep -a 'NDKT works buffers: ' $L | tail -1 | sed 's/.*works buffers: //'); echo "$R" > $O/buffers.txt
chk "a buffer goes to another process and back ($R)" "grep -q '^send 0 recv 0 same unchanged 1 ' $O/buffers.txt"
chk "no handle is taken whose planes or metadata do not lie in memory of a fixed size" "grep -q ' taken: none ' $O/buffers.txt"
chk "the memory of a buffer cannot be cut" "grep -q ' cut 0$' $O/buffers.txt"
world_end
