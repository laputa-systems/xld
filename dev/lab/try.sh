#!/bin/sh
# In the lab: runs one ladder rung with one linker and shows everything it prints.
# Usage: try.sh LINKER MACHINE RUNG_FILE
set -eu

XLD_LINKER=$1 MACHINE=$2 rung=$3
case $rung in /*) ;; *) rung=$PWD/$rung ;; esac
directory=$(mktemp -d /tmp/try.XXXXXX)
ln -s /xld/dev/lab/ld.sh "$directory/ld"
ln -s /xld/dev/lab/ld.sh "$directory/mold"
if [ "$MACHINE" = "$(uname -m)" ]; then EXEC=; else EXEC=qemu-$MACHINE; fi
export XLD_LINKER MACHINE EXEC XLD_VERIFY=1
cd "$directory"
exec sh "$rung"
