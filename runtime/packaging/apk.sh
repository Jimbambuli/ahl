#!/bin/bash
# apk.sh ROOT TREE OUT ARGUMENTS...: (pack.py) Alpine's apk, in its own root file system (components/programs.sh: programs_alpine): TREE as /tree, OUT as /out, the packages' scripts as /scripts
. "$(dirname "$0")/../components/programs.sh"; root=$1 tree=$2 out=$3; shift 3
alpine_root $root 0 --ro-bind $tree /tree --bind $out /out --ro-bind "$(cd "$(dirname "$0")" && pwd)" /scripts -- apk "$@"
