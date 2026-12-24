import Darwin
import Foundation
import Network

private final class NWByteStream: ByteStream, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "de.thomas.notizensync.nwstream")
    private var onData: (@Sendable (Data) -> Void)?
    private var onClose: (@Sendable (Error?) -> Void)?
    private var startedReceive = false
    private var closed = false

    init(connection: NWConnection) {
        self.connection = connection
    }

    func setHandlers(onData: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.onData = onData
            self.onClose = onClose
            self.connection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .failed(let err):
                    self.notifyClose(err)
                case .cancelled:
                    self.notifyClose(nil)
                default:
                    break
                }
            }
            if !self.startedReceive {
                self.startedReceive = true
                self.receiveLoop()
            }
        }
    }

    private func receiveLoop() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.onData?(data)
            }
            if let error {
                self.notifyClose(error)
                return
            }
            if isComplete {
                self.notifyClose(nil)
                return
            }
            self.receiveLoop()
        }
    }

    func send(_ data: Data) {
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    func close() {
        queue.async {
            guard !self.closed else { return }
            self.closed = true
            self.connection.cancel()
        }
    }

    private func notifyClose(_ error: Error?) {
        queue.async {
            guard !self.closed else { return }
            self.closed = true
            self.onClose?(error)
        }
    }
}

private final class SharedSyncBox: @unchecked Sendable {
    private let lock = NSLock()
    private var listeningPortValue: Int?
    private var pendingPairingValue: (secret: String, expiresAt: Int64, role: PeerRole)?

    var listeningPort: Int? {
        get { lock.withLock { listeningPortValue } }
        set { lock.withLock { listeningPortValue = newValue } }
    }

    func setPendingPairing(_ val: (secret: String, expiresAt: Int64, role: PeerRole)?) {
        lock.withLock { pendingPairingValue = val }
    }

    func consumePendingPairingIfValid(now: Int64, verify: (String) -> Bool) -> (secret: String, role: PeerRole)? {
        lock.withLock {
            guard let pending = pendingPairingValue, pending.expiresAt >= now else {
                return nil
            }
            guard verify(pending.secret) else {
                return nil
            }
            pendingPairingValue = nil
            return (pending.secret, pending.role)
        }
    }
}

public struct LastTransferSummary: Equatable, Sendable {
    public let peerId: String
    public let peerName: String
    public let sentNotes: Int
    public let receivedNotes: Int
    public let timestampMs: Int64

    public init(peerId: String, peerName: String, sentNotes: Int, receivedNotes: Int, timestampMs: Int64) {
        self.peerId = peerId
        self.peerName = peerName
        self.sentNotes = sentNotes
        self.receivedNotes = receivedNotes
        self.timestampMs = timestampMs
    }
}

@MainActor
public final class LanSyncManager: ObservableObject {
    public static let defaultSyncPort: UInt16 = 47831
    public static let bonjourType = "_notizensync._tcp"

    @Published public private(set) var syncStatus = SyncStatus()
    @Published public private(set) var identity: DeviceIdentity
    @Published public private(set) var changeTick: Int = 0
    @Published public private(set) var lastTransfer: LastTransferSummary?

    public var hasOnlineSyncPeer: Bool {
        syncStatus.peers.contains(where: \.online)
    }

    public func recentTransferSummary(peerId: String? = nil, maxAgeMs: Int64 = 10_000) -> LastTransferSummary? {
        guard let last = lastTransfer else { return nil }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        guard nowMs - last.timestampMs <= maxAgeMs else { return nil }
        if let peerId, last.peerId != peerId { return nil }
        return last
    }

    public let db: NotesDatabase
    public let peerStore: PeerStore
    public let attachmentStore: AttachmentStore

    private var listener: NWListener?
    private var browser: NWBrowser?
    private let sharedBox = SharedSyncBox()
    private var listeningPort: Int? {
        get { sharedBox.listeningPort }
        set { sharedBox.listeningPort = newValue }
    }
    private var onlineEndpoints: [String: (endpoint: NWEndpoint, host: String?, port: Int?, name: String)] = [:]
    private var activeSyncs = Set<String>()
    private var inFlightSyncs: [String: Task<SyncRunSummary, Never>] = [:]
    private var peerErrors: [String: String] = [:]
    private var lastGlobalSyncAt: Int64?
    private var lastError: String?
    private var isStarted = false

    public init(db: NotesDatabase, peerStore: PeerStore, attachmentStore: AttachmentStore = AttachmentStore()) {
        self.db = db
        self.peerStore = peerStore
        self.attachmentStore = attachmentStore
        self.identity = peerStore.getIdentity()
        refreshStatus()
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        startListener(port: Self.defaultSyncPort, retriesLeft: 1)
        startBrowser()
        refreshStatus()
    }

    public func stop() {
        isStarted = false
        browser?.cancel()
        browser = nil
        listener?.cancel()
        listener = nil
        listeningPort = nil
        onlineEndpoints.removeAll()
        refreshStatus()
    }

    private func startListener(port: UInt16, retriesLeft: Int = 1) {
        guard isStarted else { return }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let nwPort = port == 0 ? NWEndpoint.Port.any : NWEndpoint.Port(rawValue: port)!
            let listener = try NWListener(using: params, on: nwPort)

            let id = peerStore.getIdentity()
            let txt = NWTXTRecord(["deviceId": id.deviceId, "deviceName": id.deviceName])
            listener.service = NWListener.Service(
                name: "NotizenSync-\(id.deviceId.prefix(8))",
                type: Self.bonjourType,
                txtRecord: txt
            )

            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self, self.isStarted, self.listener === listener else { return }
                    switch state {
                    case .ready:
                        let bound = listener.port.map { Int($0.rawValue) }
                        NSLog("[NotizenSync] NWListener ready on requested=%d actual=%d", Int(port), bound ?? -1)
                        self.listeningPort = bound
                        self.refreshStatus()
                    case .failed(let err):
                        NSLog("[NotizenSync] NWListener failed on port %d (retriesLeft=%d): %@", Int(port), retriesLeft, err.localizedDescription)
                        listener.cancel()
                        self.listener = nil
                        if port != 0 && retriesLeft > 0 {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                                self?.startListener(port: port, retriesLeft: retriesLeft - 1)
                            }
                        } else if port != 0 {
                            self.startListener(port: 0, retriesLeft: 0)
                        } else {
                            self.lastError = err.localizedDescription
                            self.refreshStatus()
                        }
                    default:
                        break
                    }
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in
                    self?.handleIncomingConnection(connection)
                }
            }

            listener.start(queue: DispatchQueue(label: "de.thomas.notizensync.listener"))
            self.listener = listener
        } catch {
            NSLog("[NotizenSync] NWListener throw on port %d: %@", Int(port), error.localizedDescription)
            if port != 0 && retriesLeft > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    self?.startListener(port: port, retriesLeft: retriesLeft - 1)
                }
            } else if port != 0 {
                startListener(port: 0, retriesLeft: 0)
            } else {
                lastError = error.localizedDescription
                refreshStatus()
            }
        }
    }

    private func startBrowser() {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.bonjourType, domain: "local."), using: params)

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let ownId = self.peerStore.getIdentity().deviceId
                var nextOnline: [String: (endpoint: NWEndpoint, host: String?, port: Int?, name: String)] = [:]

                for result in results {
                    guard case let .bonjour(record) = result.metadata else { continue }
                    let dict = record.dictionary
                    let deviceId = dict["deviceId"] ?? dict["deviceid"]
                    guard let deviceId, deviceId != ownId else { continue }
                    let name = dict["deviceName"] ?? dict["devicename"] ?? deviceId
                    nextOnline[deviceId] = (result.endpoint, nil, nil, name)
                }

                self.onlineEndpoints = nextOnline
                for id in Array(self.peerErrors.keys) where nextOnline[id] == nil {
                    self.peerErrors.removeValue(forKey: id)
                }
                if self.peerErrors.isEmpty {
                    self.lastError = nil
                }
                self.refreshStatus()

                for deviceId in nextOnline.keys {
                    if self.peerStore.getPeer(deviceId: deviceId) != nil && ownId < deviceId {
                        Task { _ = await self.syncPeer(deviceId: deviceId) }
                    }
                }
            }
        }

        browser.start(queue: DispatchQueue(label: "de.thomas.notizensync.browser"))
        self.browser = browser
    }

    private func handleIncomingConnection(_ connection: NWConnection) {
        let remoteHost: String? = {
            if case let .hostPort(host, _) = connection.endpoint {
                return "\(host)".components(separatedBy: "%").first?.replacingOccurrences(of: "::ffff:", with: "")
            }
            return nil
        }()

        let stream = NWByteStream(connection: connection)
        connection.start(queue: DispatchQueue(label: "de.thomas.notizensync.conn.in"))

        let adapter = StorageBridge(
            manager: self,
            remoteHost: remoteHost
        )
        Task {
            do {
                let res = try await SyncProtocol.runSession(stream: stream, storage: adapter, isInitiator: false)
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                self.lastGlobalSyncAt = nowMs
                if res.sentNotes > 0 || res.receivedNotes > 0 {
                    self.lastTransfer = LastTransferSummary(
                        peerId: res.peerId,
                        peerName: res.peerName,
                        sentNotes: res.sentNotes,
                        receivedNotes: res.receivedNotes,
                        timestampMs: nowMs
                    )
                }
                self.peerErrors.removeValue(forKey: res.peerId)
                self.changeTick += 1
                self.refreshStatus()
            } catch {
                self.lastError = error.localizedDescription
                self.refreshStatus()
            }
        }
    }

    public func createPairingQr(role: PeerRole) -> (uri: String, expiresAt: Int64) {
        let id = peerStore.getIdentity()
        let secret = SyncCrypto.generatePairingSecret()
        let expiresAt = Int64(Date().timeIntervalSince1970 * 1000) + 5 * 60 * 1000
        sharedBox.setPendingPairing((secret, expiresAt, role))
        let uri = SyncCrypto.createPairingUri(PairingPayload(
            version: 2,
            deviceId: id.deviceId,
            deviceName: id.deviceName,
            pairingSecret: secret,
            host: Self.localLanIpAddress(),
            port: listeningPort ?? Int(Self.defaultSyncPort),
            expiresAt: expiresAt
        ))
        return (uri, expiresAt)
    }

    public func pairFromUri(_ uri: String, role: PeerRole) async throws -> SyncRunSummary {
        let payload = try SyncCrypto.parsePairingUri(uri)
        let peer = PairedPeer(
            deviceId: payload.deviceId,
            name: payload.deviceName,
            role: role,
            pairingSecret: payload.pairingSecret,
            lastHost: payload.host,
            lastPort: payload.port,
            pairedAt: Int64(Date().timeIntervalSince1970 * 1000)
        )
        peerStore.upsertPeer(peer)
        refreshStatus()
        if let host = payload.host, let port = payload.port {
            return await syncPeer(deviceId: payload.deviceId, overrideHost: host, overridePort: port)
        }
        return await syncPeer(deviceId: payload.deviceId)
    }

    public func setDeviceName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed == identity.deviceName {
            refreshStatus()
            return
        }
        identity = peerStore.setDeviceName(trimmed)
        if let listener {
            let txt = NWTXTRecord(["deviceId": identity.deviceId, "deviceName": identity.deviceName])
            listener.service = NWListener.Service(
                name: "NotizenSync-\(identity.deviceId.prefix(8))",
                type: Self.bonjourType,
                txtRecord: txt
            )
            refreshStatus()
        } else if isStarted {
            startListener(port: Self.defaultSyncPort, retriesLeft: 1)
        } else {
            refreshStatus()
        }
    }

    public func setPeerRole(deviceId: String, role: PeerRole) {
        peerStore.setPeerRole(deviceId: deviceId, role: role)
        refreshStatus()
    }

    public func removePeer(deviceId: String) {
        peerStore.removePeer(deviceId: deviceId)
        peerErrors.removeValue(forKey: deviceId)
        refreshStatus()
    }

    public func syncPeer(deviceId: String, overrideHost: String? = nil, overridePort: Int? = nil) async -> SyncRunSummary {
        if let existing = inFlightSyncs[deviceId] {
            return await existing.value
        }
        guard let peer = peerStore.getPeer(deviceId: deviceId) else {
            return SyncRunSummary(errors: ["Gerät nicht gekoppelt."], status: syncStatus)
        }

        let hasExplicitOverride = (overrideHost != nil && overridePort != nil)
        if !hasExplicitOverride && onlineEndpoints[deviceId] == nil {
            return SyncRunSummary(status: syncStatus)
        }

        var candidates: [(endpoint: NWEndpoint, host: String?, port: Int?)] = []
        if let h = overrideHost, let p = overridePort, let nwPort = NWEndpoint.Port(rawValue: UInt16(p)) {
            candidates.append((.hostPort(host: NWEndpoint.Host(h), port: nwPort), h, p))
        }
        if let bonjour = onlineEndpoints[deviceId] {
            candidates.append((bonjour.endpoint, bonjour.host, bonjour.port))
        }
        if let host = peer.lastHost, let port = peer.lastPort, let nwPort = NWEndpoint.Port(rawValue: UInt16(port)),
           !(overrideHost == host && overridePort == port) {
            candidates.append((.hostPort(host: NWEndpoint.Host(host), port: nwPort), host, port))
        }

        guard !candidates.isEmpty else {
            let msg = "\(peer.name): Aktuell nicht im WLAN gefunden (oder manuellen IP:Port nutzen)."
            peerErrors[deviceId] = msg
            refreshStatus()
            return SyncRunSummary(errors: [msg], status: syncStatus)
        }

        let capturedCandidates = candidates
        activeSyncs.insert(deviceId)
        peerErrors.removeValue(forKey: deviceId)
        refreshStatus()

        let task = Task<SyncRunSummary, Never> { @MainActor [weak self] in
            guard let self else { return SyncRunSummary() }
            defer {
                self.inFlightSyncs.removeValue(forKey: deviceId)
                self.activeSyncs.remove(deviceId)
                self.refreshStatus()
            }

            var connected: (connection: NWConnection, host: String?, port: Int?)?
            var lastConnectError: Error?
            for candidate in capturedCandidates {
                let conn = NWConnection(to: candidate.endpoint, using: .tcp)
                do {
                    try await Self.waitForReady(connection: conn, timeoutSeconds: 5.0)
                    connected = (conn, candidate.host, candidate.port)
                    break
                } catch {
                    lastConnectError = error
                }
            }

            guard let active = connected else {
                let msg = "\(peer.name): \(lastConnectError?.localizedDescription ?? "Verbindung fehlgeschlagen")"
                self.peerErrors[deviceId] = msg
                self.lastError = msg
                self.refreshStatus()
                return SyncRunSummary(errors: [msg], status: self.syncStatus)
            }

            do {
                let remoteHost: String? = active.host ?? {
                    if case let .hostPort(h, _) = active.connection.currentPath?.remoteEndpoint {
                        return "\(h)".components(separatedBy: "%").first?.replacingOccurrences(of: "::ffff:", with: "")
                    }
                    return nil
                }()

                let stream = NWByteStream(connection: active.connection)
                let adapter = StorageBridge(manager: self, remoteHost: remoteHost)
                let res = try await SyncProtocol.runSession(
                    stream: stream,
                    storage: adapter,
                    isInitiator: true,
                    expectedPeerId: deviceId
                )

                if let h = active.host, let p = active.port {
                    self.peerStore.updatePeerEndpoint(deviceId: deviceId, host: h, port: p)
                }
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                self.lastGlobalSyncAt = nowMs
                if res.sentNotes > 0 || res.receivedNotes > 0 {
                    self.lastTransfer = LastTransferSummary(
                        peerId: deviceId,
                        peerName: peer.name,
                        sentNotes: res.sentNotes,
                        receivedNotes: res.receivedNotes,
                        timestampMs: nowMs
                    )
                }
                self.changeTick += 1
                self.refreshStatus()
                return SyncRunSummary(
                    syncedPeers: 1,
                    sentNotes: res.sentNotes,
                    receivedNotes: res.receivedNotes,
                    errors: [],
                    status: self.syncStatus
                )
            } catch {
                let msg = "\(peer.name): \(error.localizedDescription)"
                self.peerErrors[deviceId] = msg
                self.lastError = msg
                self.refreshStatus()
                return SyncRunSummary(errors: [msg], status: self.syncStatus)
            }
        }
        inFlightSyncs[deviceId] = task
        return await task.value
    }

    public func syncAllPeers() async -> SyncRunSummary {
        let onlinePeers = peerStore.listPeers().filter { onlineEndpoints[$0.deviceId] != nil }
        guard !onlinePeers.isEmpty else {
            return SyncRunSummary(status: syncStatus)
        }
        var totalSynced = 0
        var totalSent = 0
        var totalReceived = 0
        var errors: [String] = []
        for peer in onlinePeers {
            let res = await syncPeer(deviceId: peer.deviceId)
            totalSynced += res.syncedPeers
            totalSent += res.sentNotes
            totalReceived += res.receivedNotes
            errors.append(contentsOf: res.errors)
        }
        return SyncRunSummary(
            syncedPeers: totalSynced,
            sentNotes: totalSent,
            receivedNotes: totalReceived,
            errors: errors,
            status: syncStatus
        )
    }

    public func notifyNotesChanged() {
        changeTick += 1
    }

    private func refreshStatus() {
        let pairedPeers = peerStore.listPeers()
        let pairedById = Dictionary(uniqueKeysWithValues: pairedPeers.map { ($0.deviceId, $0) })

        let peers: [SyncPeerStatus] = pairedPeers.map { p in
            let online = onlineEndpoints[p.deviceId] != nil
            return SyncPeerStatus(
                deviceId: p.deviceId,
                name: p.name,
                role: p.role,
                online: online,
                host: onlineEndpoints[p.deviceId]?.host ?? p.lastHost,
                port: onlineEndpoints[p.deviceId]?.port ?? p.lastPort,
                lastSyncedAt: p.lastSyncedAt,
                syncing: activeSyncs.contains(p.deviceId),
                lastError: peerErrors[p.deviceId]
            )
        }.sorted { lhs, rhs in
            if lhs.online != rhs.online { return lhs.online && !rhs.online }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        let discoveredDevices: [DiscoveredLanDevice] = onlineEndpoints.map { deviceId, info in
            let paired = pairedById[deviceId]
            return DiscoveredLanDevice(
                deviceId: deviceId,
                name: paired?.name ?? info.name,
                host: info.host ?? paired?.lastHost,
                port: info.port ?? paired?.lastPort,
                isPaired: paired != nil
            )
        }.sorted { lhs, rhs in
            lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        syncStatus = SyncStatus(
            state: activeSyncs.isEmpty ? (isStarted ? .discovering : .idle) : .syncing,
            listeningPort: listeningPort,
            localIp: Self.localLanIpAddress(),
            peers: peers,
            discoveredDevices: discoveredDevices,
            lastGlobalSyncAt: lastGlobalSyncAt,
            lastError: lastError
        )
    }

    private final class ReadyWaiter: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private let connection: NWConnection
        private let continuation: CheckedContinuation<Void, Error>
        private var timer: DispatchWorkItem?

        init(connection: NWConnection, continuation: CheckedContinuation<Void, Error>, timeoutSeconds: TimeInterval) {
            self.connection = connection
            self.continuation = continuation
            let work = DispatchWorkItem { [weak self] in
                self?.complete(error: NSError(
                    domain: "LanSyncManager",
                    code: 408,
                    userInfo: [NSLocalizedDescriptionKey: "Verbindungs-Timeout"]
                ))
            }
            self.timer = work
            DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds, execute: work)
        }

        func complete(error: Error?) {
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return }
            finished = true
            timer?.cancel()
            timer = nil
            if let error {
                connection.cancel()
                continuation.resume(throwing: error)
            } else {
                continuation.resume()
            }
        }
    }

    private static func waitForReady(connection: NWConnection, timeoutSeconds: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let waiter = ReadyWaiter(connection: connection, continuation: cont, timeoutSeconds: timeoutSeconds)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    waiter.complete(error: nil)
                case .failed(let err):
                    waiter.complete(error: err)
                case .cancelled:
                    waiter.complete(error: NSError(
                        domain: "LanSyncManager",
                        code: 499,
                        userInfo: [NSLocalizedDescriptionKey: "Verbindung abgebrochen"]
                    ))
                default:
                    break
                }
            }
            connection.start(queue: DispatchQueue(label: "de.thomas.notizensync.conn.out"))
        }
    }

    nonisolated fileprivate func currentListeningPort() -> Int? {
        sharedBox.listeningPort
    }

    nonisolated fileprivate func acceptPendingPairingThreadSafe(
        deviceId: String,
        deviceName: String,
        remoteHost: String?,
        verify: (String) -> Bool
    ) -> PairedPeer? {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        guard let matched = sharedBox.consumePendingPairingIfValid(now: now, verify: verify) else {
            return nil
        }
        let peer = PairedPeer(
            deviceId: deviceId,
            name: deviceName,
            role: matched.role,
            pairingSecret: matched.secret,
            lastHost: remoteHost,
            pairedAt: now
        )
        peerStore.upsertPeer(peer)
        Task { @MainActor in
            self.refreshStatus()
        }
        return peer
    }

    fileprivate func recordLearnedEndpoint(peerId: String, host: String?, port: Int) {
        if let host, !host.isEmpty, port > 0 {
            peerStore.updatePeerEndpoint(deviceId: peerId, host: host, port: port)
            refreshStatus()
        }
    }

    public static func localLanIpAddress() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var ptr = firstAddr
        while true {
            let interface = ptr.pointee
            let addrFamily = interface.ifa_addr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if name != "lo0" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(
                        interface.ifa_addr,
                        socklen_t(interface.ifa_addr.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    let nulIdx = hostname.firstIndex(of: 0) ?? hostname.endIndex
                    let ip = String(decoding: hostname[..<nulIdx].map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    if !ip.hasPrefix("169.254.") {
                        return ip
                    }
                }
            }
            guard let next = interface.ifa_next else { break }
            ptr = next
        }
        return nil
    }
}

private final class StorageBridge: SyncStorageAdapter, @unchecked Sendable {
    private unowned let manager: LanSyncManager
    private let remoteHost: String?

    init(manager: LanSyncManager, remoteHost: String?) {
        self.manager = manager
        self.remoteHost = remoteHost
    }

    nonisolated func getDeviceIdentity() -> DeviceIdentity {
        manager.peerStore.getIdentity()
    }

    nonisolated func getPairedPeer(deviceId: String) -> PairedPeer? {
        manager.peerStore.getPeer(deviceId: deviceId)
    }

    nonisolated func getListeningPort() -> Int? {
        manager.currentListeningPort()
    }

    nonisolated func onPeerEndpointLearned(peerId: String, listeningPort: Int) {
        Task { @MainActor in
            self.manager.recordLearnedEndpoint(peerId: peerId, host: self.remoteHost, port: listeningPort)
        }
    }

    nonisolated func acceptPendingPairing(deviceId: String, deviceName: String, verify: (String) -> Bool) -> PairedPeer? {
        manager.acceptPendingPairingThreadSafe(
            deviceId: deviceId,
            deviceName: deviceName,
            remoteHost: remoteHost,
            verify: verify
        )
    }

    func listAllNotesIncludingDeleted() throws -> [NoteRecord] {
        try manager.db.listAllNotesIncludingDeleted()
    }

    func getPeerBaseline(peerId: String, noteId: String) throws -> PeerSyncBaseline? {
        try manager.db.getPeerBaseline(peerId: peerId, noteId: noteId)
    }

    func setPeerBaseline(peerId: String, noteId: String, baseBodyText: String, lastSyncedHash: String, syncedAt: Int64) throws {
        try manager.db.setPeerBaseline(
            peerId: peerId,
            noteId: noteId,
            baseBodyText: baseBodyText,
            lastSyncedHash: lastSyncedHash,
            syncedAt: syncedAt
        )
    }

    func applySyncedNote(_ note: NoteRecord, revisions: [NoteRevision]) throws {
        try manager.db.applySyncedNote(note, revisions: revisions)
    }

    func updatePeerLastSynced(deviceId: String, syncedAt: Int64) {
        DispatchQueue.main.async {
            self.manager.peerStore.updatePeerLastSynced(deviceId: deviceId, syncedAt: syncedAt)
            self.manager.notifyNotesChanged()
        }
    }

    func hasAttachment(sha256: String) -> Bool {
        manager.attachmentStore.hasAttachment(sha256: sha256)
    }

    func readAttachment(sha256: String) -> Data? {
        manager.attachmentStore.readAttachment(sha256: sha256)
    }

    func saveAttachment(sha256: String, mimeType: String, data: Data) throws {
        try manager.attachmentStore.saveRawAttachment(sha256: sha256, data: data)
    }
}
