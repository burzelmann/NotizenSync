import Foundation

public struct MergeOutcome: Sendable {
    public let mergedNote: NoteRecord
    public let hadConcurrentConflict: Bool
    public let revisions: [NoteRevision]
}

public enum HybridMerge {
    /// Item-level LWW-CRDT for checklists. Simultaneous check/uncheck and adding different
    /// items on two devices always preserves all changes cleanly.
    public static func mergeChecklists(local: [ChecklistItem], remote: [ChecklistItem]) -> [ChecklistItem] {
        var order: [String] = []
        var byId: [String: ChecklistItem] = [:]

        for item in local {
            if byId[item.id] == nil { order.append(item.id) }
            byId[item.id] = item
        }
        for item in remote {
            if let existing = byId[item.id] {
                if item.updatedAt > existing.updatedAt {
                    byId[item.id] = item
                }
            } else {
                order.append(item.id)
                byId[item.id] = item
            }
        }
        let merged = order.compactMap { byId[$0] }
        if merged.contains(where: { $0.sortOrder != 0 }) {
            return merged.sorted { a, b in
                if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
                return a.id < b.id
            }
        }
        return merged
    }

    public static func mergeAttachments(local: [NoteAttachment], remote: [NoteAttachment]) -> [NoteAttachment] {
        var order: [String] = []
        var byId: [String: NoteAttachment] = [:]
        for att in local {
            if byId[att.id] == nil { order.append(att.id) }
            byId[att.id] = att
        }
        for att in remote {
            if var existing = byId[att.id] {
                if let ld = existing.deletedAt, let rd = att.deletedAt {
                    existing.deletedAt = max(ld, rd)
                } else if existing.deletedAt != nil || att.deletedAt != nil {
                    existing.deletedAt = existing.deletedAt ?? att.deletedAt
                }
                byId[att.id] = existing
            } else {
                order.append(att.id)
                byId[att.id] = att
            }
        }
        return order.compactMap { byId[$0] }
    }

    /// 3-way line merge for text notes. Non-overlapping line edits merge cleanly without markers;
    /// overlapping edits in the exact same lines preserve both versions losslessly.
    public static func mergeText3Way(
        base: String,
        local: String,
        remote: String,
        peerName: String
    ) -> (text: String, hadOverlappingLineConflict: Bool) {
        if local == remote { return (local, false) }
        if local == base { return (remote, false) }
        if remote == base { return (local, false) }

        let baseLines = base.isEmpty ? [] : base.components(separatedBy: "\n")
        let localLines = local.isEmpty ? [] : local.components(separatedBy: "\n")
        let remoteLines = remote.isEmpty ? [] : remote.components(separatedBy: "\n")

        let localEdits = computeLineHunks(base: baseLines, target: localLines)
        let remoteEdits = computeLineHunks(base: baseLines, target: remoteLines)

        var result: [String] = []
        var baseIdx = 0
        var lIdx = 0
        var rIdx = 0
        var overlappingConflict = false

        while baseIdx <= baseLines.count {
            let lHunk = lIdx < localEdits.count ? localEdits[lIdx] : nil
            let rHunk = rIdx < remoteEdits.count ? remoteEdits[rIdx] : nil

            let nextL = lHunk?.baseStart ?? Int.max
            let nextR = rHunk?.baseStart ?? Int.max

            if nextL == Int.max && nextR == Int.max {
                while baseIdx < baseLines.count {
                    result.append(baseLines[baseIdx])
                    baseIdx += 1
                }
                break
            }

            let targetPos = min(nextL, nextR)
            while baseIdx < targetPos && baseIdx < baseLines.count {
                result.append(baseLines[baseIdx])
                baseIdx += 1
            }

            if let l = lHunk, let r = rHunk, hunksOverlap(l, r) {
                if l.replacement == r.replacement {
                    result.append(contentsOf: l.replacement)
                } else {
                    overlappingConflict = true
                    result.append(contentsOf: l.replacement)
                    if !r.replacement.isEmpty {
                        result.append("--- Ergänzt von \(peerName) ---")
                        result.append(contentsOf: r.replacement)
                    }
                }
                baseIdx = max(l.baseEnd, r.baseEnd)
                lIdx += 1
                rIdx += 1
            } else if nextL <= nextR, let l = lHunk {
                result.append(contentsOf: l.replacement)
                baseIdx = max(baseIdx, l.baseEnd)
                lIdx += 1
            } else if let r = rHunk {
                result.append(contentsOf: r.replacement)
                baseIdx = max(baseIdx, r.baseEnd)
                rIdx += 1
            }
        }

        return (result.joined(separator: "\n"), overlappingConflict)
    }

    public static func mergeRemoteNote(
        existing: NoteRecord?,
        remote: SyncNotePayload,
        lastSyncedAt: Int64?,
        baseBodyText: String?,
        peerName: String,
        now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> MergeOutcome {
        guard let existing else {
            let created = NoteRecord(
                id: remote.id,
                type: remote.type,
                title: remote.title,
                bodyText: remote.bodyText,
                checklist: remote.checklist,
                tags: remote.tags,
                visibility: remote.visibility,
                color: remote.color,
                isPinned: false,
                isArchived: remote.isArchived,
                attachments: remote.attachments,
                createdAt: remote.createdAt,
                updatedAt: remote.updatedAt,
                deletedAt: remote.deletedAt,
                createdByDeviceId: remote.createdByDeviceId,
                createdByDeviceName: remote.createdByDeviceName,
                hasUnseenMerge: false,
                lastMergePeer: nil
            )
            return MergeOutcome(mergedNote: created, hadConcurrentConflict: false, revisions: [])
        }

        let localEditedSinceSync = lastSyncedAt == nil
            ? (existing.updatedAt > existing.createdAt || !existing.bodyText.isEmpty || !existing.checklist.isEmpty)
            : (existing.updatedAt > lastSyncedAt!)
        let remoteEditedSinceSync = lastSyncedAt == nil || remote.updatedAt > lastSyncedAt!

        let sameContent = SyncNotePayload(from: existing).contentHash() == remote.contentHash()
        if sameContent {
            var updated = existing
            updated.updatedAt = max(existing.updatedAt, remote.updatedAt)
            updated.deletedAt = existing.deletedAt ?? remote.deletedAt
            return MergeOutcome(mergedNote: updated, hadConcurrentConflict: false, revisions: [])
        }

        let isConcurrent = localEditedSinceSync && remoteEditedSinceSync
        let mergedChecklist = mergeChecklists(local: existing.checklist, remote: remote.checklist)
        let mergedAttachments = mergeAttachments(local: existing.attachments, remote: remote.attachments)
        let mergedTags = Array(Set(existing.tags + remote.tags)).sorted()

        let mergedTitle: String
        let mergedBody: String
        if isConcurrent {
            let base = baseBodyText ?? ""
            mergedBody = mergeText3Way(
                base: base,
                local: existing.bodyText,
                remote: remote.bodyText,
                peerName: peerName
            ).text
            mergedTitle = remote.updatedAt > existing.updatedAt && !remote.title.isEmpty
                ? remote.title
                : (existing.title.isEmpty ? remote.title : existing.title)
        } else if remote.updatedAt >= existing.updatedAt {
            mergedTitle = remote.title
            mergedBody = remote.bodyText
        } else {
            mergedTitle = existing.title
            mergedBody = existing.bodyText
        }

        let mergedVisibility: NoteVisibility =
            (existing.visibility == .shared || remote.visibility == .shared) &&
            !(existing.visibility == .private && existing.updatedAt > remote.updatedAt)
            ? .shared
            : (remote.updatedAt > existing.updatedAt ? remote.visibility : existing.visibility)

        let mergedDeletedAt: Int64? = {
            if let ld = existing.deletedAt, let rd = remote.deletedAt { return max(ld, rd) }
            if let ld = existing.deletedAt, existing.updatedAt >= remote.updatedAt { return ld }
            if let rd = remote.deletedAt, remote.updatedAt >= existing.updatedAt { return rd }
            return nil
        }()

        let mergedType: NoteType = {
            if remote.updatedAt > existing.updatedAt { return remote.type }
            if existing.updatedAt > remote.updatedAt { return existing.type }
            return (existing.type == .checklist || remote.type == .checklist) ? .checklist : .text
        }()
        let mergedColor: NoteColor = {
            if remote.updatedAt > existing.updatedAt { return remote.color }
            if existing.updatedAt > remote.updatedAt { return existing.color }
            return existing.color.rawValue >= remote.color.rawValue ? existing.color : remote.color
        }()
        let mergedArchived: Bool = {
            if remote.updatedAt > existing.updatedAt { return remote.isArchived }
            if existing.updatedAt > remote.updatedAt { return existing.isArchived }
            return existing.isArchived || remote.isArchived
        }()

        let merged = NoteRecord(
            id: existing.id,
            type: mergedType,
            title: mergedTitle,
            bodyText: mergedBody,
            checklist: mergedChecklist,
            tags: mergedTags,
            visibility: mergedVisibility,
            color: mergedColor,
            isPinned: existing.isPinned,
            isArchived: mergedArchived,
            attachments: mergedAttachments,
            createdAt: min(existing.createdAt, remote.createdAt),
            updatedAt: max(existing.updatedAt, remote.updatedAt),
            deletedAt: mergedDeletedAt,
            createdByDeviceId: existing.createdByDeviceId ?? remote.createdByDeviceId,
            createdByDeviceName: existing.createdByDeviceName ?? remote.createdByDeviceName,
            hasUnseenMerge: isConcurrent || existing.hasUnseenMerge,
            lastMergePeer: isConcurrent ? peerName : existing.lastMergePeer
        )

        var revisions: [NoteRevision] = []
        if isConcurrent {
            revisions.append(NoteRevision(
                noteId: existing.id,
                kind: .preMergeLocal,
                peerName: peerName,
                titleSnapshot: existing.title,
                bodySnapshot: existing.bodyText,
                checklistSnapshot: existing.checklist,
                tagsSnapshot: existing.tags,
                createdAt: now
            ))
            revisions.append(NoteRevision(
                noteId: existing.id,
                kind: .postMerge,
                peerName: peerName,
                titleSnapshot: merged.title,
                bodySnapshot: merged.bodyText,
                checklistSnapshot: merged.checklist,
                tagsSnapshot: merged.tags,
                createdAt: now + 1
            ))
        }

        return MergeOutcome(mergedNote: merged, hadConcurrentConflict: isConcurrent, revisions: revisions)
    }

    public static func snapshotDiffLines(title: String, bodyText: String, checklist: [ChecklistItem]) -> [String] {
        var lines: [String] = []
        if !title.isEmpty {
            lines.append("# \(title)")
        }
        if !bodyText.isEmpty {
            lines.append(contentsOf: bodyText.components(separatedBy: "\n"))
        }
        for item in checklist where item.deletedAt == nil {
            lines.append("\(item.checked ? "[x]" : "[ ]") \(item.text)")
        }
        return lines
    }

    public static func computeLineDiff(before: [String], after: [String]) -> [LineDiffEntry] {
        let m = before.count
        let n = after.count
        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        if m > 0 && n > 0 {
            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if before[i] == after[j] {
                        dp[i][j] = 1 + dp[i + 1][j + 1]
                    } else {
                        dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                    }
                }
            }
        }

        var result: [LineDiffEntry] = []
        var i = 0
        var j = 0
        var idx = 0
        while i < m && j < n {
            if before[i] == after[j] {
                result.append(LineDiffEntry(id: idx, kind: .same, text: before[i]))
                i += 1
                j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                result.append(LineDiffEntry(id: idx, kind: .removed, text: before[i]))
                i += 1
            } else {
                result.append(LineDiffEntry(id: idx, kind: .added, text: after[j]))
                j += 1
            }
            idx += 1
        }
        while i < m {
            result.append(LineDiffEntry(id: idx, kind: .removed, text: before[i]))
            i += 1
            idx += 1
        }
        while j < n {
            result.append(LineDiffEntry(id: idx, kind: .added, text: after[j]))
            j += 1
            idx += 1
        }
        return result
    }

    // MARK: - 3-way hunk helpers
    private struct LineHunk {
        let baseStart: Int
        let baseEnd: Int
        let replacement: [String]
    }

    private static func hunksOverlap(_ a: LineHunk, _ b: LineHunk) -> Bool {
        if a.baseStart == a.baseEnd && b.baseStart == b.baseEnd {
            return a.baseStart == b.baseStart
        }
        if a.baseStart == a.baseEnd {
            return a.baseStart >= b.baseStart && a.baseStart <= b.baseEnd
        }
        if b.baseStart == b.baseEnd {
            return b.baseStart >= a.baseStart && b.baseStart <= a.baseEnd
        }
        return a.baseStart < b.baseEnd && b.baseStart < a.baseEnd
    }

    private static func computeLineHunks(base: [String], target: [String]) -> [LineHunk] {
        let diff = computeLineDiff(before: base, after: target)
        var hunks: [LineHunk] = []
        var basePos = 0
        var curStart: Int?
        var curEnd = 0
        var curReplacement: [String] = []

        func flush() {
            if let start = curStart {
                hunks.append(LineHunk(baseStart: start, baseEnd: curEnd, replacement: curReplacement))
                curStart = nil
                curReplacement = []
            }
        }

        for entry in diff {
            switch entry.kind {
            case .same:
                flush()
                basePos += 1
            case .removed:
                if curStart == nil { curStart = basePos }
                basePos += 1
                curEnd = basePos
            case .added:
                if curStart == nil {
                    curStart = basePos
                    curEnd = basePos
                }
                curReplacement.append(entry.text)
            }
        }
        flush()
        return hunks
    }
}

public enum ChecklistTree {
    public static let maxIndentLevel = 2

    public static func sortedActive(_ items: [ChecklistItem]) -> [ChecklistItem] {
        let active = items.filter { $0.deletedAt == nil }
        if active.contains(where: { $0.sortOrder != 0 }) {
            return active.sorted { a, b in
                if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
                return a.id < b.id
            }
        }
        return active
    }

    public static func subtreeRange(in items: [ChecklistItem], startIndex: Int) -> Range<Int> {
        guard startIndex >= 0, startIndex < items.count else { return 0..<0 }
        let baseLevel = items[startIndex].indentLevel
        var end = startIndex + 1
        while end < items.count && items[end].indentLevel > baseLevel {
            end += 1
        }
        return startIndex..<end
    }

    public static func normalizeIndentLevels(_ items: inout [ChecklistItem], now: Int64) {
        guard !items.isEmpty else { return }
        if items[0].indentLevel != 0 {
            items[0].indentLevel = 0
            items[0].updatedAt = now
        }
        for i in 1..<items.count {
            let maxAllowed = min(maxIndentLevel, items[i - 1].indentLevel + 1)
            let clamped = min(maxAllowed, max(0, items[i].indentLevel))
            if items[i].indentLevel != clamped {
                items[i].indentLevel = clamped
                items[i].updatedAt = now
            }
        }
    }

    public static func canIndent(in items: [ChecklistItem], index: Int) -> Bool {
        guard index > 0, index < items.count else { return false }
        let maxAllowed = min(maxIndentLevel, items[index - 1].indentLevel + 1)
        return items[index].indentLevel < maxAllowed
    }

    public static func canOutdent(in items: [ChecklistItem], index: Int) -> Bool {
        guard index >= 0, index < items.count else { return false }
        return items[index].indentLevel > 0
    }

    public static func adjustIndent(in items: [ChecklistItem], index: Int, delta: Int, now: Int64) -> [ChecklistItem] {
        guard index >= 0, index < items.count, delta != 0 else { return items }
        if delta > 0 && !canIndent(in: items, index: index) { return items }
        if delta < 0 && !canOutdent(in: items, index: index) { return items }

        var result = items
        let range = subtreeRange(in: result, startIndex: index)
        for i in range {
            let next = min(maxIndentLevel, max(0, result[i].indentLevel + delta))
            if next != result[i].indentLevel {
                result[i].indentLevel = next
                result[i].updatedAt = now
            }
        }
        normalizeIndentLevels(&result, now: now)
        return result
    }

    public static func canMove(in items: [ChecklistItem], index: Int, delta: Int) -> Bool {
        guard index >= 0, index < items.count, delta != 0 else { return false }
        if delta < 0 {
            return index > 0
        }
        return subtreeRange(in: items, startIndex: index).upperBound < items.count
    }

    public static func moveSubtree(in items: [ChecklistItem], index: Int, delta: Int, now: Int64) -> [ChecklistItem] {
        guard canMove(in: items, index: index, delta: delta) else { return items }
        let original = items
        let blockRange = subtreeRange(in: original, startIndex: index)
        let block = Array(original[blockRange])
        let blockLevel = block[0].indentLevel

        var reordered = original
        if delta < 0 {
            var targetStart = blockRange.lowerBound - 1
            while targetStart > 0 && original[targetStart].indentLevel > blockLevel {
                targetStart -= 1
            }
            let movedAhead = Array(original[targetStart..<blockRange.lowerBound])
            reordered = Array(original[..<targetStart]) + block + movedAhead + Array(original[blockRange.upperBound...])
        } else {
            let nextStart = blockRange.upperBound
            let jumpEnd = subtreeRange(in: original, startIndex: nextStart).upperBound
            let jumpedSlice = Array(original[nextStart..<jumpEnd])
            reordered = Array(original[..<blockRange.lowerBound]) + jumpedSlice + block + Array(original[jumpEnd...])
        }

        normalizeIndentLevels(&reordered, now: now)
        for pos in reordered.indices {
            let newOrder = (pos + 1) * 10
            if reordered[pos].sortOrder != newOrder {
                reordered[pos].sortOrder = newOrder
                reordered[pos].updatedAt = now
            }
        }
        return reordered
    }

    public static func moveSubtree(in items: [ChecklistItem], fromIndex: Int, toIndex: Int, now: Int64) -> [ChecklistItem] {
        guard fromIndex >= 0, fromIndex < items.count,
              toIndex >= 0, toIndex < items.count,
              fromIndex != toIndex else { return items }
        let blockRange = subtreeRange(in: items, startIndex: fromIndex)
        if toIndex >= blockRange.lowerBound && toIndex < blockRange.upperBound {
            return items
        }
        let block = Array(items[blockRange])
        let remaining = Array(items[..<blockRange.lowerBound]) + Array(items[blockRange.upperBound...])

        let insertAt: Int
        if toIndex < blockRange.lowerBound {
            insertAt = toIndex
        } else if items[toIndex].indentLevel <= block[0].indentLevel {
            let targetEnd = subtreeRange(in: items, startIndex: toIndex).upperBound
            insertAt = targetEnd - block.count
        } else {
            insertAt = (toIndex - block.count) + 1
        }

        let safeInsert = min(max(0, insertAt), remaining.count)
        var reordered = Array(remaining[..<safeInsert]) + block + Array(remaining[safeInsert...])
        normalizeIndentLevels(&reordered, now: now)
        for pos in reordered.indices {
            let newOrder = (pos + 1) * 10
            if reordered[pos].sortOrder != newOrder {
                reordered[pos].sortOrder = newOrder
                reordered[pos].updatedAt = now
            }
        }
        return reordered
    }

    public static func toggleChecked(in allItems: [ChecklistItem], id: String, now: Int64) -> [ChecklistItem] {
        guard let target = allItems.first(where: { $0.id == id && $0.deletedAt == nil }) else {
            return allItems
        }
        let newChecked = !target.checked
        let active = sortedActive(allItems)
        var affectedIds = Set<String>([id])

        if newChecked {
            let openItems = active.filter { !$0.checked }
            if let openIdx = openItems.firstIndex(where: { $0.id == id }) {
                for i in subtreeRange(in: openItems, startIndex: openIdx) {
                    affectedIds.insert(openItems[i].id)
                }
            }
        } else {
            if let idx = active.firstIndex(where: { $0.id == id }) {
                let baseLevel = active[idx].indentLevel
                var cur = idx + 1
                while cur < active.count && active[cur].indentLevel > baseLevel {
                    if active[cur].checked {
                        affectedIds.insert(active[cur].id)
                    }
                    cur += 1
                }
            }
        }

        return allItems.map { item in
            guard affectedIds.contains(item.id) else { return item }
            var copy = item
            copy.checked = newChecked
            copy.updatedAt = now
            return copy
        }
    }

    public static func indentLevelFromLeadingWhitespace(_ rawLine: String) -> Int {
        var spaces = 0
        for ch in rawLine {
            if ch == "\t" {
                spaces += 2
            } else if ch == " " {
                spaces += 1
            } else {
                break
            }
        }
        return min(maxIndentLevel, max(0, spaces / 2))
    }
}
