package de.thomas.notizensync.data

import de.thomas.notizensync.core.ChecklistItem
import de.thomas.notizensync.core.NoteAttachment
import de.thomas.notizensync.core.NoteColor
import de.thomas.notizensync.core.NoteRecord
import de.thomas.notizensync.core.NoteType
import de.thomas.notizensync.core.NoteVisibility
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream

@Serializable
data class BackupManifest(
    val format: String = "notizensync-backup",
    val version: Int = 1,
    val exportedAt: Long = System.currentTimeMillis(),
    val exportedByDeviceName: String,
    val noteCount: Int,
    val attachmentCount: Int
)

@Serializable
data class BackupNoteEntry(
    val id: String,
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
    val createdAt: Long = 0L,
    val updatedAt: Long = 0L,
    val deletedAt: Long? = null,
    val createdByDeviceId: String? = null,
    val createdByDeviceName: String? = null
) {
    fun toNoteRecord(): NoteRecord = NoteRecord(
        id = id,
        type = type,
        title = title,
        bodyText = bodyText,
        checklist = checklist,
        tags = tags,
        visibility = visibility,
        color = color,
        isPinned = isPinned,
        isArchived = isArchived,
        attachments = attachments,
        createdAt = createdAt,
        updatedAt = updatedAt,
        deletedAt = deletedAt,
        createdByDeviceId = createdByDeviceId,
        createdByDeviceName = createdByDeviceName,
        hasUnseenMerge = false,
        lastMergePeer = null
    )

    companion object {
        fun fromNoteRecord(note: NoteRecord): BackupNoteEntry = BackupNoteEntry(
            id = note.id,
            type = note.type,
            title = note.title,
            bodyText = note.bodyText,
            checklist = note.checklist,
            tags = note.tags,
            visibility = note.visibility,
            color = note.color,
            isPinned = note.isPinned,
            isArchived = note.isArchived,
            attachments = note.attachments,
            createdAt = note.createdAt,
            updatedAt = note.updatedAt,
            deletedAt = note.deletedAt,
            createdByDeviceId = note.createdByDeviceId,
            createdByDeviceName = note.createdByDeviceName
        )
    }
}

data class ImportSummary(
    val importedNotes: Int = 0,
    val updatedNotes: Int = 0,
    val skippedNotes: Int = 0,
    val importedAttachments: Int = 0,
    val checklistCount: Int = 0,
    val warnings: List<String> = emptyList()
)

interface BackupNotesStore {
    suspend fun listAllNotesIncludingDeleted(): List<NoteRecord>
    suspend fun getNote(id: String): NoteRecord?
    suspend fun applyImportedNote(note: NoteRecord)
    fun hasAttachment(sha256: String): Boolean
    fun readAttachment(sha256: String): ByteArray?
    fun saveRawAttachment(sha256: String, data: ByteArray)
    fun importImageBytes(rawBytes: ByteArray): NoteAttachment
}

class RepositoryBackupNotesStore(
    private val repository: NotesRepository,
    private val attachmentStore: AttachmentStore
) : BackupNotesStore {
    override suspend fun listAllNotesIncludingDeleted(): List<NoteRecord> =
        repository.listAllNotesIncludingDeleted()

    override suspend fun getNote(id: String): NoteRecord? =
        repository.getNote(id)

    override suspend fun applyImportedNote(note: NoteRecord) {
        repository.applySyncedNote(note, emptyList())
    }

    override fun hasAttachment(sha256: String): Boolean =
        attachmentStore.hasAttachment(sha256)

    override fun readAttachment(sha256: String): ByteArray? =
        attachmentStore.readAttachment(sha256)

    override fun saveRawAttachment(sha256: String, data: ByteArray) {
        attachmentStore.saveRawAttachment(sha256, data)
    }

    override fun importImageBytes(rawBytes: ByteArray): NoteAttachment =
        attachmentStore.importImageBytes(rawBytes)
}

internal fun sanitizeZipEntryPath(raw: String): String {
    val normalized = raw.replace('\\', '/').trim('/')
    val parts = normalized.split('/').filter { it.isNotEmpty() }
    for (part in parts) {
        require(part != ".." && part != ".") { "Unsicherer Pfad in ZIP-Archiv: $raw" }
    }
    return parts.joinToString("/")
}

internal fun readAllZipEntries(input: InputStream): Map<String, ByteArray> {
    val entries = linkedMapOf<String, ByteArray>()
    ZipInputStream(input).use { zis ->
        var entry: ZipEntry? = zis.nextEntry
        while (entry != null) {
            val rawName = entry.name
            if (!entry.isDirectory && !rawName.startsWith("__MACOSX/") && !rawName.contains("/__MACOSX/")) {
                val safe = sanitizeZipEntryPath(rawName)
                if (safe.isNotEmpty()) {
                    val buf = ByteArrayOutputStream()
                    zis.copyTo(buf)
                    entries[safe] = buf.toByteArray()
                }
            }
            zis.closeEntry()
            entry = zis.nextEntry
        }
    }
    return entries
}

object BackupArchiveManager {
    private val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
        prettyPrint = true
    }

    suspend fun exportBackupZip(
        repository: NotesRepository,
        attachmentStore: AttachmentStore,
        deviceName: String,
        output: OutputStream
    ): BackupManifest = exportBackupZip(
        store = RepositoryBackupNotesStore(repository, attachmentStore),
        deviceName = deviceName,
        output = output
    )

    suspend fun exportBackupZipToBytes(
        store: BackupNotesStore,
        deviceName: String
    ): Pair<ByteArray, BackupManifest> {
        val out = ByteArrayOutputStream()
        val manifest = exportBackupZip(store, deviceName, out)
        return out.toByteArray() to manifest
    }

    suspend fun exportBackupZip(
        store: BackupNotesStore,
        deviceName: String,
        output: OutputStream
    ): BackupManifest {
        val notes = store.listAllNotesIncludingDeleted()
        val backupNotes = notes.map { BackupNoteEntry.fromNoteRecord(it) }

        val seenHashes = linkedSetOf<String>()
        val attachments = mutableListOf<Pair<String, ByteArray>>()
        for (note in notes) {
            for (att in note.activeAttachments) {
                if (seenHashes.add(att.sha256)) {
                    val bytes = store.readAttachment(att.sha256)
                    if (bytes != null) {
                        attachments.add("attachments/${att.sha256}.jpg" to bytes)
                    }
                }
            }
        }

        val manifest = BackupManifest(
            exportedByDeviceName = deviceName,
            noteCount = backupNotes.size,
            attachmentCount = attachments.size
        )

        ZipOutputStream(output).use { zos ->
            zos.putNextEntry(ZipEntry("manifest.json"))
            zos.write(json.encodeToString(manifest).toByteArray(Charsets.UTF_8))
            zos.closeEntry()

            zos.putNextEntry(ZipEntry("notes.json"))
            zos.write(json.encodeToString(backupNotes).toByteArray(Charsets.UTF_8))
            zos.closeEntry()

            for ((path, bytes) in attachments.sortedBy { it.first }) {
                zos.putNextEntry(ZipEntry(path))
                zos.write(bytes)
                zos.closeEntry()
            }
        }
        return manifest
    }

    suspend fun importBackupZip(
        input: InputStream,
        repository: NotesRepository,
        attachmentStore: AttachmentStore
    ): ImportSummary = importBackupZip(
        input = input,
        store = RepositoryBackupNotesStore(repository, attachmentStore)
    )

    suspend fun importBackupZip(
        input: InputStream,
        store: BackupNotesStore
    ): ImportSummary {
        val entries = readAllZipEntries(input)
        val byLowerPath = entries.entries.associate { it.key.lowercase() to it.value }

        val manifestBytes = byLowerPath["manifest.json"]
            ?: throw IllegalArgumentException("Die ausgewählte ZIP-Datei ist kein gültiges NotizenSync-Backup.")
        val manifest = runCatching {
            json.decodeFromString<BackupManifest>(manifestBytes.toString(Charsets.UTF_8))
        }.getOrNull()
        require(manifest != null && manifest.format == "notizensync-backup" && manifest.version >= 1) {
            "Die ausgewählte ZIP-Datei ist kein gültiges NotizenSync-Backup."
        }

        val notesBytes = byLowerPath["notes.json"]
            ?: throw IllegalArgumentException("Im Backup fehlt die Datei notes.json.")
        val backupNotes = json.decodeFromString<List<BackupNoteEntry>>(notesBytes.toString(Charsets.UTF_8))

        var importedNotes = 0
        var updatedNotes = 0
        var skippedNotes = 0
        var importedAttachments = 0
        var checklistCount = 0
        val warnings = mutableListOf<String>()

        for ((path, data) in entries) {
            if (!path.lowercase().startsWith("attachments/")) continue
            val fileName = path.substringAfterLast('/')
            val sha = fileName.substringBeforeLast('.')
            if (sha.isBlank()) continue
            runCatching {
                val existed = store.hasAttachment(sha)
                store.saveRawAttachment(sha, data)
                if (!existed) importedAttachments++
            }.onFailure { err ->
                warnings.add("Anhang $fileName: ${err.message ?: "ungültig"}")
            }
        }

        for (entry in backupNotes) {
            val record = entry.toNoteRecord()
            if (record.type == NoteType.CHECKLIST) checklistCount++
            val existing = store.getNote(record.id)
            when {
                existing == null -> {
                    store.applyImportedNote(record)
                    importedNotes++
                }
                record.updatedAt > existing.updatedAt -> {
                    store.applyImportedNote(record)
                    updatedNotes++
                }
                else -> skippedNotes++
            }
        }

        return ImportSummary(
            importedNotes = importedNotes,
            updatedNotes = updatedNotes,
            skippedNotes = skippedNotes,
            importedAttachments = importedAttachments,
            checklistCount = checklistCount,
            warnings = warnings
        )
    }
}

@Serializable
private data class GoogleKeepRawNote(
    val color: String? = null,
    val isTrashed: Boolean? = null,
    val isPinned: Boolean? = null,
    val isArchived: Boolean? = null,
    val title: String? = null,
    val textContent: String? = null,
    val listContent: List<ListItem>? = null,
    val labels: List<Label>? = null,
    val attachments: List<Attachment>? = null,
    val annotations: List<Annotation>? = null,
    val createdTimestampUsec: Long? = null,
    val userEditedTimestampUsec: Long? = null
) {
    @Serializable
    data class ListItem(val text: String? = null, val isChecked: Boolean? = null)

    @Serializable
    data class Label(val name: String? = null)

    @Serializable
    data class Attachment(val filePath: String? = null, val mimetype: String? = null)

    @Serializable
    data class Annotation(
        val description: String? = null,
        val source: String? = null,
        val title: String? = null,
        val url: String? = null
    )
}

object GoogleKeepImporter {
    private val json = Json { ignoreUnknownKeys = true }

    suspend fun importFromZipStream(
        input: InputStream,
        repository: NotesRepository,
        attachmentStore: AttachmentStore
    ): ImportSummary = importFromZipStream(
        input = input,
        store = RepositoryBackupNotesStore(repository, attachmentStore)
    )

    suspend fun importFromZipBytes(
        bytes: ByteArray,
        store: BackupNotesStore
    ): ImportSummary = importFromZipStream(ByteArrayInputStream(bytes), store)

    suspend fun importFromZipStream(
        input: InputStream,
        store: BackupNotesStore
    ): ImportSummary {
        val entries = readAllZipEntries(input)
        val assetByExactPath = mutableMapOf<String, ByteArray>()
        val assetByFileName = mutableMapOf<String, ByteArray>()
        val assetByStem = mutableMapOf<String, ByteArray>()
        val jsonEntries = mutableListOf<Pair<String, ByteArray>>()

        for ((path, data) in entries) {
            val lower = path.lowercase()
            if (lower.endsWith(".json")) {
                val base = lower.substringAfterLast('/')
                if (base != "manifest.json" && base != "notes.json" && base != "labels.json") {
                    jsonEntries.add(path to data)
                }
            } else {
                assetByExactPath[lower] = data
                val fileName = lower.substringAfterLast('/')
                assetByFileName.putIfAbsent(fileName, data)
                val stem = fileName.substringBeforeLast('.')
                if (stem.isNotEmpty()) assetByStem.putIfAbsent(stem, data)
            }
        }

        var importedNotes = 0
        var skippedNotes = 0
        var importedAttachments = 0
        var checklistCount = 0
        val warnings = mutableListOf<String>()
        var parsedAnyKeepNote = false
        val nowMs = System.currentTimeMillis()

        for ((path, data) in jsonEntries.sortedBy { it.first }) {
            val raw = runCatching {
                json.decodeFromString<GoogleKeepRawNote>(data.toString(Charsets.UTF_8))
            }.getOrNull() ?: continue

            val hasKeepSignal = raw.title != null ||
                raw.textContent != null ||
                raw.listContent != null ||
                raw.userEditedTimestampUsec != null ||
                raw.createdTimestampUsec != null
            if (!hasKeepSignal) continue
            parsedAnyKeepNote = true

            val createdMs = (raw.createdTimestampUsec ?: raw.userEditedTimestampUsec ?: (nowMs * 1000L)) / 1000L
            val updatedMs = (raw.userEditedTimestampUsec ?: raw.createdTimestampUsec ?: (nowMs * 1000L)) / 1000L
            val deterministicId = deterministicUuid("google-keep|${path.lowercase()}|${raw.createdTimestampUsec ?: 0L}")

            if (store.getNote(deterministicId) != null) {
                skippedNotes++
                continue
            }

            val title = (raw.title ?: "").trim()
            val isArchived = raw.isArchived ?: false
            val isTrashed = raw.isTrashed ?: false
            val isPinned = (raw.isPinned ?: false) && !isArchived && !isTrashed
            val deletedAt = if (isTrashed) updatedMs else null

            val tags = (raw.labels ?: emptyList())
                .mapNotNull { it.name?.trim() }
                .filter { it.isNotEmpty() }
                .distinct()
                .sorted()

            val listItems = raw.listContent ?: emptyList()
            val isChecklist = listItems.isNotEmpty()
            if (isChecklist) checklistCount++

            val checklist = listItems.mapIndexed { idx, item ->
                ChecklistItem(
                    id = deterministicUuid("$deterministicId|item|$idx"),
                    text = item.text ?: "",
                    checked = item.isChecked ?: false,
                    sortOrder = (idx + 1) * 10,
                    updatedAt = updatedMs,
                    deletedAt = null
                )
            }

            var bodyText = raw.textContent ?: ""
            if (!isChecklist && !raw.annotations.isNullOrEmpty()) {
                val extraLinks = raw.annotations.mapNotNull { ann ->
                    val url = ann.url?.trim().orEmpty()
                    if (url.isEmpty() || bodyText.contains(url)) {
                        null
                    } else {
                        val label = ann.title?.trim().orEmpty()
                        if (label.isNotEmpty()) "- [$label]($url)" else "- $url"
                    }
                }
                if (extraLinks.isNotEmpty()) {
                    bodyText = if (bodyText.isEmpty()) {
                        extraLinks.joinToString("\n")
                    } else {
                        "$bodyText\n\n${extraLinks.joinToString("\n")}"
                    }
                }
            }

            val jsonDir = path.substringBeforeLast('/', "").lowercase()
            val importedAtts = mutableListOf<NoteAttachment>()
            for (rawAtt in raw.attachments ?: emptyList()) {
                val rel = rawAtt.filePath?.trim().orEmpty()
                if (rel.isEmpty()) continue
                val mime = (rawAtt.mimetype ?: "").lowercase()
                val isImage = mime.isEmpty() || mime.startsWith("image/")
                if (!isImage) {
                    warnings.add("Nicht-Bild-Anhang übersprungen: $rel")
                    continue
                }

                val relLower = rel.replace('\\', '/').lowercase()
                val sameDirPath = if (jsonDir.isEmpty()) relLower else "$jsonDir/$relLower"
                val fileName = relLower.substringAfterLast('/')
                val stem = fileName.substringBeforeLast('.')

                val imgBytes = assetByExactPath[sameDirPath]
                    ?: assetByExactPath[relLower]
                    ?: assetByFileName[fileName]
                    ?: assetByStem[stem]

                if (imgBytes == null) {
                    warnings.add("Bilddatei nicht gefunden: $rel")
                    continue
                }

                runCatching {
                    store.importImageBytes(imgBytes)
                }.onSuccess { att ->
                    importedAtts.add(att)
                    importedAttachments++
                }.onFailure { err ->
                    warnings.add("Bild $rel: ${err.message ?: "Importfehler"}")
                }
            }

            val record = NoteRecord(
                id = deterministicId,
                type = if (isChecklist) NoteType.CHECKLIST else NoteType.TEXT,
                title = title,
                bodyText = if (isChecklist) "" else bodyText,
                checklist = checklist,
                tags = tags,
                visibility = NoteVisibility.PRIVATE,
                color = mapKeepColor(raw.color),
                isPinned = isPinned,
                isArchived = isArchived,
                attachments = importedAtts,
                createdAt = createdMs,
                updatedAt = updatedMs,
                deletedAt = deletedAt,
                createdByDeviceId = "google-keep-import",
                createdByDeviceName = "Google Keep",
                hasUnseenMerge = false,
                lastMergePeer = null
            )

            store.applyImportedNote(record)
            importedNotes++
        }

        require(parsedAnyKeepNote) {
            "Es wurden keine Google-Keep-Notizen im gewählten Archiv gefunden."
        }

        return ImportSummary(
            importedNotes = importedNotes,
            updatedNotes = 0,
            skippedNotes = skippedNotes,
            importedAttachments = importedAttachments,
            checklistCount = checklistCount,
            warnings = warnings
        )
    }

    fun mapKeepColor(raw: String?): NoteColor =
        when ((raw ?: "DEFAULT").trim().uppercase()) {
            "RED", "CORAL" -> NoteColor.CORAL
            "ORANGE", "PEACH" -> NoteColor.PEACH
            "YELLOW", "SAND" -> NoteColor.SAND
            "GREEN", "SAGE" -> NoteColor.SAGE
            "TEAL", "MINT" -> NoteColor.MINT
            "BLUE", "CERULEAN", "DARK_BLUE", "FOG", "GRAY", "GREY" -> NoteColor.FOG
            "PURPLE", "LAVENDER" -> NoteColor.LAVENDER
            "PINK", "BROWN", "BLOSSOM" -> NoteColor.BLOSSOM
            else -> NoteColor.DEFAULT
        }

    private fun deterministicUuid(seed: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(seed.toByteArray(Charsets.UTF_8))
        val b = digest.copyOfRange(0, 16)
        b[6] = ((b[6].toInt() and 0x0f) or 0x40).toByte()
        b[8] = ((b[8].toInt() and 0x3f) or 0x80).toByte()
        val hex = b.joinToString("") { "%02x".format(it) }
        return "${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20, 32)}"
    }
}
