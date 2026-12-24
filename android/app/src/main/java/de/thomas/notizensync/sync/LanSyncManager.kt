package de.thomas.notizensync.sync

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.util.Log
import androidx.annotation.RequiresApi
import de.thomas.notizensync.core.DeviceIdentity
import de.thomas.notizensync.core.DiscoveredLanDevice
import de.thomas.notizensync.core.NoteRecord
import de.thomas.notizensync.core.NoteRevision
import de.thomas.notizensync.core.PairedPeer
import de.thomas.notizensync.core.PairingPayload
import de.thomas.notizensync.core.PeerRole
import de.thomas.notizensync.core.SyncConnectionState
import de.thomas.notizensync.core.SyncPeerStatus
import de.thomas.notizensync.core.SyncRunSummary
import de.thomas.notizensync.core.SyncStatus
import de.thomas.notizensync.crypto.SyncCrypto
import de.thomas.notizensync.data.AttachmentStore
import de.thomas.notizensync.data.NotesRepository
import de.thomas.notizensync.data.PeerStore
import de.thomas.notizensync.data.PeerSyncBaseline
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.net.Inet4Address
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

data class LastTransferSummary(
    val peerId: String,
    val peerName: String,
    val sentNotes: Int,
    val receivedNotes: Int,
    val timestampMs: Long
)

class LanSyncManager(
    context: Context,
    val db: NotesRepository,
    val peerStore: PeerStore,
    val attachmentStore: AttachmentStore = AttachmentStore.forContext(context)
) {
    companion object {
        const val DEFAULT_SYNC_PORT = 47831
        const val SERVICE_TYPE = "_notizensync._tcp."
        private const val TAG = "NotizenSyncLAN"
    }

    private val appContext = context.applicationContext
    private val nsdManager = appContext.getSystemService(Context.NSD_SERVICE) as? NsdManager
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val _syncStatus = MutableStateFlow(SyncStatus())
    val syncStatus: StateFlow<SyncStatus> = _syncStatus.asStateFlow()

    private val _dataTick = MutableStateFlow(0)
    val dataTick: StateFlow<Int> = _dataTick.asStateFlow()

    private val _lastTransfer = MutableStateFlow<LastTransferSummary?>(null)
    val lastTransfer: StateFlow<LastTransferSummary?> = _lastTransfer.asStateFlow()

    private var serverSocket: ServerSocket? = null
    private var listeningPort: Int? = null
    private var started = false

    private val onlinePeers = ConcurrentHashMap<String, Triple<String, Int, String>>()
    private val serviceNameToPeerId = ConcurrentHashMap<String, String>()
    private val activeServiceCallbacks = ConcurrentHashMap<String, Any>()
    private val nsdExecutor = Executors.newSingleThreadExecutor()
    private val inFlightSyncs = ConcurrentHashMap<String, CompletableDeferred<SyncRunSummary>>()
    private val peerErrors = ConcurrentHashMap<String, String>()
    @Volatile private var lastGlobalSyncAt: Long? = null
    @Volatile private var lastError: String? = null
    @Volatile private var pendingPairing: Triple<String, Long, PeerRole>? = null

    private var registrationListener: NsdManager.RegistrationListener? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null
    private var autoSyncJob: Job? = null

    init {
        refreshStatus()
    }

    private fun createAdapter(remoteHost: String?): SyncStorageAdapter = object : SyncStorageAdapter {
        override fun getDeviceIdentity(): DeviceIdentity = peerStore.getIdentity()
        override fun getPairedPeer(deviceId: String): PairedPeer? = peerStore.getPeer(deviceId)
        override fun getListeningPort(): Int? = listeningPort
        override fun onPeerEndpointLearned(peerId: String, listeningPort: Int) {
            if (!remoteHost.isNullOrBlank() && listeningPort > 0) {
                peerStore.updatePeerEndpoint(peerId, remoteHost, listeningPort)
                refreshStatus()
            }
        }

        override fun acceptPendingPairing(
            deviceId: String,
            deviceName: String,
            verify: (String) -> Boolean
        ): PairedPeer? {
            val pending = pendingPairing ?: return null
            if (pending.second < System.currentTimeMillis()) return null
            if (!verify(pending.first)) return null
            val peer = PairedPeer(
                deviceId = deviceId,
                name = deviceName,
                role = pending.third,
                pairingSecret = pending.first,
                lastHost = remoteHost,
                pairedAt = System.currentTimeMillis()
            )
            peerStore.upsertPeer(peer)
            pendingPairing = null
            refreshStatus()
            return peer
        }

        override suspend fun listAllNotesIncludingDeleted(): List<NoteRecord> =
            db.listAllNotesIncludingDeleted()

        override suspend fun getPeerBaseline(peerId: String, noteId: String): PeerSyncBaseline? =
            db.getPeerBaseline(peerId, noteId)

        override suspend fun setPeerBaseline(
            peerId: String,
            noteId: String,
            baseBodyText: String,
            lastSyncedHash: String,
            syncedAt: Long
        ) = db.setPeerBaseline(peerId, noteId, baseBodyText, lastSyncedHash, syncedAt)

        override suspend fun applySyncedNote(note: NoteRecord, revisions: List<NoteRevision>) =
            db.applySyncedNote(note, revisions)

        override fun updatePeerLastSynced(deviceId: String, syncedAt: Long) {
            peerStore.updatePeerLastSynced(deviceId, syncedAt)
        }

        override fun hasAttachment(sha256: String): Boolean =
            attachmentStore.hasAttachment(sha256)

        override fun readAttachment(sha256: String): ByteArray? =
            attachmentStore.readAttachment(sha256)

        override fun saveAttachment(sha256: String, mimeType: String, data: ByteArray) {
            attachmentStore.saveRawAttachment(sha256, data)
        }
    }

    fun start() {
        if (started) return
        started = true
        scope.launch {
            runCatching { db.purgeExpiredTrash() }
            startTcpServer()
            startNsd()
            refreshStatus()
        }
    }

    fun stop() {
        if (!started) return
        started = false
        runCatching { registrationListener?.let { nsdManager?.unregisterService(it) } }
        runCatching { discoveryListener?.let { nsdManager?.stopServiceDiscovery(it) } }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val nsd = nsdManager
            if (nsd != null) {
                activeServiceCallbacks.values.forEach { cb ->
                    runCatching { unregisterCallbackApi34(nsd, cb) }
                }
            }
        }
        activeServiceCallbacks.clear()
        serviceNameToPeerId.clear()
        onlinePeers.clear()
        registrationListener = null
        discoveryListener = null
        runCatching { serverSocket?.close() }
        serverSocket = null
        listeningPort = null
        refreshStatus()
    }

    private fun startTcpServer() {
        val srv = runCatching { ServerSocket(DEFAULT_SYNC_PORT) }
            .getOrElse { ServerSocket(0) }
        serverSocket = srv
        listeningPort = srv.localPort

        scope.launch {
            while (started && !srv.isClosed) {
                try {
                    val client = srv.accept()
                    val remoteHost = client.inetAddress?.hostAddress?.removePrefix("::ffff:")
                    scope.launch {
                        try {
                            val res = SyncProtocol.runSessionOnSocket(
                                socket = client,
                                storage = createAdapter(remoteHost),
                                isInitiator = false
                            )
                            val now = System.currentTimeMillis()
                            lastGlobalSyncAt = now
                            if (res.sentNotes > 0 || res.receivedNotes > 0) {
                                _lastTransfer.value = LastTransferSummary(
                                    peerId = res.peerId,
                                    peerName = res.peerName,
                                    sentNotes = res.sentNotes,
                                    receivedNotes = res.receivedNotes,
                                    timestampMs = now
                                )
                            }
                            peerErrors.remove(res.peerId)
                            _dataTick.value += 1
                            refreshStatus()
                        } catch (t: Throwable) {
                            Log.e(TAG, "Incoming sync error", t)
                            lastError = t.message
                            refreshStatus()
                        }
                    }
                } catch (_: Throwable) {
                    if (!started) break
                }
            }
        }
    }

    private fun startNsd() {
        val nsd = nsdManager ?: return
        val identity = peerStore.getIdentity()
        val port = listeningPort ?: return

        val info = NsdServiceInfo().apply {
            serviceName = "NotizenSync-${identity.deviceId.take(8)}"
            serviceType = SERVICE_TYPE
            setPort(port)
            setAttribute("deviceId", identity.deviceId)
            setAttribute("deviceName", identity.deviceName)
        }

        val regListener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(serviceInfo: NsdServiceInfo) {}
            override fun onRegistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                Log.w(TAG, "NSD register failed: $errorCode")
            }
            override fun onServiceUnregistered(serviceInfo: NsdServiceInfo) {}
            override fun onUnregistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {}
        }
        registrationListener = regListener
        runCatching { nsd.registerService(info, NsdManager.PROTOCOL_DNS_SD, regListener) }

        val discListener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {}
            override fun onServiceFound(service: NsdServiceInfo) {
                if (!service.serviceType.contains("notizensync", ignoreCase = true)) return
                if (service.serviceName == "NotizenSync-${identity.deviceId.take(8)}") return
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                    registerCallbackApi34(nsd, service, identity.deviceId)
                } else {
                    nsdExecutor.execute {
                        runCatching {
                            @Suppress("DEPRECATION")
                            nsd.resolveService(service, object : NsdManager.ResolveListener {
                                override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                                    Log.w(TAG, "NSD resolve failed for ${serviceInfo.serviceName}: $errorCode")
                                }
                                override fun onServiceResolved(resolved: NsdServiceInfo) {
                                    @Suppress("DEPRECATION")
                                    val host = resolved.host?.hostAddress?.removePrefix("::ffff:") ?: return
                                    handleResolvedService(
                                        serviceName = resolved.serviceName,
                                        attrs = resolved.attributes,
                                        host = host,
                                        remotePort = resolved.port,
                                        ownDeviceId = identity.deviceId
                                    )
                                }
                            })
                        }
                    }
                }
            }

            override fun onServiceLost(service: NsdServiceInfo) {
                val lostId = serviceNameToPeerId.remove(service.serviceName)
                if (lostId != null) {
                    onlinePeers.remove(lostId)
                    peerErrors.remove(lostId)
                    if (peerErrors.isEmpty()) lastError = null
                    refreshStatus()
                }
            }
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                runCatching { nsd.stopServiceDiscovery(this) }
            }
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
        }
        discoveryListener = discListener
        runCatching { nsd.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, discListener) }
    }

    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private fun registerCallbackApi34(nsd: NsdManager, service: NsdServiceInfo, ownDeviceId: String) {
        val svcName = service.serviceName
        if (activeServiceCallbacks.containsKey(svcName)) return
        val cb = object : NsdManager.ServiceInfoCallback {
            override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {
                activeServiceCallbacks.remove(svcName)
                Log.w(TAG, "NSD ServiceInfoCallback registration failed ($svcName): $errorCode")
            }

            override fun onServiceUpdated(resolved: NsdServiceInfo) {
                val addrs = resolved.hostAddresses
                val host = (addrs.firstOrNull { it is Inet4Address } ?: addrs.firstOrNull())
                    ?.hostAddress?.removePrefix("::ffff:") ?: return
                handleResolvedService(
                    serviceName = resolved.serviceName,
                    attrs = resolved.attributes,
                    host = host,
                    remotePort = resolved.port,
                    ownDeviceId = ownDeviceId
                )
            }

            override fun onServiceLost() {
                val lostId = serviceNameToPeerId.remove(svcName)
                if (lostId != null) {
                    onlinePeers.remove(lostId)
                    peerErrors.remove(lostId)
                    if (peerErrors.isEmpty()) lastError = null
                    refreshStatus()
                }
            }

            override fun onServiceInfoCallbackUnregistered() {
                activeServiceCallbacks.remove(svcName)
            }
        }
        activeServiceCallbacks[svcName] = cb
        runCatching { nsd.registerServiceInfoCallback(service, nsdExecutor, cb) }
            .onFailure { activeServiceCallbacks.remove(svcName) }
    }

    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private fun unregisterCallbackApi34(nsd: NsdManager, callback: Any) {
        (callback as? NsdManager.ServiceInfoCallback)?.let {
            nsd.unregisterServiceInfoCallback(it)
        }
    }

    private fun handleResolvedService(
        serviceName: String,
        attrs: Map<String, ByteArray?>,
        host: String,
        remotePort: Int,
        ownDeviceId: String
    ) {
        val remoteId = attrs["deviceId"]?.toString(Charsets.UTF_8)
            ?: attrs["deviceid"]?.toString(Charsets.UTF_8)
            ?: return
        if (remoteId == ownDeviceId) return
        val remoteName = attrs["deviceName"]?.toString(Charsets.UTF_8)
            ?: attrs["devicename"]?.toString(Charsets.UTF_8)
            ?: serviceName
        serviceNameToPeerId[serviceName] = remoteId
        onlinePeers[remoteId] = Triple(host, remotePort, remoteName)
        Log.i(TAG, "Resolved peer $remoteName ($remoteId) at $host:$remotePort")
        if (peerStore.getPeer(remoteId) != null) {
            peerStore.updatePeerEndpoint(remoteId, host, remotePort)
            if (ownDeviceId < remoteId) {
                scope.launch { syncPeer(remoteId) }
            }
        }
        refreshStatus()
    }

    fun createPairingQr(role: PeerRole): Pair<String, Long> {
        val id = peerStore.getIdentity()
        val secret = SyncCrypto.generatePairingSecret()
        val expiresAt = System.currentTimeMillis() + 5 * 60 * 1000L
        pendingPairing = Triple(secret, expiresAt, role)
        val uri = SyncCrypto.createPairingUri(
            PairingPayload(
                version = 2,
                deviceId = id.deviceId,
                deviceName = id.deviceName,
                pairingSecret = secret,
                host = getLocalLanIp(),
                port = listeningPort ?: DEFAULT_SYNC_PORT,
                expiresAt = expiresAt
            )
        )
        return uri to expiresAt
    }

    suspend fun pairFromUri(uri: String, role: PeerRole): SyncRunSummary {
        val payload = SyncCrypto.parsePairingUri(uri)
        peerStore.upsertPeer(
            PairedPeer(
                deviceId = payload.deviceId,
                name = payload.deviceName,
                role = role,
                pairingSecret = payload.pairingSecret,
                lastHost = payload.host,
                lastPort = payload.port,
                pairedAt = System.currentTimeMillis()
            )
        )
        refreshStatus()
        return syncPeer(payload.deviceId, payload.host, payload.port)
    }

    fun hasOnlineSyncPeer(): Boolean =
        peerStore.listPeers().any { onlinePeers.containsKey(it.deviceId) }

    fun recentTransferSummary(peerId: String? = null, maxAgeMs: Long = 10_000L): LastTransferSummary? {
        val last = _lastTransfer.value ?: return null
        if (System.currentTimeMillis() - last.timestampMs > maxAgeMs) return null
        if (peerId != null && last.peerId != peerId) return null
        return last
    }

    suspend fun syncPeer(
        deviceId: String,
        overrideHost: String? = null,
        overridePort: Int? = null
    ): SyncRunSummary = withContext(Dispatchers.IO) {
        val myDeferred = CompletableDeferred<SyncRunSummary>()
        val existing = inFlightSyncs.putIfAbsent(deviceId, myDeferred)
        if (existing != null) {
            return@withContext existing.await()
        }

        var result = SyncRunSummary(status = _syncStatus.value)
        try {
            val peer = peerStore.getPeer(deviceId)
            if (peer == null) {
                result = SyncRunSummary(errors = listOf("Gerät nicht gekoppelt."), status = _syncStatus.value)
                return@withContext result
            }

            val hasExplicitOverride = !overrideHost.isNullOrBlank() && overridePort != null
            if (!hasExplicitOverride && !onlinePeers.containsKey(deviceId)) {
                result = SyncRunSummary(status = _syncStatus.value)
                return@withContext result
            }

            val candidates = linkedSetOf<Pair<String, Int>>()
            if (!overrideHost.isNullOrBlank() && overridePort != null) {
                candidates.add(overrideHost to overridePort)
            }
            onlinePeers[deviceId]?.let { candidates.add(it.first to it.second) }
            if (!peer.lastHost.isNullOrBlank() && peer.lastPort != null) {
                candidates.add(peer.lastHost to peer.lastPort)
            }
            if (candidates.isEmpty()) {
                val msg = "${peer.name}: Aktuell nicht im WLAN erreichbar."
                peerErrors[deviceId] = msg
                refreshStatus()
                result = SyncRunSummary(errors = listOf(msg), status = _syncStatus.value)
                return@withContext result
            }

            peerErrors.remove(deviceId)
            refreshStatus()

            try {
                var connectedSocket: Socket? = null
                var connectedHost: String? = null
                var connectedPort: Int? = null
                var lastConnectErr: Throwable? = null

                for ((candHost, candPort) in candidates) {
                    val sock = Socket()
                    try {
                        sock.connect(InetSocketAddress(candHost, candPort), 5000)
                        connectedSocket = sock
                        connectedHost = candHost
                        connectedPort = candPort
                        break
                    } catch (t: Throwable) {
                        runCatching { sock.close() }
                        lastConnectErr = t
                        Log.w(TAG, "Connect candidate $candHost:$candPort failed: ${t.message}")
                    }
                }

                val socket = connectedSocket ?: throw (lastConnectErr ?: IllegalStateException("Verbindung fehlgeschlagen"))
                val host = connectedHost!!
                val port = connectedPort!!
                val res = SyncProtocol.runSessionOnSocket(
                    socket = socket,
                    storage = createAdapter(host),
                    isInitiator = true,
                    expectedPeerId = deviceId
                )
                peerStore.updatePeerEndpoint(deviceId, host, port)
                if (!hasExplicitOverride) {
                    onlinePeers[deviceId] = Triple(host, port, peer.name)
                }
                val now = System.currentTimeMillis()
                lastError = null
                lastGlobalSyncAt = now
                if (res.sentNotes > 0 || res.receivedNotes > 0) {
                    _lastTransfer.value = LastTransferSummary(
                        peerId = deviceId,
                        peerName = peer.name,
                        sentNotes = res.sentNotes,
                        receivedNotes = res.receivedNotes,
                        timestampMs = now
                    )
                }
                _dataTick.value += 1
                refreshStatus()
                result = SyncRunSummary(
                    syncedPeers = 1,
                    sentNotes = res.sentNotes,
                    receivedNotes = res.receivedNotes,
                    errors = emptyList(),
                    status = _syncStatus.value
                )
            } catch (t: Throwable) {
                Log.e(TAG, "Outgoing sync error", t)
                val msg = "${peer.name}: ${t.message ?: "Verbindungsfehler"}"
                peerErrors[deviceId] = msg
                lastError = msg
                refreshStatus()
                result = SyncRunSummary(errors = listOf(msg), status = _syncStatus.value)
            }
            return@withContext result
        } finally {
            inFlightSyncs.remove(deviceId, myDeferred)
            if (!myDeferred.isCompleted) {
                myDeferred.complete(result)
            }
            refreshStatus()
        }
    }

    suspend fun syncAllPeers(): SyncRunSummary {
        val onlinePaired = peerStore.listPeers().filter { onlinePeers.containsKey(it.deviceId) }
        if (onlinePaired.isEmpty()) {
            return SyncRunSummary(status = _syncStatus.value)
        }
        var synced = 0
        var sent = 0
        var received = 0
        val errors = mutableListOf<String>()
        for (p in onlinePaired) {
            val res = syncPeer(p.deviceId)
            synced += res.syncedPeers
            sent += res.sentNotes
            received += res.receivedNotes
            errors.addAll(res.errors)
        }
        return SyncRunSummary(synced, sent, received, errors, _syncStatus.value)
    }

    fun notifyNotesChanged(triggerSync: Boolean = true, immediate: Boolean = false) {
        _dataTick.value += 1
        if (!triggerSync || !started || !hasOnlineSyncPeer()) return
        autoSyncJob?.cancel()
        autoSyncJob = scope.launch {
            if (!immediate) delay(1200)
            if (started && hasOnlineSyncPeer()) {
                syncAllPeers()
            }
        }
    }

    fun setDeviceName(name: String) {
        val trimmed = name.trim()
        if (trimmed.isEmpty()) return
        if (trimmed == peerStore.getIdentity().deviceName) {
            refreshStatus()
            return
        }
        peerStore.setDeviceName(trimmed)
        if (started) {
            stop()
            start()
        } else {
            refreshStatus()
        }
    }

    fun setPeerRole(deviceId: String, role: PeerRole) {
        peerStore.setPeerRole(deviceId, role)
        refreshStatus()
    }

    fun removePeer(deviceId: String) {
        peerStore.removePeer(deviceId)
        peerErrors.remove(deviceId)
        refreshStatus()
    }

    private fun refreshStatus() {
        val pairedPeers = peerStore.listPeers()
        val pairedById = pairedPeers.associateBy { it.deviceId }

        val peers = pairedPeers.map { p ->
            val online = onlinePeers[p.deviceId]
            val isOnline = online != null
            SyncPeerStatus(
                deviceId = p.deviceId,
                name = p.name,
                role = p.role,
                online = isOnline,
                host = online?.first ?: p.lastHost,
                port = online?.second ?: p.lastPort,
                lastSyncedAt = p.lastSyncedAt,
                syncing = inFlightSyncs.containsKey(p.deviceId),
                lastError = peerErrors[p.deviceId]
            )
        }.sortedWith(compareByDescending<SyncPeerStatus> { it.online }.thenBy { it.name.lowercase() })

        val discoveredDevices = onlinePeers.entries.map { (deviceId, triple) ->
            val paired = pairedById[deviceId]
            DiscoveredLanDevice(
                deviceId = deviceId,
                name = paired?.name ?: triple.third,
                host = triple.first,
                port = triple.second,
                isPaired = paired != null
            )
        }.sortedBy { it.name.lowercase() }

        _syncStatus.value = SyncStatus(
            state = when {
                inFlightSyncs.isNotEmpty() -> SyncConnectionState.SYNCING
                started -> SyncConnectionState.DISCOVERING
                else -> SyncConnectionState.IDLE
            },
            listeningPort = listeningPort,
            localIp = getLocalLanIp(),
            peers = peers,
            discoveredDevices = discoveredDevices,
            lastGlobalSyncAt = lastGlobalSyncAt,
            lastError = lastError
        )
    }

    private fun getLocalLanIp(): String? = runCatching {
        NetworkInterface.getNetworkInterfaces()?.toList()
            ?.flatMap { it.inetAddresses.toList() }
            ?.firstOrNull { addr -> !addr.isLoopbackAddress && addr is Inet4Address }
            ?.hostAddress
    }.getOrNull()
}
