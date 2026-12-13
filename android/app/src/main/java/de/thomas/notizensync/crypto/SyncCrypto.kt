package de.thomas.notizensync.crypto

import de.thomas.notizensync.core.PairingPayload
import org.bouncycastle.crypto.agreement.X25519Agreement
import org.bouncycastle.crypto.digests.SHA256Digest
import org.bouncycastle.crypto.generators.HKDFBytesGenerator
import org.bouncycastle.crypto.modes.ChaCha20Poly1305
import org.bouncycastle.crypto.params.AEADParameters
import org.bouncycastle.crypto.params.HKDFParameters
import org.bouncycastle.crypto.params.KeyParameter
import org.bouncycastle.crypto.params.X25519PrivateKeyParameters
import org.bouncycastle.crypto.params.X25519PublicKeyParameters
import java.io.ByteArrayOutputStream
import java.net.URLDecoder
import java.net.URLEncoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

data class SessionKeys(
    val txKey: ByteArray,
    val rxKey: ByteArray
)

data class EphemeralKeyPair(
    val privateKey: X25519PrivateKeyParameters,
    val publicKeyBytes: ByteArray
)

object SyncCrypto {
    private val secureRandom = SecureRandom()

    fun toBase64Url(data: ByteArray): String =
        Base64.getUrlEncoder().withoutPadding().encodeToString(data)

    fun fromBase64Url(str: String): ByteArray =
        Base64.getUrlDecoder().decode(str)

    fun sha256Base64Url(data: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(data)
        return toBase64Url(digest)
    }

    fun randomBytes(count: Int): ByteArray =
        ByteArray(count).also { secureRandom.nextBytes(it) }

    fun generatePairingSecret(): String = toBase64Url(randomBytes(32))

    fun generateEphemeralKeyPair(): EphemeralKeyPair {
        val priv = X25519PrivateKeyParameters(secureRandom)
        return EphemeralKeyPair(priv, priv.generatePublicKey().encoded)
    }

    fun createPairingUri(payload: PairingPayload): String {
        val parts = mutableListOf(
            "v=${payload.version}",
            "id=${URLEncoder.encode(payload.deviceId, "UTF-8")}",
            "name=${URLEncoder.encode(payload.deviceName, "UTF-8")}",
            "key=${URLEncoder.encode(payload.pairingSecret, "UTF-8")}",
            "exp=${payload.expiresAt}"
        )
        if (!payload.host.isNullOrBlank()) {
            parts.add("ip=${URLEncoder.encode(payload.host, "UTF-8")}")
        }
        if (payload.port != null) {
            parts.add("port=${payload.port}")
        }
        return "notizensync://pair?${parts.joinToString("&")}"
    }

    fun parsePairingUri(rawUri: String, nowMs: Long = System.currentTimeMillis()): PairingPayload {
        val trimmed = rawUri.trim()
        if (!trimmed.startsWith("notizensync://pair?")) {
            throw IllegalArgumentException("Ungültiges Kopplungs-Format (erwartet notizensync://pair).")
        }
        val query = trimmed.removePrefix("notizensync://pair?")
        val params = query.split("&").mapNotNull { part ->
            val idx = part.indexOf('=')
            if (idx <= 0) null
            else {
                val k = URLDecoder.decode(part.substring(0, idx), "UTF-8")
                val v = URLDecoder.decode(part.substring(idx + 1), "UTF-8")
                k to v
            }
        }.toMap()

        val version = params["v"]?.toIntOrNull()
        val deviceId = params["id"]
        val deviceName = params["name"]
        val key = params["key"]
        val expiresAt = params["exp"]?.toLongOrNull()

        if ((version != 2 && version != 1) || deviceId.isNullOrBlank() || deviceName.isNullOrBlank() || key.isNullOrBlank() || expiresAt == null) {
            throw IllegalArgumentException("Kopplungs-Code unvollständig.")
        }
        val secretBytes = fromBase64Url(key)
        if (secretBytes.size != 32) {
            throw IllegalArgumentException("Kopplungsschlüssel hat ungültige Länge.")
        }
        if (expiresAt < nowMs) {
            throw IllegalArgumentException("Kopplungs-Code ist abgelaufen. Bitte neuen QR-Code erzeugen.")
        }
        val port = params["port"]?.toIntOrNull()
        if (port != null && (port <= 0 || port > 65535)) {
            throw IllegalArgumentException("Ungültiger Port im Kopplungs-Code.")
        }

        return PairingPayload(
            version = version,
            deviceId = deviceId,
            deviceName = deviceName,
            pairingSecret = key,
            host = params["ip"]?.takeIf { it.isNotBlank() },
            port = port,
            expiresAt = expiresAt
        )
    }

    fun computeHandshakeProof(
        pairingSecretBase64Url: String,
        deviceId: String,
        ephemeralPubKey: ByteArray,
        nonce: ByteArray
    ): ByteArray {
        val secretBytes = fromBase64Url(pairingSecretBase64Url)
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(secretBytes, "HmacSHA256"))
        mac.update(deviceId.toByteArray(Charsets.UTF_8))
        mac.update(ephemeralPubKey)
        mac.update(nonce)
        return mac.doFinal()
    }

    fun verifyHandshakeProof(
        pairingSecretBase64Url: String,
        deviceId: String,
        ephemeralPubKey: ByteArray,
        nonce: ByteArray,
        proof: ByteArray
    ): Boolean {
        return try {
            val expected = computeHandshakeProof(pairingSecretBase64Url, deviceId, ephemeralPubKey, nonce)
            MessageDigest.isEqual(expected, proof)
        } catch (_: Exception) {
            false
        }
    }

    fun deriveSessionKeys(
        ownPrivateKey: X25519PrivateKeyParameters,
        peerPublicKeyBytes: ByteArray,
        pairingSecretBase64Url: String,
        isInitiator: Boolean
    ): SessionKeys {
        val peerPub = X25519PublicKeyParameters(peerPublicKeyBytes, 0)
        val agreement = X25519Agreement()
        agreement.init(ownPrivateKey)
        val shared = ByteArray(agreement.agreementSize)
        agreement.calculateAgreement(peerPub, shared, 0)

        val salt = fromBase64Url(pairingSecretBase64Url)
        val i2r = hkdfSha256(shared, salt, "notizensync-v2-i2r".toByteArray(Charsets.UTF_8), 32)
        val r2i = hkdfSha256(shared, salt, "notizensync-v2-r2i".toByteArray(Charsets.UTF_8), 32)

        return if (isInitiator) SessionKeys(i2r, r2i) else SessionKeys(r2i, i2r)
    }

    private fun hkdfSha256(ikm: ByteArray, salt: ByteArray, info: ByteArray, length: Int): ByteArray {
        val gen = HKDFBytesGenerator(SHA256Digest())
        gen.init(HKDFParameters(ikm, salt, info))
        val out = ByteArray(length)
        gen.generateBytes(out, 0, length)
        return out
    }

    fun makeNonce(counter: Long): ByteArray {
        val nonce = ByteArray(12)
        for (i in 0 until 8) {
            nonce[4 + i] = ((counter ushr (56 - i * 8)) and 0xff).toByte()
        }
        return nonce
    }

    fun encryptBytes(key: ByteArray, counter: Long, plaintext: ByteArray): ByteArray {
        val cipher = ChaCha20Poly1305()
        cipher.init(true, AEADParameters(KeyParameter(key), 128, makeNonce(counter), null))
        val out = ByteArray(cipher.getOutputSize(plaintext.size))
        val len = cipher.processBytes(plaintext, 0, plaintext.size, out, 0)
        cipher.doFinal(out, len)
        return out
    }

    fun decryptBytes(key: ByteArray, counter: Long, combined: ByteArray): ByteArray {
        val cipher = ChaCha20Poly1305()
        cipher.init(false, AEADParameters(KeyParameter(key), 128, makeNonce(counter), null))
        val out = ByteArray(cipher.getOutputSize(combined.size))
        val len = cipher.processBytes(combined, 0, combined.size, out, 0)
        val finalLen = cipher.doFinal(out, len)
        return out.copyOf(len + finalLen)
    }

    fun encodeLengthPrefixed(payload: ByteArray): ByteArray {
        val len = payload.size
        val frame = ByteArray(4 + len)
        frame[0] = ((len ushr 24) and 0xff).toByte()
        frame[1] = ((len ushr 16) and 0xff).toByte()
        frame[2] = ((len ushr 8) and 0xff).toByte()
        frame[3] = (len and 0xff).toByte()
        System.arraycopy(payload, 0, frame, 4, len)
        return frame
    }
}

class LengthPrefixedFrameDecoder(private val maxFrameBytes: Int = 16 * 1024 * 1024) {
    private val stream = ByteArrayOutputStream()

    fun push(chunk: ByteArray): List<ByteArray> {
        stream.write(chunk)
        var bytes = stream.toByteArray()
        var offset = 0
        val frames = mutableListOf<ByteArray>()

        while (bytes.size - offset >= 4) {
            val len = ((bytes[offset].toInt() and 0xff) shl 24) or
                ((bytes[offset + 1].toInt() and 0xff) shl 16) or
                ((bytes[offset + 2].toInt() and 0xff) shl 8) or
                (bytes[offset + 3].toInt() and 0xff)
            if (len < 0 || len > maxFrameBytes) {
                throw IllegalStateException("Frame überschreitet Maximalgröße ($len Bytes)")
            }
            if (bytes.size - offset < 4 + len) {
                break
            }
            frames.add(bytes.copyOfRange(offset + 4, offset + 4 + len))
            offset += 4 + len
        }

        if (offset > 0) {
            stream.reset()
            if (offset < bytes.size) {
                stream.write(bytes, offset, bytes.size - offset)
            }
        }
        return frames
    }
}
