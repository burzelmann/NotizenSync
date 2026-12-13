# NotizenSync

100 % native, offline-fähige Notizen- & Checklisten-App (inspiriert von Google Keep) ohne Server-Backend für **macOS**, **iOS (iPhone SE 2022)** und **Android (Google Pixel 9)** mit direkter Ende-zu-Ende-verschlüsselter LAN-/WLAN-Synchronisation.

## Funktionen

- **Privat vs. Geteilt (`PrivacyGuard`):** Jede neue Notiz startet privat (`own`-Geräte wie MacBook ↔ Pixel 9 syncen alles; `partner`-Geräte wie das iPhone SE erhalten ausschließlich explizit freigegebene Notizen).
- **Ende-zu-Ende-verschlüsselter LAN-Sync:** QR-Code- & NFC-Kopplung, automatische WLAN-Erkennung (Bonjour / Android NSD) mit Live-Online-Anzeige, gegenseitige HMAC-SHA256-Authentifizierung, ephemere X25519-Sitzungsschlüssel (HKDF-SHA256) und **ChaCha20-Poly1305** AEAD (Protokoll in [spec/protocol.md](spec/protocol.md)).
- **Intelligenter Hybrid-Merge:** Item-CRDT (inkl. `sortOrder`) für Checklisten, 3-Wege-Zeilen-Merge mit Revisions-Historie & Diff-Viewer für Textnotizen.
- **Google-Keep-Komfort:** Zweispaltige Masonry-Kacheln & Listenansicht, 9 Keep-Pastellfarben (Light & Dark), Archiv & 30-Tage-Papierkorb, einklappbare erledigte Checklistenpunkte, explizites Speichern (+ Speichern bei Fokusverlust ohne Tipp-Auto-Save).
- **Bild-Anhänge:** Automatische Skalierung auf max. `1600 px` JPEG (`80 %`), Content-Adressierung per SHA-256 und verschlüsselter Delta-Sync.
- **Google-Keep-Takeout-Import & portables `.zip`-Backup:** Import von Takeout-`.zip`/Ordnern (standardmäßig Privat) sowie plattformübergreifender `.zip`-Export/-Import aller Notizen und Bilder.

## Projektstruktur

- [`apple/`](apple/) – Swift 6 / SwiftUI für macOS (`NotizenSyncMac`) und iOS (`NotizenSynciOS`) inkl. shared Core (`NotizenCore`) und [`apple/NotizenSync.xcodeproj`](apple/NotizenSync.xcodeproj)
- [`android/`](android/) – Kotlin / Jetpack Compose (Material 3) + Room + BouncyCastle für Android
- [`spec/`](spec/) – Drahtprotokoll v2 (`protocol.md`) & kryptografische Cross-Plattform-Testvektoren (`test-vectors.json`)
- [`scripts/`](scripts/) – Hilfsskripte (u. a. einheitliche App-Icon-Generierung)

## Tests & Builds

```bash
# Apple Core Tests (Swift 6)
cd apple && swift test

# macOS App-Bundle bauen
./apple/scripts/build_macos_app.sh

# Android Unit-Tests & Debug-APK
cd android && ./gradlew testDebugUnitTest assembleDebug
```
