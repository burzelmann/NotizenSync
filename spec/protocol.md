# NotizenSync Wire & Merge Protocol v2 (100 % Native)

## 1. Gerätekopplung (QR-Code & optional NFC-Tag)

URI-Format (UTF-8):
```text
notizensync://pair?v=2&id=<deviceId>&name=<urlencoded>&key=<b64url-32B>&ip=<ipv4>&port=<port>&exp=<epochMs>
```

- `v`: Protokollversion (`2`)
- `id`: Eindeutige Geräte-UUID
- `name`: Anzeigename (URL-kodiert)
- `key`: 32-Byte Zufallsschlüssel (Base64url ohne Padding `=`)
- `ip` / `port`: optionaler letzter LAN-Endpunkt (Standard-Listening-Port: `47831`)
- `exp`: Ablaufzeit in Millisekunden seit Unix-Epoche (z. B. `+ 300_000`)

---

## 2. TCP-Framing & Handshake

Jeder Frame über TCP beginnt mit einer **4-Byte Big-Endian uint32 Längenangabe**, gefolgt von `length` Payload-Bytes (max. 16 MiB).

### Phase 1: Plaintext `HELLO` / `ERROR`
Der Initiator sendet zuerst:
```json
{
  "kind": "HELLO",
  "deviceId": "<uuid>",
  "deviceName": "Pixel 9",
  "listeningPort": 47831,
  "ephemeralPubKey": "<b64url-32B-x25519>",
  "nonce": "<b64url-16B>",
  "proof": "<b64url-32B-hmac>"
}
```
Dabei gilt:
```text
proof = HMAC-SHA256(key = pairingSecretBytes, msg = utf8(deviceId) || ephemeralPubKeyBytes || nonceBytes)
```

Der Empfänger (Responder):
1. Prüft, ob `deviceId` bereits gekoppelt ist (`getPairedPeer`).
2. Falls nicht, prüft er einen aktiven QR-Code (`acceptPendingPairing`) mit gültiger Ablaufzeit und `proof`.
3. Bei gültigem `proof` wird `listeningPort` + Remote-IP gespeichert (`onPeerEndpointLearned`) und der eigene `HELLO` zurückgesendet.
4. Bei Fehler sendet er `{ "kind": "ERROR", "message": "..." }` und schließt nach kurzem Flush.

### Phase 2: Schlüsselaustausch & AEAD
Beide Seiten berechnen das X25519-Shared-Secret und leiten mit **HKDF-SHA256** (`salt = pairingSecretBytes`) zwei 32-Byte-Richtungsschlüssel ab:
- `i2rKey`: `HKDF-SHA256(ikm = sharedSecret, salt = pairingSecret, info = utf8("notizensync-v2-i2r"), len = 32)`
- `r2iKey`: `HKDF-SHA256(ikm = sharedSecret, salt = pairingSecret, info = utf8("notizensync-v2-r2i"), len = 32)`

Initiator nutzt `txKey = i2rKey`, `rxKey = r2iKey`; Responder umgekehrt.

Jede nachfolgende Nachricht wird mit **ChaCha20-Poly1305** verschlüsselt:
- 12-Byte-Nonce: `[0, 0, 0, 0, bigEndianUInt64(counter)]` (Counter beginnt je Richtung bei `0`)
- Frame-Bytes: `ciphertext || 16-byte Poly1305-tag` (kein zusätzliches AAD).

---

## 3. Verschlüsselte Sync-Nachrichten (`MANIFEST` → `UPDATES` → `ATTACHMENT_*` → `ACK`)

1. **`MANIFEST`:** Beide Seiten tauschen die Liste ihrer für diesen Peer freigegebenen Notizen aus (`PrivacyGuard`: Rolle `own` → `private` + `shared`; Rolle `partner` → nur `shared`):
   - `{ id, updatedAt, deletedAt, contentHash }`
2. **`UPDATES`:** Jede Seite sendet Notizen, die beim Peer fehlen oder neuer/geändert sind (`SyncNotePayload`):
   - `{ id, type, title, bodyText, checklist: [{ id, text, checked, sortOrder, indentLevel, updatedAt, deletedAt }], tags, visibility, color, isArchived, attachments: [{ id, sha256, mimeType, width, height, sizeBytes, createdAt, deletedAt }], createdAt, updatedAt, deletedAt, createdByDeviceId, createdByDeviceName }`
   - `indentLevel` (Default `0`): Einrückungstiefe pro Checklisten-Eintrag (`0` = Hauptebene, `1` = 1. Unterebene, `2` = 2. Unterebene).
   - Wichtig: `createdByDeviceId` und `createdByDeviceName` werden bei Erstellung gesetzt und beim Sync niemals überschrieben.
   - `color` (Default `"default"`): einer der 9 Google-Keep-Töne (`default`, `coral`, `peach`, `sand`, `sage`, `mint`, `fog`, `lavender`, `blossom`).
   - `isArchived` (Default `false`): kennzeichnet archivierte Notizen; `deletedAt != null` kennzeichnet Notizen im Papierkorb (lokale Bereinigung nach 30 Tagen; Wiederherstellung setzt `deletedAt = null` und erhöht `updatedAt`).
3. **Bild-Anhänge per SHA-256-Delta (`ATTACHMENT_REQUEST` → `ATTACHMENT_DATA` → `ATTACHMENT_DONE`):**
   - Nach `UPDATES` sendet jede Seite `ATTACHMENT_REQUEST { attachmentHashes: [sha256] }` für alle aktiven Bilder freigegebener Notizen, die lokal noch fehlen (komprimiert als JPEG max. `1600 px`, `80 %`).
   - Die Gegenstelle liefert nur Hashes aus, die laut `PrivacyGuard` für diesen Peer sichtbar sind (`ATTACHMENT_DATA { sha256, mimeType, dataBase64 }`), prüft der Empfänger über SHA-256 auf Integrität, und schließt mit `ATTACHMENT_DONE` ab.
4. **`ACK`:** Beide Seiten bestätigen den Erhalt und aktualisieren `peer_sync_state` (`base_body_text`, `last_synced_hash`, `last_synced_at`).

---

## 4. Hybrid-Merge

- **Checklisten (Item-CRDT):** Zusammenführung anhand der Item-`id`. Pro Eintrag gewinnt der höhere `updatedAt`-Zeitstempel (`deletedAt` inklusive). Gleichzeitiges Abhaken und Hinzufügen verschiedener Punkte auf mehreren Geräten bleibt 100 % erhalten.
- **Textnotizen (3-Wege-Zeilen-Merge):**
  - Hat nur eine Seite seit dem letzten Sync geändert → Übernahme ohne Konflikthinweis.
  - Haben **beide** Seiten seit dem gemeinsamen `baseBodyText` geändert → automatischer 3-Wege-Zeilen-Merge. Unabhängige Absätze werden sauber kombiniert; sich direkt überschneidende Zeilen bleiben beide verlustfrei erhalten. Zusätzlich wird der lokale Stand vor dem Merge als `pre_merge_local` in `note_revisions` gesichert und `hasUnseenMerge = true` gesetzt.

---

## 5. Portables Backup-Format (`.zip` v1) & Google-Keep-Import

- **Backup-`.zip`-Struktur (plattformübergreifend macOS / iOS / Android):**
  - `manifest.json`: `{ format: "notizensync-backup", version: 1, exportedAt, exportedByDeviceName, noteCount, attachmentCount }`
  - `notes.json`: Array von `BackupNoteEntry` (`id`, `type`, `title`, `bodyText`, `checklist`, `tags`, `visibility`, `color`, `isPinned`, `isArchived`, `attachments`, `createdAt`, `updatedAt`, `deletedAt`, `createdByDeviceId`, `createdByDeviceName`)
  - `attachments/<sha256>.jpg`: Alle aktiven komprimierten Bild-Anhänge (bei Re-Import über SHA-256 verifiziert).
- **Google Keep Takeout-Import (`.zip` oder entpackter `Takeout/Keep`-Ordner):**
  - Parst alle Keep-`.json`-Dateien inkl. `listContent` (Checklisten mit `sortOrder`), `textContent` + `annotations` (Web-Links), `labels` (Tags), Keep-Farben (`DEFAULT`/`WHITE`, `RED`/`CORAL`, `ORANGE`/`PEACH`, `YELLOW`/`SAND`, `GREEN`/`SAGE`, `TEAL`/`MINT`, `BLUE`/`CERULEAN`/`DARK_BLUE`/`GRAY`, `PURPLE`/`LAVENDER`, `PINK`/`BROWN`), `isPinned`, `isArchived`, `isTrashed` sowie verknüpfte Bilder (`attachments`).
  - Importierte Notizen starten aus Datenschutzgründen immer mit **`visibility: "private"`** und deterministischer ID (wiederholtes Importieren desselben Takeout-Exports überspringt Duplikate).
