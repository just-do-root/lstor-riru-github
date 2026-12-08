# Vector (Riru) + LSPosed Manager – Complete Source Tree

Magisk module based on JingMatrix/Vector (libxposed API 102 + Legacy Xposed API), using the LSPosed Manager as its UI, without Zygisk, loaded through Riru >= 26.1.7 (API 26).

Optimized for Android 10 (API 29), Magisk 24.1.

Project Structure

Path| Contents
"Vector/"| Vector master @ 7afa2b83, all submodules included, "zygisk/" converted to "riru/", all "manager*" components removed
"Vector/riru/"| Riru loader ("src/main/cpp/riru_module.cpp"), "riru.h" (from RikkaApps/Riru), Magisk scripts ("module/")
"LSPosed/"| LSPosed master @ df74d83e, all submodules included; Manager bridge located under "app/src/main/java/org/lsposed/manager/bridge/"
"build_ubuntu.sh", "build_windows.ps1"| Build scripts. No git clone, no patching – they build the source tree locally
"tools/"| "patches.json" = list of all changes compared to upstream (for reference and traceability only)

All versions are hardcoded (Vector 3120 / v2.2, LSPosed 7058 / 1.9.2), so no ".git" directory is required.

Building

Requirements: JDK 21, Android SDK + NDK 30.0.16248370, "cmake", "ninja", "zip"/"unzip" (Ubuntu).

export ANDROID_HOME=...
export ANDROID_NDK_HOME=$ANDROID_HOME/ndk/30.0.16248370
export GRADLE_USER_HOME=/path/to/build-drive/gradle-home   # optional
./build_ubuntu.sh

.\build_windows.ps1            # Native Windows 11, PowerShell 5.1/7+, no WSL required

Output: "output/Vector-Riru-LSPosed-<version>.zip" – flash it using the Magisk app (install Riru >= 26.1.7 beforehand).

Building Without a Network Connection – What Works and What Doesn't

The source code is fully available locally (nothing is cloned). However, Gradle still requires Maven dependencies and Gradle distributions, which could not be included (they were unavailable in my environment and would take up several gigabytes).

Therefore:

1. Build once with an internet connection ("./build_ubuntu.sh"). This populates "GRADLE_USER_HOME" with Gradle 9.9.3 + 8.5 and all required dependencies.
2. After that, you can build repeatedly without an internet connection:
   - Ubuntu: "OFFLINE=1 ./build_ubuntu.sh"
   - Windows: ".\build_windows.ps1 -Offline"

The scripts check whether the cache appears sufficiently complete before starting and abort with an explanatory message if anything is missing.

The Android SDK and NDK must also be installed beforehand ("sdkmanager").

Status (Honest Assessment)

Verified:

- All patches checked against the actual upstream source code.
- "riru_module.cpp" compiled with "clang++" against the actual headers (no errors in the custom code).
- Ubuntu build script execution verified up to the Gradle startup stage.

Not verified:

- The actual Gradle/NDK build.
- "VectorManagerAdapter.java" (not compiled).
- "build_windows.ps1" (not executed).
- Runtime behaviour on a physical device.

Differences and Notes

- The Riru entry point is named "init" in the v26 header (not "riru_init").
- JDK 21 is required instead of JDK 17 (Vector uses Java language level 21).
- "minSdk = targetSdk = 29" (Vector and Manager); version-specific code paths for newer Android versions have not been removed.
- The Manager bridge has no corresponding implementation in the daemon for the following methods: "setHiddenIcon", "clearApplicationProfileData", "setDexObfuscate", "getDenyListPackages" (no-op / approximation).
- The Manager's update check has been disabled (otherwise it would offer upstream LSPosed ZIPs).
- Both builds sign the output using a locally generated keystore ("keystore/"); the daemon verifies the "manager.apk" against that keystore.

Credits and License

LSPosed Team (Manager), JingMatrix (Vector), Claude / Anthropic (Riru port, Manager bridge, build scripts), RikkaApps (Riru headers).

GPL-3.0-or-later. See "LICENSE" and "CREDITS.md".
