package de.thomas.notizensync.data

import android.content.Context
import android.content.SharedPreferences
import android.os.Build
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import de.thomas.notizensync.core.DeviceIdentity
import de.thomas.notizensync.core.PairedPeer
import de.thomas.notizensync.core.PeerRole
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.util.UUID

@Serializable
private data class StoredPeerFile(
    val identity: DeviceIdentity,
    val peers: List<PairedPeer> = emptyList()
)

class PeerStore(context: Context) {
    private val json = Json { ignoreUnknownKeys = true }
    private val prefs: SharedPreferences
    private val lock = Any()
    private var state: StoredPeerFile

    init {
        prefs = runCatching {
            val masterKey = MasterKey.Builder(context)
                .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
                .build()
            EncryptedSharedPreferences.create(
                context,
                "notizensync_peers_secure",
                masterKey,
                EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
                EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM
            )
        }.getOrElse {
            context.getSharedPreferences("notizensync_peers_fallback", Context.MODE_PRIVATE)
        }

        val raw = prefs.getString("state_v2", null)
        val loaded = raw?.let { runCatching { json.decodeFromString<StoredPeerFile>(it) }.getOrNull() }
        if (loaded != null) {
            state = loaded
        } else {
            val defaultName = Build.MODEL?.takeIf { it.isNotBlank() } ?: "Pixel 9"
            state = StoredPeerFile(
                identity = DeviceIdentity(
                    deviceId = UUID.randomUUID().toString().lowercase(),
                    deviceName = defaultName
                ),
                peers = emptyList()
            )
            saveLocked()
        }
    }

    private fun saveLocked() {
        prefs.edit().putString("state_v2", json.encodeToString(state)).apply()
    }

    fun getIdentity(): DeviceIdentity = synchronized(lock) { state.identity }

    fun setDeviceName(name: String): DeviceIdentity = synchronized(lock) {
        val trimmed = name.trim()
        if (trimmed.isNotEmpty()) {
            state = state.copy(identity = state.identity.copy(deviceName = trimmed))
            saveLocked()
        }
        state.identity
    }

    fun listPeers(): List<PairedPeer> = synchronized(lock) { state.peers }

    fun getPeer(deviceId: String): PairedPeer? = synchronized(lock) {
        state.peers.firstOrNull { it.deviceId == deviceId }
    }

    fun upsertPeer(peer: PairedPeer) = synchronized(lock) {
        val list = state.peers.toMutableList()
        val idx = list.indexOfFirst { it.deviceId == peer.deviceId }
        if (idx >= 0) {
            val cur = list[idx]
            list[idx] = cur.copy(
                name = peer.name,
                role = peer.role,
                pairingSecret = peer.pairingSecret,
                lastHost = peer.lastHost ?: cur.lastHost,
                lastPort = peer.lastPort ?: cur.lastPort,
                lastSyncedAt = peer.lastSyncedAt ?: cur.lastSyncedAt
            )
        } else {
            list.add(peer)
        }
        state = state.copy(peers = list)
        saveLocked()
    }

    fun setPeerRole(deviceId: String, role: PeerRole) = synchronized(lock) {
        state = state.copy(peers = state.peers.map { if (it.deviceId == deviceId) it.copy(role = role) else it })
        saveLocked()
    }

    fun updatePeerEndpoint(deviceId: String, host: String, port: Int) = synchronized(lock) {
        state = state.copy(
            peers = state.peers.map {
                if (it.deviceId == deviceId) it.copy(lastHost = host, lastPort = port) else it
            }
        )
        saveLocked()
    }

    fun updatePeerLastSynced(deviceId: String, syncedAt: Long) = synchronized(lock) {
        state = state.copy(
            peers = state.peers.map {
                if (it.deviceId == deviceId) it.copy(lastSyncedAt = syncedAt) else it
            }
        )
        saveLocked()
    }

    fun removePeer(deviceId: String) = synchronized(lock) {
        state = state.copy(peers = state.peers.filterNot { it.deviceId == deviceId })
        saveLocked()
    }
}
