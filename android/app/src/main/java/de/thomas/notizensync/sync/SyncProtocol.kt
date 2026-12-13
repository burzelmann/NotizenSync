package de.thomas.notizensync.sync

import de.thomas.notizensync.core.DeviceIdentity
import de.thomas.notizensync.core.HybridMerge
import de.thomas.notizensync.core.NoteRecord
import de.thomas.notizensync.core.NoteRevision
import de.thomas.notizensync.core.PairedPeer
import de.thomas.notizensync.core.PrivacyGuard
import de.thomas.notizensync.core.SyncNotePayload
import de.thomas.notizensync.crypto.EphemeralKeyPair
import de.thomas.notizensync.crypto.LengthPrefixedFrameDecoder
import de.thomas.notizensync.crypto.SessionKeys
import de.thomas.notizensync.crypto.SyncCrypto
import de.thomas.notizensync.data.PeerSyncBaseline
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.InputStream
import java.io.OutputStream
import java.net.Socket
import java.util.Base64

interface SyncStorageAdapter {
    fun getDeviceIdentity(): DeviceIdentity
    fun getPairedPeer(deviceId: String): PairedPeer?
    fun getListeningPort(): Int?
    fun onPeerEndpointLearned(peerId: String, listeningPort: Int)
    fun acceptPendingPairing(deviceId: String, deviceName: String, verify: (String) -> Boolean): PairedPeer?
    suspend fun listAllNotesIncludingDeleted(): List<NoteRecord>
    suspend fun getPeerBaseline(peerId: String, noteId: String): PeerSyncBaseline?
    suspend fun setPeerBaseline(peerId: String, noteId: String, baseBodyText: String, lastSyncedHash: String, syncedAt: Long)
    suspend fun applySyncedNote(note: NoteRecord, revisions: List<NoteRevision>)
    fun updatePeerLastSynced(deviceId: String, syncedAt: Long)
    fun hasAttachment(sha256: String): Boolean
    fun readAttachment(sha256: String): ByteArray?
    fun saveAttachment(sha256: String, mimeType: String, data: ByteArray)
}

data class SyncSessionResult(
    val peerId: String,
    val peerName: String,
    val sentNotes: Int,
    val receivedNotes: Int,
    val conflictsDetected: Int
)

@Serializable
private data class PlaintextWireMessage(
    val kind: String,
    val deviceId: String? = null,
    val deviceName: String? = null,
    val listeningPort: Int? = null,
    val ephemeralPubKey: String? = null,
    val nonce: String? = null,
    val proof: String? = null,
    val message: String? = null
)

@Serializable
private data class ManifestItem(
    val id: String,
    val updatedAt: Long,
    val deletedAt: Long? = null,
    val contentHash: String
)

@Serializable
private data class EncryptedWirePayload(
    val type: String,
    val message: String? = null,
    val manifest: List<ManifestItem>? = null,
    val updates: List<SyncNotePayload>? = null,
    val attachmentHashes: List<String>? = null,
    val sha256: String? = null,
    val mimeType: String? = null,
    val dataBase64: String? = null
)

object SyncProtocol {
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }

    suspend fun runSessionOnSocket(
        socket: Socket,
        storage: SyncStorageAdapter,
        isInitiator: Boolean,
        expectedPeerId: String? = null,
        timeoutMs: Int = 45_000
    ): SyncSessionResult = withContext(Dispatchers.IO) {
        socket.soTimeout = timeoutMs
        val input = socket.getInputStream()
        val output = socket.getOutputStream()
        try {
            runSession(input, output, storage, isInitiator, expectedPeerId)
        } finally {
            runCatching { socket.close() }
        }
    }

    suspend fun runSession(
        input: InputStream,
        output: OutputStream,
        storage: SyncStorageAdapter,
        isInitiator: Boolean,
        expectedPeerId: String? = null
    ): SyncSessionResult {
        val decoder = LengthPrefixedFrameDecoder()
        var eph: EphemeralKeyPair? = null
        var keys: SessionKeys? = null
        var txCounter = 0L
        var rxCounter = 0L
        var peer: PairedPeer? = null
        var peerDeviceName = ""
        var localNotesById = mutableMapOf<String, NoteRecord>()
        var remoteManifestReceived = false
        var remoteUpdatesReceived = false
        var sentAttachmentDone = false
        var remoteAttachmentDone = false
        var sentAck = false
        var receivedAck = false
        var sentNotes = 0
        var receivedNotes = 0
        var conflictsDetected = 0
        var phase = "WAIT_HELLO"

        fun sendPlain(msg: PlaintextWireMessage) {
            val bytes = json.encodeToString(msg).toByteArray(Charsets.UTF_8)
            synchronized(output) {
                output.write(SyncCrypto.encodeLengthPrefixed(bytes))
                output.flush()
            }
        }

        fun sendEncrypted(payload: EncryptedWirePayload) {
            val sessionKeys = keys ?: error("Session keys not ready")
            val plain = json.encodeToString(payload).toByteArray(Charsets.UTF_8)
            val cipher = SyncCrypto.encryptBytes(sessionKeys.txKey, txCounter++, plain)
            synchronized(output) {
                output.write(SyncCrypto.encodeLengthPrefixed(cipher))
                output.flush()
            }
        }

        fun failWithRemoteNotice(err: Throwable): Nothing {
            val msg = err.message ?: "Unbekannter Fehler"
            runCatching {
                if (phase == "ENCRYPTED" && keys != null) {
                    sendEncrypted(EncryptedWirePayload(type = "ERROR", message = msg))
                } else if (phase == "WAIT_HELLO") {
                    sendPlain(PlaintextWireMessage(kind = "ERROR", message = msg))
                }
            }
            throw err
        }

        try {
            if (isInitiator) {
                val targetId = expectedPeerId ?: error("Initiator benötigt expectedPeerId")
                val paired = storage.getPairedPeer(targetId) ?: error("Gerät ist nicht gekoppelt.")
                peer = paired
                val identity = storage.getDeviceIdentity()
                val pair = SyncCrypto.generateEphemeralKeyPair()
                eph = pair
                val nonce = SyncCrypto.randomBytes(16)
                val proof = SyncCrypto.computeHandshakeProof(
                    paired.pairingSecret,
                    identity.deviceId,
                    pair.publicKeyBytes,
                    nonce
                )
                sendPlain(
                    PlaintextWireMessage(
                        kind = "HELLO",
                        deviceId = identity.deviceId,
                        deviceName = identity.deviceName,
                        listeningPort = storage.getListeningPort(),
                        ephemeralPubKey = SyncCrypto.toBase64Url(pair.publicKeyBytes),
                        nonce = SyncCrypto.toBase64Url(nonce),
                        proof = SyncCrypto.toBase64Url(proof)
                    )
                )
            }

            val buf = ByteArray(16384)
            while (true) {
                val read = input.read(buf)
                if (read < 0) {
                    if ((sentAck && receivedAck) || (sentAck && remoteManifestReceived && remoteUpdatesReceived && sentAttachmentDone && remoteAttachmentDone)) {
                        break
                    }
                    error("Verbindung vor Sync-Abschluss geschlossen.")
                }
                if (read == 0) continue

                val frames = decoder.push(buf.copyOf(read))
                for (frame in frames) {
                    if (phase == "WAIT_HELLO") {
                        val msg = json.decodeFromString<PlaintextWireMessage>(frame.toString(Charsets.UTF_8))
                        if (msg.kind == "ERROR") {
                            throw IllegalStateException("Gegenstelle: ${msg.message ?: "Unbekannter Fehler"}")
                        }
                        if (msg.kind != "HELLO" || msg.deviceId == null || msg.ephemeralPubKey == null || msg.nonce == null || msg.proof == null) {
                            error("Ungültige HELLO-Nachricht.")
                        }
                        if (expectedPeerId != null && msg.deviceId != expectedPeerId) {
                            error("Unerwartete Geräte-ID: ${msg.deviceId}")
                        }

                        val remotePub = SyncCrypto.fromBase64Url(msg.ephemeralPubKey)
                        val nonce = SyncCrypto.fromBase64Url(msg.nonce)
                        val proof = SyncCrypto.fromBase64Url(msg.proof)

                        var paired = storage.getPairedPeer(msg.deviceId)
                        if (paired == null && !isInitiator) {
                            paired = storage.acceptPendingPairing(
                                msg.deviceId,
                                msg.deviceName ?: msg.deviceId
                            ) { secret ->
                                SyncCrypto.verifyHandshakeProof(secret, msg.deviceId, remotePub, nonce, proof)
                            }
                        }
                        if (paired == null) {
                            error("Unbekanntes oder nicht gekoppeltes Gerät: ${msg.deviceId}")
                        }
                        if (!SyncCrypto.verifyHandshakeProof(paired.pairingSecret, msg.deviceId, remotePub, nonce, proof)) {
                            error("Authentifizierung fehlgeschlagen (ungültiger Kopplungsschlüssel).")
                        }

                        peer = paired
                        peerDeviceName = msg.deviceName ?: paired.name
                        if (msg.listeningPort != null && msg.listeningPort > 0) {
                            storage.onPeerEndpointLearned(msg.deviceId, msg.listeningPort)
                        }

                        if (!isInitiator) {
                            val identity = storage.getDeviceIdentity()
                            val pair = SyncCrypto.generateEphemeralKeyPair()
                            eph = pair
                            val ownNonce = SyncCrypto.randomBytes(16)
                            val ownProof = SyncCrypto.computeHandshakeProof(
                                paired.pairingSecret,
                                identity.deviceId,
                                pair.publicKeyBytes,
                                ownNonce
                            )
                            sendPlain(
                                PlaintextWireMessage(
                                    kind = "HELLO",
                                    deviceId = identity.deviceId,
                                    deviceName = identity.deviceName,
                                    listeningPort = storage.getListeningPort(),
                                    ephemeralPubKey = SyncCrypto.toBase64Url(pair.publicKeyBytes),
                                    nonce = SyncCrypto.toBase64Url(ownNonce),
                                    proof = SyncCrypto.toBase64Url(ownProof)
                                )
                            )
                        }

                        keys = SyncCrypto.deriveSessionKeys(
                            eph!!.privateKey,
                            remotePub,
                            paired.pairingSecret,
                            isInitiator
                        )
                        phase = "ENCRYPTED"

                        val allNotes = storage.listAllNotesIncludingDeleted()
                        val syncable = PrivacyGuard.filterSyncable(allNotes, paired.role)
                        localNotesById = syncable.associateBy { it.id }.toMutableMap()
                        val manifest = syncable.map { note ->
                            ManifestItem(
                                id = note.id,
                                updatedAt = note.updatedAt,
                                deletedAt = note.deletedAt,
                                contentHash = SyncNotePayload(note).contentHash()
                            )
                        }
                        sendEncrypted(EncryptedWirePayload(type = "MANIFEST", manifest = manifest))
                    } else if (phase == "ENCRYPTED") {
                        val plainBytes = SyncCrypto.decryptBytes(keys!!.rxKey, rxCounter++, frame)
                        val payload = json.decodeFromString<EncryptedWirePayload>(plainBytes.toString(Charsets.UTF_8))

                        when (payload.type) {
                            "ERROR" -> throw IllegalStateException("Gegenstelle: ${payload.message ?: "Unbekannter Fehler"}")
                            "MANIFEST" -> {
                                remoteManifestReceived = true
                                val remoteById = (payload.manifest ?: emptyList()).associateBy { it.id }
                                val updates = mutableListOf<SyncNotePayload>()
                                for (note in localNotesById.values) {
                                    if (!PrivacyGuard.canSync(note.visibility, peer!!.role)) continue
                                    val notePayload = SyncNotePayload(note)
                                    val localHash = notePayload.contentHash()
                                    val remote = remoteById[note.id]
                                    if (remote == null || remote.contentHash != localHash || (note.deletedAt != null && remote.deletedAt == null)) {
                                        updates.add(notePayload)
                                    }
                                }
                                sentNotes = updates.size
                                sendEncrypted(EncryptedWirePayload(type = "UPDATES", updates = updates))
                            }
                            "UPDATES" -> {
                                remoteUpdatesReceived = true
                                val now = System.currentTimeMillis()
                                val remoteUpdates = payload.updates ?: emptyList()
                                for (remote in remoteUpdates) {
                                    if (!PrivacyGuard.canSync(remote.visibility, peer!!.role)) continue
                                    val existing = localNotesById[remote.id]
                                    val baseline = storage.getPeerBaseline(peer!!.deviceId, remote.id)
                                    val outcome = HybridMerge.mergeRemoteNote(
                                        existing = existing,
                                        remote = remote,
                                        lastSyncedAt = baseline?.lastSyncedAt,
                                        baseBodyText = baseline?.baseBodyText,
                                        peerName = peerDeviceName.ifEmpty { peer!!.name },
                                        now = now
                                    )
                                    if (outcome.hadConcurrentConflict) {
                                        conflictsDetected++
                                    }
                                    storage.applySyncedNote(outcome.mergedNote, outcome.revisions)
                                    val mergedPayload = SyncNotePayload(outcome.mergedNote)
                                    storage.setPeerBaseline(
                                        peer!!.deviceId,
                                        remote.id,
                                        outcome.mergedNote.bodyText,
                                        mergedPayload.contentHash(),
                                        now
                                    )
                                    localNotesById[remote.id] = outcome.mergedNote
                                    receivedNotes++
                                }

                                val missingHashes = linkedSetOf<String>()
                                for (note in localNotesById.values) {
                                    if (note.deletedAt != null || !PrivacyGuard.canSync(note.visibility, peer!!.role)) continue
                                    for (att in note.activeAttachments) {
                                        if (!storage.hasAttachment(att.sha256)) {
                                            missingHashes.add(att.sha256)
                                        }
                                    }
                                }
                                sendEncrypted(EncryptedWirePayload(type = "ATTACHMENT_REQUEST", attachmentHashes = missingHashes.toList()))

                                if (sentAttachmentDone && remoteAttachmentDone && !sentAck) {
                                    for (note in localNotesById.values) {
                                        storage.setPeerBaseline(
                                            peer!!.deviceId,
                                            note.id,
                                            note.bodyText,
                                            SyncNotePayload(note).contentHash(),
                                            now
                                        )
                                    }
                                    storage.updatePeerLastSynced(peer!!.deviceId, now)
                                    sentAck = true
                                    sendEncrypted(EncryptedWirePayload(type = "ACK"))
                                    if (receivedAck) {
                                        Thread.sleep(100)
                                        return SyncSessionResult(
                                            peerId = peer!!.deviceId,
                                            peerName = peerDeviceName.ifEmpty { peer!!.name },
                                            sentNotes = sentNotes,
                                            receivedNotes = receivedNotes,
                                            conflictsDetected = conflictsDetected
                                        )
                                    }
                                }
                            }
                            "ATTACHMENT_REQUEST" -> {
                                val allowedHashes = mutableSetOf<String>()
                                for (note in localNotesById.values) {
                                    if (note.deletedAt != null || !PrivacyGuard.canSync(note.visibility, peer!!.role)) continue
                                    for (att in note.activeAttachments) {
                                        allowedHashes.add(att.sha256)
                                    }
                                }
                                val sentHashes = mutableSetOf<String>()
                                for (hash in payload.attachmentHashes ?: emptyList()) {
                                    if (hash in allowedHashes && sentHashes.add(hash)) {
                                        val bytes = storage.readAttachment(hash)
                                        if (bytes != null) {
                                            sendEncrypted(
                                                EncryptedWirePayload(
                                                    type = "ATTACHMENT_DATA",
                                                    sha256 = hash,
                                                    mimeType = "image/jpeg",
                                                    dataBase64 = Base64.getEncoder().encodeToString(bytes)
                                                )
                                            )
                                        }
                                    }
                                }
                                sendEncrypted(EncryptedWirePayload(type = "ATTACHMENT_DONE"))
                                sentAttachmentDone = true
                                if (remoteUpdatesReceived && remoteAttachmentDone && !sentAck) {
                                    val now = System.currentTimeMillis()
                                    for (note in localNotesById.values) {
                                        storage.setPeerBaseline(
                                            peer!!.deviceId,
                                            note.id,
                                            note.bodyText,
                                            SyncNotePayload(note).contentHash(),
                                            now
                                        )
                                    }
                                    storage.updatePeerLastSynced(peer!!.deviceId, now)
                                    sentAck = true
                                    sendEncrypted(EncryptedWirePayload(type = "ACK"))
                                    if (receivedAck) {
                                        Thread.sleep(100)
                                        return SyncSessionResult(
                                            peerId = peer!!.deviceId,
                                            peerName = peerDeviceName.ifEmpty { peer!!.name },
                                            sentNotes = sentNotes,
                                            receivedNotes = receivedNotes,
                                            conflictsDetected = conflictsDetected
                                        )
                                    }
                                }
                            }
                            "ATTACHMENT_DATA" -> {
                                val hash = payload.sha256
                                val b64 = payload.dataBase64
                                if (!hash.isNullOrBlank() && !b64.isNullOrBlank()) {
                                    val data = Base64.getDecoder().decode(b64)
                                    storage.saveAttachment(hash, payload.mimeType ?: "image/jpeg", data)
                                }
                            }
                            "ATTACHMENT_DONE" -> {
                                remoteAttachmentDone = true
                                if (remoteUpdatesReceived && sentAttachmentDone && !sentAck) {
                                    val now = System.currentTimeMillis()
                                    for (note in localNotesById.values) {
                                        storage.setPeerBaseline(
                                            peer!!.deviceId,
                                            note.id,
                                            note.bodyText,
                                            SyncNotePayload(note).contentHash(),
                                            now
                                        )
                                    }
                                    storage.updatePeerLastSynced(peer!!.deviceId, now)
                                    sentAck = true
                                    sendEncrypted(EncryptedWirePayload(type = "ACK"))
                                    if (receivedAck) {
                                        Thread.sleep(100)
                                        return SyncSessionResult(
                                            peerId = peer!!.deviceId,
                                            peerName = peerDeviceName.ifEmpty { peer!!.name },
                                            sentNotes = sentNotes,
                                            receivedNotes = receivedNotes,
                                            conflictsDetected = conflictsDetected
                                        )
                                    }
                                }
                            }
                            "ACK" -> {
                                receivedAck = true
                                if (sentAck && remoteManifestReceived && remoteUpdatesReceived && sentAttachmentDone && remoteAttachmentDone) {
                                    Thread.sleep(100)
                                    return SyncSessionResult(
                                        peerId = peer!!.deviceId,
                                        peerName = peerDeviceName.ifEmpty { peer!!.name },
                                        sentNotes = sentNotes,
                                        receivedNotes = receivedNotes,
                                        conflictsDetected = conflictsDetected
                                    )
                                }
                            }
                        }
                    }
                }
            }

            return SyncSessionResult(
                peerId = peer?.deviceId ?: "",
                peerName = peerDeviceName.ifEmpty { peer?.name ?: "" },
                sentNotes = sentNotes,
                receivedNotes = receivedNotes,
                conflictsDetected = conflictsDetected
            )
        } catch (t: Throwable) {
            if (t.message?.startsWith("Gegenstelle:") == true) {
                throw t
            }
            failWithRemoteNotice(t)
        }
    }
}
