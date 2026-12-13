import Foundation
import Security

public final class PeerStore: @unchecked Sendable {
    private struct StoredState: Codable {
        var identity: DeviceIdentity
        var peers: [PairedPeer]
    }

    private let service = "de.thomas.notizensync.peerstore"
    private let account = "peers_v2"
    private let fallbackUrl: URL?
    private let useKeychain: Bool
    private let lock = NSLock()
    private var state: StoredState

    public init(fallbackUrl: URL? = nil, defaultDeviceName: String? = nil, useKeychain: Bool = true) {
        self.fallbackUrl = fallbackUrl
        self.useKeychain = useKeychain
        let loaded = (useKeychain ? Self.loadFromKeychain(service: service, account: account) : nil)
            ?? Self.loadFromFile(fallbackUrl)
        if let loaded {
            self.state = loaded
        } else {
            let host = defaultDeviceName ?? Self.defaultHostName()
            self.state = StoredState(
                identity: DeviceIdentity(
                    deviceId: UUID().uuidString.lowercased(),
                    deviceName: host
                ),
                peers: []
            )
            persistLocked()
        }
    }

    private static func defaultHostName() -> String {
        #if os(macOS)
        return Host.current().localizedName ?? "MacBook"
        #elseif os(iOS)
        return "iPhone SE"
        #else
        return "Apple Gerät"
        #endif
    }

    private static func loadFromKeychain(service: String, account: String) -> StoredState? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(StoredState.self, from: data)
    }

    private static func loadFromFile(_ url: URL?) -> StoredState? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(StoredState.self, from: data)
    }

    private func persistLocked() {
        guard let data = try? JSONEncoder().encode(state) else { return }

        // Save to fallback file (atomic) and best-effort Keychain
        if let fallbackUrl {
            try? FileManager.default.createDirectory(
                at: fallbackUrl.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: fallbackUrl, options: .atomic)
        }

        if useKeychain {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
            ]
            let attributes: [String: Any] = [kSecValueData as String: data]
            let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if updateStatus == errSecItemNotFound {
                var addQuery = query
                addQuery[kSecValueData as String] = data
                SecItemAdd(addQuery as CFDictionary, nil)
            }
        }
    }

    public func getIdentity() -> DeviceIdentity {
        lock.withLock { state.identity }
    }

    @discardableResult
    public func setDeviceName(_ name: String) -> DeviceIdentity {
        lock.withLock {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                state.identity.deviceName = trimmed
                persistLocked()
            }
            return state.identity
        }
    }

    public func listPeers() -> [PairedPeer] {
        lock.withLock { state.peers }
    }

    public func getPeer(deviceId: String) -> PairedPeer? {
        lock.withLock { state.peers.first { $0.deviceId == deviceId } }
    }

    public func upsertPeer(_ peer: PairedPeer) {
        lock.withLock {
            if let idx = state.peers.firstIndex(where: { $0.deviceId == peer.deviceId }) {
                var merged = state.peers[idx]
                merged.name = peer.name
                merged.role = peer.role
                merged.pairingSecret = peer.pairingSecret
                if let h = peer.lastHost { merged.lastHost = h }
                if let p = peer.lastPort { merged.lastPort = p }
                if let s = peer.lastSyncedAt { merged.lastSyncedAt = s }
                state.peers[idx] = merged
            } else {
                state.peers.append(peer)
            }
            persistLocked()
        }
    }

    public func setPeerRole(deviceId: String, role: PeerRole) {
        lock.withLock {
            guard let idx = state.peers.firstIndex(where: { $0.deviceId == deviceId }) else { return }
            state.peers[idx].role = role
            persistLocked()
        }
    }

    public func updatePeerEndpoint(deviceId: String, host: String, port: Int) {
        lock.withLock {
            guard let idx = state.peers.firstIndex(where: { $0.deviceId == deviceId }) else { return }
            state.peers[idx].lastHost = host
            state.peers[idx].lastPort = port
            persistLocked()
        }
    }

    public func updatePeerLastSynced(deviceId: String, syncedAt: Int64) {
        lock.withLock {
            guard let idx = state.peers.firstIndex(where: { $0.deviceId == deviceId }) else { return }
            state.peers[idx].lastSyncedAt = syncedAt
            persistLocked()
        }
    }

    public func removePeer(deviceId: String) {
        lock.withLock {
            state.peers.removeAll { $0.deviceId == deviceId }
            persistLocked()
        }
    }
}
