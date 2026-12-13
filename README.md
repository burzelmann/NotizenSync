# NotizenSync

**Deine privaten und geteilten Notizen – 100 % nativ, komplett offline-fähig und ohne Cloud-Server.**  
Inspiriert von Google Keep für **macOS**, **iOS (iPhone SE 2022)** und **Android (Google Pixel 9)** mit direkter, Ende-zu-Ende-verschlüsselter Synchronisation im heimischen WLAN.

---

## Warum NotizenSync? – Vorteile auf einen Blick

| Vorteil | Was das konkret bedeutet |
| :--- | :--- |
| **Kein Cloud-Server, keine Abos** | Alle Daten bleiben ausschließlich auf deinen eigenen Geräten (lokales SQLite mit FTS5 bzw. Room). Es existiert kein Backend, kein Tracking und kein Account-Zwang. |
| **Ende-zu-Ende-verschlüsselter LAN-Sync** | Kopplung per QR-Code oder NFC-Tag. Danach synchronisieren sich Geräte im gleichen WLAN automatisch über **X25519** (ephemere Sitzungsschlüssel), **HKDF-SHA256** und **ChaCha20-Poly1305** – inkl. Live-Anzeige der online befindlichen Geräte. |
| **Strikter Datenschutz (`PrivacyGuard`)** | Jede neue Notiz ist standardmäßig **Privat**. Eigene Geräte (`own`, z. B. MacBook ↔ Pixel 9) syncen alles; Partner-Geräte (`partner`, z. B. iPhone SE) erhalten ausschließlich explizit als **Geteilt** markierte Notizen und Bilder. |
| **100 % Nativer Code statt Web-Wrapper** | Keine Electron- oder Cross-Platform-Webviews: **Swift 6 + SwiftUI** (Apple) und **Kotlin + Jetpack Compose / Material 3** (Android) mit direkter System-Integration, Edge-to-Edge-Layout und niedrigem Akkuverbrauch. |
| **Intelligenter Hybrid-Merge ohne Datenverlust** | Gleichzeitige Änderungen an Checklisten werden per **Item-CRDT** (inkl. `sortOrder`) zusammengeführt; Textnotizen nutzen einen **3-Wege-Zeilen-Merge** mit Revisions-Historie und Diff-Viewer. |
| **Google-Keep-UX + sauberer Umzug** | Vertrautes Masonry-Kachel-Layout, 9 Keep-Farben (Light & Dark), Archiv & 30-Tage-Papierkorb, Bild-Anhänge (max. 1600 px JPEG + SHA-256-Delta-Sync), **Google Keep Takeout-Import** (`.zip`/Ordner) sowie portables **`.zip`-Backup**. |
| **Volle Kontrolle beim Schreiben** | Kein nerviges Hintergrund-Auto-Save während des Tippens – gespeichert wird bewusst per **Speichern** (`⌘S`) oder sauber beim Fokusverlust. |

---

## Einblicke in die getesteten Oberflächen

### macOS – Dreispaltige Ansicht mit Texteditor, Tags & Checklisten (Dark Mode)
<img src="docs/screenshots/macos-dark-editor.png" width="780" alt="NotizenSync macOS Dark Mode Editor mit Welcome-Notiz, Tags und Checkliste" />

### macOS – Google Keep Kachel-Layout & Live-LAN-Status (Light Mode)
<img src="docs/screenshots/macos-keep-light.png" width="780" alt="NotizenSync macOS Light Mode Keep-Kachel-Layout mit Live-LAN-Sync-Status" />

### Android (Google Pixel 9) – Synchronisierte Checkliste im Masonry-Board
<img src="docs/screenshots/android-pixel9-keep.png" width="300" alt="NotizenSync Android auf Google Pixel 9 mit synchronisierter Checkliste" />

*(Hinweis: Aus Datenschutzgründen zeigen die Screenshots ausschließlich Beispiel-Notizen ohne private Fotos.)*

---

## Funktionsumfang

- **Notizen & Checklisten:** Rich-Text/Markdown inkl. Vorschau sowie interaktive Checklisten mit einklappbarer *„Erledigt“*-Sektion, Umsortieren (`sortOrder`), *„Alle Häkchen entfernen“*, *„Erledigte löschen“* und Konvertierung `Textnotiz ↔ Checkliste`.
- **Organisation:** 9 synchronisierte Keep-Pastellfarben (Light & Dark), Anpinnen, Tags/Labels, Volltextsuche, Archiv und 30-Tage-Papierkorb mit Wiederherstellung.
- **Bild-Anhänge:** Import aus Fotomediathek, Kamera (Android) oder per Drag & Drop (macOS), lokale Skalierung auf max. `1600 px` (JPEG 80 %), Kachel-Vorschau, Vollbild-Lightbox und SHA-256-verifizierter Delta-Sync über das LAN.
- **Migration & Backup (Meilenstein 3):** Direkter Import von Google-Keep-Takeout-Archiven (`.zip` oder entpackter Ordner; startet standardmäßig als `Privat` mit Duplikatschutz) sowie plattformübergreifender `.zip`-Export/-Import aller Notizen und Bilder.

---

## Sicherheit & Protokoll

Die komplette Spezifikation von Wire-Framing, QR-/NFC-Kopplung, Kryptografie (Swift `CryptoKit` ↔ Kotlin `BouncyCastle`), Merge-Semantik und Backup-Format liegt in [spec/protocol.md](spec/protocol.md), die bytegenauen Testvektoren in [spec/test-vectors.json](spec/test-vectors.json).

---

## Projektstruktur

- [`apple/`](apple/) – Swift 6 / SwiftUI für macOS (`NotizenSyncMac`) und iOS (`NotizenSynciOS`) inkl. shared Core (`NotizenCore`) und [`apple/NotizenSync.xcodeproj`](apple/NotizenSync.xcodeproj)
- [`android/`](android/) – Kotlin / Jetpack Compose (Material 3), Room & BouncyCastle für Android
- [`spec/`](spec/) – Drahtprotokoll v2 (`protocol.md`) & kryptografische Cross-Plattform-Testvektoren (`test-vectors.json`)
- [`scripts/`](scripts/) – Hilfsskripte (u. a. einheitliche App-Icon-Generierung für macOS, iOS & Android)
- [`docs/screenshots/`](docs/screenshots/) – Verifizierte UI-Screenshots der macOS- und Android-Apps

---

## Tests & Builds

```bash
# Apple Core Tests (Swift 6 – 8/8 Conformance-, Merge-, Attachment- & Backup/Keep-Tests)
cd apple && swift test

# macOS App-Bundle bauen & signieren
./apple/scripts/build_macos_app.sh

# iOS-Simulator-Build (iPhone SE / NotizenSynciOS)
xcodebuild -project apple/NotizenSync.xcodeproj -scheme NotizenSynciOS \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build

# Android Unit-Tests (8/8 Tests) & Debug-APK
cd android && ./gradlew testDebugUnitTest assembleDebug
```
