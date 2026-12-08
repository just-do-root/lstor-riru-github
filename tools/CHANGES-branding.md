# Branding-Aenderungen (nicht in patches.json, direkte Dateiaenderungen)

- Vector/daemon/src/main/res/drawable/ic_lsposed_notification.xml: Icon aus LSPosed/daemon (ic_notification.xml)
- NotificationManager.kt: getNotificationIcon() nutzt ic_lsposed_notification statt ic_statue_monochrome
- values*/strings.xml: vector_running_notification_title = "LSPosed loaded" (Sprachen: Uebersetzung aus LSPosed/daemon, sonst Englisch)
- LSPosed/build.gradle.kts: latestTag = "1.9.3_vector-riru" (Manager-Version, About-Seite)
- VectorManagerAdapter.getXposedVersionName(): liefert BuildConfig.VERSION_NAME (Home-Karte, Einstellungen)

- build.gradle.kts: abiFilters nur arm64-v8a + armeabi-v7a
- customize.sh: nur ARM, Geraete-Info (Galaxy S8 / dreamlte)
- riru/src/main/cpp/CMakeLists.txt: Thin LTO fuer libriru_vector.so (Release only, mit Feature-Check; betrifft NICHT daemon/dex2oat)

## Stabilitaets-Audit (riru_module.cpp)
- Bugfix: PostSystemServer() uebergab an forkCommon() unconditional manager_binder statt dem
  bereits berechneten effective_binder-Fallback. Main.kt's forkCommon(binder: IBinder) ist nicht
  nullable (Kotlin-Intrinsics pruefen das sofort) -> ein fehlschlagender Manager-Binder-Request
  bei erfolgreichem System-Binder haette system_server zum Absturz gebracht.
- Haertung: LoadDex() prueft jetzt explizit `if (!dex)` nach einem fehlgeschlagenen mmap(), statt
  sich auf ART's Null-Rueckgabe von NewDirectByteBuffer(nullptr,0) zu verlassen.
- Kommentar-Korrektur: riru.h wird nicht mehr "vom Build-Skript kopiert" (die Build-Skripte klonen
  nichts mehr), sondern liegt fest im Quellbaum.
- Gegengeprueft und bestaetigt KEIN Bug: alle sechs Riru-Callback-Signaturen wurden Parameter fuer
  Parameter gegen den echten riru.h (RikkaApps/Riru) abgeglichen - exakte Uebereinstimmung.
- Gegengeprueft und bestaetigt KEIN Bug: PreloadedDex besitzt den File-Descriptor nicht (nur das
  mmap-Mapping), das explizite close(dex_fd) danach ist korrekt und kein doppeltes Schliessen.
