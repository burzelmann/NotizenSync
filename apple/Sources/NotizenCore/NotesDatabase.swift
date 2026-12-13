import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public struct NoteFilter: Sendable {
    public var visibility: NoteVisibility?
    public var tag: String?
    public var search: String
    public var scope: NoteListScope

    public init(
        visibility: NoteVisibility? = nil,
        tag: String? = nil,
        search: String = "",
        scope: NoteListScope = .active
    ) {
        self.visibility = visibility
        self.tag = tag
        self.search = search
        self.scope = scope
    }
}

public struct PeerSyncBaseline: Sendable {
    public let lastSyncedAt: Int64
    public let baseBodyText: String
    public let lastSyncedHash: String
}

public final class NotesDatabase: @unchecked Sendable {
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "de.thomas.notizensync.sqlite")
    private var hasFts5 = false

    public init(path: String) throws {
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        var handle: OpaquePointer?
        if sqlite3_open_v2(path, &handle, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(handle)
            throw NSError(domain: "NotesDatabase", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        self.db = handle
        try migrate()
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    private func migrate() throws {
        try queue.sync {
            let statements = [
                """
                CREATE TABLE IF NOT EXISTS notes (
                  id TEXT PRIMARY KEY,
                  type TEXT NOT NULL DEFAULT 'text',
                  title TEXT NOT NULL DEFAULT '',
                  body_text TEXT NOT NULL DEFAULT '',
                  checklist_json TEXT NOT NULL DEFAULT '[]',
                  tags_json TEXT NOT NULL DEFAULT '[]',
                  visibility TEXT NOT NULL DEFAULT 'private',
                  color TEXT NOT NULL DEFAULT 'default',
                  is_pinned INTEGER NOT NULL DEFAULT 0,
                  is_archived INTEGER NOT NULL DEFAULT 0,
                  attachments_json TEXT NOT NULL DEFAULT '[]',
                  created_at INTEGER NOT NULL,
                  updated_at INTEGER NOT NULL,
                  deleted_at INTEGER,
                  created_by_device_id TEXT,
                  created_by_device_name TEXT,
                  has_unseen_merge INTEGER NOT NULL DEFAULT 0,
                  last_merge_peer TEXT
                );
                """,
                "CREATE INDEX IF NOT EXISTS idx_notes_vis_updated ON notes(visibility, deleted_at, updated_at DESC);",
                "CREATE INDEX IF NOT EXISTS idx_notes_pinned ON notes(is_pinned, updated_at DESC);",
                """
                CREATE TABLE IF NOT EXISTS note_revisions (
                  id TEXT PRIMARY KEY,
                  note_id TEXT NOT NULL,
                  kind TEXT NOT NULL,
                  peer_name TEXT,
                  title_snapshot TEXT NOT NULL DEFAULT '',
                  body_snapshot TEXT NOT NULL DEFAULT '',
                  checklist_snapshot TEXT NOT NULL DEFAULT '[]',
                  tags_snapshot TEXT NOT NULL DEFAULT '[]',
                  created_at INTEGER NOT NULL
                );
                """,
                "CREATE INDEX IF NOT EXISTS idx_revisions_note_created ON note_revisions(note_id, created_at DESC);",
                """
                CREATE TABLE IF NOT EXISTS peer_sync_state (
                  peer_id TEXT NOT NULL,
                  note_id TEXT NOT NULL,
                  base_body_text TEXT NOT NULL DEFAULT '',
                  last_synced_hash TEXT NOT NULL DEFAULT '',
                  last_synced_at INTEGER NOT NULL,
                  PRIMARY KEY (peer_id, note_id)
                );
                """,
            ]

            for sql in statements {
                try execLocked(sql)
            }

            try ensureNoteColumnsLocked([
                "color": "TEXT NOT NULL DEFAULT 'default'",
                "is_archived": "INTEGER NOT NULL DEFAULT 0",
                "attachments_json": "TEXT NOT NULL DEFAULT '[]'"
            ])

            do {
                try execLocked(
                    """
                    CREATE VIRTUAL TABLE IF NOT EXISTS notes_fts USING fts5(
                      note_id UNINDEXED,
                      title,
                      body_text,
                      checklist_text,
                      tags_text
                    );
                    """
                )
                hasFts5 = true
            } catch {
                hasFts5 = false
            }
        }
        try? purgeExpiredTrash(olderThanDays: 30)
    }

    private func ensureNoteColumnsLocked(_ required: [String: String]) throws {
        let stmt = try prepare("PRAGMA table_info(notes);")
        defer { sqlite3_finalize(stmt) }
        var existing = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let colName = columnText(stmt, 1) {
                existing.insert(colName)
            }
        }
        for (col, def) in required where !existing.contains(col) {
            try execLocked("ALTER TABLE notes ADD COLUMN \(col) \(def);")
        }
    }

    private func execLocked(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "exec error"
            sqlite3_free(errMsg)
            throw NSError(domain: "NotesDatabase", code: 2, userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "prepare failed"
            throw NSError(domain: "NotesDatabase", code: 3, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        return stmt
    }

    private func bindText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindInt64(_ stmt: OpaquePointer?, _ index: Int32, _ value: Int64?) {
        if let value {
            sqlite3_bind_int64(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnText(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: ptr)
    }

    private func columnInt64(_ stmt: OpaquePointer?, _ index: Int32) -> Int64? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else {
            return nil
        }
        return sqlite3_column_int64(stmt, index)
    }

    private func rowToNote(_ stmt: OpaquePointer?) -> NoteRecord {
        let checklistJson = columnText(stmt, 4) ?? "[]"
        let tagsJson = columnText(stmt, 5) ?? "[]"
        let attachmentsJson = columnText(stmt, 10) ?? "[]"
        let checklist = (try? JSONDecoder().decode([ChecklistItem].self, from: Data(checklistJson.utf8))) ?? []
        let tags = (try? JSONDecoder().decode([String].self, from: Data(tagsJson.utf8))) ?? []
        let attachments = (try? JSONDecoder().decode([NoteAttachment].self, from: Data(attachmentsJson.utf8))) ?? []

        return NoteRecord(
            id: columnText(stmt, 0) ?? "",
            type: (columnText(stmt, 1) == "checklist") ? .checklist : .text,
            title: columnText(stmt, 2) ?? "",
            bodyText: columnText(stmt, 3) ?? "",
            checklist: checklist,
            tags: tags,
            visibility: (columnText(stmt, 6) == "shared") ? .shared : .private,
            color: NoteColor(rawValue: columnText(stmt, 7) ?? "default") ?? .default,
            isPinned: (columnInt64(stmt, 8) ?? 0) == 1,
            isArchived: (columnInt64(stmt, 9) ?? 0) == 1,
            attachments: attachments,
            createdAt: columnInt64(stmt, 11) ?? 0,
            updatedAt: columnInt64(stmt, 12) ?? 0,
            deletedAt: columnInt64(stmt, 13),
            createdByDeviceId: columnText(stmt, 14),
            createdByDeviceName: columnText(stmt, 15),
            hasUnseenMerge: (columnInt64(stmt, 16) ?? 0) == 1,
            lastMergePeer: columnText(stmt, 17)
        )
    }

    private func updateFtsLocked(_ note: NoteRecord) throws {
        guard hasFts5 else { return }
        let del = try prepare("DELETE FROM notes_fts WHERE note_id = ?;")
        defer { sqlite3_finalize(del) }
        bindText(del, 1, note.id)
        sqlite3_step(del)

        if note.deletedAt == nil {
            let ins = try prepare(
                "INSERT INTO notes_fts (note_id, title, body_text, checklist_text, tags_text) VALUES (?, ?, ?, ?, ?);"
            )
            defer { sqlite3_finalize(ins) }
            bindText(ins, 1, note.id)
            bindText(ins, 2, note.title)
            bindText(ins, 3, note.bodyText)
            bindText(ins, 4, note.activeChecklist.map(\.text).joined(separator: "\n"))
            bindText(ins, 5, note.tags.joined(separator: " "))
            sqlite3_step(ins)
        }
    }

    public func listNotes(filter: NoteFilter = NoteFilter()) throws -> [NoteRecord] {
        try queue.sync {
            var clauses: [String]
            switch filter.scope {
            case .active:
                clauses = ["deleted_at IS NULL", "is_archived = 0"]
            case .archived:
                clauses = ["deleted_at IS NULL", "is_archived = 1"]
            case .trash:
                clauses = ["deleted_at IS NOT NULL"]
            }
            var params: [String] = []

            if let vis = filter.visibility {
                clauses.append("visibility = ?")
                params.append(vis.rawValue)
            }

            let trimmedSearch = filter.search.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedSearch.isEmpty {
                if hasFts5 {
                    let tokens = trimmedSearch
                        .replacingOccurrences(of: "\"", with: " ")
                        .replacingOccurrences(of: "'", with: " ")
                        .replacingOccurrences(of: "*", with: " ")
                        .split(whereSeparator: \.isWhitespace)
                        .map { "\($0)*" }
                    if !tokens.isEmpty {
                        clauses.append("id IN (SELECT note_id FROM notes_fts WHERE notes_fts MATCH ?)")
                        params.append(tokens.joined(separator: " "))
                    }
                } else {
                    let like = "%\(trimmedSearch.lowercased())%"
                    clauses.append("(LOWER(title) LIKE ? OR LOWER(body_text) LIKE ? OR LOWER(checklist_json) LIKE ? OR LOWER(tags_json) LIKE ?)")
                    params.append(contentsOf: [like, like, like, like])
                }
            }

            let orderBy = filter.scope == .trash
                ? "deleted_at DESC, updated_at DESC"
                : "is_pinned DESC, updated_at DESC"

            let sql = """
            SELECT id, type, title, body_text, checklist_json, tags_json, visibility, color, is_pinned, is_archived,
                   attachments_json, created_at, updated_at, deleted_at, created_by_device_id, created_by_device_name,
                   has_unseen_merge, last_merge_peer
            FROM notes
            WHERE \(clauses.joined(separator: " AND "))
            ORDER BY \(orderBy);
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            for (idx, val) in params.enumerated() {
                bindText(stmt, Int32(idx + 1), val)
            }

            var results: [NoteRecord] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let note = rowToNote(stmt)
                if let tagFilter = filter.tag, !note.tags.contains(tagFilter) {
                    continue
                }
                results.append(note)
            }
            return results
        }
    }

    public func listAllNotesIncludingDeleted() throws -> [NoteRecord] {
        try queue.sync {
            let sql = """
            SELECT id, type, title, body_text, checklist_json, tags_json, visibility, color, is_pinned, is_archived,
                   attachments_json, created_at, updated_at, deleted_at, created_by_device_id, created_by_device_name,
                   has_unseen_merge, last_merge_peer
            FROM notes
            ORDER BY updated_at DESC;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            var results: [NoteRecord] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                results.append(rowToNote(stmt))
            }
            return results
        }
    }

    public func getNote(id: String) throws -> NoteRecord? {
        try queue.sync { try getNoteLocked(id: id) }
    }

    private func getNoteLocked(id: String) throws -> NoteRecord? {
        let sql = """
        SELECT id, type, title, body_text, checklist_json, tags_json, visibility, color, is_pinned, is_archived,
               attachments_json, created_at, updated_at, deleted_at, created_by_device_id, created_by_device_name,
               has_unseen_merge, last_merge_peer
        FROM notes WHERE id = ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return rowToNote(stmt)
        }
        return nil
    }

    @discardableResult
    public func createNote(
        type: NoteType = .text,
        title: String = "",
        bodyText: String = "",
        checklist: [ChecklistItem]? = nil,
        tags: [String] = [],
        visibility: NoteVisibility = .private,
        color: NoteColor = .default,
        isPinned: Bool = false,
        isArchived: Bool = false,
        creator: DeviceIdentity
    ) throws -> NoteRecord {
        try queue.sync {
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            let initialChecklist = checklist ?? (type == .checklist ? [ChecklistItem(text: "", checked: false, updatedAt: now)] : [])
            let note = NoteRecord(
                id: UUID().uuidString.lowercased(),
                type: type,
                title: title,
                bodyText: bodyText,
                checklist: initialChecklist,
                tags: Array(Set(tags.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })).sorted(),
                visibility: visibility,
                color: color,
                isPinned: isPinned,
                isArchived: isArchived,
                createdAt: now,
                updatedAt: now,
                deletedAt: nil,
                createdByDeviceId: creator.deviceId,
                createdByDeviceName: creator.deviceName,
                hasUnseenMerge: false,
                lastMergePeer: nil
            )
            try upsertNoteLocked(note)
            try updateFtsLocked(note)
            return note
        }
    }

    @discardableResult
    public func saveNote(_ note: NoteRecord, touchUpdatedAt: Bool = true) throws -> NoteRecord {
        try queue.sync {
            var next = note
            if touchUpdatedAt {
                next.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
            }
            next.tags = Array(Set(next.tags.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })).sorted()
            try upsertNoteLocked(next)
            try updateFtsLocked(next)
            return next
        }
    }

    private func upsertNoteLocked(_ note: NoteRecord) throws {
        let checklistJson = String(data: try JSONEncoder().encode(note.checklist), encoding: .utf8) ?? "[]"
        let tagsJson = String(data: try JSONEncoder().encode(note.tags), encoding: .utf8) ?? "[]"
        let attachmentsJson = String(data: try JSONEncoder().encode(note.attachments), encoding: .utf8) ?? "[]"
        let sql = """
        INSERT INTO notes (
          id, type, title, body_text, checklist_json, tags_json, visibility, color, is_pinned, is_archived,
          attachments_json, created_at, updated_at, deleted_at, created_by_device_id, created_by_device_name,
          has_unseen_merge, last_merge_peer
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
          type = excluded.type,
          title = excluded.title,
          body_text = excluded.body_text,
          checklist_json = excluded.checklist_json,
          tags_json = excluded.tags_json,
          visibility = excluded.visibility,
          color = excluded.color,
          is_pinned = excluded.is_pinned,
          is_archived = excluded.is_archived,
          attachments_json = excluded.attachments_json,
          updated_at = excluded.updated_at,
          deleted_at = excluded.deleted_at,
          created_by_device_id = COALESCE(notes.created_by_device_id, excluded.created_by_device_id),
          created_by_device_name = COALESCE(notes.created_by_device_name, excluded.created_by_device_name),
          has_unseen_merge = excluded.has_unseen_merge,
          last_merge_peer = excluded.last_merge_peer;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, note.id)
        bindText(stmt, 2, note.type.rawValue)
        bindText(stmt, 3, note.title)
        bindText(stmt, 4, note.bodyText)
        bindText(stmt, 5, checklistJson)
        bindText(stmt, 6, tagsJson)
        bindText(stmt, 7, note.visibility.rawValue)
        bindText(stmt, 8, note.color.rawValue)
        sqlite3_bind_int64(stmt, 9, note.isPinned ? 1 : 0)
        sqlite3_bind_int64(stmt, 10, note.isArchived ? 1 : 0)
        bindText(stmt, 11, attachmentsJson)
        sqlite3_bind_int64(stmt, 12, note.createdAt)
        sqlite3_bind_int64(stmt, 13, note.updatedAt)
        bindInt64(stmt, 14, note.deletedAt)
        bindText(stmt, 15, note.createdByDeviceId)
        bindText(stmt, 16, note.createdByDeviceName)
        sqlite3_bind_int64(stmt, 17, note.hasUnseenMerge ? 1 : 0)
        bindText(stmt, 18, note.lastMergePeer)
        if sqlite3_step(stmt) != SQLITE_DONE {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "upsert failed"
            throw NSError(domain: "NotesDatabase", code: 4, userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    public func deleteNote(id: String) throws {
        try queue.sync {
            guard var note = try getNoteLocked(id: id) else { return }
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            note.deletedAt = now
            note.isPinned = false
            note.updatedAt = now
            try upsertNoteLocked(note)
            try updateFtsLocked(note)
        }
    }

    @discardableResult
    public func setArchived(id: String, archived: Bool) throws -> NoteRecord? {
        try queue.sync {
            guard var note = try getNoteLocked(id: id) else { return nil }
            note.isArchived = archived
            if archived { note.isPinned = false }
            note.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
            try upsertNoteLocked(note)
            try updateFtsLocked(note)
            return note
        }
    }

    @discardableResult
    public func restoreFromTrash(id: String) throws -> NoteRecord? {
        try queue.sync {
            guard var note = try getNoteLocked(id: id) else { return nil }
            note.deletedAt = nil
            note.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
            try upsertNoteLocked(note)
            try updateFtsLocked(note)
            return note
        }
    }

    public func deletePermanently(id: String) throws {
        try queue.sync {
            for sql in [
                "DELETE FROM notes WHERE id = ?;",
                "DELETE FROM note_revisions WHERE note_id = ?;",
                "DELETE FROM peer_sync_state WHERE note_id = ?;"
            ] {
                let stmt = try prepare(sql)
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, id)
                sqlite3_step(stmt)
            }
            if hasFts5 {
                let stmt = try prepare("DELETE FROM notes_fts WHERE note_id = ?;")
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, id)
                sqlite3_step(stmt)
            }
        }
    }

    public func emptyTrash() throws {
        try queue.sync {
            try deleteTrashWhereLocked("deleted_at IS NOT NULL", cutoff: nil)
        }
    }

    public func purgeExpiredTrash(olderThanDays: Int = 30, nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) throws {
        let cutoff = nowMs - Int64(olderThanDays) * 24 * 60 * 60 * 1000
        try queue.sync {
            try deleteTrashWhereLocked("deleted_at IS NOT NULL AND deleted_at < ?", cutoff: cutoff)
        }
    }

    private func deleteTrashWhereLocked(_ clause: String, cutoff: Int64?) throws {
        let select = try prepare("SELECT id FROM notes WHERE \(clause);")
        defer { sqlite3_finalize(select) }
        if let cutoff { sqlite3_bind_int64(select, 1, cutoff) }
        var ids: [String] = []
        while sqlite3_step(select) == SQLITE_ROW {
            if let id = columnText(select, 0) { ids.append(id) }
        }
        for id in ids {
            for sql in [
                "DELETE FROM notes WHERE id = ?;",
                "DELETE FROM note_revisions WHERE note_id = ?;",
                "DELETE FROM peer_sync_state WHERE note_id = ?;"
            ] {
                let stmt = try prepare(sql)
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, id)
                sqlite3_step(stmt)
            }
            if hasFts5 {
                let stmt = try prepare("DELETE FROM notes_fts WHERE note_id = ?;")
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, id)
                sqlite3_step(stmt)
            }
        }
    }

    public func acknowledgeMerge(id: String) throws -> NoteRecord? {
        try queue.sync {
            let stmt = try prepare("UPDATE notes SET has_unseen_merge = 0 WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, id)
            sqlite3_step(stmt)
            return try getNoteLocked(id: id)
        }
    }

    public func getRevisions(noteId: String) throws -> [NoteRevision] {
        try queue.sync {
            let sql = """
            SELECT id, note_id, kind, peer_name, title_snapshot, body_snapshot, checklist_snapshot, tags_snapshot, created_at
            FROM note_revisions WHERE note_id = ? ORDER BY created_at DESC LIMIT 30;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, noteId)
            var list: [NoteRevision] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let cJson = columnText(stmt, 6) ?? "[]"
                let tJson = columnText(stmt, 7) ?? "[]"
                let checklist = (try? JSONDecoder().decode([ChecklistItem].self, from: Data(cJson.utf8))) ?? []
                let tags = (try? JSONDecoder().decode([String].self, from: Data(tJson.utf8))) ?? []
                list.append(NoteRevision(
                    id: columnText(stmt, 0) ?? "",
                    noteId: columnText(stmt, 1) ?? noteId,
                    kind: RevisionKind(rawValue: columnText(stmt, 2) ?? "") ?? .preMergeLocal,
                    peerName: columnText(stmt, 3),
                    titleSnapshot: columnText(stmt, 4) ?? "",
                    bodySnapshot: columnText(stmt, 5) ?? "",
                    checklistSnapshot: checklist,
                    tagsSnapshot: tags,
                    createdAt: columnInt64(stmt, 8) ?? 0
                ))
            }
            return list
        }
    }

    public func restoreRevision(noteId: String, revisionId: String) throws -> NoteRecord? {
        try queue.sync {
            guard var note = try getNoteLocked(id: noteId) else { return nil }
            let stmt = try prepare(
                """
                SELECT title_snapshot, body_snapshot, checklist_snapshot, tags_snapshot
                FROM note_revisions WHERE id = ? AND note_id = ?;
                """
            )
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, revisionId)
            bindText(stmt, 2, noteId)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

            let now = Int64(Date().timeIntervalSince1970 * 1000)
            note.title = columnText(stmt, 0) ?? ""
            note.bodyText = columnText(stmt, 1) ?? ""
            let cJson = columnText(stmt, 2) ?? "[]"
            let tJson = columnText(stmt, 3) ?? "[]"
            note.checklist = (try? JSONDecoder().decode([ChecklistItem].self, from: Data(cJson.utf8))) ?? []
            note.tags = (try? JSONDecoder().decode([String].self, from: Data(tJson.utf8))) ?? []
            note.hasUnseenMerge = false
            note.updatedAt = now

            try upsertNoteLocked(note)
            try updateFtsLocked(note)

            let rev = NoteRevision(
                noteId: noteId,
                kind: .manualRestore,
                peerName: nil,
                titleSnapshot: note.title,
                bodySnapshot: note.bodyText,
                checklistSnapshot: note.checklist,
                tagsSnapshot: note.tags,
                createdAt: now
            )
            try insertRevisionLocked(rev)
            return note
        }
    }

    private func insertRevisionLocked(_ rev: NoteRevision) throws {
        let cJson = String(data: try JSONEncoder().encode(rev.checklistSnapshot), encoding: .utf8) ?? "[]"
        let tJson = String(data: try JSONEncoder().encode(rev.tagsSnapshot), encoding: .utf8) ?? "[]"
        let stmt = try prepare(
            """
            INSERT INTO note_revisions (
              id, note_id, kind, peer_name, title_snapshot, body_snapshot, checklist_snapshot, tags_snapshot, created_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
        )
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, rev.id)
        bindText(stmt, 2, rev.noteId)
        bindText(stmt, 3, rev.kind.rawValue)
        bindText(stmt, 4, rev.peerName)
        bindText(stmt, 5, rev.titleSnapshot)
        bindText(stmt, 6, rev.bodySnapshot)
        bindText(stmt, 7, cJson)
        bindText(stmt, 8, tJson)
        sqlite3_bind_int64(stmt, 9, rev.createdAt)
        sqlite3_step(stmt)
    }

    public func getPeerBaseline(peerId: String, noteId: String) throws -> PeerSyncBaseline? {
        try queue.sync {
            let stmt = try prepare(
                "SELECT last_synced_at, base_body_text, last_synced_hash FROM peer_sync_state WHERE peer_id = ? AND note_id = ?;"
            )
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, peerId)
            bindText(stmt, 2, noteId)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
            return PeerSyncBaseline(
                lastSyncedAt: columnInt64(stmt, 0) ?? 0,
                baseBodyText: columnText(stmt, 1) ?? "",
                lastSyncedHash: columnText(stmt, 2) ?? ""
            )
        }
    }

    public func setPeerBaseline(
        peerId: String,
        noteId: String,
        baseBodyText: String,
        lastSyncedHash: String,
        syncedAt: Int64
    ) throws {
        try queue.sync {
            let stmt = try prepare(
                """
                INSERT INTO peer_sync_state (peer_id, note_id, base_body_text, last_synced_hash, last_synced_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(peer_id, note_id) DO UPDATE SET
                  base_body_text = excluded.base_body_text,
                  last_synced_hash = excluded.last_synced_hash,
                  last_synced_at = excluded.last_synced_at;
                """
            )
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, peerId)
            bindText(stmt, 2, noteId)
            bindText(stmt, 3, baseBodyText)
            bindText(stmt, 4, lastSyncedHash)
            sqlite3_bind_int64(stmt, 5, syncedAt)
            sqlite3_step(stmt)
        }
    }

    public func applySyncedNote(_ note: NoteRecord, revisions: [NoteRevision]) throws {
        try queue.sync {
            try upsertNoteLocked(note)
            try updateFtsLocked(note)
            for rev in revisions {
                try insertRevisionLocked(rev)
            }
        }
    }

    public func listAllTags() throws -> [(tag: String, count: Int)] {
        let all = try listNotes()
        var counts: [String: Int] = [:]
        for note in all {
            for tag in note.tags {
                counts[tag, default: 0] += 1
            }
        }
        return counts
            .map { (tag: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.tag < $1.tag }
    }

    public func seedWelcomeNotesIfEmpty(creator: DeviceIdentity) throws {
        let count: Int64 = try queue.sync {
            let stmt = try prepare("SELECT COUNT(*) FROM notes;")
            defer { sqlite3_finalize(stmt) }
            return sqlite3_step(stmt) == SQLITE_ROW ? (columnInt64(stmt, 0) ?? 0) : 0
        }
        guard count == 0 else { return }

        _ = try createNote(
            type: .text,
            title: "Willkommen bei NotizenSync",
            bodyText: """
            ## 100 % Nativ · Offline-First · Serverlos

            Alle Notizen bleiben lokal auf deinem **MacBook**, **Pixel 9** oder **iPhone SE**.

            - **Privat (Standard):** Synchronisiert nur zwischen deinen eigenen Geräten (Pixel 9 ↔ MacBook).
            - **Geteilt:** Synchronisiert im Heim-WLAN mit allen gekoppelten Geräten (inkl. iPhone SE).
            - **Hybrid-Merge:** Gleichzeitige Änderungen werden zusammengeführt und im Verlauf gesichert.
            """,
            tags: ["info", "anleitung"],
            visibility: .private,
            isPinned: true,
            creator: creator
        )

        _ = try createNote(
            type: .checklist,
            title: "Wocheneinkauf",
            checklist: [
                ChecklistItem(text: "Hafermilch & Kaffeebohnen", checked: false),
                ChecklistItem(text: "Frisches Sauerteigbrot", checked: false),
                ChecklistItem(text: "Äpfel & Bananen", checked: false),
                ChecklistItem(text: "Olivenöl", checked: false),
            ],
            tags: ["einkauf", "haushalt"],
            visibility: .shared,
            isPinned: false,
            creator: creator
        )
    }
}
