#!/bin/sh
# (the package has FUSE loaded at each start, by nothing else there)
# at once what the next start of the system does
modprobe -q fuse
exit 0
