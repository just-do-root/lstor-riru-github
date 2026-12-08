<#
.SYNOPSIS
  Baut "Vector (Riru) + LSPosed-Manager" als flashbares Magisk-Modul - nativ unter Windows 11.
  Kein WSL, kein Cygwin, kein Git Bash. PowerShell 5.1 oder 7+.

.DESCRIPTION
  Der Quellbaum liegt komplett neben diesem Skript (Vector\ und LSPosed\, alle Submodule enthalten,
  bereits integriert und gepatcht). Das Skript klont und patcht NICHTS und braucht kein git.

  Umgebung: ANDROID_HOME (oder ANDROID_SDK_ROOT), ANDROID_NDK_HOME, JDK 21 im PATH/JAVA_HOME
  Optional: GRADLE_USER_HOME (z. B. auf die Build-Platte), -Offline (Gradle --offline)

  Credits: LSPosed Team (Manager), JingMatrix (Vector), Claude / Anthropic (Riru-Port, Bridge)
  Lizenz:  GPL-3.0-or-later
#>
[CmdletBinding()]
param(
    [string]$OutDir = (Join-Path $PSScriptRoot 'output'),
    [switch]$Offline,
    [switch]$AllowLongPath
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$Here = $PSScriptRoot
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Vec = Join-Path $Here 'Vector'
$Lsp = Join-Path $Here 'LSPosed'

function Log($m)  { Write-Host ""; Write-Host "==> $m" -ForegroundColor Cyan }
function Warn($m) { Write-Host "!! $m" -ForegroundColor Yellow }
function Die($m)  { Write-Host "FEHLER: $m" -ForegroundColor Red; exit 1 }

# Externe Programme werfen in PowerShell keine Exceptions - Exit-Code selbst pruefen.
function Exec([string]$Exe, [string[]]$Arguments, [string]$Cwd = $null) {
    if ($Cwd) { Push-Location $Cwd }
    try {
        & $Exe @Arguments
        if ($LASTEXITCODE -ne 0) { $shown = ($Arguments | ForEach-Object { $_ -replace '(?i)(Password=).*', '$1***' }) -join ' '; Die "$Exe $shown endete mit Exit-Code $LASTEXITCODE" }
    } finally { if ($Cwd) { Pop-Location } }
}

if (-not ((Test-Path (Join-Path $Vec 'riru')) -and (Test-Path (Join-Path $Lsp 'app')))) { Die 'Quellbaum unvollstaendig (Vector\riru oder LSPosed\app fehlt)' }
if ($Here.Length -gt 50 -and -not $AllowLongPath) {
    Die "Pfad '$Here' ist zu lang: CMake meldet bei lsplant schon Objektpfade mit 228 von 250 Zeichen. Bitte nach C:\vr verschieben (oder -AllowLongPath, auf eigenes Risiko)."
}

# ----------------------------------------------------------------------------- 1. Tools
Log 'Tools pruefen'
foreach ($t in 'java', 'keytool') {
    if (-not (Get-Command $t -ErrorAction SilentlyContinue)) { Die "'$t' nicht im PATH gefunden" }
}
# `java -version` schreibt nach stderr -> in String umleiten, ohne dass Stop-Preference eingreift.
$prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
$javaOut = (& java -version 2>&1 | Out-String)
$ErrorActionPreference = $prevEap
if ($javaOut -notmatch 'version "(\d+)') { Die "Java-Version nicht erkennbar:`n$javaOut" }
$javaMajor = [int]$Matches[1]
# Vectors master kompiliert mit Java-Quell-Level 21; JDK 17 reicht nicht (obwohl in der Aufgabe genannt).
if ($javaMajor -lt 21) { Die "JDK >= 21 erforderlich (gefunden: $javaMajor). JAVA_HOME/PATH anpassen." }
Write-Host "JDK $javaMajor"

# ANDROID_HOME: eine schon gesetzte Variable wird respektiert, sonst wird eine Reihe bekannter
# Standardpfade probiert (darunter der, den diese Anleitung bisher empfohlen hat).
$AndroidHome = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } elseif ($env:ANDROID_SDK_ROOT) { $env:ANDROID_SDK_ROOT } else { $null }
if (-not $AndroidHome) {
    foreach ($cand in 'C:\android-sdk', (Join-Path $env:LOCALAPPDATA 'Android\Sdk')) {
        if (Test-Path $cand) { $AndroidHome = $cand; Warn "ANDROID_HOME nicht gesetzt - verwende gefundenes SDK: $cand"; break }
    }
}
if (-not $AndroidHome -or -not (Test-Path $AndroidHome)) { Die 'Kein Android SDK gefunden. Setze ANDROID_HOME oder installiere nach C:\android-sdk (siehe README).' }
$env:ANDROID_HOME = $AndroidHome; $env:ANDROID_SDK_ROOT = $AndroidHome

# ANDROID_NDK_HOME: ebenso - gesetzt gewinnt, sonst die von Vector erwartete Version unter
# $AndroidHome\ndk\, sonst die hoechste dort vorhandene NDK-Version.
$WantNdk = $null
$verLine = Select-String -Path (Join-Path $Vec 'build.gradle.kts') -Pattern 'val androidCompileNdkVersion = "(.*)"' -ErrorAction SilentlyContinue | Select-Object -First 1
if ($verLine) { $WantNdk = $verLine.Matches[0].Groups[1].Value }
if (-not $env:ANDROID_NDK_HOME) {
    $ndkDir = Join-Path $AndroidHome 'ndk'
    if ($WantNdk -and (Test-Path (Join-Path $ndkDir $WantNdk))) {
        $env:ANDROID_NDK_HOME = Join-Path $ndkDir $WantNdk
    } elseif (Test-Path $ndkDir) {
        $latest = Get-ChildItem $ndkDir -Directory -ErrorAction SilentlyContinue | Sort-Object { [version]($_.Name -replace '[^0-9.].*$','') } -ErrorAction SilentlyContinue | Select-Object -Last 1
        if ($latest) { $env:ANDROID_NDK_HOME = $latest.FullName }
    }
    if ($env:ANDROID_NDK_HOME) { Warn "ANDROID_NDK_HOME nicht gesetzt - verwende gefundenes NDK: $($env:ANDROID_NDK_HOME)" }
}
if (-not $env:ANDROID_NDK_HOME -or -not (Test-Path $env:ANDROID_NDK_HOME)) { Die "Kein Android NDK gefunden unter $AndroidHome\ndk\. sdkmanager `"ndk;$(if($WantNdk){$WantNdk}else{'30.0.16248370'})`" ausfuehren oder ANDROID_NDK_HOME setzen." }
Write-Host "ANDROID_HOME     = $AndroidHome"
Write-Host "ANDROID_NDK_HOME = $($env:ANDROID_NDK_HOME)"

# cmake / ninja: PATH oder das, was das Android SDK mitbringt (AGP findet es dort selbst).
foreach ($t in 'cmake', 'ninja') {
    if (Get-Command $t -ErrorAction SilentlyContinue) { continue }
    $found = Get-ChildItem -Path (Join-Path $AndroidHome 'cmake') -Recurse -Filter "$t.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) {
        Warn "$t nicht im PATH, aber im Android SDK vorhanden: $($found.FullName)"
        $env:PATH = "$($found.DirectoryName);$env:PATH"
    } else {
        Die "$t weder im PATH noch im Android SDK (sdkmanager `"cmake;3.31.6`" oder winget install Ninja-build.Ninja Kitware.CMake)"
    }
}
$sdkmgr = Join-Path $AndroidHome 'cmdline-tools\latest\bin\sdkmanager.bat'
if ((-not $Offline) -and (Test-Path $sdkmgr)) {
    Write-Host 'Android-Lizenzen akzeptieren ...'
    $yes = ('y' * 40 -split '') -join "`n"
    $yes | & $sdkmgr --licenses 2>&1 | Out-Null
} elseif (-not $Offline) {
    Warn 'sdkmanager.bat nicht gefunden - Lizenzen muessen bereits akzeptiert sein.'
}


# GRADLE_USER_HOME: respektiert eine gesetzte Variable; sonst, wenn schon einmal unter
# C:\gradle-home gebaut wurde, denselben Cache weiterverwenden, sonst Gradles eigenen
# Standardort (%USERPROFILE%\.gradle) belassen.
$GradleHome = $env:GRADLE_USER_HOME
if (-not $GradleHome) {
    if (Test-Path 'C:\gradle-home\caches') { $GradleHome = 'C:\gradle-home'; Warn "GRADLE_USER_HOME nicht gesetzt - verwende vorhandenen Cache: $GradleHome" }
    else { $GradleHome = Join-Path $env:USERPROFILE '.gradle' }
}
$env:GRADLE_USER_HOME = $GradleHome
$GR = @('--console=plain')
if ($Offline) {
    $GR += '--offline'
    foreach ($d in 'gradle-9.9.3-bin', 'gradle-8.5-bin') {
        if (-not (Test-Path (Join-Path $GradleHome "wrapper\dists\$d"))) { Die "-Offline, aber $d fehlt in $GradleHome\wrapper\dists. Einmal OHNE -Offline bauen (siehe README)." }
    }
    if (-not (Test-Path (Join-Path $GradleHome 'caches\modules-2'))) { Die "-Offline, aber $GradleHome\caches\modules-2 ist leer. Einmal OHNE -Offline bauen." }
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

# Anfuehrungszeichen in Umgebungsvariablen brechen das Java-Path-Parsing mancher Gradle-Plugins
# ("Illegal char <\"> at index 0: ...ccache.exe").
foreach ($n in 'NDK_CCACHE', 'CCACHE', 'PATH') {
    $v = [Environment]::GetEnvironmentVariable($n, 'Process')
    if ($v -and $v.Contains('"')) {
        Warn "$n enthaelt Anfuehrungszeichen - bereinige fuer diesen Lauf"
        [Environment]::SetEnvironmentVariable($n, $v.Replace('"', ''), 'Process')
    }
}
# ccache auf eine nicht vorhandene Datei? Dann weglassen.
foreach ($n in 'NDK_CCACHE', 'CCACHE') {
    $v = [Environment]::GetEnvironmentVariable($n, 'Process')
    if ($v -and -not (Test-Path $v)) {
        Warn "$n zeigt auf eine nicht vorhandene Datei ($v) - wird ignoriert"
        [Environment]::SetEnvironmentVariable($n, $null, 'Process')
    }
}

# ----------------------------------------------------------------------------- 2. Keystore
# Der Daemon bettet das Zertifikat des Managers ein und prueft die manager.apk zur Laufzeit:
# beide Gradle-Builds muessen denselben Schluessel benutzen.
Log 'Signatur-Keystore'
$KsDir = Join-Path $Here 'keystore'; New-Item -ItemType Directory -Force -Path $KsDir | Out-Null
$Ks = Join-Path $KsDir 'vector.p12'; $KsPass = Join-Path $KsDir 'signing.txt'
if (-not (Test-Path $Ks)) {
    $chars = [char[]]'abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789'
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    $pw = -join (1..24 | ForEach-Object { $b = New-Object byte[] 1; do { $rng.GetBytes($b) } while ($b[0] -ge 250); $chars[$b[0] % $chars.Length] })
    Exec keytool @('-genkeypair', '-keystore', $Ks, '-storetype', 'pkcs12', '-storepass', $pw, '-keypass', $pw,
                   '-alias', 'vector', '-keyalg', 'RSA', '-keysize', '4096', '-validity', '36500',
                   '-dname', 'CN=Vector Riru LSPosed, O=Local Build')
    [IO.File]::WriteAllText($KsPass, $pw, $Utf8NoBom)
}
$Pw = ([IO.File]::ReadAllText($KsPass)).Trim()
$KsForGradle = $Ks -replace '\\', '/'
$Sign = @("-PandroidStoreFile=$KsForGradle", "-PandroidStorePassword=$Pw", '-PandroidKeyAlias=vector', "-PandroidKeyPassword=$Pw")

# ----------------------------------------------------------------------------- 3. LSPosed-Manager
Log 'LSPosed-Manager bauen (eigener Gradle-Build mit LSPosed-Toolchain)'
Exec (Join-Path $Lsp 'gradlew.bat') ($GR + @(':app:assembleRelease') + $Sign) $Lsp
$apk = Get-ChildItem (Join-Path $Lsp 'app\build\outputs\apk\release') -Filter '*.apk' -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $apk) { Die 'Manager-APK wurde nicht erzeugt' }
Copy-Item $apk.FullName (Join-Path $Vec 'prebuilt\manager\manager.apk') -Force
Write-Host "Manager-APK: $($apk.FullName)"

# ----------------------------------------------------------------------------- 4. Vector / Riru
Log 'Vector (Riru-Modul) bauen'
Exec (Join-Path $Vec 'gradlew.bat') ($GR + @(':riru:checkXResourcesIsolationRelease', ':riru:prepareModuleFilesRelease') + $Sign) $Vec
$Stage = Join-Path $Vec 'riru\build\module\release'
if (-not (Test-Path (Join-Path $Stage 'module.prop'))) { Die "Modulverzeichnis fehlt: $Stage" }
foreach ($must in 'lib\arm64-v8a\libriru_vector.so', 'framework\vector.dex', 'daemon.apk', 'manager.apk', 'customize.sh', 'META-INF\com\google\android\update-binary') {
    if (-not (Test-Path (Join-Path $Stage $must))) { Die "Im Modul fehlt: $must" }
}
# Magisk-Skripte muessen LF haben.
Get-ChildItem $Stage -Recurse -File | Where-Object { $_.Extension -in '.sh', '.prop' -or $_.Name -in 'daemon', 'cli', 'update-binary', 'updater-script' } | ForEach-Object {
    if ([Array]::IndexOf([IO.File]::ReadAllBytes($_.FullName), [byte]13) -ge 0) { Die "CRLF in $($_.FullName) - Magisk-Skripte benoetigen LF" }
}

# ----------------------------------------------------------------------------- 5. ZIP (Unix-Slashes)
$ver = ((Select-String -Path (Join-Path $Stage 'module.prop') -Pattern '^version=(.*)$' | Select-Object -First 1).Matches[0].Groups[1].Value) -replace '[^A-Za-z0-9._-]', '_'
$Zip = Join-Path $OutDir "Vector-Riru-LSPosed-$ver.zip"
Log "Magisk-ZIP erstellen: $Zip"
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
if (Test-Path $Zip) { Remove-Item -Force $Zip }
$stageFull = (Resolve-Path $Stage).Path.TrimEnd('\')
$archive = [System.IO.Compression.ZipFile]::Open($Zip, [System.IO.Compression.ZipArchiveMode]::Create)
try {
    Get-ChildItem $stageFull -Recurse -File | Sort-Object FullName | ForEach-Object {
        # .NET Framework (PowerShell 5.1) wuerde sonst Backslashes ins Archiv schreiben.
        $entryName = $_.FullName.Substring($stageFull.Length + 1).Replace('\', '/')
        [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $_.FullName, $entryName, [System.IO.Compression.CompressionLevel]::Optimal)
    }
} finally { $archive.Dispose() }

# Gegenprobe: kein Backslash in irgendeinem Eintrag.
$check = [System.IO.Compression.ZipFile]::OpenRead($Zip)
try {
    $bad = $check.Entries | Where-Object { $_.FullName.Contains('\') }
    if ($bad) { Die "Backslashes im ZIP: $($bad.FullName -join ', ')" }
    Write-Host "$($check.Entries.Count) Eintraege, alle mit '/'"
} finally { $check.Dispose() }

Log "Fertig: $Zip  (ueber die Magisk-App flashen; Riru >= 26.1.7 muss installiert sein)"
