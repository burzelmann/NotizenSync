import Foundation

public enum NoteType: String, Codable, Sendable, CaseIterable {
    case text
    case checklist
}

public enum NoteVisibility: String, Codable, Sendable, CaseIterable {
    case `private`
    case shared
}

public enum NoteColor: String, Codable, Sendable, CaseIterable {
    case `default`
    case coral
    case peach
    case sand
    case sage
    case mint
    case fog
    case lavender
    case blossom
}

public enum NoteListScope: String, Sendable, CaseIterable {
    case active
    case archived
    case trash
}

/// - `own`: Synchronizes both private and shared notes (e.g. Pixel 9 <-> MacBook)
/// - `partner`: Synchronizes ONLY shared notes (e.g. <-> iPhone SE)
public enum PeerRole: String, Codable, Sendable, CaseIterable {
    case own
    case partner
}

public struct ChecklistItem: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var text: String
    public var checked: Bool
    public var sortOrder: Int
    public var indentLevel: Int
    public var updatedAt: Int64
    public var deletedAt: Int64?

    enum CodingKeys: String, CodingKey {
        case id, text, checked, sortOrder, indentLevel, updatedAt, deletedAt
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        text: String,
        checked: Bool = false,
        sortOrder: Int = 0,
        indentLevel: Int = 0,
        updatedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        deletedAt: Int64? = nil
    ) {
        self.id = id
        self.text = text
        self.checked = checked
        self.sortOrder = sortOrder
        self.indentLevel = min(2, max(0, indentLevel))
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString.lowercased()
        self.text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        self.checked = try c.decodeIfPresent(Bool.self, forKey: .checked) ?? false
        self.sortOrder = try c.decodeIfPresent(Int.self, forKey: .sortOrder) ?? 0
        self.indentLevel = min(2, max(0, (try c.decodeIfPresent(Int.self, forKey: .indentLevel)) ?? 0))
        self.updatedAt = try c.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0
        self.deletedAt = try c.decodeIfPresent(Int64.self, forKey: .deletedAt)
    }
}

public struct NoteAttachment: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var sha256: String
    public var mimeType: String
    public var width: Int
    public var height: Int
    public var sizeBytes: Int
    public var createdAt: Int64
    public var deletedAt: Int64?

    enum CodingKeys: String, CodingKey {
        case id, sha256, mimeType, width, height, sizeBytes, createdAt, deletedAt
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        sha256: String,
        mimeType: String = "image/jpeg",
        width: Int = 0,
        height: Int = 0,
        sizeBytes: Int = 0,
        createdAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        deletedAt: Int64? = nil
    ) {
        self.id = id
        self.sha256 = sha256
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.sizeBytes = sizeBytes
        self.createdAt = createdAt
        self.deletedAt = deletedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString.lowercased()
        self.sha256 = try c.decode(String.self, forKey: .sha256)
        self.mimeType = try c.decodeIfPresent(String.self, forKey: .mimeType) ?? "image/jpeg"
        self.width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 0
        self.height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 0
        self.sizeBytes = try c.decodeIfPresent(Int.self, forKey: .sizeBytes) ?? 0
        self.createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        self.deletedAt = try c.decodeIfPresent(Int64.self, forKey: .deletedAt)
    }
}

public struct NoteRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var type: NoteType
    public var title: String
    public var bodyText: String
    public var checklist: [ChecklistItem]
    public var tags: [String]
    public var visibility: NoteVisibility
    public var color: NoteColor
    public var isPinned: Bool
    public var isArchived: Bool
    public var attachments: [NoteAttachment]
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?
    public var createdByDeviceId: String?
    public var createdByDeviceName: String?
    public var hasUnseenMerge: Bool
    public var lastMergePeer: String?

    public var activeChecklist: [ChecklistItem] {
        checklist.filter { $0.deletedAt == nil }
    }

    public var activeAttachments: [NoteAttachment] {
        attachments.filter { $0.deletedAt == nil }
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        type: NoteType = .text,
        title: String = "",
        bodyText: String = "",
        checklist: [ChecklistItem] = [],
        tags: [String] = [],
        visibility: NoteVisibility = .private,
        color: NoteColor = .default,
        isPinned: Bool = false,
        isArchived: Bool = false,
        attachments: [NoteAttachment] = [],
        createdAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        updatedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        deletedAt: Int64? = nil,
        createdByDeviceId: String? = nil,
        createdByDeviceName: String? = nil,
        hasUnseenMerge: Bool = false,
        lastMergePeer: String? = nil
    ) {
        self.id = id
        self.type = type
        self.title = title
        self.bodyText = bodyText
        self.checklist = checklist
        self.tags = tags
        self.visibility = visibility
        self.color = color
        self.isPinned = isPinned
        self.isArchived = isArchived
        self.attachments = attachments
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.createdByDeviceId = createdByDeviceId
        self.createdByDeviceName = createdByDeviceName
        self.hasUnseenMerge = hasUnseenMerge
        self.lastMergePeer = lastMergePeer
    }
}

public enum RevisionKind: String, Codable, Sendable {
    case preMergeLocal = "pre_merge_local"
    case postMerge = "post_merge"
    case manualRestore = "manual_restore"
}

public struct NoteRevision: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var noteId: String
    public var kind: RevisionKind
    public var peerName: String?
    public var titleSnapshot: String
    public var bodySnapshot: String
    public var checklistSnapshot: [ChecklistItem]
    public var tagsSnapshot: [String]
    public var createdAt: Int64

    public init(
        id: String = UUID().uuidString.lowercased(),
        noteId: String,
        kind: RevisionKind,
        peerName: String? = nil,
        titleSnapshot: String,
        bodySnapshot: String,
        checklistSnapshot: [ChecklistItem],
        tagsSnapshot: [String],
        createdAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.id = id
        self.noteId = noteId
        self.kind = kind
        self.peerName = peerName
        self.titleSnapshot = titleSnapshot
        self.bodySnapshot = bodySnapshot
        self.checklistSnapshot = checklistSnapshot
        self.tagsSnapshot = tagsSnapshot
        self.createdAt = createdAt
    }
}

public struct PairedPeer: Identifiable, Codable, Equatable, Sendable {
    public var id: String { deviceId }
    public var deviceId: String
    public var name: String
    public var role: PeerRole
    public var pairingSecret: String
    public var lastHost: String?
    public var lastPort: Int?
    public var lastSyncedAt: Int64?
    public var pairedAt: Int64

    public init(
        deviceId: String,
        name: String,
        role: PeerRole,
        pairingSecret: String,
        lastHost: String? = nil,
        lastPort: Int? = nil,
        lastSyncedAt: Int64? = nil,
        pairedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.deviceId = deviceId
        self.name = name
        self.role = role
        self.pairingSecret = pairingSecret
        self.lastHost = lastHost
        self.lastPort = lastPort
        self.lastSyncedAt = lastSyncedAt
        self.pairedAt = pairedAt
    }
}

public struct DeviceIdentity: Codable, Equatable, Sendable {
    public var deviceId: String
    public var deviceName: String

    public init(deviceId: String, deviceName: String) {
        self.deviceId = deviceId
        self.deviceName = deviceName
    }
}

public struct SyncPeerStatus: Identifiable, Equatable, Sendable {
    public var id: String { deviceId }
    public var deviceId: String
    public var name: String
    public var role: PeerRole
    public var online: Bool
    public var host: String?
    public var port: Int?
    public var lastSyncedAt: Int64?
    public var syncing: Bool
    public var lastError: String?

    public init(
        deviceId: String,
        name: String,
        role: PeerRole,
        online: Bool,
        host: String? = nil,
        port: Int? = nil,
        lastSyncedAt: Int64? = nil,
        syncing: Bool = false,
        lastError: String? = nil
    ) {
        self.deviceId = deviceId
        self.name = name
        self.role = role
        self.online = online
        self.host = host
        self.port = port
        self.lastSyncedAt = lastSyncedAt
        self.syncing = syncing
        self.lastError = lastError
    }
}

public struct DiscoveredLanDevice: Identifiable, Equatable, Sendable {
    public var id: String { deviceId }
    public var deviceId: String
    public var name: String
    public var host: String?
    public var port: Int?
    public var isPaired: Bool

    public init(
        deviceId: String,
        name: String,
        host: String? = nil,
        port: Int? = nil,
        isPaired: Bool
    ) {
        self.deviceId = deviceId
        self.name = name
        self.host = host
        self.port = port
        self.isPaired = isPaired
    }
}

public enum SyncConnectionState: String, Sendable {
    case idle
    case discovering
    case syncing
    case error
}

public struct SyncStatus: Equatable, Sendable {
    public var state: SyncConnectionState
    public var listeningPort: Int?
    public var localIp: String?
    public var peers: [SyncPeerStatus]
    public var discoveredDevices: [DiscoveredLanDevice]
    public var lastGlobalSyncAt: Int64?
    public var lastError: String?

    public init(
        state: SyncConnectionState = .idle,
        listeningPort: Int? = nil,
        localIp: String? = nil,
        peers: [SyncPeerStatus] = [],
        discoveredDevices: [DiscoveredLanDevice] = [],
        lastGlobalSyncAt: Int64? = nil,
        lastError: String? = nil
    ) {
        self.state = state
        self.listeningPort = listeningPort
        self.localIp = localIp
        self.peers = peers
        self.discoveredDevices = discoveredDevices
        self.lastGlobalSyncAt = lastGlobalSyncAt
        self.lastError = lastError
    }
}

public struct SyncRunSummary: Equatable, Sendable {
    public var syncedPeers: Int
    public var sentNotes: Int
    public var receivedNotes: Int
    public var errors: [String]
    public var status: SyncStatus

    public init(
        syncedPeers: Int = 0,
        sentNotes: Int = 0,
        receivedNotes: Int = 0,
        errors: [String] = [],
        status: SyncStatus = SyncStatus()
    ) {
        self.syncedPeers = syncedPeers
        self.sentNotes = sentNotes
        self.receivedNotes = receivedNotes
        self.errors = errors
        self.status = status
    }
}

public struct LineDiffEntry: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case same
        case added
        case removed
    }

    public let id: Int
    public let kind: Kind
    public let text: String

    public init(id: Int, kind: Kind, text: String) {
        self.id = id
        self.kind = kind
        self.text = text
    }
}

public struct PairingPayload: Equatable, Sendable {
    public var version: Int
    public var deviceId: String
    public var deviceName: String
    public var pairingSecret: String
    public var host: String?
    public var port: Int?
    public var expiresAt: Int64

    public init(
        version: Int = 2,
        deviceId: String,
        deviceName: String,
        pairingSecret: String,
        host: String? = nil,
        port: Int? = nil,
        expiresAt: Int64
    ) {
        self.version = version
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.pairingSecret = pairingSecret
        self.host = host
        self.port = port
        self.expiresAt = expiresAt
    }
}

public struct SyncNotePayload: Codable, Equatable, Sendable {
    public var id: String
    public var type: NoteType
    public var title: String
    public var bodyText: String
    public var checklist: [ChecklistItem]
    public var tags: [String]
    public var visibility: NoteVisibility
    public var color: NoteColor
    public var isArchived: Bool
    public var attachments: [NoteAttachment]
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?
    public var createdByDeviceId: String?
    public var createdByDeviceName: String?

    enum CodingKeys: String, CodingKey {
        case id, type, title, bodyText, checklist, tags, visibility, color, isArchived, attachments
        case createdAt, updatedAt, deletedAt, createdByDeviceId, createdByDeviceName
    }

    public init(from note: NoteRecord) {
        self.id = note.id
        self.type = note.type
        self.title = note.title
        self.bodyText = note.bodyText
        self.checklist = note.checklist
        self.tags = note.tags
        self.visibility = note.visibility
        self.color = note.color
        self.isArchived = note.isArchived
        self.attachments = note.attachments
        self.createdAt = note.createdAt
        self.updatedAt = note.updatedAt
        self.deletedAt = note.deletedAt
        self.createdByDeviceId = note.createdByDeviceId
        self.createdByDeviceName = note.createdByDeviceName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.type = try c.decode(NoteType.self, forKey: .type)
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.bodyText = try c.decodeIfPresent(String.self, forKey: .bodyText) ?? ""
        self.checklist = try c.decodeIfPresent([ChecklistItem].self, forKey: .checklist) ?? []
        self.tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        self.visibility = try c.decodeIfPresent(NoteVisibility.self, forKey: .visibility) ?? .private
        self.color = try c.decodeIfPresent(NoteColor.self, forKey: .color) ?? .default
        self.isArchived = try c.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        self.attachments = try c.decodeIfPresent([NoteAttachment].self, forKey: .attachments) ?? []
        self.createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        self.updatedAt = try c.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0
        self.deletedAt = try c.decodeIfPresent(Int64.self, forKey: .deletedAt)
        self.createdByDeviceId = try c.decodeIfPresent(String.self, forKey: .createdByDeviceId)
        self.createdByDeviceName = try c.decodeIfPresent(String.self, forKey: .createdByDeviceName)
    }

    public func contentHash() -> String {
        let joinedChecklist = checklist
            .sorted { $0.id < $1.id }
            .map { "\($0.id)|\($0.text)|\($0.checked)|\($0.sortOrder)|\($0.indentLevel)|\($0.updatedAt)|\($0.deletedAt ?? -1)" }
            .joined(separator: ";")
        let joinedAttachments = attachments
            .sorted { $0.id < $1.id }
            .map { "\($0.id)|\($0.sha256)|\($0.deletedAt ?? -1)" }
            .joined(separator: ";")
        let joinedTags = tags.sorted().joined(separator: ",")
        let raw = "\(type.rawValue)|\(title)|\(bodyText)|\(joinedChecklist)|\(joinedTags)|\(visibility.rawValue)|\(color.rawValue)|\(isArchived ? 1 : 0)|\(joinedAttachments)|\(deletedAt ?? -1)"
        return SyncCrypto.sha256Base64Url(Data(raw.utf8))
    }
}
