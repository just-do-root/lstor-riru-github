# Vector (Riru) + LSPosed-Manager - kompletter Quellbaum

Magisk-Modul auf Basis von **JingMatrix/Vector** (libxposed API 102 + Legacy-Xposed-API) mit dem
**LSPosed-Manager** als UI, **ohne Zygisk**, geladen ueber **Riru >= 26.1.7** (API 26).
Ziel: Android 10 (API 29), Magisk 24.1.

## Aufbau

| Pfad | Inhalt |
|---|---|
| `Vector/` | Vector master @ 7afa2b83, alle Submodule enthalten, `zygisk/` -> `riru/` umgebaut, `manager*` entfernt |
| `Vector/riru/` | Riru-Loader (`src/main/cpp/riru_module.cpp`), `riru.h` (aus RikkaApps/Riru), Magisk-Skripte (`module/`) |
| `LSPosed/` | LSPosed master @ df74d83e, alle Submodule; Manager-Bridge unter `app/src/main/java/org/lsposed/manager/bridge/` |
| `build_ubuntu.sh`, `build_windows.ps1` | Build-Skripte. **Kein git clone, kein Patchen** - sie bauen den Baum hier |
| `tools/` | `patches.json` = Liste aller Aenderungen gegenueber Upstream (nur zur Nachvollziehbarkeit) |

Versionen sind fest eingetragen (Vector 3120 / v2.2, LSPosed 7058 / 1.9.2), damit kein `.git` noetig ist.

## Bauen

Voraussetzungen: **JDK 21**, Android SDK + **NDK 30.0.16248370**, `cmake`, `ninja`, `zip`/`unzip` (Ubuntu).
```bash
export ANDROID_HOME=...  ANDROID_NDK_HOME=$ANDROID_HOME/ndk/30.0.16248370
export GRADLE_USER_HOME=/pfad/auf/build-platte/gradle-home   # optional
./build_ubuntu.sh
```
```powershell
.\build_windows.ps1            # Windows 11 nativ, PowerShell 5.1/7+, kein WSL
```
Ergebnis: `output/Vector-Riru-LSPosed-<version>.zip` - ueber die **Magisk-App** flashen (Riru >= 26.1.7 vorher installieren).

## "Ohne Netzwerk bauen" - was geht und was nicht

Der **Quellcode ist vollstaendig lokal** (nichts wird geklont). Gradle braucht aber Maven-Pakete
und die Gradle-Distributionen, und die konnte ich nicht beilegen (in meiner Umgebung nicht abrufbar,
ausserdem mehrere GB). Deshalb:

1. **Einmal mit Netz bauen** (`./build_ubuntu.sh`). Das fuellt `GRADLE_USER_HOME` (Gradle 9.9.3 + 8.5 + alle Abhaengigkeiten).
2. Danach beliebig oft **ohne Netz**: `OFFLINE=1 ./build_ubuntu.sh` bzw. `.\build_windows.ps1 -Offline`.
   Das Skript prueft vorher, ob der Cache vollstaendig genug aussieht, und bricht sonst mit Hinweis ab.

SDK und NDK muessen ebenfalls vorher installiert sein (`sdkmanager`).

## Status (ehrlich)

Geprueft: alle Patches gegen den echten Code; `riru_module.cpp` mit clang++ gegen die echten Header (keine Fehler im eigenen Code);
Ablauf des Ubuntu-Skripts bis zum Gradle-Start.
**Nicht** geprueft: der Gradle/NDK-Build selbst, `VectorManagerAdapter.java` (nicht kompiliert), `build_windows.ps1` (nicht ausgefuehrt), Verhalten auf einem Geraet.

## Abweichungen / Hinweise

- Riru-Einstiegspunkt heisst im v26-Header `init` (nicht `riru_init`). JDK 21 statt 17 (Vectors Java-Level 21).
- `minSdk = targetSdk = 29` (Vector und Manager); Versionszweige fuer neuere Android-Versionen wurden nicht entfernt.
- Manager-Bridge ohne Gegenstueck im Daemon: `setHiddenIcon`, `clearApplicationProfileData`, `setDexObfuscate`, `getDenyListPackages` (no-op/Naeherung).
- Update-Check des Managers ist abgeschaltet (wuerde LSPosed-Upstream-ZIPs anbieten).
- Beide Builds signieren mit einem lokal erzeugten Keystore (`keystore/`); der Daemon prueft die `manager.apk` dagegen.

## Credits / Lizenz

LSPosed Team (Manager), JingMatrix (Vector), Claude / Anthropic (Riru-Port, Manager-Bridge, Skripte), RikkaApps (Riru-Header).
GPL-3.0-or-later, siehe `LICENSE` und `CREDITS.md`.
