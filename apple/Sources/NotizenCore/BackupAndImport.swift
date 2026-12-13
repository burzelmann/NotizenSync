import CryptoKit
import Foundation

public struct BackupManifest: Codable, Equatable, Sendable {
    public var format: String
    public var version: Int
    public var exportedAt: Int64
    public var exportedByDeviceName: String
    public var noteCount: Int
    public var attachmentCount: Int

    public init(
        format: String = "notizensync-backup",
        version: Int = 1,
        exportedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        exportedByDeviceName: String,
        noteCount: Int,
        attachmentCount: Int
    ) {
        self.format = format
        self.version = version
        self.exportedAt = exportedAt
        self.exportedByDeviceName = exportedByDeviceName
        self.noteCount = noteCount
        self.attachmentCount = attachmentCount
    }
}

public struct BackupNoteEntry: Codable, Equatable, Sendable {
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

    enum CodingKeys: String, CodingKey {
        case id, type, title, bodyText, checklist, tags, visibility, color
        case isPinned, isArchived, attachments, createdAt, updatedAt, deletedAt
        case createdByDeviceId, createdByDeviceName
    }

    public init(note: NoteRecord) {
        self.id = note.id
        self.type = note.type
        self.title = note.title
        self.bodyText = note.bodyText
        self.checklist = note.checklist
        self.tags = note.tags
        self.visibility = note.visibility
        self.color = note.color
        self.isPinned = note.isPinned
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
        self.type = try c.decodeIfPresent(NoteType.self, forKey: .type) ?? .text
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.bodyText = try c.decodeIfPresent(String.self, forKey: .bodyText) ?? ""
        self.checklist = try c.decodeIfPresent([ChecklistItem].self, forKey: .checklist) ?? []
        self.tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        self.visibility = try c.decodeIfPresent(NoteVisibility.self, forKey: .visibility) ?? .private
        self.color = try c.decodeIfPresent(NoteColor.self, forKey: .color) ?? .default
        self.isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        self.isArchived = try c.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        self.attachments = try c.decodeIfPresent([NoteAttachment].self, forKey: .attachments) ?? []
        self.createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        self.updatedAt = try c.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0
        self.deletedAt = try c.decodeIfPresent(Int64.self, forKey: .deletedAt)
        self.createdByDeviceId = try c.decodeIfPresent(String.self, forKey: .createdByDeviceId)
        self.createdByDeviceName = try c.decodeIfPresent(String.self, forKey: .createdByDeviceName)
    }

    public func toNoteRecord() -> NoteRecord {
        NoteRecord(
            id: id,
            type: type,
            title: title,
            bodyText: bodyText,
            checklist: checklist,
            tags: tags,
            visibility: visibility,
            color: color,
            isPinned: isPinned,
            isArchived: isArchived,
            attachments: attachments,
            createdAt: createdAt,
            updatedAt: updatedAt,
            deletedAt: deletedAt,
            createdByDeviceId: createdByDeviceId,
            createdByDeviceName: createdByDeviceName,
            hasUnseenMerge: false,
            lastMergePeer: nil
        )
    }
}

public struct ImportSummary: Equatable, Sendable {
    public var importedNotes: Int
    public var updatedNotes: Int
    public var skippedNotes: Int
    public var importedAttachments: Int
    public var checklistCount: Int
    public var warnings: [String]

    public init(
        importedNotes: Int = 0,
        updatedNotes: Int = 0,
        skippedNotes: Int = 0,
        importedAttachments: Int = 0,
        checklistCount: Int = 0,
        warnings: [String] = []
    ) {
        self.importedNotes = importedNotes
        self.updatedNotes = updatedNotes
        self.skippedNotes = skippedNotes
        self.importedAttachments = importedAttachments
        self.checklistCount = checklistCount
        self.warnings = warnings
    }
}

public enum BackupImportError: LocalizedError {
    case invalidManifest
    case missingNotesFile
    case noKeepNotesFound

    public var errorDescription: String? {
        switch self {
        case .invalidManifest:
            return "Die ausgewählte ZIP-Datei ist kein gültiges NotizenSync-Backup."
        case .missingNotesFile:
            return "Im Backup fehlt die Datei notes.json."
        case .noKeepNotesFound:
            return "Es wurden keine Google-Keep-Notizen im gewählten Archiv/Ordner gefunden."
        }
    }
}

public enum BackupArchiveManager {
    public static func exportBackupZip(
        db: NotesDatabase,
        attachmentStore: AttachmentStore,
        deviceName: String
    ) throws -> (data: Data, manifest: BackupManifest) {
        let notes = try db.listAllNotesIncludingDeleted()
        let backupNotes = notes.map(BackupNoteEntry.init(note:))

        var seenHashes = Set<String>()
        var attachmentEntries: [ZipEntry] = []
        for note in notes {
            for att in note.activeAttachments where seenHashes.insert(att.sha256).inserted {
                if let bytes = attachmentStore.readAttachment(sha256: att.sha256) {
                    attachmentEntries.append(ZipEntry(path: "attachments/\(att.sha256).jpg", data: bytes))
                }
            }
        }

        let manifest = BackupManifest(
            exportedByDeviceName: deviceName,
            noteCount: backupNotes.count,
            attachmentCount: attachmentEntries.count
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try encoder.encode(manifest)
        let notesData = try encoder.encode(backupNotes)

        var entries: [ZipEntry] = [
            ZipEntry(path: "manifest.json", data: manifestData),
            ZipEntry(path: "notes.json", data: notesData),
        ]
        entries.append(contentsOf: attachmentEntries.sorted { $0.path < $1.path })
        let archiveData = try MiniZip.createArchive(entries: entries)
        return (archiveData, manifest)
    }

    public static func importBackupZip(
        _ data: Data,
        db: NotesDatabase,
        attachmentStore: AttachmentStore
    ) throws -> ImportSummary {
        let entries = try MiniZip.extractArchive(data)
        let byPath = Dictionary(uniqueKeysWithValues: entries.map { ($0.path, $0.data) })

        guard let manifestData = byPath["manifest.json"],
              let manifest = try? JSONDecoder().decode(BackupManifest.self, from: manifestData),
              manifest.format == "notizensync-backup",
              manifest.version >= 1 else {
            throw BackupImportError.invalidManifest
        }
        guard let notesData = byPath["notes.json"] else {
            throw BackupImportError.missingNotesFile
        }

        let backupNotes = try JSONDecoder().decode([BackupNoteEntry].self, from: notesData)
        var summary = ImportSummary()

        for entry in entries where entry.path.hasPrefix("attachments/") {
            let fileName = (entry.path as NSString).lastPathComponent
            let sha = (fileName as NSString).deletingPathExtension
            guard !sha.isEmpty else { continue }
            do {
                let existed = attachmentStore.hasAttachment(sha256: sha)
                try attachmentStore.saveRawAttachment(sha256: sha, data: entry.data)
                if !existed {
                    summary.importedAttachments += 1
                }
            } catch {
                summary.warnings.append("Anhang \(fileName): \(error.localizedDescription)")
            }
        }

        for entry in backupNotes {
            let record = entry.toNoteRecord()
            if record.type == .checklist {
                summary.checklistCount += 1
            }
            if let existing = try db.getNote(id: record.id) {
                if record.updatedAt > existing.updatedAt {
                    try db.applySyncedNote(record, revisions: [])
                    summary.updatedNotes += 1
                } else {
                    summary.skippedNotes += 1
                }
            } else {
                try db.applySyncedNote(record, revisions: [])
                summary.importedNotes += 1
            }
        }

        return summary
    }
}

private struct GoogleKeepRawNote: Decodable {
    struct ListItem: Decodable {
        let text: String?
        let isChecked: Bool?
    }

    struct Label: Decodable {
        let name: String?
    }

    struct Attachment: Decodable {
        let filePath: String?
        let mimetype: String?
    }

    struct Annotation: Decodable {
        let description: String?
        let source: String?
        let title: String?
        let url: String?
    }

    let color: String?
    let isTrashed: Bool?
    let isPinned: Bool?
    let isArchived: Bool?
    let title: String?
    let textContent: String?
    let listContent: [ListItem]?
    let labels: [Label]?
    let attachments: [Attachment]?
    let annotations: [Annotation]?
    let createdTimestampUsec: Int64?
    let userEditedTimestampUsec: Int64?
}

public enum GoogleKeepImporter {
    public static func importFromZipData(
        _ data: Data,
        db: NotesDatabase,
        attachmentStore: AttachmentStore
    ) throws -> ImportSummary {
        let entries = try MiniZip.extractArchive(data)
        return try importEntries(entries, db: db, attachmentStore: attachmentStore)
    }

    public static func importFromFolderUrl(
        _ folderUrl: URL,
        db: NotesDatabase,
        attachmentStore: AttachmentStore
    ) throws -> ImportSummary {
        let entries = try MiniZip.extractDirectory(folderUrl)
        return try importEntries(entries, db: db, attachmentStore: attachmentStore)
    }

    public static func importEntries(
        _ entries: [ZipEntry],
        db: NotesDatabase,
        attachmentStore: AttachmentStore
    ) throws -> ImportSummary {
        var assetByExactPath: [String: Data] = [:]
        var assetByFileName: [String: Data] = [:]
        var assetByStem: [String: Data] = [:]
        var jsonEntries: [ZipEntry] = []

        for entry in entries {
            let lower = entry.path.lowercased()
            if lower.hasSuffix(".json") {
                let base = (lower as NSString).lastPathComponent
                if base != "manifest.json" && base != "notes.json" && base != "labels.json" {
                    jsonEntries.append(entry)
                }
            } else {
                assetByExactPath[lower] = entry.data
                let fileName = (lower as NSString).lastPathComponent
                if assetByFileName[fileName] == nil {
                    assetByFileName[fileName] = entry.data
                }
                let stem = (fileName as NSString).deletingPathExtension
                if !stem.isEmpty && assetByStem[stem] == nil {
                    assetByStem[stem] = entry.data
                }
            }
        }

        let decoder = JSONDecoder()
        var summary = ImportSummary()
        var parsedAnyKeepNote = false
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        for entry in jsonEntries.sorted(by: { $0.path < $1.path }) {
            guard let raw = try? decoder.decode(GoogleKeepRawNote.self, from: entry.data) else {
                continue
            }
            let hasKeepSignal = raw.title != nil
                || raw.textContent != nil
                || raw.listContent != nil
                || raw.userEditedTimestampUsec != nil
                || raw.createdTimestampUsec != nil
            guard hasKeepSignal else { continue }
            parsedAnyKeepNote = true

            let createdMs = (raw.createdTimestampUsec ?? raw.userEditedTimestampUsec ?? (nowMs * 1000)) / 1000
            let updatedMs = (raw.userEditedTimestampUsec ?? raw.createdTimestampUsec ?? (nowMs * 1000)) / 1000
            let deterministicId = deterministicUuid(seed: "google-keep|\(entry.path.lowercased())|\(raw.createdTimestampUsec ?? 0)")

            if (try? db.getNote(id: deterministicId)) != nil {
                summary.skippedNotes += 1
                continue
            }

            let title = (raw.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let isArchived = raw.isArchived ?? false
            let isTrashed = raw.isTrashed ?? false
            let isPinned = (raw.isPinned ?? false) && !isArchived && !isTrashed
            let deletedAt: Int64? = isTrashed ? updatedMs : nil

            let tags = Array(Set(
                (raw.labels ?? [])
                    .compactMap { $0.name?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            )).sorted()

            let isChecklist = (raw.listContent?.isEmpty == false)
            let noteType: NoteType = isChecklist ? .checklist : .text
            if isChecklist { summary.checklistCount += 1 }

            let checklistItems: [ChecklistItem] = (raw.listContent ?? []).enumerated().map { idx, item in
                ChecklistItem(
                    id: deterministicUuid(seed: "\(deterministicId)|item|\(idx)"),
                    text: item.text ?? "",
                    checked: item.isChecked ?? false,
                    sortOrder: (idx + 1) * 10,
                    updatedAt: updatedMs,
                    deletedAt: nil
                )
            }

            var bodyText = raw.textContent ?? ""
            if !isChecklist, let annotations = raw.annotations {
                let extraLinks = annotations.compactMap { ann -> String? in
                    guard let url = ann.url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else { return nil }
                    if bodyText.contains(url) { return nil }
                    let label = ann.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let label, !label.isEmpty {
                        return "- [\(label)](\(url))"
                    }
                    return "- \(url)"
                }
                if !extraLinks.isEmpty {
                    bodyText = bodyText.isEmpty ? extraLinks.joined(separator: "\n") : "\(bodyText)\n\n\(extraLinks.joined(separator: "\n"))"
                }
            }

            let jsonDir = ((entry.path as NSString).deletingLastPathComponent).lowercased()
            var importedAtts: [NoteAttachment] = []
            for rawAtt in raw.attachments ?? [] {
                guard let rel = rawAtt.filePath?.trimmingCharacters(in: .whitespacesAndNewlines), !rel.isEmpty else { continue }
                let mime = (rawAtt.mimetype ?? "").lowercased()
                let isImage = mime.isEmpty || mime.hasPrefix("image/")
                guard isImage else {
                    summary.warnings.append("Nicht-Bild-Anhang übersprungen: \(rel)")
                    continue
                }

                let relLower = rel.replacingOccurrences(of: "\\", with: "/").lowercased()
                let sameDirPath = jsonDir.isEmpty ? relLower : "\(jsonDir)/\(relLower)"
                let fileName = (relLower as NSString).lastPathComponent
                let stem = (fileName as NSString).deletingPathExtension

                guard let imgBytes = assetByExactPath[sameDirPath]
                    ?? assetByExactPath[relLower]
                    ?? assetByFileName[fileName]
                    ?? assetByStem[stem] else {
                    summary.warnings.append("Bilddatei nicht gefunden: \(rel)")
                    continue
                }

                do {
                    let att = try attachmentStore.importImageData(imgBytes)
                    importedAtts.append(att)
                    summary.importedAttachments += 1
                } catch {
                    summary.warnings.append("Bild \(rel): \(error.localizedDescription)")
                }
            }

            let record = NoteRecord(
                id: deterministicId,
                type: noteType,
                title: title,
                bodyText: isChecklist ? "" : bodyText,
                checklist: checklistItems,
                tags: tags,
                visibility: .private,
                color: mapKeepColor(raw.color),
                isPinned: isPinned,
                isArchived: isArchived,
                attachments: importedAtts,
                createdAt: createdMs,
                updatedAt: updatedMs,
                deletedAt: deletedAt,
                createdByDeviceId: "google-keep-import",
                createdByDeviceName: "Google Keep",
                hasUnseenMerge: false,
                lastMergePeer: nil
            )

            try db.applySyncedNote(record, revisions: [])
            summary.importedNotes += 1
        }

        if !parsedAnyKeepNote {
            throw BackupImportError.noKeepNotesFound
        }
        return summary
    }

    public static func mapKeepColor(_ raw: String?) -> NoteColor {
        switch (raw ?? "DEFAULT").trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "RED", "CORAL": return .coral
        case "ORANGE", "PEACH": return .peach
        case "YELLOW", "SAND": return .sand
        case "GREEN", "SAGE": return .sage
        case "TEAL", "MINT": return .mint
        case "BLUE", "CERULEAN", "DARK_BLUE", "FOG", "GRAY", "GREY": return .fog
        case "PURPLE", "LAVENDER": return .lavender
        case "PINK", "BROWN", "BLOSSOM": return .blossom
        default: return .default
        }
    }

    private static func deterministicUuid(seed: String) -> String {
        let digest = Array(SHA256.hash(data: Data(seed.utf8)))
        var b = Array(digest.prefix(16))
        b[6] = (b[6] & 0x0f) | 0x40
        b[8] = (b[8] & 0x3f) | 0x80
        let hex = b.map { String(format: "%02x", $0) }.joined()
        let p1 = hex.prefix(8)
        let p2 = hex.dropFirst(8).prefix(4)
        let p3 = hex.dropFirst(12).prefix(4)
        let p4 = hex.dropFirst(16).prefix(4)
        let p5 = hex.dropFirst(20).prefix(12)
        return "\(p1)-\(p2)-\(p3)-\(p4)-\(p5)"
    }
}
