#!/system/bin/sh
# late_start service stage of Magisk 24.1.
MODDIR="${0%/*}"
cd "$MODDIR" || exit 1

# This module is only useful together with Riru. Without it nothing injects the framework, and
# a daemon running alone would just sit there.
RIRU_DIR="/data/adb/modules/riru-core"
if [ ! -d "$RIRU_DIR" ] || [ -f "$RIRU_DIR/disable" ] || [ -f "$RIRU_DIR/remove" ]; then
  log -p w -t "Vector" "Riru (riru-core) is missing or disabled; not starting the daemon"
  exit 0
fi

# A root manager runs this script with its own busybox, but a manual bootstrap has nothing in
# front of it except Android's utilities, so this is written for toybox's unshare: it makes a
# mount namespace with -m and takes no propagation flag. The namespace therefore marks its own
# root slave before handing over, which keeps the daemon's dex2oat bind-mounts out of the global
# one.
unshare -m /system/bin/sh -c '
    mount -o rslave none / || echo "vector: this mount namespace stays shared" >&2
    exec "$0" "$@"
' "$MODDIR/daemon" "$@" &
