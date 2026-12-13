package de.thomas.notizensync.core

import de.thomas.notizensync.crypto.SyncCrypto
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.util.UUID

@Serializable
enum class NoteType {
    @SerialName("text") TEXT,
    @SerialName("checklist") CHECKLIST
}

@Serializable
enum class NoteVisibility {
    @SerialName("private") PRIVATE,
    @SerialName("shared") SHARED
}

@Serializable
enum class NoteColor(val wire: String) {
    @SerialName("default") DEFAULT("default"),
    @SerialName("coral") CORAL("coral"),
    @SerialName("peach") PEACH("peach"),
    @SerialName("sand") SAND("sand"),
    @SerialName("sage") SAGE("sage"),
    @SerialName("mint") MINT("mint"),
    @SerialName("fog") FOG("fog"),
    @SerialName("lavender") LAVENDER("lavender"),
    @SerialName("blossom") BLOSSOM("blossom");

    companion object {
        fun fromWire(value: String?): NoteColor =
            entries.firstOrNull { it.wire == value } ?: DEFAULT
    }
}

enum class NoteListScope {
    ACTIVE, ARCHIVED, TRASH
}

@Serializable
enum class PeerRole {
    @SerialName("own") OWN,
    @SerialName("partner") PARTNER
}

@Serializable
data class ChecklistItem(
    val id: String = UUID.randomUUID().toString().lowercase(),
    val text: String = "",
    val checked: Boolean = false,
    val sortOrder: Int = 0,
    val indentLevel: Int = 0,
    val updatedAt: Long = System.currentTimeMillis(),
    val deletedAt: Long? = null
)

@Serializable
data class NoteAttachment(
    val id: String = UUID.randomUUID().toString().lowercase(),
    val sha256: String,
    val mimeType: String = "image/jpeg",
    val width: Int = 0,
    val height: Int = 0,
    val sizeBytes: Int = 0,
    val createdAt: Long = System.currentTimeMillis(),
    val deletedAt: Long? = null
)

data class NoteRecord(
    val id: String = UUID.randomUUID().toString().lowercase(),
    val type: NoteType = NoteType.TEXT,
    val title: String = "",
    val bodyText: String = "",
    val checklist: List<ChecklistItem> = emptyList(),
    val tags: List<String> = emptyList(),
    val visibility: NoteVisibility = NoteVisibility.PRIVATE,
    val color: NoteColor = NoteColor.DEFAULT,
    val isPinned: Boolean = false,
    val isArchived: Boolean = false,
    val attachments: List<NoteAttachment> = emptyList(),
    val createdAt: Long = System.currentTimeMillis(),
    val updatedAt: Long = System.currentTimeMillis(),
    val deletedAt: Long? = null,
    val createdByDeviceId: String? = null,
    val createdByDeviceName: String? = null,
    val hasUnseenMerge: Boolean = false,
    val lastMergePeer: String? = null
) {
    val activeChecklist: List<ChecklistItem>
        get() = checklist.filter { it.deletedAt == null }

    val activeAttachments: List<NoteAttachment>
        get() = attachments.filter { it.deletedAt == null }
}

enum class RevisionKind(val wire: String) {
    PRE_MERGE_LOCAL("pre_merge_local"),
    POST_MERGE("post_merge"),
    MANUAL_RESTORE("manual_restore");

    companion object {
        fun fromWire(value: String): RevisionKind =
            entries.firstOrNull { it.wire == value } ?: PRE_MERGE_LOCAL
    }
}

data class NoteRevision(
    val id: String = UUID.randomUUID().toString().lowercase(),
    val noteId: String,
    val kind: RevisionKind,
    val peerName: String? = null,
    val titleSnapshot: String = "",
    val bodySnapshot: String = "",
    val checklistSnapshot: List<ChecklistItem> = emptyList(),
    val tagsSnapshot: List<String> = emptyList(),
    val createdAt: Long = System.currentTimeMillis()
)

@Serializable
data class PairedPeer(
    val deviceId: String,
    val name: String,
    val role: PeerRole,
    val pairingSecret: String,
    val lastHost: String? = null,
    val lastPort: Int? = null,
    val lastSyncedAt: Long? = null,
    val pairedAt: Long = System.currentTimeMillis()
)

@Serializable
data class DeviceIdentity(
    val deviceId: String,
    val deviceName: String
)

data class SyncPeerStatus(
    val deviceId: String,
    val name: String,
    val role: PeerRole,
    val online: Boolean,
    val host: String? = null,
    val port: Int? = null,
    val lastSyncedAt: Long? = null,
    val syncing: Boolean = false,
    val lastError: String? = null
)

data class DiscoveredLanDevice(
    val deviceId: String,
    val name: String,
    val host: String? = null,
    val port: Int? = null,
    val isPaired: Boolean
)

enum class SyncConnectionState {
    IDLE, DISCOVERING, SYNCING, ERROR
}

data class SyncStatus(
    val state: SyncConnectionState = SyncConnectionState.IDLE,
    val listeningPort: Int? = null,
    val localIp: String? = null,
    val peers: List<SyncPeerStatus> = emptyList(),
    val discoveredDevices: List<DiscoveredLanDevice> = emptyList(),
    val lastGlobalSyncAt: Long? = null,
    val lastError: String? = null
)

data class SyncRunSummary(
    val syncedPeers: Int = 0,
    val sentNotes: Int = 0,
    val receivedNotes: Int = 0,
    val errors: List<String> = emptyList(),
    val status: SyncStatus = SyncStatus()
)

data class LineDiffEntry(
    val kind: Kind,
    val text: String
) {
    enum class Kind { SAME, ADDED, REMOVED }
}

data class PairingPayload(
    val version: Int = 2,
    val deviceId: String,
    val deviceName: String,
    val pairingSecret: String,
    val host: String? = null,
    val port: Int? = null,
    val expiresAt: Long
)

@Serializable
data class SyncNotePayload(
    val id: String,
    val type: NoteType,
    val title: String,
    val bodyText: String,
    val checklist: List<ChecklistItem>,
    val tags: List<String>,
    val visibility: NoteVisibility,
    val color: NoteColor = NoteColor.DEFAULT,
    val isArchived: Boolean = false,
    val attachments: List<NoteAttachment> = emptyList(),
    val createdAt: Long,
    val updatedAt: Long,
    val deletedAt: Long? = null,
    val createdByDeviceId: String? = null,
    val createdByDeviceName: String? = null
) {
    constructor(note: NoteRecord) : this(
        id = note.id,
        type = note.type,
        title = note.title,
        bodyText = note.bodyText,
        checklist = note.checklist,
        tags = note.tags,
        visibility = note.visibility,
        color = note.color,
        isArchived = note.isArchived,
        attachments = note.attachments,
        createdAt = note.createdAt,
        updatedAt = note.updatedAt,
        deletedAt = note.deletedAt,
        createdByDeviceId = note.createdByDeviceId,
        createdByDeviceName = note.createdByDeviceName
    )

    fun contentHash(): String {
        val joinedChecklist = checklist
            .sortedBy { it.id }
            .joinToString(";") { "${it.id}|${it.text}|${it.checked}|${it.sortOrder}|${it.indentLevel.coerceIn(0, 2)}|${it.updatedAt}|${it.deletedAt ?: -1L}" }
        val joinedAttachments = attachments
            .sortedBy { it.id }
            .joinToString(";") { "${it.id}|${it.sha256}|${it.deletedAt ?: -1L}" }
        val joinedTags = tags.sorted().joinToString(",")
        val visWire = if (visibility == NoteVisibility.SHARED) "shared" else "private"
        val typeWire = if (type == NoteType.CHECKLIST) "checklist" else "text"
        val archFlag = if (isArchived) 1 else 0
        val raw = "$typeWire|$title|$bodyText|$joinedChecklist|$joinedTags|$visWire|${color.wire}|$archFlag|$joinedAttachments|${deletedAt ?: -1L}"
        return SyncCrypto.sha256Base64Url(raw.toByteArray(Charsets.UTF_8))
    }
}
