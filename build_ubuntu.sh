#!/usr/bin/env bash
# build_ubuntu.sh - baut "Vector (Riru) + LSPosed-Manager" als flashbares Magisk-Modul.
#
# Der Quellbaum liegt komplett neben diesem Skript (Vector/ und LSPosed/, alle Submodule
# enthalten, bereits integriert und gepatcht). Das Skript klont und patcht NICHTS.
#
# Umgebung:  ANDROID_HOME (oder ANDROID_SDK_ROOT), ANDROID_NDK_HOME
# Optional:  GRADLE_USER_HOME  (z. B. auf die Build-Platte legen)
#            OFFLINE=1         (Gradle --offline: kein Netzwerkzugriff, siehe README)
#            OUTDIR            (Standard ./output)
#
# Credits: LSPosed Team (Manager), JingMatrix (Vector), Claude / Anthropic (Riru-Port, Bridge)
# Lizenz:  GPL-3.0-or-later
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VEC="$HERE/Vector"; LSP="$HERE/LSPosed"
OUTDIR="${OUTDIR:-$HERE/output}"
OFFLINE="${OFFLINE:-0}"
# GRADLE_USER_HOME wird weiter unten gesetzt, nachdem ANDROID_HOME feststeht
KSDIR="${KSDIR:-$HERE/keystore}"

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m!! %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[1;31mFEHLER: %s\033[0m\n' "$*" >&2; exit 1; }

[ -d "$VEC/riru" ] && [ -d "$LSP/app" ] || die "Quellbaum unvollstaendig (Vector/riru oder LSPosed/app fehlt)"

# ---------------------------------------------------------------- 1. Werkzeuge
log "Werkzeuge pruefen"
need=()
for pair in zip:zip unzip:unzip cmake:cmake ninja:ninja-build; do
  command -v "${pair%%:*}" >/dev/null 2>&1 || need+=("${pair##*:}")
done
java_major() { java -version 2>&1 | sed -n '1s/.*version "\([0-9]*\).*/\1/p'; }
# Vectors Quelltext nutzt Java-Level 21 -> JDK 17 reicht nicht.
if ! command -v java >/dev/null 2>&1 || [ "$(java_major)" -lt 21 ] || ! command -v keytool >/dev/null 2>&1; then
  need+=("openjdk-21-jdk")
fi
if [ "${#need[@]}" -gt 0 ]; then
  [ "$OFFLINE" = "1" ] && die "Fehlende Pakete: ${need[*]} (OFFLINE=1: bitte vorher installieren)"
  warn "Installiere: ${need[*]}"
  SUDO=""; [ "$(id -u)" -ne 0 ] && SUDO="sudo"
  $SUDO apt-get update && $SUDO apt-get install -y "${need[@]}"
fi
[ "$(java_major)" -ge 21 ] || die "JDK >= 21 erforderlich (gefunden: $(java_major))"

# ANDROID_HOME: eine schon gesetzte Variable wird respektiert, sonst wird eine Reihe bekannter
# Standardpfade probiert (darunter der, den diese Anleitung bisher empfohlen hat).
if [ -z "${ANDROID_HOME:-}" ] && [ -n "${ANDROID_SDK_ROOT:-}" ]; then ANDROID_HOME="$ANDROID_SDK_ROOT"; fi
if [ -z "${ANDROID_HOME:-}" ]; then
  for cand in "$HOME/android-sdk" "$HOME/Android/Sdk" "/opt/android-sdk" "/usr/lib/android-sdk"; do
    [ -d "$cand" ] && { ANDROID_HOME="$cand"; warn "ANDROID_HOME nicht gesetzt - verwende gefundenes SDK: $cand"; break; }
  done
fi
[ -n "${ANDROID_HOME:-}" ] && [ -d "$ANDROID_HOME" ] || die "Kein Android SDK gefunden. Setze ANDROID_HOME oder installiere nach \$HOME/android-sdk (siehe README)."
export ANDROID_HOME; export ANDROID_SDK_ROOT="$ANDROID_HOME"

# ANDROID_NDK_HOME: ebenso - gesetzt gewinnt, sonst die von Vector erwartete Version unter
# $ANDROID_HOME/ndk/, sonst die hoechste dort vorhandene NDK-Version.
WANT_NDK="$(sed -n 's/^val androidCompileNdkVersion = "\(.*\)"/\1/p' "$HERE/Vector/build.gradle.kts" 2>/dev/null || true)"
if [ -z "${ANDROID_NDK_HOME:-}" ]; then
  if [ -n "$WANT_NDK" ] && [ -d "$ANDROID_HOME/ndk/$WANT_NDK" ]; then
    ANDROID_NDK_HOME="$ANDROID_HOME/ndk/$WANT_NDK"
  elif [ -d "$ANDROID_HOME/ndk" ]; then
    ANDROID_NDK_HOME="$(find "$ANDROID_HOME/ndk" -maxdepth 1 -mindepth 1 -type d | sort -V | tail -n1)"
  fi
  [ -n "${ANDROID_NDK_HOME:-}" ] && warn "ANDROID_NDK_HOME nicht gesetzt - verwende gefundenes NDK: $ANDROID_NDK_HOME"
fi
[ -n "${ANDROID_NDK_HOME:-}" ] && [ -d "$ANDROID_NDK_HOME" ] || die "Kein Android NDK gefunden unter \$ANDROID_HOME/ndk/. sdkmanager \"ndk;${WANT_NDK:-30.0.16248370}\" ausfuehren oder ANDROID_NDK_HOME setzen."
export ANDROID_NDK_HOME

# GRADLE_USER_HOME: respektiert eine gesetzte Variable; sonst, wenn schon einmal unter
# $HOME/gradle-home gebaut wurde, denselben Cache weiterverwenden, sonst Gradles eigenen
# Standardort (~/.gradle) belassen.
if [ -z "${GRADLE_USER_HOME:-}" ] && [ -d "$HOME/gradle-home/caches" ]; then
  GRADLE_USER_HOME="$HOME/gradle-home"
  warn "GRADLE_USER_HOME nicht gesetzt - verwende vorhandenen Cache: $GRADLE_USER_HOME"
fi
export GRADLE_USER_HOME="${GRADLE_USER_HOME:-$HOME/.gradle}"
echo "ANDROID_HOME=$ANDROID_HOME  NDK=$ANDROID_NDK_HOME  GRADLE_USER_HOME=$GRADLE_USER_HOME"

GR=(--console=plain)
if [ "$OFFLINE" = "1" ]; then
  GR+=(--offline)
  for d in gradle-9.9.3-bin gradle-8.5-bin; do
    [ -d "$GRADLE_USER_HOME/wrapper/dists/$d" ] || die "OFFLINE=1, aber $d fehlt in $GRADLE_USER_HOME/wrapper/dists. Einmal OHNE OFFLINE=1 bauen (siehe README)."
  done
  [ -d "$GRADLE_USER_HOME/caches/modules-2" ] || die "OFFLINE=1, aber $GRADLE_USER_HOME/caches/modules-2 ist leer. Einmal OHNE OFFLINE=1 bauen."
else
  yes 2>/dev/null | "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" --licenses >/dev/null 2>&1 || true
fi

# Anfuehrungszeichen in diesen Variablen brechen das Path-Parsing mancher Gradle-Plugins.
for v in NDK_CCACHE CCACHE; do
  val="${!v:-}"; val="${val//\"/}"
  if [ -n "$val" ] && [ ! -e "$val" ]; then warn "$v zeigt auf nicht vorhandene Datei - ignoriert"; unset "$v"; elif [ -n "$val" ]; then export "$v=$val"; fi
done

# ---------------------------------------------------------------- 2. Signatur-Schluessel
# Der Daemon bettet das Zertifikat des Managers ein und prueft die manager.apk zur Laufzeit:
# beide Builds muessen denselben Schluessel benutzen.
log "Signatur-Keystore"
mkdir -p "$KSDIR" "$OUTDIR"
KS="$KSDIR/vector.p12"; KSENV="$KSDIR/signing.env"
if [ ! -f "$KS" ]; then
  PASS="$(head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 24)"
  keytool -genkeypair -keystore "$KS" -storetype pkcs12 -storepass "$PASS" -keypass "$PASS" \
    -alias vector -keyalg RSA -keysize 4096 -validity 36500 -dname "CN=Vector Riru LSPosed, O=Local Build"
  printf 'PASS=%s\n' "$PASS" > "$KSENV"; chmod 600 "$KSENV"
fi
# shellcheck disable=SC1090
. "$KSENV"
SIGN=(-PandroidStoreFile="$KS" -PandroidStorePassword="$PASS" -PandroidKeyAlias=vector -PandroidKeyPassword="$PASS")

# ---------------------------------------------------------------- 3. LSPosed-Manager
log "LSPosed-Manager bauen"
( cd "$LSP" && chmod +x gradlew && ./gradlew "${GR[@]}" :app:assembleRelease "${SIGN[@]}" )
APK="$(find "$LSP/app/build/outputs/apk/release" -name '*.apk' | head -n1)"
[ -f "$APK" ] || die "Manager-APK wurde nicht erzeugt"
mkdir -p "$VEC/prebuilt/manager"; cp "$APK" "$VEC/prebuilt/manager/manager.apk"

# ---------------------------------------------------------------- 4. Vector / Riru
log "Vector (Riru-Modul) bauen"
( cd "$VEC" && chmod +x gradlew && ./gradlew "${GR[@]}" \
    :riru:checkXResourcesIsolationRelease :riru:prepareModuleFilesRelease "${SIGN[@]}" )
STAGE="$VEC/riru/build/module/release"
[ -f "$STAGE/module.prop" ] || die "Modulverzeichnis fehlt: $STAGE"
for must in lib/arm64-v8a/libriru_vector.so framework/vector.dex daemon.apk manager.apk customize.sh META-INF/com/google/android/update-binary; do
  [ -f "$STAGE/$must" ] || die "Im Modul fehlt: $must"
done
while IFS= read -r -d '' f; do
  grep -q $'\r' "$f" && die "CRLF in $f - Magisk-Skripte benoetigen LF"
done < <(find "$STAGE" -type f \( -name '*.sh' -o -name daemon -o -name cli -o -name update-binary -o -name updater-script -o -name module.prop \) -print0)

# ---------------------------------------------------------------- 5. ZIP
VERSION="$(grep -m1 '^version=' "$STAGE/module.prop" | cut -d= -f2- | sed 's/[^A-Za-z0-9._-]/_/g')"
ZIP="$OUTDIR/Vector-Riru-LSPosed-${VERSION}.zip"
log "Magisk-ZIP erstellen: $ZIP"
rm -f "$ZIP"
( cd "$STAGE" && zip -r9 "$ZIP" . )
unzip -tq "$ZIP"
log "Fertig: $ZIP  (Riru >= 26.1.7 muss installiert sein; ueber die Magisk-App flashen)"
