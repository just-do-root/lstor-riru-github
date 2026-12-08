#!/system/bin/sh
# Runs in Magisk 24.1's post-fs-data stage (blocking, 40 s limit). Keep it short and never wait.
# Riru loads libriru_vector.so from riru/lib{,64}; nothing has to be mounted here.
MODDIR="${0%/*}"

# Stale state of a previous boot. The daemon recreates it.
rm -rf "$MODDIR/.resource-cache" 2>/dev/null

# The dex2oat wrapper must carry the xposed_file label that sepolicy.rule defines. The label is
# lost when the module directory is restored from a backup or touched by an OTA tool.
if [ -d "$MODDIR/bin" ]; then
  chcon -R u:object_r:xposed_file:s0 "$MODDIR/bin" 2>/dev/null
fi

# Riru's module libraries need the system_file label to be dlopen()ed by zygote.
if [ -d "$MODDIR/riru" ]; then
  chcon -R u:object_r:system_file:s0 "$MODDIR/riru" 2>/dev/null
fi

exit 0
