package de.thomas.notizensync.data

import android.content.Context
import androidx.room.ColumnInfo
import androidx.room.Dao
import androidx.room.Database
import androidx.room.Entity
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.PrimaryKey
import androidx.room.Query
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase
import de.thomas.notizensync.core.ChecklistItem
import de.thomas.notizensync.core.DeviceIdentity
import de.thomas.notizensync.core.NoteAttachment
import de.thomas.notizensync.core.NoteColor
import de.thomas.notizensync.core.NoteListScope
import de.thomas.notizensync.core.NoteRecord
import de.thomas.notizensync.core.NoteRevision
import de.thomas.notizensync.core.NoteType
import de.thomas.notizensync.core.NoteVisibility
import de.thomas.notizensync.core.RevisionKind
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.util.UUID

@Entity(tableName = "notes")
data class NoteEntity(
    @PrimaryKey val id: String,
    val type: String,
    val title: String,
    @ColumnInfo(name = "body_text") val bodyText: String,
    @ColumnInfo(name = "checklist_json") val checklistJson: String,
    @ColumnInfo(name = "tags_json") val tagsJson: String,
    val visibility: String,
    val color: String = "default",
    @ColumnInfo(name = "is_pinned") val isPinned: Boolean,
    @ColumnInfo(name = "is_archived") val isArchived: Boolean = false,
    @ColumnInfo(name = "attachments_json") val attachmentsJson: String = "[]",
    @ColumnInfo(name = "created_at") val createdAt: Long,
    @ColumnInfo(name = "updated_at") val updatedAt: Long,
    @ColumnInfo(name = "deleted_at") val deletedAt: Long?,
    @ColumnInfo(name = "created_by_device_id") val createdByDeviceId: String?,
    @ColumnInfo(name = "created_by_device_name") val createdByDeviceName: String?,
    @ColumnInfo(name = "has_unseen_merge") val hasUnseenMerge: Boolean,
    @ColumnInfo(name = "last_merge_peer") val lastMergePeer: String?
)

@Entity(tableName = "note_revisions")
data class NoteRevisionEntity(
    @PrimaryKey val id: String,
    @ColumnInfo(name = "note_id") val noteId: String,
    val kind: String,
    @ColumnInfo(name = "peer_name") val peerName: String?,
    @ColumnInfo(name = "title_snapshot") val titleSnapshot: String,
    @ColumnInfo(name = "body_snapshot") val bodySnapshot: String,
    @ColumnInfo(name = "checklist_snapshot") val checklistSnapshot: String,
    @ColumnInfo(name = "tags_snapshot") val tagsSnapshot: String,
    @ColumnInfo(name = "created_at") val createdAt: Long
)

@Entity(tableName = "peer_sync_state", primaryKeys = ["peer_id", "note_id"])
data class PeerSyncStateEntity(
    @ColumnInfo(name = "peer_id") val peerId: String,
    @ColumnInfo(name = "note_id") val noteId: String,
    @ColumnInfo(name = "base_body_text") val baseBodyText: String,
    @ColumnInfo(name = "last_synced_hash") val lastSyncedHash: String,
    @ColumnInfo(name = "last_synced_at") val lastSyncedAt: Long
)

@Dao
interface NotesDao {
    @Query("SELECT * FROM notes WHERE deleted_at IS NULL AND is_archived = 0 ORDER BY is_pinned DESC, updated_at DESC")
    suspend fun listActive(): List<NoteEntity>

    @Query("SELECT * FROM notes WHERE deleted_at IS NULL AND is_archived = 1 ORDER BY is_pinned DESC, updated_at DESC")
    suspend fun listArchived(): List<NoteEntity>

    @Query("SELECT * FROM notes WHERE deleted_at IS NOT NULL ORDER BY deleted_at DESC, updated_at DESC")
    suspend fun listTrash(): List<NoteEntity>

    @Query("DELETE FROM notes WHERE id = :id")
    suspend fun deleteHard(id: String)

    @Query("DELETE FROM note_revisions WHERE note_id = :id")
    suspend fun deleteRevisionsForNote(id: String)

    @Query("DELETE FROM peer_sync_state WHERE note_id = :id")
    suspend fun deleteBaselinesForNote(id: String)

    @Query("SELECT id FROM notes WHERE deleted_at IS NOT NULL")
    suspend fun listTrashIds(): List<String>

    @Query("SELECT id FROM notes WHERE deleted_at IS NOT NULL AND deleted_at < :cutoff")
    suspend fun listExpiredTrashIds(cutoff: Long): List<String>

    @Query("SELECT * FROM notes ORDER BY updated_at DESC")
    suspend fun listAllIncludingDeleted(): List<NoteEntity>

    @Query("SELECT * FROM notes WHERE id = :id LIMIT 1")
    suspend fun getById(id: String): NoteEntity?

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(note: NoteEntity)

    @Query("UPDATE notes SET has_unseen_merge = 0 WHERE id = :id")
    suspend fun clearUnseenMerge(id: String)

    @Query("SELECT * FROM note_revisions WHERE note_id = :noteId ORDER BY created_at DESC LIMIT 30")
    suspend fun getRevisions(noteId: String): List<NoteRevisionEntity>

    @Query("SELECT * FROM note_revisions WHERE id = :revId AND note_id = :noteId LIMIT 1")
    suspend fun getRevision(noteId: String, revId: String): NoteRevisionEntity?

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun insertRevision(rev: NoteRevisionEntity)

    @Query("SELECT * FROM peer_sync_state WHERE peer_id = :peerId AND note_id = :noteId LIMIT 1")
    suspend fun getPeerBaseline(peerId: String, noteId: String): PeerSyncStateEntity?

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsertPeerBaseline(state: PeerSyncStateEntity)

    @Query("SELECT COUNT(*) FROM notes")
    suspend fun totalCount(): Int
}

@Database(
    entities = [NoteEntity::class, NoteRevisionEntity::class, PeerSyncStateEntity::class],
    version = 3,
    exportSchema = false
)
abstract class AppRoomDatabase : RoomDatabase() {
    abstract fun notesDao(): NotesDao

    companion object {
        val MIGRATION_1_2 = object : Migration(1, 2) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE notes ADD COLUMN color TEXT NOT NULL DEFAULT 'default'")
                db.execSQL("ALTER TABLE notes ADD COLUMN is_archived INTEGER NOT NULL DEFAULT 0")
            }
        }
        val MIGRATION_2_3 = object : Migration(2, 3) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE notes ADD COLUMN attachments_json TEXT NOT NULL DEFAULT '[]'")
            }
        }
    }
}

data class PeerSyncBaseline(
    val lastSyncedAt: Long,
    val baseBodyText: String,
    val lastSyncedHash: String
)

class NotesRepository(context: Context) {
    private val json = Json { ignoreUnknownKeys = true }
    private val room = Room.databaseBuilder(
        context.applicationContext,
        AppRoomDatabase::class.java,
        "notizensync_native.db"
    ).addMigrations(AppRoomDatabase.MIGRATION_1_2, AppRoomDatabase.MIGRATION_2_3).build()
    private val dao = room.notesDao()

    private fun NoteEntity.toDomain(): NoteRecord = NoteRecord(
        id = id,
        type = if (type == "checklist") NoteType.CHECKLIST else NoteType.TEXT,
        title = title,
        bodyText = bodyText,
        checklist = runCatching { json.decodeFromString<List<ChecklistItem>>(checklistJson) }.getOrDefault(emptyList()),
        tags = runCatching { json.decodeFromString<List<String>>(tagsJson) }.getOrDefault(emptyList()),
        visibility = if (visibility == "shared") NoteVisibility.SHARED else NoteVisibility.PRIVATE,
        color = NoteColor.fromWire(color),
        isPinned = isPinned,
        isArchived = isArchived,
        attachments = runCatching { json.decodeFromString<List<NoteAttachment>>(attachmentsJson) }.getOrDefault(emptyList()),
        createdAt = createdAt,
        updatedAt = updatedAt,
        deletedAt = deletedAt,
        createdByDeviceId = createdByDeviceId,
        createdByDeviceName = createdByDeviceName,
        hasUnseenMerge = hasUnseenMerge,
        lastMergePeer = lastMergePeer
    )

    private fun NoteRecord.toEntity(): NoteEntity = NoteEntity(
        id = id,
        type = if (type == NoteType.CHECKLIST) "checklist" else "text",
        title = title,
        bodyText = bodyText,
        checklistJson = json.encodeToString(checklist),
        tagsJson = json.encodeToString(tags),
        visibility = if (visibility == NoteVisibility.SHARED) "shared" else "private",
        color = color.wire,
        isPinned = isPinned,
        isArchived = isArchived,
        attachmentsJson = json.encodeToString(attachments),
        createdAt = createdAt,
        updatedAt = updatedAt,
        deletedAt = deletedAt,
        createdByDeviceId = createdByDeviceId,
        createdByDeviceName = createdByDeviceName,
        hasUnseenMerge = hasUnseenMerge,
        lastMergePeer = lastMergePeer
    )

    suspend fun listNotes(
        visibility: NoteVisibility? = null,
        tag: String? = null,
        search: String = "",
        scope: NoteListScope = NoteListScope.ACTIVE
    ): List<NoteRecord> = withContext(Dispatchers.IO) {
        val q = search.trim().lowercase()
        val rows = when (scope) {
            NoteListScope.ACTIVE -> dao.listActive()
            NoteListScope.ARCHIVED -> dao.listArchived()
            NoteListScope.TRASH -> dao.listTrash()
        }
        rows.map { it.toDomain() }.filter { note ->
            val visOk = visibility == null || note.visibility == visibility
            val tagOk = tag == null || note.tags.contains(tag)
            val searchOk = q.isEmpty() ||
                note.title.lowercase().contains(q) ||
                note.bodyText.lowercase().contains(q) ||
                note.activeChecklist.any { it.text.lowercase().contains(q) } ||
                note.tags.any { it.lowercase().contains(q) }
            visOk && tagOk && searchOk
        }
    }

    suspend fun listAllNotesIncludingDeleted(): List<NoteRecord> = withContext(Dispatchers.IO) {
        dao.listAllIncludingDeleted().map { it.toDomain() }
    }

    suspend fun getNote(id: String): NoteRecord? = withContext(Dispatchers.IO) {
        dao.getById(id)?.toDomain()
    }

    suspend fun createNote(
        type: NoteType = NoteType.TEXT,
        title: String = "",
        bodyText: String = "",
        checklist: List<ChecklistItem>? = null,
        tags: List<String> = emptyList(),
        visibility: NoteVisibility = NoteVisibility.PRIVATE,
        color: NoteColor = NoteColor.DEFAULT,
        isPinned: Boolean = false,
        isArchived: Boolean = false,
        creator: DeviceIdentity
    ): NoteRecord = withContext(Dispatchers.IO) {
        val now = System.currentTimeMillis()
        val note = NoteRecord(
            id = UUID.randomUUID().toString().lowercase(),
            type = type,
            title = title,
            bodyText = bodyText,
            checklist = checklist ?: if (type == NoteType.CHECKLIST) listOf(ChecklistItem(text = "", checked = false, updatedAt = now)) else emptyList(),
            tags = tags.map { it.trim() }.filter { it.isNotEmpty() }.distinct().sorted(),
            visibility = visibility,
            color = color,
            isPinned = isPinned,
            isArchived = isArchived,
            createdAt = now,
            updatedAt = now,
            deletedAt = null,
            createdByDeviceId = creator.deviceId,
            createdByDeviceName = creator.deviceName,
            hasUnseenMerge = false,
            lastMergePeer = null
        )
        dao.upsert(note.toEntity())
        note
    }

    suspend fun saveNote(note: NoteRecord, touchUpdatedAt: Boolean = true): NoteRecord = withContext(Dispatchers.IO) {
        val existing = dao.getById(note.id)?.toDomain()
        val next = note.copy(
            updatedAt = if (touchUpdatedAt) System.currentTimeMillis() else note.updatedAt,
            tags = note.tags.map { it.trim() }.filter { it.isNotEmpty() }.distinct().sorted(),
            createdByDeviceId = existing?.createdByDeviceId ?: note.createdByDeviceId,
            createdByDeviceName = existing?.createdByDeviceName ?: note.createdByDeviceName
        )
        dao.upsert(next.toEntity())
        next
    }

    suspend fun deleteNote(id: String) = withContext(Dispatchers.IO) {
        val note = dao.getById(id)?.toDomain() ?: return@withContext
        val now = System.currentTimeMillis()
        dao.upsert(note.copy(deletedAt = now, isPinned = false, updatedAt = now).toEntity())
    }

    suspend fun setArchived(id: String, archived: Boolean): NoteRecord? = withContext(Dispatchers.IO) {
        val note = dao.getById(id)?.toDomain() ?: return@withContext null
        val updated = note.copy(
            isArchived = archived,
            isPinned = if (archived) false else note.isPinned,
            updatedAt = System.currentTimeMillis()
        )
        dao.upsert(updated.toEntity())
        updated
    }

    suspend fun restoreFromTrash(id: String): NoteRecord? = withContext(Dispatchers.IO) {
        val note = dao.getById(id)?.toDomain() ?: return@withContext null
        val restored = note.copy(deletedAt = null, updatedAt = System.currentTimeMillis())
        dao.upsert(restored.toEntity())
        restored
    }

    suspend fun deletePermanently(id: String) = withContext(Dispatchers.IO) {
        dao.deleteHard(id)
        dao.deleteRevisionsForNote(id)
        dao.deleteBaselinesForNote(id)
    }

    suspend fun emptyTrash() = withContext(Dispatchers.IO) {
        for (id in dao.listTrashIds()) {
            dao.deleteHard(id)
            dao.deleteRevisionsForNote(id)
            dao.deleteBaselinesForNote(id)
        }
    }

    suspend fun purgeExpiredTrash(olderThanDays: Int = 30, nowMs: Long = System.currentTimeMillis()) = withContext(Dispatchers.IO) {
        val cutoff = nowMs - olderThanDays * 24L * 60L * 60L * 1000L
        for (id in dao.listExpiredTrashIds(cutoff)) {
            dao.deleteHard(id)
            dao.deleteRevisionsForNote(id)
            dao.deleteBaselinesForNote(id)
        }
    }

    suspend fun acknowledgeMerge(id: String): NoteRecord? = withContext(Dispatchers.IO) {
        dao.clearUnseenMerge(id)
        dao.getById(id)?.toDomain()
    }

    suspend fun getRevisions(noteId: String): List<NoteRevision> = withContext(Dispatchers.IO) {
        dao.getRevisions(noteId).map { rev ->
            NoteRevision(
                id = rev.id,
                noteId = rev.noteId,
                kind = RevisionKind.fromWire(rev.kind),
                peerName = rev.peerName,
                titleSnapshot = rev.titleSnapshot,
                bodySnapshot = rev.bodySnapshot,
                checklistSnapshot = runCatching { json.decodeFromString<List<ChecklistItem>>(rev.checklistSnapshot) }.getOrDefault(emptyList()),
                tagsSnapshot = runCatching { json.decodeFromString<List<String>>(rev.tagsSnapshot) }.getOrDefault(emptyList()),
                createdAt = rev.createdAt
            )
        }
    }

    suspend fun restoreRevision(noteId: String, revId: String): NoteRecord? = withContext(Dispatchers.IO) {
        val note = dao.getById(noteId)?.toDomain() ?: return@withContext null
        val rev = dao.getRevision(noteId, revId) ?: return@withContext null
        val now = System.currentTimeMillis()
        val restored = note.copy(
            title = rev.titleSnapshot,
            bodyText = rev.bodySnapshot,
            checklist = runCatching { json.decodeFromString<List<ChecklistItem>>(rev.checklistSnapshot) }.getOrDefault(emptyList()),
            tags = runCatching { json.decodeFromString<List<String>>(rev.tagsSnapshot) }.getOrDefault(emptyList()),
            hasUnseenMerge = false,
            updatedAt = now
        )
        dao.upsert(restored.toEntity())
        dao.insertRevision(
            NoteRevisionEntity(
                id = UUID.randomUUID().toString().lowercase(),
                noteId = noteId,
                kind = RevisionKind.MANUAL_RESTORE.wire,
                peerName = null,
                titleSnapshot = restored.title,
                bodySnapshot = restored.bodyText,
                checklistSnapshot = json.encodeToString(restored.checklist),
                tagsSnapshot = json.encodeToString(restored.tags),
                createdAt = now
            )
        )
        restored
    }

    suspend fun getPeerBaseline(peerId: String, noteId: String): PeerSyncBaseline? = withContext(Dispatchers.IO) {
        dao.getPeerBaseline(peerId, noteId)?.let {
            PeerSyncBaseline(it.lastSyncedAt, it.baseBodyText, it.lastSyncedHash)
        }
    }

    suspend fun setPeerBaseline(
        peerId: String,
        noteId: String,
        baseBodyText: String,
        lastSyncedHash: String,
        syncedAt: Long
    ) = withContext(Dispatchers.IO) {
        dao.upsertPeerBaseline(PeerSyncStateEntity(peerId, noteId, baseBodyText, lastSyncedHash, syncedAt))
    }

    suspend fun applySyncedNote(note: NoteRecord, revisions: List<NoteRevision>) = withContext(Dispatchers.IO) {
        val existing = dao.getById(note.id)?.toDomain()
        val toSave = note.copy(
            createdByDeviceId = existing?.createdByDeviceId ?: note.createdByDeviceId,
            createdByDeviceName = existing?.createdByDeviceName ?: note.createdByDeviceName
        )
        dao.upsert(toSave.toEntity())
        for (rev in revisions) {
            dao.insertRevision(
                NoteRevisionEntity(
                    id = rev.id,
                    noteId = rev.noteId,
                    kind = rev.kind.wire,
                    peerName = rev.peerName,
                    titleSnapshot = rev.titleSnapshot,
                    bodySnapshot = rev.bodySnapshot,
                    checklistSnapshot = json.encodeToString(rev.checklistSnapshot),
                    tagsSnapshot = json.encodeToString(rev.tagsSnapshot),
                    createdAt = rev.createdAt
                )
            )
        }
    }

    suspend fun listAllTags(): List<Pair<String, Int>> = withContext(Dispatchers.IO) {
        val counts = linkedMapOf<String, Int>()
        for (note in dao.listActive().map { it.toDomain() }) {
            for (t in note.tags) {
                counts[t] = (counts[t] ?: 0) + 1
            }
        }
        counts.entries
            .map { it.key to it.value }
            .sortedWith(compareByDescending<Pair<String, Int>> { it.second }.thenBy { it.first })
    }
}
