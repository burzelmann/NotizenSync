import CryptoKit
import Foundation

public protocol ByteStream: AnyObject, Sendable {
    func send(_ data: Data)
    func setHandlers(onData: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void)
    func close()
}

public protocol SyncStorageAdapter: AnyObject, Sendable {
    func getDeviceIdentity() -> DeviceIdentity
    func getPairedPeer(deviceId: String) -> PairedPeer?
    func getListeningPort() -> Int?
    func onPeerEndpointLearned(peerId: String, listeningPort: Int)
    func acceptPendingPairing(deviceId: String, deviceName: String, verify: (String) -> Bool) -> PairedPeer?
    func listAllNotesIncludingDeleted() throws -> [NoteRecord]
    func getPeerBaseline(peerId: String, noteId: String) throws -> PeerSyncBaseline?
    func setPeerBaseline(peerId: String, noteId: String, baseBodyText: String, lastSyncedHash: String, syncedAt: Int64) throws
    func applySyncedNote(_ note: NoteRecord, revisions: [NoteRevision]) throws
    func updatePeerLastSynced(deviceId: String, syncedAt: Int64)
    func hasAttachment(sha256: String) -> Bool
    func readAttachment(sha256: String) -> Data?
    func saveAttachment(sha256: String, mimeType: String, data: Data) throws
}

public struct SyncSessionResult: Sendable {
    public let peerId: String
    public let peerName: String
    public let sentNotes: Int
    public let receivedNotes: Int
    public let conflictsDetected: Int
}

private struct PlaintextWireMessage: Codable {
    var kind: String
    var deviceId: String?
    var deviceName: String?
    var listeningPort: Int?
    var ephemeralPubKey: String?
    var nonce: String?
    var proof: String?
    var message: String?
}

private struct ManifestItem: Codable {
    var id: String
    var updatedAt: Int64
    var deletedAt: Int64?
    var contentHash: String
}

private struct EncryptedWirePayload: Codable {
    var type: String
    var message: String?
    var manifest: [ManifestItem]?
    var updates: [SyncNotePayload]?
    var attachmentHashes: [String]?
    var sha256: String?
    var mimeType: String?
    var dataBase64: String?
}

public enum SyncProtocol {
    public static func runSession(
        stream: ByteStream,
        storage: SyncStorageAdapter,
        isInitiator: Bool,
        expectedPeerId: String? = nil,
        timeoutSeconds: TimeInterval = 45.0
    ) async throws -> SyncSessionResult {
        try await withCheckedThrowingContinuation { continuation in
            let state = SessionRunner(
                stream: stream,
                storage: storage,
                isInitiator: isInitiator,
                expectedPeerId: expectedPeerId,
                timeoutSeconds: timeoutSeconds,
                continuation: continuation
            )
            state.start()
        }
    }
}

private final class SessionRunner: @unchecked Sendable {
    private enum Phase {
        case waitHello
        case encrypted
        case done
    }

    private let stream: ByteStream
    private let storage: SyncStorageAdapter
    private let isInitiator: Bool
    private let expectedPeerId: String?
    private let continuation: CheckedContinuation<SyncSessionResult, Error>
    private let queue = DispatchQueue(label: "de.thomas.notizensync.session")
    private let decoder = LengthPrefixedFrameDecoder()

    private var phase: Phase = .waitHello
    private var settled = false
    private var timeoutWork: DispatchWorkItem?
    private var ephPrivate: Curve25519.KeyAgreement.PrivateKey?
    private var keys: SessionKeys?
    private var txCounter: UInt64 = 0
    private var rxCounter: UInt64 = 0

    private var peer: PairedPeer?
    private var peerDeviceName = ""
    private var localNotesById: [String: NoteRecord] = [:]
    private var remoteManifestReceived = false
    private var remoteUpdatesReceived = false
    private var sentAttachmentDone = false
    private var remoteAttachmentDone = false
    private var sentAck = false
    private var receivedAck = false
    private var sentNotes = 0
    private var receivedNotes = 0
    private var conflictsDetected = 0
    private var retainedSelf: SessionRunner?

    init(
        stream: ByteStream,
        storage: SyncStorageAdapter,
        isInitiator: Bool,
        expectedPeerId: String?,
        timeoutSeconds: TimeInterval,
        continuation: CheckedContinuation<SyncSessionResult, Error>
    ) {
        self.stream = stream
        self.storage = storage
        self.isInitiator = isInitiator
        self.expectedPeerId = expectedPeerId
        self.continuation = continuation

        let work = DispatchWorkItem { [weak self] in
            self?.finishError(NSError(
                domain: "SyncProtocol",
                code: 408,
                userInfo: [NSLocalizedDescriptionKey: "Sync-Zeitüberschreitung"]
            ))
        }
        self.timeoutWork = work
        queue.asyncAfter(deadline: .now() + timeoutSeconds, execute: work)
    }

    func start() {
        self.retainedSelf = self
        stream.setHandlers(
            onData: { [weak self] chunk in
                self?.queue.async {
                    self?.handleChunk(chunk)
                }
            },
            onClose: { [weak self] err in
                self?.queue.async {
                    guard let self, !self.settled else { return }
                    if (self.sentAck && self.receivedAck) ||
                        (err == nil && self.sentAck && self.remoteManifestReceived && self.remoteUpdatesReceived && self.sentAttachmentDone && self.remoteAttachmentDone) {
                        self.finishOk()
                    } else {
                        self.finishError(
                            err ?? NSError(
                                domain: "SyncProtocol",
                                code: 500,
                                userInfo: [NSLocalizedDescriptionKey: "Verbindung vor Sync-Abschluss geschlossen."]
                            ),
                            notifyPeer: false
                        )
                    }
                }
            }
        )

        queue.async { [weak self] in
            self?.sendInitialHelloIfNeeded()
        }
    }

    private func sendInitialHelloIfNeeded() {
        guard isInitiator else { return }
        do {
            guard let expectedPeerId else {
                throw NSError(domain: "SyncProtocol", code: 400, userInfo: [NSLocalizedDescriptionKey: "Initiator benötigt expectedPeerId"])
            }
            guard let paired = storage.getPairedPeer(deviceId: expectedPeerId) else {
                throw NSError(domain: "SyncProtocol", code: 401, userInfo: [NSLocalizedDescriptionKey: "Gerät ist nicht gekoppelt."])
            }
            self.peer = paired
            let identity = storage.getDeviceIdentity()
            let priv = Curve25519.KeyAgreement.PrivateKey()
            self.ephPrivate = priv
            let nonce = SyncCrypto.randomBytes(16)
            let proof = try SyncCrypto.computeHandshakeProof(
                pairingSecretBase64Url: paired.pairingSecret,
                deviceId: identity.deviceId,
                ephemeralPubKey: priv.publicKey.rawRepresentation,
                nonce: nonce
            )
            let hello = PlaintextWireMessage(
                kind: "HELLO",
                deviceId: identity.deviceId,
                deviceName: identity.deviceName,
                listeningPort: storage.getListeningPort(),
                ephemeralPubKey: SyncCrypto.toBase64Url(priv.publicKey.rawRepresentation),
                nonce: SyncCrypto.toBase64Url(nonce),
                proof: SyncCrypto.toBase64Url(proof),
                message: nil
            )
            let data = try JSONEncoder().encode(hello)
            stream.send(SyncCrypto.encodeLengthPrefixed(data))
        } catch {
            finishError(error)
        }
    }

    private func handleChunk(_ chunk: Data) {
        guard !settled else { return }
        do {
            let frames = try decoder.push(chunk)
            for frame in frames {
                if settled { return }
                switch phase {
                case .waitHello:
                    let msg = try JSONDecoder().decode(PlaintextWireMessage.self, from: frame)
                    if msg.kind == "ERROR" {
                        finishError(
                            NSError(
                                domain: "SyncProtocol",
                                code: 403,
                                userInfo: [NSLocalizedDescriptionKey: "Gegenstelle: \(msg.message ?? "Unbekannter Fehler")"]
                            ),
                            notifyPeer: false
                        )
                        return
                    }
                    try handleHello(msg)
                case .encrypted:
                    guard let keys else { throw SyncCryptoError.decryptionFailed }
                    let payload = try SyncCrypto.decryptFrame(key: keys.rxKey, counter: rxCounter, combined: frame, as: EncryptedWirePayload.self)
                    rxCounter += 1
                    switch payload.type {
                    case "ERROR":
                        finishError(
                            NSError(
                                domain: "SyncProtocol",
                                code: 500,
                                userInfo: [NSLocalizedDescriptionKey: "Gegenstelle: \(payload.message ?? "Unbekannter Fehler")"]
                            ),
                            notifyPeer: false
                        )
                        return
                    case "MANIFEST":
                        try handleManifest(payload.manifest ?? [])
                    case "UPDATES":
                        try handleUpdates(payload.updates ?? [])
                    case "ATTACHMENT_REQUEST":
                        try handleAttachmentRequest(payload.attachmentHashes ?? [])
                    case "ATTACHMENT_DATA":
                        try handleAttachmentData(
                            sha256: payload.sha256,
                            mimeType: payload.mimeType,
                            dataBase64: payload.dataBase64
                        )
                    case "ATTACHMENT_DONE":
                        try handleAttachmentDone()
                    case "ACK":
                        handleAck()
                    default:
                        break
                    }
                case .done:
                    return
                }
            }
        } catch {
            finishError(error)
        }
    }

    private func handleHello(_ msg: PlaintextWireMessage) throws {
        guard msg.kind == "HELLO",
              let remoteDeviceId = msg.deviceId,
              let pubB64 = msg.ephemeralPubKey,
              let nonceB64 = msg.nonce,
              let proofB64 = msg.proof,
              let remoteEphPub = SyncCrypto.fromBase64Url(pubB64),
              let nonce = SyncCrypto.fromBase64Url(nonceB64),
              let proof = SyncCrypto.fromBase64Url(proofB64) else {
            throw NSError(domain: "SyncProtocol", code: 400, userInfo: [NSLocalizedDescriptionKey: "Ungültige HELLO-Nachricht."])
        }

        if let expectedPeerId, remoteDeviceId != expectedPeerId {
            throw NSError(domain: "SyncProtocol", code: 403, userInfo: [NSLocalizedDescriptionKey: "Unerwartete Geräte-ID: \(remoteDeviceId)"])
        }

        var paired = storage.getPairedPeer(deviceId: remoteDeviceId)
        if paired == nil && !isInitiator {
            paired = storage.acceptPendingPairing(
                deviceId: remoteDeviceId,
                deviceName: msg.deviceName ?? remoteDeviceId,
                verify: { secret in
                    SyncCrypto.verifyHandshakeProof(
                        pairingSecretBase64Url: secret,
                        deviceId: remoteDeviceId,
                        ephemeralPubKey: remoteEphPub,
                        nonce: nonce,
                        proof: proof
                    )
                }
            )
        }

        guard let paired else {
            throw NSError(domain: "SyncProtocol", code: 401, userInfo: [NSLocalizedDescriptionKey: "Unbekanntes oder nicht gekoppeltes Gerät: \(remoteDeviceId)"])
        }

        guard SyncCrypto.verifyHandshakeProof(
            pairingSecretBase64Url: paired.pairingSecret,
            deviceId: remoteDeviceId,
            ephemeralPubKey: remoteEphPub,
            nonce: nonce,
            proof: proof
        ) else {
            throw NSError(domain: "SyncProtocol", code: 401, userInfo: [NSLocalizedDescriptionKey: "Authentifizierung fehlgeschlagen (ungültiger Kopplungsschlüssel)."])
        }

        self.peer = paired
        self.peerDeviceName = msg.deviceName ?? paired.name

        if let port = msg.listeningPort, port > 0 {
            storage.onPeerEndpointLearned(peerId: remoteDeviceId, listeningPort: port)
        }

        if !isInitiator {
            let identity = storage.getDeviceIdentity()
            let priv = Curve25519.KeyAgreement.PrivateKey()
            self.ephPrivate = priv
            let ownNonce = SyncCrypto.randomBytes(16)
            let ownProof = try SyncCrypto.computeHandshakeProof(
                pairingSecretBase64Url: paired.pairingSecret,
                deviceId: identity.deviceId,
                ephemeralPubKey: priv.publicKey.rawRepresentation,
                nonce: ownNonce
            )
            let reply = PlaintextWireMessage(
                kind: "HELLO",
                deviceId: identity.deviceId,
                deviceName: identity.deviceName,
                listeningPort: storage.getListeningPort(),
                ephemeralPubKey: SyncCrypto.toBase64Url(priv.publicKey.rawRepresentation),
                nonce: SyncCrypto.toBase64Url(ownNonce),
                proof: SyncCrypto.toBase64Url(ownProof),
                message: nil
            )
            let data = try JSONEncoder().encode(reply)
            stream.send(SyncCrypto.encodeLengthPrefixed(data))
        }

        guard let ownPriv = self.ephPrivate else {
            throw SyncCryptoError.decryptionFailed
        }
        self.keys = try SyncCrypto.deriveSessionKeys(
            ownPrivateKey: ownPriv,
            peerPublicKeyRaw: remoteEphPub,
            pairingSecretBase64Url: paired.pairingSecret,
            isInitiator: isInitiator
        )
        self.phase = .encrypted

        let allNotes = try storage.listAllNotesIncludingDeleted()
        let syncable = PrivacyGuard.filterSyncable(allNotes, for: paired.role)
        self.localNotesById = Dictionary(uniqueKeysWithValues: syncable.map { ($0.id, $0) })

        let manifest = syncable.map { note in
            ManifestItem(
                id: note.id,
                updatedAt: note.updatedAt,
                deletedAt: note.deletedAt,
                contentHash: SyncNotePayload(from: note).contentHash()
            )
        }
        try sendEncrypted(EncryptedWirePayload(type: "MANIFEST", manifest: manifest))
    }

    private func handleManifest(_ remoteManifest: [ManifestItem]) throws {
        guard let peer else { return }
        remoteManifestReceived = true
        let remoteById = Dictionary(uniqueKeysWithValues: remoteManifest.map { ($0.id, $0) })

        var updates: [SyncNotePayload] = []
        for note in localNotesById.values where PrivacyGuard.canSync(visibility: note.visibility, to: peer.role) {
            let payload = SyncNotePayload(from: note)
            let localHash = payload.contentHash()
            if let remote = remoteById[note.id] {
                if remote.contentHash != localHash || (note.deletedAt != nil && remote.deletedAt == nil) {
                    updates.append(payload)
                }
            } else {
                updates.append(payload)
            }
        }

        sentNotes = updates.count
        try sendEncrypted(EncryptedWirePayload(type: "UPDATES", updates: updates))
    }

    private func handleUpdates(_ updates: [SyncNotePayload]) throws {
        guard let peer else { return }
        remoteUpdatesReceived = true
        let now = Int64(Date().timeIntervalSince1970 * 1000)

        for remote in updates {
            guard PrivacyGuard.canSync(visibility: remote.visibility, to: peer.role) else {
                continue
            }
            let existing = localNotesById[remote.id]
            let baseline = try storage.getPeerBaseline(peerId: peer.deviceId, noteId: remote.id)
            let outcome = HybridMerge.mergeRemoteNote(
                existing: existing,
                remote: remote,
                lastSyncedAt: baseline?.lastSyncedAt,
                baseBodyText: baseline?.baseBodyText,
                peerName: peerDeviceName.isEmpty ? peer.name : peerDeviceName,
                now: now
            )

            if outcome.hadConcurrentConflict {
                conflictsDetected += 1
            }

            try storage.applySyncedNote(outcome.mergedNote, revisions: outcome.revisions)
            let mergedPayload = SyncNotePayload(from: outcome.mergedNote)
            try storage.setPeerBaseline(
                peerId: peer.deviceId,
                noteId: remote.id,
                baseBodyText: outcome.mergedNote.bodyText,
                lastSyncedHash: mergedPayload.contentHash(),
                syncedAt: now
            )
            localNotesById[remote.id] = outcome.mergedNote
            receivedNotes += 1
        }

        // Request missing attachment blobs for allowed notes
        var seenHashes = Set<String>()
        var missingHashes: [String] = []
        for note in localNotesById.values where note.deletedAt == nil && PrivacyGuard.canSync(visibility: note.visibility, to: peer.role) {
            for att in note.activeAttachments {
                if !seenHashes.contains(att.sha256) && !storage.hasAttachment(sha256: att.sha256) {
                    seenHashes.insert(att.sha256)
                    missingHashes.append(att.sha256)
                }
            }
        }
        try sendEncrypted(EncryptedWirePayload(type: "ATTACHMENT_REQUEST", attachmentHashes: missingHashes))
        try maybeSendAck(now: now)
    }

    private func handleAttachmentRequest(_ requestedHashes: [String]) throws {
        guard let peer else { return }
        var allowedHashes = Set<String>()
        for note in localNotesById.values where note.deletedAt == nil && PrivacyGuard.canSync(visibility: note.visibility, to: peer.role) {
            for att in note.activeAttachments {
                allowedHashes.insert(att.sha256)
            }
        }

        var sentHashes = Set<String>()
        for hash in requestedHashes where allowedHashes.contains(hash) && !sentHashes.contains(hash) {
            sentHashes.insert(hash)
            if let data = storage.readAttachment(sha256: hash) {
                try sendEncrypted(
                    EncryptedWirePayload(
                        type: "ATTACHMENT_DATA",
                        sha256: hash,
                        mimeType: "image/jpeg",
                        dataBase64: data.base64EncodedString()
                    )
                )
            }
        }

        try sendEncrypted(EncryptedWirePayload(type: "ATTACHMENT_DONE"))
        sentAttachmentDone = true
        try maybeSendAck(now: Int64(Date().timeIntervalSince1970 * 1000))
    }

    private func handleAttachmentData(sha256: String?, mimeType: String?, dataBase64: String?) throws {
        guard let sha256, let dataBase64, let data = Data(base64Encoded: dataBase64) else {
            return
        }
        try storage.saveAttachment(sha256: sha256, mimeType: mimeType ?? "image/jpeg", data: data)
    }

    private func handleAttachmentDone() throws {
        remoteAttachmentDone = true
        try maybeSendAck(now: Int64(Date().timeIntervalSince1970 * 1000))
    }

    private func maybeSendAck(now: Int64) throws {
        guard let peer,
              remoteUpdatesReceived,
              sentAttachmentDone,
              remoteAttachmentDone,
              !sentAck else {
            return
        }

        // Update baselines for all shared notes cleanly
        for note in localNotesById.values {
            let payload = SyncNotePayload(from: note)
            try storage.setPeerBaseline(
                peerId: peer.deviceId,
                noteId: note.id,
                baseBodyText: note.bodyText,
                lastSyncedHash: payload.contentHash(),
                syncedAt: now
            )
        }

        storage.updatePeerLastSynced(deviceId: peer.deviceId, syncedAt: now)
        sentAck = true
        try sendEncrypted(EncryptedWirePayload(type: "ACK"))
        if receivedAck {
            finishOk()
        }
    }

    private func handleAck() {
        receivedAck = true
        if sentAck && remoteManifestReceived && remoteUpdatesReceived && sentAttachmentDone && remoteAttachmentDone {
            finishOk()
        }
    }

    private func sendEncrypted(_ payload: EncryptedWirePayload) throws {
        guard let keys else { throw SyncCryptoError.decryptionFailed }
        let cipher = try SyncCrypto.encryptFrame(key: keys.txKey, counter: txCounter, payload: payload)
        txCounter += 1
        stream.send(SyncCrypto.encodeLengthPrefixed(cipher))
    }

    private func finishOk() {
        guard !settled else { return }
        settled = true
        phase = .done
        timeoutWork?.cancel()
        timeoutWork = nil
        retainedSelf = nil
        queue.asyncAfter(deadline: .now() + 0.12) { [stream] in
            stream.close()
        }
        continuation.resume(returning: SyncSessionResult(
            peerId: peer?.deviceId ?? "",
            peerName: peerDeviceName.isEmpty ? (peer?.name ?? "") : peerDeviceName,
            sentNotes: sentNotes,
            receivedNotes: receivedNotes,
            conflictsDetected: conflictsDetected
        ))
    }

    private func finishError(_ error: Error, notifyPeer: Bool = true) {
        guard !settled else { return }
        settled = true
        let prevPhase = phase
        phase = .done
        timeoutWork?.cancel()
        timeoutWork = nil
        retainedSelf = nil

        if notifyPeer {
            let msg = error.localizedDescription
            if prevPhase == .encrypted, let keys {
                if let cipher = try? SyncCrypto.encryptFrame(
                    key: keys.txKey,
                    counter: txCounter,
                    payload: EncryptedWirePayload(type: "ERROR", message: msg)
                ) {
                    txCounter += 1
                    stream.send(SyncCrypto.encodeLengthPrefixed(cipher))
                }
            } else if prevPhase == .waitHello {
                if let data = try? JSONEncoder().encode(PlaintextWireMessage(kind: "ERROR", message: msg)) {
                    stream.send(SyncCrypto.encodeLengthPrefixed(data))
                }
            }
            queue.asyncAfter(deadline: .now() + 0.1) { [stream] in
                stream.close()
            }
        } else {
            stream.close()
        }

        continuation.resume(throwing: error)
    }
}
