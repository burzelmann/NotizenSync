import CryptoKit
import Foundation

public enum SyncCryptoError: LocalizedError {
    case invalidPairingUri(String)
    case expiredPairingUri
    case invalidKeyLength
    case frameTooLarge(Int)
    case decryptionFailed

    public var errorDescription: String? {
        switch self {
        case .invalidPairingUri(let detail):
            return "Ungültiger Kopplungs-Link: \(detail)"
        case .expiredPairingUri:
            return "Kopplungs-Code ist abgelaufen. Bitte neuen QR-Code erzeugen."
        case .invalidKeyLength:
            return "Kopplungsschlüssel hat ungültige Länge."
        case .frameTooLarge(let size):
            return "Datenpaket überschreitet Maximalgröße (\(size) Bytes)."
        case .decryptionFailed:
            return "Entschlüsselung fehlgeschlagen."
        }
    }
}

public struct SessionKeys: Sendable {
    public let txKey: SymmetricKey
    public let rxKey: SymmetricKey
}

public enum SyncCrypto {
    public static func toBase64Url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func fromBase64Url(_ string: String) -> Data? {
        var b64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem > 0 {
            b64 += String(repeating: "=", count: 4 - rem)
        }
        return Data(base64Encoded: b64)
    }

    public static func sha256Base64Url(_ data: Data) -> String {
        toBase64Url(Data(SHA256.hash(data: data)))
    }

    public static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    public static func generatePairingSecret() -> String {
        toBase64Url(randomBytes(32))
    }

    public static func createPairingUri(_ payload: PairingPayload) -> String {
        var components = URLComponents()
        components.scheme = "notizensync"
        components.host = "pair"
        var items = [
            URLQueryItem(name: "v", value: String(payload.version)),
            URLQueryItem(name: "id", value: payload.deviceId),
            URLQueryItem(name: "name", value: payload.deviceName),
            URLQueryItem(name: "key", value: payload.pairingSecret),
            URLQueryItem(name: "exp", value: String(payload.expiresAt)),
        ]
        if let host = payload.host, !host.isEmpty {
            items.append(URLQueryItem(name: "ip", value: host))
        }
        if let port = payload.port {
            items.append(URLQueryItem(name: "port", value: String(port)))
        }
        components.queryItems = items
        return components.string ?? ""
    }

    public static func parsePairingUri(
        _ rawUri: String,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) throws -> PairingPayload {
        let trimmed = rawUri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            let components = URLComponents(string: trimmed),
            components.scheme == "notizensync",
            components.host == "pair"
        else {
            throw SyncCryptoError.invalidPairingUri("erwartet notizensync://pair")
        }

        let map = Dictionary(
            (components.queryItems ?? []).compactMap { item in
                item.value.map { (item.name, $0) }
            },
            uniquingKeysWith: { _, last in last }
        )

        guard
            let versionStr = map["v"],
            let version = Int(versionStr),
            version == 2 || version == 1,
            let deviceId = map["id"], !deviceId.isEmpty,
            let deviceName = map["name"], !deviceName.isEmpty,
            let key = map["key"],
            let expStr = map["exp"],
            let expiresAt = Int64(expStr)
        else {
            throw SyncCryptoError.invalidPairingUri("Pflichtfelder fehlen")
        }

        guard let secretData = fromBase64Url(key), secretData.count == 32 else {
            throw SyncCryptoError.invalidKeyLength
        }
        guard expiresAt >= nowMs else {
            throw SyncCryptoError.expiredPairingUri
        }

        let port = map["port"].flatMap(Int.init)
        if let port, (port <= 0 || port > 65535) {
            throw SyncCryptoError.invalidPairingUri("ungültiger Port")
        }

        return PairingPayload(
            version: version,
            deviceId: deviceId,
            deviceName: deviceName,
            pairingSecret: key,
            host: map["ip"].flatMap { $0.isEmpty ? nil : $0 },
            port: port,
            expiresAt: expiresAt
        )
    }

    public static func computeHandshakeProof(
        pairingSecretBase64Url: String,
        deviceId: String,
        ephemeralPubKey: Data,
        nonce: Data
    ) throws -> Data {
        guard let secretData = fromBase64Url(pairingSecretBase64Url), secretData.count == 32 else {
            throw SyncCryptoError.invalidKeyLength
        }
        var msg = Data(deviceId.utf8)
        msg.append(ephemeralPubKey)
        msg.append(nonce)
        let mac = HMAC<SHA256>.authenticationCode(for: msg, using: SymmetricKey(data: secretData))
        return Data(mac)
    }

    public static func verifyHandshakeProof(
        pairingSecretBase64Url: String,
        deviceId: String,
        ephemeralPubKey: Data,
        nonce: Data,
        proof: Data
    ) -> Bool {
        guard let expected = try? computeHandshakeProof(
            pairingSecretBase64Url: pairingSecretBase64Url,
            deviceId: deviceId,
            ephemeralPubKey: ephemeralPubKey,
            nonce: nonce
        ) else {
            return false
        }
        guard expected.count == proof.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(expected, proof) {
            diff |= a ^ b
        }
        return diff == 0
    }

    public static func deriveSessionKeys(
        ownPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        peerPublicKeyRaw: Data,
        pairingSecretBase64Url: String,
        isInitiator: Bool
    ) throws -> SessionKeys {
        guard let salt = fromBase64Url(pairingSecretBase64Url), salt.count == 32 else {
            throw SyncCryptoError.invalidKeyLength
        }
        let peerPub = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerPublicKeyRaw)
        let shared = try ownPrivateKey.sharedSecretFromKeyAgreement(with: peerPub)

        let i2r = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: Data("notizensync-v2-i2r".utf8),
            outputByteCount: 32
        )
        let r2i = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: Data("notizensync-v2-r2i".utf8),
            outputByteCount: 32
        )

        return isInitiator ? SessionKeys(txKey: i2r, rxKey: r2i) : SessionKeys(txKey: r2i, rxKey: i2r)
    }

    public static func makeNonce(counter: UInt64) -> ChaChaPoly.Nonce {
        var data = Data(count: 12)
        for i in 0..<8 {
            data[4 + i] = UInt8((counter >> (56 - i * 8)) & 0xff)
        }
        return try! ChaChaPoly.Nonce(data: data)
    }

    public static func encryptFrame<T: Encodable>(key: SymmetricKey, counter: UInt64, payload: T) throws -> Data {
        let plaintext = try JSONEncoder().encode(payload)
        let sealed = try ChaChaPoly.seal(plaintext, using: key, nonce: makeNonce(counter: counter))
        var out = Data(sealed.ciphertext)
        out.append(sealed.tag)
        return out
    }

    public static func decryptFrame<T: Decodable>(key: SymmetricKey, counter: UInt64, combined: Data, as type: T.Type) throws -> T {
        guard combined.count >= 16 else {
            throw SyncCryptoError.decryptionFailed
        }
        let ciphertext = combined.prefix(combined.count - 16)
        let tag = combined.suffix(16)
        let box = try ChaChaPoly.SealedBox(nonce: makeNonce(counter: counter), ciphertext: ciphertext, tag: tag)
        let plaintext = try ChaChaPoly.open(box, using: key)
        return try JSONDecoder().decode(T.self, from: plaintext)
    }

    public static func encodeLengthPrefixed(_ payload: Data) -> Data {
        var frame = Data(capacity: 4 + payload.count)
        var len = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &len) { frame.append(contentsOf: $0) }
        frame.append(payload)
        return frame
    }
}

public final class LengthPrefixedFrameDecoder {
    private var buffer = Data()
    private let maxFrameBytes: Int

    public init(maxFrameBytes: Int = 16 * 1024 * 1024) {
        self.maxFrameBytes = maxFrameBytes
    }

    public func push(_ chunk: Data) throws -> [Data] {
        buffer.append(chunk)
        var frames: [Data] = []
        while buffer.count >= 4 {
            let len = Int(buffer.withUnsafeBytes { ptr -> UInt32 in
                let b0 = UInt32(ptr[0]) << 24
                let b1 = UInt32(ptr[1]) << 16
                let b2 = UInt32(ptr[2]) << 8
                let b3 = UInt32(ptr[3])
                return b0 | b1 | b2 | b3
            })
            if len > maxFrameBytes {
                throw SyncCryptoError.frameTooLarge(len)
            }
            if buffer.count < 4 + len {
                break
            }
            let start = buffer.index(buffer.startIndex, offsetBy: 4)
            let end = buffer.index(start, offsetBy: len)
            frames.append(Data(buffer[start..<end]))
            buffer.removeSubrange(buffer.startIndex..<end)
        }
        return frames
    }
}
