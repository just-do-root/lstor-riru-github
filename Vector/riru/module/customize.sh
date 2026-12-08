SKIPUNZIP=1

# =========================================================
# Vector (Riru) + LSPosed manager
# Requires: Magisk >= 24.1 (24100), Riru >= 26.1.7 (API 26), Android 10+ (API 29)
# Credits: LSPosed Team (LSPosed manager), JingMatrix (Vector), Claude / Anthropic (Riru port)
# =========================================================

MIN_MAGISK_CODE=24100
MIN_API=29
MIN_RIRU_API=26
MIN_RIRU_VERSION="26.1.7"

TMPDIR_FOR_VERIFY="$TMPDIR/.vunzip"
mkdir -p "$TMPDIR_FOR_VERIFY"

abort_verify() {
  ui_print "*********************************************************"
  ui_print "! $1"
  ui_print "! This zip may be corrupted, please try downloading again"
  abort    "*********************************************************"
}

# Usage: extract <zip> <file> <target dir> [junk_paths: true|false]
extract() {
  local zip="$1"
  local file="$2"
  local dir="$3"
  local junk_paths="${4:-false}"
  local opts="-o"
  local file_path hash_path file_basename

  file_basename=$(basename "$file")

  if [ "$junk_paths" = "true" ]; then
    opts="-oj"
    file_path="$dir/$file_basename"
    hash_path="${TMPDIR_FOR_VERIFY}/$file_basename.sha256"
  else
    file_path="$dir/$file"
    hash_path="${TMPDIR_FOR_VERIFY}/$file.sha256"
  fi

  unzip $opts "$zip" "$file" -d "$dir" >/dev/null 2>&1
  [ -f "$file_path" ] || abort_verify "Extracted $file does not exist"

  unzip $opts "$zip" "$file.sha256" -d "${TMPDIR_FOR_VERIFY}" >/dev/null 2>&1
  [ -f "$hash_path" ] || abort_verify "Hash file $file.sha256 does not exist"

  local expected_hash
  read -r expected_hash < "$hash_path"
  expected_hash="${expected_hash%% *}"

  if ! echo "$expected_hash  $file_path" | sha256sum -c -s -; then
    abort_verify "Failed to verify $file"
  fi

  ui_print "- Verified $file"
}

# Compares dotted versions "a.b.c" numerically. Returns 0 if $1 >= $2.
version_ge() {
  local IFS=.
  set -- $1 $2
  local a1=${1:-0} a2=${2:-0} a3=${3:-0} b1=${4:-0} b2=${5:-0} b3=${6:-0}
  [ "$a1" -gt "$b1" ] && return 0; [ "$a1" -lt "$b1" ] && return 1
  [ "$a2" -gt "$b2" ] && return 0; [ "$a2" -lt "$b2" ] && return 1
  [ "$a3" -ge "$b3" ]
}

# ---------------------------------------------------------
# 1. Environment checks
# ---------------------------------------------------------
if ! $BOOTMODE; then
  ui_print "*********************************************************"
  ui_print "! Installing from recovery is not supported (Riru requirement)"
  abort    "! Please install from the Magisk app"
fi

ui_print "- Magisk version: $MAGISK_VER ($MAGISK_VER_CODE)"
if [ -z "$MAGISK_VER_CODE" ] || [ "$MAGISK_VER_CODE" -lt "$MIN_MAGISK_CODE" ]; then
  abort "! Magisk 24.1 or newer is required"
fi

ui_print "- Android SDK: $API"
DEVICE_MODEL=$(getprop ro.product.model)
DEVICE_NAME=$(getprop ro.product.device)
ui_print "- Device: ${DEVICE_MODEL:-?} (${DEVICE_NAME:-?})"
case "$DEVICE_NAME" in
  dreamlte) ui_print "- Galaxy S8 (SM-G950F) detected: installing arm64 and arm32 libraries" ;;
esac
if [ "$API" -lt "$MIN_API" ]; then
  abort "! Android 10 (API 29) or newer is required"
fi
if [ "$API" -gt 29 ]; then
  ui_print "! Warning: this build is tuned for and tested on Android 10 (API 29)."
  ui_print "! Newer Android versions may work but are not what it is optimized for."
fi

# Riru: look at the installed module first, then at one that is staged for the next boot.
RIRU_PROP=""
for d in /data/adb/modules_update/riru-core /data/adb/modules/riru-core; do
  if [ -f "$d/module.prop" ] && [ ! -f "$d/disable" ] && [ ! -f "$d/remove" ]; then
    RIRU_PROP="$d/module.prop"
    break
  fi
done
[ -n "$RIRU_PROP" ] || abort "! Riru (module id riru-core) is not installed or is disabled. Install Riru >= 26.1.7 first."

RIRU_API_FOUND=$(grep_prop riruApi "$RIRU_PROP")
RIRU_VERSION_RAW=$(grep_prop version "$RIRU_PROP")          # e.g. v26.1.7.r512.0a3c9d1
RIRU_VERSION=$(echo "$RIRU_VERSION_RAW" | sed -E 's/^v?([0-9]+\.[0-9]+\.[0-9]+).*/\1/')
ui_print "- Riru: $RIRU_VERSION_RAW (API ${RIRU_API_FOUND:-?})"

[ -n "$RIRU_API_FOUND" ] && [ "$RIRU_API_FOUND" -ge "$MIN_RIRU_API" ] || abort "! Riru API $MIN_RIRU_API or newer is required"
version_ge "$RIRU_VERSION" "$MIN_RIRU_VERSION" || abort "! Riru $MIN_RIRU_VERSION or newer is required (found $RIRU_VERSION)"

VERSION=$(grep_prop version "${TMPDIR}/module.prop")
ui_print "- Vector (Riru) version ${VERSION}"

# ---------------------------------------------------------
# 2. Conflicting installations (never run two Xposed frameworks)
# ---------------------------------------------------------
for conflict in zygisk_lsposed riru_lsposed zygisk_vector; do
  if [ -d "/data/adb/modules/$conflict" ]; then
    ui_print "*********************************************************"
    ui_print "Existing installation '$conflict' detected, disabling it"
    touch "/data/adb/modules/$conflict/disable"
    ui_print "*********************************************************"
  fi
done

# ---------------------------------------------------------
# 3. Architecture
# ---------------------------------------------------------
# This build ships ARM libraries only (Galaxy S8 / Exynos 8895 and other ARM devices).
case "$ARCH" in
    arm|arm64)
        ABI32="armeabi-v7a"
        ABI64="arm64-v8a"
        ;;
    *)
        abort "! Unsupported platform: $ARCH (this build contains ARM libraries only)"
        ;;
esac
ui_print "- Device platform: $ARCH ($ABI32 / $ABI64)"

# ---------------------------------------------------------
# 4. Files
# ---------------------------------------------------------
ui_print "- Extracting root module files"
for file in module.prop post-fs-data.sh service.sh uninstall.sh sepolicy.rule framework/vector.dex cli daemon.apk daemon manager.apk; do
    extract "$ZIPFILE" "$file" "$MODPATH"
done

# Riru module layout: riru/lib/libriru_<id>.so and riru/lib64/libriru_<id>.so
ui_print "- Extracting Riru libraries"
mkdir -p "$MODPATH/riru/lib"
extract "$ZIPFILE" "lib/$ABI32/libriru_vector.so" "$MODPATH/riru/lib" true
if [ "$IS64BIT" = true ]; then
    mkdir -p "$MODPATH/riru/lib64"
    extract "$ZIPFILE" "lib/$ABI64/libriru_vector.so" "$MODPATH/riru/lib64" true
fi

# dex2oat wrapper (API >= 29, always true here)
ui_print "- Extracting dex2oat binaries"
mkdir -p "$MODPATH/bin"

extract "$ZIPFILE" "bin/$ABI32/dex2oat" "$MODPATH/bin" true
extract "$ZIPFILE" "bin/$ABI32/liboat_hook.so" "$MODPATH/bin" true
mv "$MODPATH/bin/dex2oat" "$MODPATH/bin/dex2oat32"
mv "$MODPATH/bin/liboat_hook.so" "$MODPATH/bin/liboat_hook32.so"

if [ "$IS64BIT" = true ]; then
    extract "$ZIPFILE" "bin/$ABI64/dex2oat" "$MODPATH/bin" true
    extract "$ZIPFILE" "bin/$ABI64/liboat_hook.so" "$MODPATH/bin" true
    mv "$MODPATH/bin/dex2oat" "$MODPATH/bin/dex2oat64"
    mv "$MODPATH/bin/liboat_hook.so" "$MODPATH/bin/liboat_hook64.so"
fi

ui_print "- Patching binaries for anti-detection"
DEV_PATH=$(tr -dc 'a-z0-9' </dev/urandom | head -c 32)
[ -f "$MODPATH/daemon.apk" ] && sed -i "s/5291374ceda0aef7c5d86cd2a4f6a3ac/$DEV_PATH/g" "$MODPATH/daemon.apk"
[ -f "$MODPATH/bin/dex2oat32" ] && sed -i "s/5291374ceda0aef7c5d86cd2a4f6a3ac/$DEV_PATH/" "$MODPATH/bin/dex2oat32"
[ -f "$MODPATH/bin/dex2oat64" ] && sed -i "s/5291374ceda0aef7c5d86cd2a4f6a3ac/$DEV_PATH/" "$MODPATH/bin/dex2oat64"

# ---------------------------------------------------------
# 5. Permissions
# ---------------------------------------------------------
ui_print "- Setting permissions"
set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm_recursive "$MODPATH/riru" 0 0 0755 0644 u:object_r:system_file:s0
[ -d "$MODPATH/bin" ] && set_perm_recursive "$MODPATH/bin" 0 2000 0755 0755 u:object_r:xposed_file:s0

set_perm "$MODPATH/daemon" 0 0 0744
set_perm "$MODPATH/cli" 0 0 0744
set_perm "$MODPATH/post-fs-data.sh" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755

if [ "$(grep_prop ro.maple.enable)" = "1" ]; then
    ui_print "- Add ro.maple.enable=0"
    echo "ro.maple.enable=0" >>"$MODPATH/system.prop"
fi

ui_print "- Welcome to Vector (Riru) with the LSPosed manager!"
ui_print "- Credits: LSPosed Team, JingMatrix, Claude (Anthropic)"
