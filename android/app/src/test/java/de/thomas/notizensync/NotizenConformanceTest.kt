package de.thomas.notizensync

import de.thomas.notizensync.core.ChecklistItem
import de.thomas.notizensync.core.ChecklistTree
import de.thomas.notizensync.core.DeviceIdentity
import de.thomas.notizensync.core.HybridMerge
import de.thomas.notizensync.core.NoteAttachment
import de.thomas.notizensync.core.NoteColor
import de.thomas.notizensync.core.NoteRecord
import de.thomas.notizensync.core.NoteRevision
import de.thomas.notizensync.core.NoteType
import de.thomas.notizensync.core.NoteVisibility
import de.thomas.notizensync.core.PairedPeer
import de.thomas.notizensync.core.PeerRole
import de.thomas.notizensync.core.PrivacyGuard
import de.thomas.notizensync.core.RevisionKind
import de.thomas.notizensync.core.SyncNotePayload
import de.thomas.notizensync.crypto.SyncCrypto
import de.thomas.notizensync.data.AttachmentStore
import de.thomas.notizensync.data.BackupArchiveManager
import de.thomas.notizensync.data.BackupNotesStore
import de.thomas.notizensync.data.GoogleKeepImporter
import de.thomas.notizensync.data.PeerSyncBaseline
import de.thomas.notizensync.sync.SyncProtocol
import de.thomas.notizensync.sync.SyncStorageAdapter
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import org.bouncycastle.crypto.params.X25519PrivateKeyParameters
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

@Serializable
private data class CryptoTestVectors(
    val pairingSecretB64u: String,
    val alicePrivB64u: String,
    val alicePubB64u: String,
    val bobPrivB64u: String,
    val bobPubB64u: String,
    val sharedSecretB64u: String,
    val i2rKeyB64u: String,
    val r2iKeyB64u: String,
    val deviceId: String,
    val helloNonceB64u: String,
    val helloProofB64u: String,
    val counter: Long,
    val aeadNonceB64u: String,
    val plaintextUtf8: String,
    val ciphertextWithTagB64u: String
)

private class InMemorySyncStorage(
    private val identity: DeviceIdentity,
    var pendingSecret: String? = null,
    var pendingRole: PeerRole = PeerRole.OWN
) : SyncStorageAdapter {
    val notes = ConcurrentHashMap<String, NoteRecord>()
    val peers = ConcurrentHashMap<String, PairedPeer>()
    val baselines = ConcurrentHashMap<String, PeerSyncBaseline>()
    val revisions = mutableListOf<NoteRevision>()
    val attachmentDir = File(System.getProperty("java.io.tmpdir"), "notizen-att-${java.util.UUID.randomUUID()}")
    val attachmentStore = AttachmentStore(attachmentDir)
    var currentPort: Int? = null

    override fun getDeviceIdentity(): DeviceIdentity = identity
    override fun getPairedPeer(deviceId: String): PairedPeer? = peers[deviceId]
    override fun getListeningPort(): Int? = currentPort

    override fun onPeerEndpointLearned(peerId: String, listeningPort: Int) {
        peers[peerId]?.let { peers[peerId] = it.copy(lastPort = listeningPort) }
    }

    override fun acceptPendingPairing(
        deviceId: String,
        deviceName: String,
        verify: (String) -> Boolean
    ): PairedPeer? {
        val secret = pendingSecret ?: return null
        if (!verify(secret)) return null
        val peer = PairedPeer(
            deviceId = deviceId,
            name = deviceName,
            role = pendingRole,
            pairingSecret = secret
        )
        peers[deviceId] = peer
        pendingSecret = null
        return peer
    }

    override suspend fun listAllNotesIncludingDeleted(): List<NoteRecord> = notes.values.toList()

    override suspend fun getPeerBaseline(peerId: String, noteId: String): PeerSyncBaseline? =
        baselines["$peerId|$noteId"]

    override suspend fun setPeerBaseline(
        peerId: String,
        noteId: String,
        baseBodyText: String,
        lastSyncedHash: String,
        syncedAt: Long
    ) {
        baselines["$peerId|$noteId"] = PeerSyncBaseline(syncedAt, baseBodyText, lastSyncedHash)
    }

    override suspend fun applySyncedNote(note: NoteRecord, revisions: List<NoteRevision>) {
        notes[note.id] = note
        this.revisions.addAll(revisions)
    }

    override fun updatePeerLastSynced(deviceId: String, syncedAt: Long) {
        peers[deviceId]?.let { peers[deviceId] = it.copy(lastSyncedAt = syncedAt) }
    }

    override fun hasAttachment(sha256: String): Boolean = attachmentStore.hasAttachment(sha256)
    override fun readAttachment(sha256: String): ByteArray? = attachmentStore.readAttachment(sha256)
    override fun saveAttachment(sha256: String, mimeType: String, data: ByteArray) {
        attachmentStore.saveRawAttachment(sha256, data)
    }
}

class NotizenConformanceTest {

    private fun loadTestVectors(): CryptoTestVectors {
        val candidates = listOf(
            File("../spec/test-vectors.json"),
            File("../../spec/test-vectors.json"),
            File("spec/test-vectors.json")
        )
        val file = candidates.firstOrNull { it.exists() }
            ?: error("spec/test-vectors.json nicht gefunden (cwd=${File(".").absolutePath})")
        return Json { ignoreUnknownKeys = true }.decodeFromString(file.readText())
    }

    @Test
    fun crossPlatformCryptoVectorsMatchSwiftCryptoKit() {
        val vec = loadTestVectors()

        val alicePriv = X25519PrivateKeyParameters(SyncCrypto.fromBase64Url(vec.alicePrivB64u), 0)
        val alicePub = alicePriv.generatePublicKey().encoded
        assertEquals(vec.alicePubB64u, SyncCrypto.toBase64Url(alicePub))

        val bobPriv = X25519PrivateKeyParameters(SyncCrypto.fromBase64Url(vec.bobPrivB64u), 0)
        val bobPub = bobPriv.generatePublicKey().encoded
        assertEquals(vec.bobPubB64u, SyncCrypto.toBase64Url(bobPub))

        val initiatorKeys = SyncCrypto.deriveSessionKeys(
            ownPrivateKey = alicePriv,
            peerPublicKeyBytes = bobPub,
            pairingSecretBase64Url = vec.pairingSecretB64u,
            isInitiator = true
        )
        val responderKeys = SyncCrypto.deriveSessionKeys(
            ownPrivateKey = bobPriv,
            peerPublicKeyBytes = alicePub,
            pairingSecretBase64Url = vec.pairingSecretB64u,
            isInitiator = false
        )

        assertEquals(vec.i2rKeyB64u, SyncCrypto.toBase64Url(initiatorKeys.txKey))
        assertEquals(vec.r2iKeyB64u, SyncCrypto.toBase64Url(initiatorKeys.rxKey))
        assertArrayEquals(initiatorKeys.txKey, responderKeys.rxKey)
        assertArrayEquals(initiatorKeys.rxKey, responderKeys.txKey)

        val proof = SyncCrypto.computeHandshakeProof(
            pairingSecretBase64Url = vec.pairingSecretB64u,
            deviceId = vec.deviceId,
            ephemeralPubKey = alicePub,
            nonce = SyncCrypto.fromBase64Url(vec.helloNonceB64u)
        )
        assertEquals(vec.helloProofB64u, SyncCrypto.toBase64Url(proof))

        val nonce = SyncCrypto.makeNonce(vec.counter)
        assertEquals(vec.aeadNonceB64u, SyncCrypto.toBase64Url(nonce))

        val decrypted = SyncCrypto.decryptBytes(
            key = initiatorKeys.txKey,
            counter = vec.counter,
            combined = SyncCrypto.fromBase64Url(vec.ciphertextWithTagB64u)
        )
        assertEquals(vec.plaintextUtf8, decrypted.toString(Charsets.UTF_8))

        val reEncrypted = SyncCrypto.encryptBytes(
            key = initiatorKeys.txKey,
            counter = vec.counter,
            plaintext = vec.plaintextUtf8.toByteArray(Charsets.UTF_8)
        )
        assertEquals(vec.ciphertextWithTagB64u, SyncCrypto.toBase64Url(reEncrypted))
    }

    @Test
    fun privacyGuardEnforcesPartnerBoundary() {
        assertTrue(PrivacyGuard.canSync(NoteVisibility.PRIVATE, PeerRole.OWN))
        assertTrue(PrivacyGuard.canSync(NoteVisibility.SHARED, PeerRole.OWN))
        assertFalse(PrivacyGuard.canSync(NoteVisibility.PRIVATE, PeerRole.PARTNER))
        assertTrue(PrivacyGuard.canSync(NoteVisibility.SHARED, PeerRole.PARTNER))
    }

    @Test
    fun hybridMergeThreeWayTextAndChecklistCrdt() {
        val base = "Zeile 1\nZeile 2\nZeile 3"
        val local = "Zeile 1 (Thomas)\nZeile 2\nZeile 3"
        val remote = "Zeile 1\nZeile 2\nZeile 3 (Irina)"
        val (cleanMerged, cleanConflict) = HybridMerge.mergeText3Way(base, local, remote, "iPhone SE")
        assertFalse(cleanConflict)
        assertEquals("Zeile 1 (Thomas)\nZeile 2\nZeile 3 (Irina)", cleanMerged)

        val itemA = ChecklistItem(id = "a", text = "Milch", checked = false, updatedAt = 1000)
        val itemBLocal = ChecklistItem(id = "b", text = "Brot", checked = false, updatedAt = 1000)
        val itemBRemote = ChecklistItem(id = "b", text = "Vollkornbrot", checked = true, updatedAt = 2000)
        val itemC = ChecklistItem(id = "c", text = "Eier", checked = false, updatedAt = 1500)
        val mergedChecklist = HybridMerge.mergeChecklists(listOf(itemA, itemBLocal), listOf(itemBRemote, itemC))
        assertEquals(listOf("a", "b", "c"), mergedChecklist.map { it.id })
        assertTrue(mergedChecklist.first { it.id == "b" }.checked)
        assertEquals("Vollkornbrot", mergedChecklist.first { it.id == "b" }.text)

        val localNote = NoteRecord(
            id = "n1",
            type = NoteType.TEXT,
            title = "Urlaub",
            bodyText = "Zeile 1\nMein Text",
            updatedAt = 200,
            createdAt = 100
        )
        val remotePayload = SyncNotePayload(
            id = "n1",
            type = NoteType.TEXT,
            title = "Urlaub",
            bodyText = "Zeile 1\nIrinas Text",
            checklist = emptyList(),
            tags = listOf("familie"),
            visibility = NoteVisibility.SHARED,
            createdAt = 100,
            updatedAt = 250
        )
        val outcome = HybridMerge.mergeRemoteNote(
            existing = localNote,
            remote = remotePayload,
            lastSyncedAt = 150,
            baseBodyText = "Zeile 1",
            peerName = "iPhone SE"
        )
        assertTrue(outcome.hadConcurrentConflict)
        assertTrue(outcome.mergedNote.hasUnseenMerge)
        assertEquals(2, outcome.revisions.size)
        assertEquals(RevisionKind.PRE_MERGE_LOCAL, outcome.revisions[0].kind)
        assertEquals(RevisionKind.POST_MERGE, outcome.revisions[1].kind)
    }

    @Test
    fun tcpLoopbackOneWayPairingAndThreeDevicePrivacySync() = runBlocking {
        val secretOwn = SyncCrypto.generatePairingSecret()
        val secretPartner = SyncCrypto.generatePairingSecret()

        val mac = InMemorySyncStorage(DeviceIdentity("mac-id", "MacBook"), pendingSecret = secretOwn, pendingRole = PeerRole.OWN)
        val pixel = InMemorySyncStorage(DeviceIdentity("pixel-id", "Pixel 9"), pendingSecret = secretPartner, pendingRole = PeerRole.PARTNER)
        val iphone = InMemorySyncStorage(DeviceIdentity("iphone-id", "iPhone SE"))

        mac.notes["priv-1"] = NoteRecord(
            id = "priv-1",
            title = "Geheim",
            bodyText = "Nur für Thomas",
            visibility = NoteVisibility.PRIVATE,
            createdByDeviceId = "mac-id",
            createdByDeviceName = "MacBook"
        )
        mac.notes["shared-1"] = NoteRecord(
            id = "shared-1",
            title = "Einkauf",
            bodyText = "Äpfel",
            visibility = NoteVisibility.SHARED,
            createdByDeviceId = "mac-id",
            createdByDeviceName = "MacBook"
        )

        pixel.peers["mac-id"] = PairedPeer("mac-id", "MacBook", PeerRole.OWN, secretOwn)
        syncOverLoopback(initiator = pixel, responder = mac)

        assertNotNull(pixel.notes["priv-1"])
        assertNotNull(pixel.notes["shared-1"])
        assertEquals("MacBook", pixel.notes["priv-1"]?.createdByDeviceName)

        iphone.peers["pixel-id"] = PairedPeer("pixel-id", "Pixel 9", PeerRole.PARTNER, secretPartner)
        syncOverLoopback(initiator = iphone, responder = pixel)

        assertNotNull(iphone.notes["shared-1"])
        assertNull(iphone.notes["priv-1"])

        val rogue = InMemorySyncStorage(DeviceIdentity("rogue-id", "Fremd"))
        rogue.peers["mac-id"] = PairedPeer("mac-id", "MacBook", PeerRole.OWN, SyncCrypto.generatePairingSecret())
        try {
            syncOverLoopback(initiator = rogue, responder = mac)
            fail("Falscher Schlüssel hätte abgelehnt werden müssen.")
        } catch (ex: Exception) {
            assertTrue(ex.message?.isNotBlank() == true)
        }
    }

    @Test
    fun keepColorArchiveTrashRestoreAndSortOrder() {
        val localItem = ChecklistItem("b", "Zwei", false, 20, 0, 100L, null)
        val remoteItem = ChecklistItem("a", "Eins", false, 10, 0, 200L, null)
        val local = NoteRecord(
            id = "keep-1",
            type = NoteType.TEXT,
            title = "Packliste",
            checklist = listOf(localItem),
            visibility = NoteVisibility.SHARED,
            color = NoteColor.DEFAULT,
            isArchived = false,
            createdAt = 50L,
            updatedAt = 100L,
            deletedAt = 100L
        )
        val remote = SyncNotePayload(
            id = "keep-1",
            type = NoteType.CHECKLIST,
            title = "Packliste",
            bodyText = "",
            checklist = listOf(remoteItem),
            tags = emptyList(),
            visibility = NoteVisibility.SHARED,
            color = NoteColor.SAGE,
            isArchived = true,
            createdAt = 50L,
            updatedAt = 250L,
            deletedAt = null
        )
        val outcome = HybridMerge.mergeRemoteNote(
            existing = local,
            remote = remote,
            lastSyncedAt = 40L,
            baseBodyText = "",
            peerName = "MacBook"
        )
        assertNull(outcome.mergedNote.deletedAt)
        assertEquals(NoteType.CHECKLIST, outcome.mergedNote.type)
        assertEquals(NoteColor.SAGE, outcome.mergedNote.color)
        assertTrue(outcome.mergedNote.isArchived)
        assertEquals(listOf("a", "b"), outcome.mergedNote.checklist.map { it.id })
    }

    @Test
    fun attachmentDeltaSyncPrivacyAndHashCheck() = runBlocking {
        val secretMP = SyncCrypto.generatePairingSecret()
        val secretPI = SyncCrypto.generatePairingSecret()

        val mac = InMemorySyncStorage(DeviceIdentity("mac-a", "MacBook"))
        val pixel = InMemorySyncStorage(DeviceIdentity("pixel-a", "Pixel 9"))
        val iphone = InMemorySyncStorage(DeviceIdentity("iphone-a", "iPhone SE"))

        mac.peers["pixel-a"] = PairedPeer("pixel-a", "Pixel 9", PeerRole.OWN, secretMP)
        pixel.peers["mac-a"] = PairedPeer("mac-a", "MacBook", PeerRole.OWN, secretMP)
        pixel.peers["iphone-a"] = PairedPeer("iphone-a", "iPhone SE", PeerRole.PARTNER, secretPI)
        iphone.peers["pixel-a"] = PairedPeer("pixel-a", "Pixel 9", PeerRole.PARTNER, secretPI)

        val sharedBytes = "fake-jpeg-shared-receipt".toByteArray()
        val sharedHash = AttachmentStore.sha256Hex(sharedBytes)
        mac.attachmentStore.saveRawAttachment(sharedHash, sharedBytes)

        val privBytes = "fake-jpeg-private-doc".toByteArray()
        val privHash = AttachmentStore.sha256Hex(privBytes)
        mac.attachmentStore.saveRawAttachment(privHash, privBytes)

        val attShared = NoteAttachment(id = "att-1", sha256 = sharedHash, width = 800, height = 600, sizeBytes = sharedBytes.size)
        val attPriv = NoteAttachment(id = "att-2", sha256 = privHash, width = 640, height = 480, sizeBytes = privBytes.size)

        mac.notes["n-shared"] = NoteRecord(id = "n-shared", title = "Beleg", visibility = NoteVisibility.SHARED, attachments = listOf(attShared))
        mac.notes["n-priv"] = NoteRecord(id = "n-priv", title = "Privatfoto", visibility = NoteVisibility.PRIVATE, attachments = listOf(attPriv))

        syncOverLoopback(initiator = pixel, responder = mac)
        assertTrue(pixel.attachmentStore.hasAttachment(sharedHash))
        assertTrue(pixel.attachmentStore.hasAttachment(privHash))
        assertArrayEquals(sharedBytes, pixel.attachmentStore.readAttachment(sharedHash))

        syncOverLoopback(initiator = iphone, responder = pixel)
        assertTrue(iphone.attachmentStore.hasAttachment(sharedHash))
        assertFalse(iphone.attachmentStore.hasAttachment(privHash))
    }

    private class InMemoryBackupStore(private val storage: InMemorySyncStorage) : BackupNotesStore {
        override suspend fun listAllNotesIncludingDeleted(): List<NoteRecord> = storage.listAllNotesIncludingDeleted()
        override suspend fun getNote(id: String): NoteRecord? = storage.notes[id]
        override suspend fun applyImportedNote(note: NoteRecord) {
            storage.applySyncedNote(note, emptyList())
        }
        override fun hasAttachment(sha256: String): Boolean = storage.attachmentStore.hasAttachment(sha256)
        override fun readAttachment(sha256: String): ByteArray? = storage.attachmentStore.readAttachment(sha256)
        override fun saveRawAttachment(sha256: String, data: ByteArray) = storage.attachmentStore.saveRawAttachment(sha256, data)
        override fun importImageBytes(rawBytes: ByteArray): NoteAttachment {
            val hash = AttachmentStore.sha256Hex(rawBytes)
            storage.attachmentStore.saveRawAttachment(hash, rawBytes)
            return NoteAttachment(sha256 = hash, width = 800, height = 600, sizeBytes = rawBytes.size)
        }
    }

    @Test
    fun portableBackupZipRoundTripAndIdempotency() = runBlocking {
        val src = InMemorySyncStorage(DeviceIdentity("pixel-bkp", "Pixel 9"))
        val imgBytes = "jpeg-backup-test-payload".toByteArray()
        val imgHash = AttachmentStore.sha256Hex(imgBytes)
        src.attachmentStore.saveRawAttachment(imgHash, imgBytes)

        src.notes["bkp-1"] = NoteRecord(
            id = "bkp-1",
            type = NoteType.TEXT,
            title = "Reise",
            bodyText = "Zugtickets prüfen",
            tags = listOf("urlaub"),
            visibility = NoteVisibility.SHARED,
            color = NoteColor.FOG,
            isPinned = true,
            attachments = listOf(NoteAttachment(id = "a1", sha256 = imgHash, width = 1200, height = 900, sizeBytes = imgBytes.size)),
            createdAt = 1000L,
            updatedAt = 2000L,
            createdByDeviceId = "pixel-bkp",
            createdByDeviceName = "Pixel 9"
        )
        src.notes["bkp-2"] = NoteRecord(
            id = "bkp-2",
            type = NoteType.CHECKLIST,
            title = "Packliste",
            checklist = listOf(ChecklistItem(id = "i1", text = "Pass", checked = true, sortOrder = 10, updatedAt = 1500L)),
            visibility = NoteVisibility.PRIVATE,
            color = NoteColor.SAGE,
            isArchived = true,
            createdAt = 1000L,
            updatedAt = 1500L
        )

        val (zipBytes, manifest) = BackupArchiveManager.exportBackupZipToBytes(InMemoryBackupStore(src), "Pixel 9")
        assertEquals("notizensync-backup", manifest.format)
        assertEquals(2, manifest.noteCount)
        assertEquals(1, manifest.attachmentCount)

        val dst = InMemorySyncStorage(DeviceIdentity("mac-restore", "MacBook"))
        val dstStore = InMemoryBackupStore(dst)
        val first = BackupArchiveManager.importBackupZip(ByteArrayInputStream(zipBytes), dstStore)
        assertEquals(2, first.importedNotes)
        assertEquals(0, first.updatedNotes)
        assertEquals(1, first.importedAttachments)
        assertArrayEquals(imgBytes, dst.attachmentStore.readAttachment(imgHash))
        assertEquals(NoteColor.FOG, dst.notes["bkp-1"]?.color)
        assertTrue(dst.notes["bkp-1"]?.isPinned == true)
        assertTrue(dst.notes["bkp-2"]?.isArchived == true)

        val second = BackupArchiveManager.importBackupZip(ByteArrayInputStream(zipBytes), dstStore)
        assertEquals(0, second.importedNotes)
        assertEquals(2, second.skippedNotes)
    }

    @Test
    fun googleKeepTakeoutZipImportMappingAndPrivacy() = runBlocking {
        val sampleImg = "keep-photo-bytes".toByteArray()
        val checklistJson = """
            {
              "color": "YELLOW",
              "isTrashed": false,
              "isPinned": true,
              "isArchived": false,
              "listContent": [
                { "text": "Brot", "isChecked": false },
                { "text": "Käse", "isChecked": true }
              ],
              "title": "Einkauf",
              "userEditedTimestampUsec": 1730000000000000,
              "createdTimestampUsec": 1729990000000000,
              "labels": [ { "name": "Alltag" } ]
            }
        """.trimIndent().toByteArray(Charsets.UTF_8)

        val textJson = """
            {
              "color": "TEAL",
              "isTrashed": false,
              "isPinned": false,
              "isArchived": false,
              "textContent": "Idee für Wochenende",
              "title": "Ausflug",
              "attachments": [ { "filePath": "photo_1.jpeg", "mimetype": "image/jpeg" } ],
              "annotations": [ { "title": "Route", "url": "https://example.org/route" } ],
              "userEditedTimestampUsec": 1730000500000000,
              "createdTimestampUsec": 1730000100000000
            }
        """.trimIndent().toByteArray(Charsets.UTF_8)

        val zipOut = ByteArrayOutputStream()
        ZipOutputStream(zipOut).use { zos ->
            zos.putNextEntry(ZipEntry("Takeout/Keep/Einkauf.json"))
            zos.write(checklistJson)
            zos.closeEntry()

            zos.putNextEntry(ZipEntry("Takeout/Keep/Ausflug.json"))
            zos.write(textJson)
            zos.closeEntry()

            zos.putNextEntry(ZipEntry("Takeout/Keep/photo_1.jpg"))
            zos.write(sampleImg)
            zos.closeEntry()
        }
        val keepZip = zipOut.toByteArray()

        val dst = InMemorySyncStorage(DeviceIdentity("pixel-k", "Pixel 9"))
        val store = InMemoryBackupStore(dst)
        val summary = GoogleKeepImporter.importFromZipBytes(keepZip, store)
        assertEquals(2, summary.importedNotes)
        assertEquals(1, summary.checklistCount)
        assertEquals(1, summary.importedAttachments)

        val all = dst.notes.values.toList()
        assertTrue(all.all { it.visibility == NoteVisibility.PRIVATE })
        assertTrue(all.all { it.createdByDeviceName == "Google Keep" })

        val einkauf = all.first { it.title == "Einkauf" }
        assertEquals(NoteType.CHECKLIST, einkauf.type)
        assertEquals(NoteColor.SAND, einkauf.color)
        assertTrue(einkauf.isPinned)
        assertEquals(listOf("Alltag"), einkauf.tags)
        assertEquals(listOf(10, 20), einkauf.checklist.map { it.sortOrder })

        val ausflug = all.first { it.title == "Ausflug" }
        assertEquals(NoteColor.MINT, ausflug.color)
        assertTrue(ausflug.bodyText.contains("https://example.org/route"))
        assertEquals(1, ausflug.attachments.size)

        val again = GoogleKeepImporter.importFromZipBytes(keepZip, store)
        assertEquals(0, again.importedNotes)
        assertEquals(2, again.skippedNotes)
    }

    @Test
    fun checklistIndentationSubtreeMoveAndParentToggle() {
        val legacyJson = """{"id":"leg-1","text":"Alt","checked":false,"sortOrder":10,"updatedAt":100}"""
        val legacy = Json { ignoreUnknownKeys = true }.decodeFromString<ChecklistItem>(legacyJson)
        assertEquals(0, legacy.indentLevel)

        var items = listOf(
            ChecklistItem(id = "a", text = "A", sortOrder = 10, indentLevel = 0, updatedAt = 100L),
            ChecklistItem(id = "a1", text = "A1", sortOrder = 20, indentLevel = 0, updatedAt = 100L),
            ChecklistItem(id = "a2", text = "A2", sortOrder = 30, indentLevel = 0, updatedAt = 100L),
            ChecklistItem(id = "b", text = "B", sortOrder = 40, indentLevel = 0, updatedAt = 100L),
            ChecklistItem(id = "b1", text = "B1", sortOrder = 50, indentLevel = 0, updatedAt = 100L)
        )

        assertFalse(ChecklistTree.canIndent(items, 0))
        assertTrue(ChecklistTree.canIndent(items, 1))
        items = ChecklistTree.adjustIndent(items, 1, 1, 200L)
        items = ChecklistTree.adjustIndent(items, 2, 1, 200L)
        items = ChecklistTree.adjustIndent(items, 2, 1, 200L)
        items = ChecklistTree.adjustIndent(items, 4, 1, 200L)
        assertEquals(listOf(0, 1, 2, 0, 1), items.map { it.indentLevel })
        assertFalse(ChecklistTree.canIndent(items, 2))

        val movedDown = ChecklistTree.moveSubtree(items, 0, 1, 300L)
        assertEquals(listOf("b", "b1", "a", "a1", "a2"), movedDown.map { it.id })
        assertEquals(listOf(0, 1, 0, 1, 2), movedDown.map { it.indentLevel })

        val movedUp = ChecklistTree.moveSubtree(movedDown, 2, -1, 400L)
        assertEquals(listOf("a", "a1", "a2", "b", "b1"), movedUp.map { it.id })

        val draggedDown = ChecklistTree.moveSubtreeTo(movedUp, 0, 3, 420L)
        assertEquals(listOf("b", "b1", "a", "a1", "a2"), draggedDown.map { it.id })
        assertEquals(listOf(0, 1, 0, 1, 2), draggedDown.map { it.indentLevel })
        val draggedIntoOwnChild = ChecklistTree.moveSubtreeTo(movedUp, 0, 1, 430L)
        assertEquals(listOf("a", "a1", "a2", "b", "b1"), draggedIntoOwnChild.map { it.id })
        val draggedUp = ChecklistTree.moveSubtreeTo(draggedDown, 2, 0, 440L)
        assertEquals(listOf("a", "a1", "a2", "b", "b1"), draggedUp.map { it.id })
        val childToTop = ChecklistTree.moveSubtreeTo(movedUp, 4, 0, 450L)
        assertEquals(listOf("b1", "a", "a1", "a2", "b"), childToTop.map { it.id })
        assertEquals(0, childToTop.first().indentLevel)

        val checkedA = ChecklistTree.toggleChecked(movedUp, "a", 500L)
        assertEquals(listOf("a", "a1", "a2"), checkedA.filter { it.checked }.map { it.id })
        val uncheckedA = ChecklistTree.toggleChecked(checkedA, "a", 600L)
        assertTrue(uncheckedA.none { it.checked })

        val p0 = SyncNotePayload(NoteRecord(id = "h1", type = NoteType.CHECKLIST, checklist = listOf(ChecklistItem(id = "x", text = "X", indentLevel = 0, updatedAt = 10L))))
        val p2 = SyncNotePayload(NoteRecord(id = "h1", type = NoteType.CHECKLIST, checklist = listOf(ChecklistItem(id = "x", text = "X", indentLevel = 2, updatedAt = 20L))))
        assertFalse(p0.contentHash() == p2.contentHash())
        assertEquals(2, HybridMerge.mergeChecklists(p0.checklist, p2.checklist).first().indentLevel)
    }

    private suspend fun syncOverLoopback(initiator: InMemorySyncStorage, responder: InMemorySyncStorage) {
        ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { server ->
            val port = server.localPort
            responder.currentPort = port
            kotlinx.coroutines.coroutineScope {
                val serverJob = async(kotlinx.coroutines.Dispatchers.IO) {
                    server.accept().use { client ->
                        SyncProtocol.runSessionOnSocket(client, responder, isInitiator = false)
                    }
                }
                val clientJob = async(kotlinx.coroutines.Dispatchers.IO) {
                    Socket("127.0.0.1", port).use { sock ->
                        SyncProtocol.runSessionOnSocket(
                            sock,
                            initiator,
                            isInitiator = true,
                            expectedPeerId = responder.getDeviceIdentity().deviceId
                        )
                    }
                }
                serverJob.await()
                clientJob.await()
            }
        }
    }
}
