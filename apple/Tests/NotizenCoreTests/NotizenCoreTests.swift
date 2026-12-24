import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Network
import UniformTypeIdentifiers
import XCTest
@testable import NotizenCore

private struct TestVectors: Decodable {
    let pairingSecretB64u: String
    let alicePrivB64u: String
    let alicePubB64u: String
    let bobPrivB64u: String
    let bobPubB64u: String
    let sharedSecretB64u: String
    let i2rKeyB64u: String
    let r2iKeyB64u: String
    let deviceId: String
    let helloNonceB64u: String
    let helloProofB64u: String
    let counter: UInt64
    let aeadNonceB64u: String
    let plaintextUtf8: String
    let ciphertextWithTagB64u: String
}

private final class InMemoryStorageAdapter: SyncStorageAdapter, @unchecked Sendable {
    let identity: DeviceIdentity
    let db: NotesDatabase
    let store: PeerStore
    let attachments: AttachmentStore
    var pendingPairing: (secret: String, role: PeerRole, expiresAt: Int64)?
    var listeningPort: Int = 47831

    init(deviceId: String, deviceName: String) throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("notizensync-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.identity = DeviceIdentity(deviceId: deviceId, deviceName: deviceName)
        self.db = try NotesDatabase(path: dir.appendingPathComponent("test.sqlite").path)
        self.store = PeerStore(
            fallbackUrl: dir.appendingPathComponent("peers.json"),
            defaultDeviceName: deviceName,
            useKeychain: false
        )
        self.attachments = AttachmentStore(directory: dir.appendingPathComponent("attachments", isDirectory: true))
    }

    func getDeviceIdentity() -> DeviceIdentity { identity }
    func getPairedPeer(deviceId: String) -> PairedPeer? { store.getPeer(deviceId: deviceId) }
    func getListeningPort() -> Int? { listeningPort }
    func onPeerEndpointLearned(peerId: String, listeningPort: Int) {
        store.updatePeerEndpoint(deviceId: peerId, host: "127.0.0.1", port: listeningPort)
    }

    func acceptPendingPairing(deviceId: String, deviceName: String, verify: (String) -> Bool) -> PairedPeer? {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        guard let pending = pendingPairing, pending.expiresAt >= now, verify(pending.secret) else {
            return nil
        }
        let peer = PairedPeer(
            deviceId: deviceId,
            name: deviceName,
            role: pending.role,
            pairingSecret: pending.secret,
            pairedAt: now
        )
        store.upsertPeer(peer)
        pendingPairing = nil
        return peer
    }

    func listAllNotesIncludingDeleted() throws -> [NoteRecord] {
        try db.listAllNotesIncludingDeleted()
    }

    func getPeerBaseline(peerId: String, noteId: String) throws -> PeerSyncBaseline? {
        try db.getPeerBaseline(peerId: peerId, noteId: noteId)
    }

    func setPeerBaseline(peerId: String, noteId: String, baseBodyText: String, lastSyncedHash: String, syncedAt: Int64) throws {
        try db.setPeerBaseline(peerId: peerId, noteId: noteId, baseBodyText: baseBodyText, lastSyncedHash: lastSyncedHash, syncedAt: syncedAt)
    }

    func applySyncedNote(_ note: NoteRecord, revisions: [NoteRevision]) throws {
        try db.applySyncedNote(note, revisions: revisions)
    }

    func updatePeerLastSynced(deviceId: String, syncedAt: Int64) {
        store.updatePeerLastSynced(deviceId: deviceId, syncedAt: syncedAt)
    }

    func hasAttachment(sha256: String) -> Bool {
        attachments.hasAttachment(sha256: sha256)
    }

    func readAttachment(sha256: String) -> Data? {
        attachments.readAttachment(sha256: sha256)
    }

    func saveAttachment(sha256: String, mimeType: String, data: Data) throws {
        try attachments.saveRawAttachment(sha256: sha256, data: data)
    }
}

private final class PipeStream: ByteStream, @unchecked Sendable {
    weak var peer: PipeStream?
    private let queue = DispatchQueue(label: "pipe.stream")
    private var onData: (@Sendable (Data) -> Void)?
    private var onClose: (@Sendable (Error?) -> Void)?
    private var pendingChunks: [Data] = []
    private var closed = false

    static func makePair() -> (PipeStream, PipeStream) {
        let a = PipeStream()
        let b = PipeStream()
        a.peer = b
        b.peer = a
        return (a, b)
    }

    func setHandlers(onData: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void) {
        queue.async {
            self.onData = onData
            self.onClose = onClose
            let buffered = self.pendingChunks
            self.pendingChunks.removeAll()
            for chunk in buffered {
                onData(chunk)
            }
            if self.closed {
                onClose(nil)
            }
        }
    }

    func send(_ data: Data) {
        guard let target = peer else { return }
        target.queue.async {
            guard !target.closed else { return }
            if let handler = target.onData {
                handler(data)
            } else {
                target.pendingChunks.append(data)
            }
        }
    }

    func close() {
        queue.async {
            guard !self.closed else { return }
            self.closed = true
            self.onClose?(nil)
        }
        if let target = peer {
            target.queue.async {
                guard !target.closed else { return }
                target.closed = true
                target.onClose?(nil)
            }
        }
    }
}

final class NotizenCoreTests: XCTestCase {
    func testConformanceWithSharedCryptoVectors() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // NotizenCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // apple
            .deletingLastPathComponent() // NotizenApp
        let vectorUrl = root.appendingPathComponent("spec/test-vectors.json")
        let data = try Data(contentsOf: vectorUrl)
        let v = try JSONDecoder().decode(TestVectors.self, from: data)

        let alicePrivData = try XCTUnwrap(SyncCrypto.fromBase64Url(v.alicePrivB64u))
        let bobPubData = try XCTUnwrap(SyncCrypto.fromBase64Url(v.bobPubB64u))
        let alicePriv = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: alicePrivData)
        XCTAssertEqual(SyncCrypto.toBase64Url(alicePriv.publicKey.rawRepresentation), v.alicePubB64u)

        let keys = try SyncCrypto.deriveSessionKeys(
            ownPrivateKey: alicePriv,
            peerPublicKeyRaw: bobPubData,
            pairingSecretBase64Url: v.pairingSecretB64u,
            isInitiator: true
        )
        let txBytes = keys.txKey.withUnsafeBytes { Data($0) }
        let rxBytes = keys.rxKey.withUnsafeBytes { Data($0) }
        XCTAssertEqual(SyncCrypto.toBase64Url(txBytes), v.i2rKeyB64u)
        XCTAssertEqual(SyncCrypto.toBase64Url(rxBytes), v.r2iKeyB64u)

        let nonceData = try XCTUnwrap(SyncCrypto.fromBase64Url(v.helloNonceB64u))
        let proof = try SyncCrypto.computeHandshakeProof(
            pairingSecretBase64Url: v.pairingSecretB64u,
            deviceId: v.deviceId,
            ephemeralPubKey: alicePriv.publicKey.rawRepresentation,
            nonce: nonceData
        )
        XCTAssertEqual(SyncCrypto.toBase64Url(proof), v.helloProofB64u)

        let combined = try XCTUnwrap(SyncCrypto.fromBase64Url(v.ciphertextWithTagB64u))
        let decoded = try SyncCrypto.decryptFrame(key: keys.txKey, counter: v.counter, combined: combined, as: [String: String].self)
        XCTAssertEqual(decoded["type"], "ACK")
    }

    func testPrivacyGuardRoles() {
        XCTAssertTrue(PrivacyGuard.canSync(visibility: .private, to: .own))
        XCTAssertTrue(PrivacyGuard.canSync(visibility: .shared, to: .own))
        XCTAssertFalse(PrivacyGuard.canSync(visibility: .private, to: .partner))
        XCTAssertTrue(PrivacyGuard.canSync(visibility: .shared, to: .partner))
    }

    func testHybridMergeChecklistsAndText() {
        let base = NoteRecord(
            id: "n1",
            type: .text,
            title: "Plan",
            bodyText: "Zeile 1\nZeile 2\nZeile 3",
            visibility: .shared,
            createdAt: 1000,
            updatedAt: 1000,
            createdByDeviceId: "pixel-9",
            createdByDeviceName: "Pixel 9"
        )

        var local = base
        local.bodyText = "Zeile 1 (Mac)\nZeile 2\nZeile 3"
        local.updatedAt = 2000

        var remote = SyncNotePayload(from: base)
        remote.bodyText = "Zeile 1\nZeile 2\nZeile 3 (iPhone)"
        remote.updatedAt = 2100

        let outcome = HybridMerge.mergeRemoteNote(
            existing: local,
            remote: remote,
            lastSyncedAt: 1000,
            baseBodyText: base.bodyText,
            peerName: "iPhone SE"
        )
        XCTAssertTrue(outcome.hadConcurrentConflict)
        XCTAssertEqual(outcome.revisions.count, 2)
        XCTAssertTrue(outcome.mergedNote.bodyText.contains("Zeile 1 (Mac)"))
        XCTAssertTrue(outcome.mergedNote.bodyText.contains("Zeile 3 (iPhone)"))
        XCTAssertEqual(outcome.mergedNote.createdByDeviceName, "Pixel 9")

        // Checklist simultaneous edits
        let cLocal = [
            ChecklistItem(id: "1", text: "Milch", checked: true, updatedAt: 2000),
            ChecklistItem(id: "2", text: "Brot", checked: false, updatedAt: 1000),
            ChecklistItem(id: "3", text: "Äpfel", checked: false, updatedAt: 2000),
        ]
        let cRemote = [
            ChecklistItem(id: "1", text: "Milch", checked: false, updatedAt: 1000),
            ChecklistItem(id: "2", text: "Brot", checked: true, updatedAt: 2100),
            ChecklistItem(id: "4", text: "Käse", checked: false, updatedAt: 2100),
        ]
        let mergedList = HybridMerge.mergeChecklists(local: cLocal, remote: cRemote)
        XCTAssertEqual(mergedList.first(where: { $0.id == "1" })?.checked, true)
        XCTAssertEqual(mergedList.first(where: { $0.id == "2" })?.checked, true)
        XCTAssertTrue(mergedList.contains(where: { $0.text == "Äpfel" }))
        XCTAssertTrue(mergedList.contains(where: { $0.text == "Käse" }))
    }

    func testEndToEndThreeDeviceSyncAndOneWayPairing() async throws {
        let mac = try InMemoryStorageAdapter(deviceId: "mac-1", deviceName: "MacBook Thomas")
        let pixel = try InMemoryStorageAdapter(deviceId: "pixel-1", deviceName: "Pixel 9")
        let iphone = try InMemoryStorageAdapter(deviceId: "iphone-1", deviceName: "iPhone SE")

        // 1. One-way QR pairing MacBook -> Pixel 9
        let secretPM = SyncCrypto.generatePairingSecret()
        mac.pendingPairing = (secretPM, .own, Int64(Date().timeIntervalSince1970 * 1000) + 60_000)
        pixel.store.upsertPeer(PairedPeer(deviceId: mac.identity.deviceId, name: mac.identity.deviceName, role: .own, pairingSecret: secretPM))

        _ = try pixel.db.createNote(
            type: .text,
            title: "Geheim Pixel",
            bodyText: "Nur meine Geräte",
            visibility: .private,
            creator: pixel.identity
        )
        _ = try pixel.db.createNote(
            type: .checklist,
            title: "Einkauf",
            checklist: [ChecklistItem(id: "i1", text: "Kaffee", checked: false)],
            visibility: .shared,
            creator: pixel.identity
        )

        let (s1, s2) = PipeStream.makePair()
        async let r1 = SyncProtocol.runSession(stream: s1, storage: pixel, isInitiator: true, expectedPeerId: mac.identity.deviceId)
        async let r2 = SyncProtocol.runSession(stream: s2, storage: mac, isInitiator: false)
        _ = try await (r1, r2)

        XCTAssertNotNil(mac.store.getPeer(deviceId: pixel.identity.deviceId))
        let macNotes = try mac.db.listNotes()
        XCTAssertEqual(macNotes.count, 2)
        XCTAssertTrue(macNotes.contains(where: { $0.title == "Geheim Pixel" && $0.createdByDeviceName == "Pixel 9" }))

        // 2. MacBook <-> iPhone SE (partner): private note MUST NOT leak
        let secretMI = SyncCrypto.generatePairingSecret()
        mac.store.upsertPeer(PairedPeer(deviceId: iphone.identity.deviceId, name: iphone.identity.deviceName, role: .partner, pairingSecret: secretMI))
        iphone.store.upsertPeer(PairedPeer(deviceId: mac.identity.deviceId, name: mac.identity.deviceName, role: .partner, pairingSecret: secretMI))

        let (s3, s4) = PipeStream.makePair()
        async let r3 = SyncProtocol.runSession(stream: s3, storage: mac, isInitiator: true, expectedPeerId: iphone.identity.deviceId)
        async let r4 = SyncProtocol.runSession(stream: s4, storage: iphone, isInitiator: false)
        _ = try await (r3, r4)

        let iphoneNotes = try iphone.db.listNotes()
        XCTAssertEqual(iphoneNotes.count, 1)
        XCTAssertEqual(iphoneNotes.first?.title, "Einkauf")
        XCTAssertEqual(iphoneNotes.first?.createdByDeviceName, "Pixel 9")
    }

    func testKeepFeaturesColorArchiveTrashAndSortOrder() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("notizensync-keep-\(UUID().uuidString)", isDirectory: true)
        let db = try NotesDatabase(path: dir.appendingPathComponent("keep.sqlite").path)
        let me = DeviceIdentity(deviceId: "mac-1", deviceName: "MacBook")

        let created = try db.createNote(
            type: .checklist,
            title: "Packliste",
            checklist: [
                ChecklistItem(id: "i1", text: "Zelt", sortOrder: 10),
                ChecklistItem(id: "i2", text: "Schlafsack", sortOrder: 20),
            ],
            color: .sage,
            creator: me
        )
        XCTAssertEqual(created.color, .sage)
        XCTAssertEqual(try db.listNotes(filter: NoteFilter(scope: .active)).count, 1)

        // Archive hides from active, keeps in archived
        _ = try db.setArchived(id: created.id, archived: true)
        XCTAssertEqual(try db.listNotes(filter: NoteFilter(scope: .active)).count, 0)
        XCTAssertEqual(try db.listNotes(filter: NoteFilter(scope: .archived)).count, 1)

        // Trash & Restore
        try db.deleteNote(id: created.id)
        XCTAssertEqual(try db.listNotes(filter: NoteFilter(scope: .archived)).count, 0)
        XCTAssertEqual(try db.listNotes(filter: NoteFilter(scope: .trash)).count, 1)
        _ = try db.restoreFromTrash(id: created.id)
        XCTAssertEqual(try db.listNotes(filter: NoteFilter(scope: .trash)).count, 0)
        XCTAssertEqual(try db.listNotes(filter: NoteFilter(scope: .archived)).count, 1)

        // 30-day expired trash purge
        let oldNow = Int64(Date().timeIntervalSince1970 * 1000)
        try db.deleteNote(id: created.id)
        try db.purgeExpiredTrash(olderThanDays: 30, nowMs: oldNow + 31 * 24 * 60 * 60 * 1000)
        XCTAssertEqual(try db.listNotes(filter: NoteFilter(scope: .trash)).count, 0)

        // Checklists sortOrder CRDT merge
        let merged = HybridMerge.mergeChecklists(
            local: [ChecklistItem(id: "b", text: "Zwei", sortOrder: 20, updatedAt: 100)],
            remote: [ChecklistItem(id: "a", text: "Eins", sortOrder: 10, updatedAt: 200)]
        )
        XCTAssertEqual(merged.map(\.id), ["a", "b"])

        // Converting text <-> checklist syncs cleanly
        let localText = NoteRecord(id: "conv-1", type: .text, title: "Speiseplan", updatedAt: 100)
        let remoteChecklist = NoteRecord(
            id: "conv-1",
            type: .checklist,
            title: "Speiseplan",
            checklist: [ChecklistItem(id: "f1", text: "Fajita", sortOrder: 10, updatedAt: 200)],
            updatedAt: 200
        )
        let convOutcome = HybridMerge.mergeRemoteNote(
            existing: localText,
            remote: SyncNotePayload(from: remoteChecklist),
            lastSyncedAt: 50,
            baseBodyText: "",
            peerName: "MacBook"
        )
        XCTAssertEqual(convOutcome.mergedNote.type, .checklist)
        XCTAssertEqual(convOutcome.mergedNote.checklist.map(\.text), ["Fajita"])
    }

    func testAttachmentCompressionDeltaSyncAndPrivacy() async throws {
        let mac = try InMemoryStorageAdapter(deviceId: "mac-att", deviceName: "MacBook")
        let pixel = try InMemoryStorageAdapter(deviceId: "pixel-att", deviceName: "Pixel 9")
        let iphone = try InMemoryStorageAdapter(deviceId: "iphone-att", deviceName: "iPhone SE")

        let secretMP = SyncCrypto.generatePairingSecret()
        let secretPI = SyncCrypto.generatePairingSecret()
        mac.store.upsertPeer(PairedPeer(deviceId: "pixel-att", name: "Pixel 9", role: .own, pairingSecret: secretMP))
        pixel.store.upsertPeer(PairedPeer(deviceId: "mac-att", name: "MacBook", role: .own, pairingSecret: secretMP))
        pixel.store.upsertPeer(PairedPeer(deviceId: "iphone-att", name: "iPhone SE", role: .partner, pairingSecret: secretPI))
        iphone.store.upsertPeer(PairedPeer(deviceId: "pixel-att", name: "Pixel 9", role: .partner, pairingSecret: secretPI))

        let rawSharedPng = try makeTestPng(width: 2400, height: 1200, red: 0.9, green: 0.3, blue: 0.2)
        let rawPrivatePng = try makeTestPng(width: 800, height: 600, red: 0.1, green: 0.4, blue: 0.8)
        let attShared = try mac.attachments.importImageData(rawSharedPng)
        let attPrivate = try mac.attachments.importImageData(rawPrivatePng)
        XCTAssertEqual(attShared.width, 1600)
        XCTAssertEqual(attShared.height, 800)

        var sharedNote = try mac.db.createNote(type: .text, title: "Beleg", visibility: .shared, creator: mac.identity)
        sharedNote.attachments = [attShared]
        try mac.db.saveNote(sharedNote)

        var privNote = try mac.db.createNote(type: .text, title: "Passfoto", visibility: .private, creator: mac.identity)
        privNote.attachments = [attPrivate]
        try mac.db.saveNote(privNote)

        // MacBook <-> Pixel (OWN) gets both attachments
        let (s1, s2) = PipeStream.makePair()
        async let r1 = SyncProtocol.runSession(stream: s1, storage: pixel, isInitiator: true, expectedPeerId: "mac-att")
        async let r2 = SyncProtocol.runSession(stream: s2, storage: mac, isInitiator: false)
        _ = try await (r1, r2)
        XCTAssertTrue(pixel.attachments.hasAttachment(sha256: attShared.sha256))
        XCTAssertTrue(pixel.attachments.hasAttachment(sha256: attPrivate.sha256))

        // Pixel <-> iPhone (PARTNER) gets ONLY shared attachment
        let (s3, s4) = PipeStream.makePair()
        async let r3 = SyncProtocol.runSession(stream: s3, storage: iphone, isInitiator: true, expectedPeerId: "pixel-att")
        async let r4 = SyncProtocol.runSession(stream: s4, storage: pixel, isInitiator: false)
        _ = try await (r3, r4)
        XCTAssertTrue(iphone.attachments.hasAttachment(sha256: attShared.sha256))
        XCTAssertFalse(iphone.attachments.hasAttachment(sha256: attPrivate.sha256))
    }

    func testPortableBackupZipExportAndImportRoundTrip() throws {
        let dir1 = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("notizensync-bkp1-\(UUID().uuidString)", isDirectory: true)
        let db1 = try NotesDatabase(path: dir1.appendingPathComponent("db1.sqlite").path)
        let attStore1 = AttachmentStore(directory: dir1.appendingPathComponent("att1", isDirectory: true))
        let me = DeviceIdentity(deviceId: "mac-bkp", deviceName: "MacBook Pro")

        let imgPng = try makeTestPng(width: 900, height: 600, red: 0.2, green: 0.7, blue: 0.4)
        let att = try attStore1.importImageData(imgPng)

        var note1 = try db1.createNote(
            type: .text,
            title: "Rezept",
            bodyText: "Pfannkuchen mit Blaubeeren",
            tags: ["kochen"],
            visibility: .shared,
            color: .peach,
            isPinned: true,
            creator: me
        )
        note1.attachments = [att]
        try db1.saveNote(note1)

        let note2 = try db1.createNote(
            type: .checklist,
            title: "Baumarkt",
            checklist: [
                ChecklistItem(id: "c1", text: "Dübel", checked: false, sortOrder: 10),
                ChecklistItem(id: "c2", text: "Schrauben", checked: true, sortOrder: 20),
            ],
            visibility: .private,
            color: .sage,
            isArchived: true,
            creator: me
        )

        let (zipData, manifest) = try BackupArchiveManager.exportBackupZip(
            db: db1,
            attachmentStore: attStore1,
            deviceName: "MacBook Pro"
        )
        XCTAssertEqual(manifest.format, "notizensync-backup")
        XCTAssertEqual(manifest.noteCount, 2)
        XCTAssertEqual(manifest.attachmentCount, 1)

        // Restore into clean DB + AttachmentStore
        let dir2 = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("notizensync-bkp2-\(UUID().uuidString)", isDirectory: true)
        let db2 = try NotesDatabase(path: dir2.appendingPathComponent("db2.sqlite").path)
        let attStore2 = AttachmentStore(directory: dir2.appendingPathComponent("att2", isDirectory: true))

        let summary = try BackupArchiveManager.importBackupZip(zipData, db: db2, attachmentStore: attStore2)
        XCTAssertEqual(summary.importedNotes, 2)
        XCTAssertEqual(summary.updatedNotes, 0)
        XCTAssertEqual(summary.skippedNotes, 0)
        XCTAssertEqual(summary.importedAttachments, 1)
        XCTAssertTrue(attStore2.hasAttachment(sha256: att.sha256))
        XCTAssertEqual(attStore2.readAttachment(sha256: att.sha256), attStore1.readAttachment(sha256: att.sha256))

        let restored1 = try XCTUnwrap(db2.getNote(id: note1.id))
        XCTAssertEqual(restored1.color, .peach)
        XCTAssertTrue(restored1.isPinned)
        XCTAssertEqual(restored1.visibility, .shared)
        XCTAssertEqual(restored1.attachments.map(\.sha256), [att.sha256])

        let restored2 = try XCTUnwrap(db2.getNote(id: note2.id))
        XCTAssertTrue(restored2.isArchived)
        XCTAssertEqual(restored2.checklist.count, 2)

        // Second import skips existing unchanged notes
        let summaryAgain = try BackupArchiveManager.importBackupZip(zipData, db: db2, attachmentStore: attStore2)
        XCTAssertEqual(summaryAgain.importedNotes, 0)
        XCTAssertEqual(summaryAgain.skippedNotes, 2)
    }

    func testGoogleKeepTakeoutZipImport() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("notizensync-keep-import-\(UUID().uuidString)", isDirectory: true)
        let db = try NotesDatabase(path: dir.appendingPathComponent("keep_imp.sqlite").path)
        let attStore = AttachmentStore(directory: dir.appendingPathComponent("att", isDirectory: true))

        let sampleImg = try makeTestPng(width: 2000, height: 1000, red: 0.8, green: 0.6, blue: 0.1)
        let checklistJson = """
        {
          "color": "YELLOW",
          "isTrashed": false,
          "isPinned": true,
          "isArchived": false,
          "listContent": [
            { "text": "Kaffee", "isChecked": false },
            { "text": "Milch", "isChecked": true }
          ],
          "title": "Wocheneinkauf",
          "userEditedTimestampUsec": 1730000000000000,
          "createdTimestampUsec": 1729990000000000,
          "labels": [ { "name": "Haushalt" } ]
        }
        """.data(using: .utf8)!

        let photoTextJson = """
        {
          "color": "TEAL",
          "isTrashed": false,
          "isPinned": false,
          "isArchived": false,
          "textContent": "Sonnenuntergang am Niederrhein",
          "title": "Ausflug",
          "attachments": [
            { "filePath": "123456.jpeg", "mimetype": "image/jpeg" }
          ],
          "annotations": [
            { "title": "Tourinfos", "url": "https://example.org/tour" }
          ],
          "userEditedTimestampUsec": 1730000500000000,
          "createdTimestampUsec": 1730000100000000
        }
        """.data(using: .utf8)!

        let archivedTrashedJson = """
        {
          "color": "GRAY",
          "isTrashed": true,
          "isPinned": true,
          "isArchived": true,
          "textContent": "Alter Zettel",
          "title": "Gelöscht",
          "userEditedTimestampUsec": 1730000900000000,
          "createdTimestampUsec": 1730000800000000
        }
        """.data(using: .utf8)!

        let zipData = try MiniZip.createArchive(entries: [
            ZipEntry(path: "Takeout/Keep/Wocheneinkauf.json", data: checklistJson),
            ZipEntry(path: "Takeout/Keep/Ausflug.json", data: photoTextJson),
            ZipEntry(path: "Takeout/Keep/123456.jpg", data: sampleImg),
            ZipEntry(path: "Takeout/Keep/Geloescht.json", data: archivedTrashedJson),
        ])

        let summary = try GoogleKeepImporter.importFromZipData(zipData, db: db, attachmentStore: attStore)
        XCTAssertEqual(summary.importedNotes, 3)
        XCTAssertEqual(summary.checklistCount, 1)
        XCTAssertEqual(summary.importedAttachments, 1)

        let all = try db.listAllNotesIncludingDeleted()
        XCTAssertEqual(all.count, 3)
        XCTAssertTrue(all.allSatisfy { $0.visibility == .private })
        XCTAssertTrue(all.allSatisfy { $0.createdByDeviceName == "Google Keep" })

        let einkauf = try XCTUnwrap(all.first(where: { $0.title == "Wocheneinkauf" }))
        XCTAssertEqual(einkauf.type, .checklist)
        XCTAssertEqual(einkauf.color, .sand)
        XCTAssertTrue(einkauf.isPinned)
        XCTAssertEqual(einkauf.tags, ["Haushalt"])
        XCTAssertEqual(einkauf.checklist.map(\.sortOrder), [10, 20])
        XCTAssertEqual(einkauf.checklist.map(\.checked), [false, true])

        let ausflug = try XCTUnwrap(all.first(where: { $0.title == "Ausflug" }))
        XCTAssertEqual(ausflug.color, .mint)
        XCTAssertTrue(ausflug.bodyText.contains("https://example.org/tour"))
        XCTAssertEqual(ausflug.attachments.count, 1)
        XCTAssertEqual(ausflug.attachments.first?.width, 1600)

        let trashed = try XCTUnwrap(all.first(where: { $0.title == "Gelöscht" }))
        XCTAssertTrue(trashed.isArchived)
        XCTAssertNotNil(trashed.deletedAt)
        XCTAssertFalse(trashed.isPinned)

        // Idempotent re-import skips already imported Keep notes
        let second = try GoogleKeepImporter.importFromZipData(zipData, db: db, attachmentStore: attStore)
        XCTAssertEqual(second.importedNotes, 0)
        XCTAssertEqual(second.skippedNotes, 3)
    }

    func testChecklistIndentationSubtreeMoveAndParentToggle() throws {
        // Legacy JSON without indentLevel decodes as 0
        let legacyData = #"{"id":"leg-1","text":"Alt","checked":false,"sortOrder":10,"updatedAt":100}"#.data(using: .utf8)!
        let legacyItem = try JSONDecoder().decode(ChecklistItem.self, from: legacyData)
        XCTAssertEqual(legacyItem.indentLevel, 0)

        var items = [
            ChecklistItem(id: "a", text: "A", sortOrder: 10, indentLevel: 0, updatedAt: 100),
            ChecklistItem(id: "a1", text: "A1", sortOrder: 20, indentLevel: 0, updatedAt: 100),
            ChecklistItem(id: "a2", text: "A2", sortOrder: 30, indentLevel: 0, updatedAt: 100),
            ChecklistItem(id: "b", text: "B", sortOrder: 40, indentLevel: 0, updatedAt: 100),
            ChecklistItem(id: "b1", text: "B1", sortOrder: 50, indentLevel: 0, updatedAt: 100),
        ]

        // First item cannot indent; second can indent to 1; third to 2
        XCTAssertFalse(ChecklistTree.canIndent(in: items, index: 0))
        XCTAssertTrue(ChecklistTree.canIndent(in: items, index: 1))
        items = ChecklistTree.adjustIndent(in: items, index: 1, delta: 1, now: 200)
        XCTAssertEqual(items[1].indentLevel, 1)
        items = ChecklistTree.adjustIndent(in: items, index: 2, delta: 1, now: 200)
        items = ChecklistTree.adjustIndent(in: items, index: 2, delta: 1, now: 200)
        XCTAssertEqual(items[2].indentLevel, 2)
        XCTAssertFalse(ChecklistTree.canIndent(in: items, index: 2)) // max depth 2
        items = ChecklistTree.adjustIndent(in: items, index: 4, delta: 1, now: 200)
        XCTAssertEqual(items[4].indentLevel, 1)

        // Subtree move: move A [a, a1, a2] down past B [b, b1]
        XCTAssertTrue(ChecklistTree.canMove(in: items, index: 0, delta: 1))
        let movedDown = ChecklistTree.moveSubtree(in: items, index: 0, delta: 1, now: 300)
        XCTAssertEqual(movedDown.map(\.id), ["b", "b1", "a", "a1", "a2"])
        XCTAssertEqual(movedDown.map(\.indentLevel), [0, 1, 0, 1, 2])

        // Move [a, a1, a2] back up past [b, b1]
        let movedUp = ChecklistTree.moveSubtree(in: movedDown, index: 2, delta: -1, now: 400)
        XCTAssertEqual(movedUp.map(\.id), ["a", "a1", "a2", "b", "b1"])

        // Drag & Drop moveSubtree(fromIndex:toIndex:)
        let draggedDown = ChecklistTree.moveSubtree(in: movedUp, fromIndex: 0, toIndex: 3, now: 420)
        XCTAssertEqual(draggedDown.map(\.id), ["b", "b1", "a", "a1", "a2"])
        XCTAssertEqual(draggedDown.map(\.indentLevel), [0, 1, 0, 1, 2])
        let draggedIntoOwnChild = ChecklistTree.moveSubtree(in: movedUp, fromIndex: 0, toIndex: 1, now: 430)
        XCTAssertEqual(draggedIntoOwnChild.map(\.id), ["a", "a1", "a2", "b", "b1"])
        let draggedUp = ChecklistTree.moveSubtree(in: draggedDown, fromIndex: 2, toIndex: 0, now: 440)
        XCTAssertEqual(draggedUp.map(\.id), ["a", "a1", "a2", "b", "b1"])
        let childToTop = ChecklistTree.moveSubtree(in: movedUp, fromIndex: 4, toIndex: 0, now: 450)
        XCTAssertEqual(childToTop.map(\.id), ["b1", "a", "a1", "a2", "b"])
        XCTAssertEqual(childToTop.first?.indentLevel, 0)

        // Checking parent A auto-checks A1 and A2; unchecking A unchecks them
        let checkedA = ChecklistTree.toggleChecked(in: movedUp, id: "a", now: 500)
        XCTAssertEqual(checkedA.filter(\.checked).map(\.id), ["a", "a1", "a2"])
        let uncheckedA = ChecklistTree.toggleChecked(in: checkedA, id: "a", now: 600)
        XCTAssertTrue(uncheckedA.allSatisfy { !$0.checked })

        // Sync hash & CRDT preserve indentLevel
        let n0 = NoteRecord(id: "h1", type: .checklist, checklist: [ChecklistItem(id: "x", text: "X", indentLevel: 0, updatedAt: 10)])
        let n2 = NoteRecord(id: "h1", type: .checklist, checklist: [ChecklistItem(id: "x", text: "X", indentLevel: 2, updatedAt: 20)])
        XCTAssertNotEqual(SyncNotePayload(from: n0).contentHash(), SyncNotePayload(from: n2).contentHash())
        let merged = HybridMerge.mergeChecklists(local: n0.checklist, remote: n2.checklist)
        XCTAssertEqual(merged.first?.indentLevel, 2)
    }

    private func makeTestPng(width: Int, height: Int, red: CGFloat, green: CGFloat, blue: CGFloat) throws -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let img = ctx.makeImage()!
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }
}
