package de.thomas.notizensync.core

data class MergeOutcome(
    val mergedNote: NoteRecord,
    val hadConcurrentConflict: Boolean,
    val revisions: List<NoteRevision>
)

object HybridMerge {
    fun mergeChecklists(local: List<ChecklistItem>, remote: List<ChecklistItem>): List<ChecklistItem> {
        val order = mutableListOf<String>()
        val byId = linkedMapOf<String, ChecklistItem>()

        for (item in local) {
            if (!byId.containsKey(item.id)) order.add(item.id)
            byId[item.id] = item
        }
        for (item in remote) {
            val existing = byId[item.id]
            if (existing != null) {
                if (item.updatedAt > existing.updatedAt) {
                    byId[item.id] = item
                }
            } else {
                order.add(item.id)
                byId[item.id] = item
            }
        }
        val merged = order.mapNotNull { byId[it] }
        return if (merged.any { it.sortOrder != 0 }) {
            merged.sortedWith(compareBy<ChecklistItem> { it.sortOrder }.thenBy { it.id })
        } else {
            merged
        }
    }

    fun mergeAttachments(local: List<NoteAttachment>, remote: List<NoteAttachment>): List<NoteAttachment> {
        val order = mutableListOf<String>()
        val byId = linkedMapOf<String, NoteAttachment>()
        for (att in local) {
            if (!byId.containsKey(att.id)) order.add(att.id)
            byId[att.id] = att
        }
        for (att in remote) {
            val existing = byId[att.id]
            if (existing != null) {
                val deleted = when {
                    existing.deletedAt != null && att.deletedAt != null -> maxOf(existing.deletedAt, att.deletedAt)
                    else -> existing.deletedAt ?: att.deletedAt
                }
                byId[att.id] = existing.copy(deletedAt = deleted)
            } else {
                order.add(att.id)
                byId[att.id] = att
            }
        }
        return order.mapNotNull { byId[it] }
    }

    fun mergeText3Way(
        base: String,
        local: String,
        remote: String,
        peerName: String
    ): Pair<String, Boolean> {
        if (local == remote) return local to false
        if (local == base) return remote to false
        if (remote == base) return local to false

        val baseLines = if (base.isEmpty()) emptyList() else base.split("\n")
        val localLines = if (local.isEmpty()) emptyList() else local.split("\n")
        val remoteLines = if (remote.isEmpty()) emptyList() else remote.split("\n")

        val localEdits = computeLineHunks(baseLines, localLines)
        val remoteEdits = computeLineHunks(baseLines, remoteLines)

        val result = mutableListOf<String>()
        var baseIdx = 0
        var lIdx = 0
        var rIdx = 0
        var overlappingConflict = false

        while (baseIdx <= baseLines.size) {
            val lHunk = localEdits.getOrNull(lIdx)
            val rHunk = remoteEdits.getOrNull(rIdx)
            val nextL = lHunk?.baseStart ?: Int.MAX_VALUE
            val nextR = rHunk?.baseStart ?: Int.MAX_VALUE

            if (nextL == Int.MAX_VALUE && nextR == Int.MAX_VALUE) {
                while (baseIdx < baseLines.size) {
                    result.add(baseLines[baseIdx++])
                }
                break
            }

            val targetPos = minOf(nextL, nextR)
            while (baseIdx < targetPos && baseIdx < baseLines.size) {
                result.add(baseLines[baseIdx++])
            }

            if (lHunk != null && rHunk != null && hunksOverlap(lHunk, rHunk)) {
                if (lHunk.replacement == rHunk.replacement) {
                    result.addAll(lHunk.replacement)
                } else {
                    overlappingConflict = true
                    result.addAll(lHunk.replacement)
                    if (rHunk.replacement.isNotEmpty()) {
                        result.add("--- Ergänzt von $peerName ---")
                        result.addAll(rHunk.replacement)
                    }
                }
                baseIdx = maxOf(lHunk.baseEnd, rHunk.baseEnd)
                lIdx++
                rIdx++
            } else if (nextL <= nextR && lHunk != null) {
                result.addAll(lHunk.replacement)
                baseIdx = maxOf(baseIdx, lHunk.baseEnd)
                lIdx++
            } else if (rHunk != null) {
                result.addAll(rHunk.replacement)
                baseIdx = maxOf(baseIdx, rHunk.baseEnd)
                rIdx++
            }
        }

        return result.joinToString("\n") to overlappingConflict
    }

    fun mergeRemoteNote(
        existing: NoteRecord?,
        remote: SyncNotePayload,
        lastSyncedAt: Long?,
        baseBodyText: String?,
        peerName: String,
        now: Long = System.currentTimeMillis()
    ): MergeOutcome {
        if (existing == null) {
            val created = NoteRecord(
                id = remote.id,
                type = remote.type,
                title = remote.title,
                bodyText = remote.bodyText,
                checklist = remote.checklist,
                tags = remote.tags,
                visibility = remote.visibility,
                color = remote.color,
                isPinned = false,
                isArchived = remote.isArchived,
                attachments = remote.attachments,
                createdAt = remote.createdAt,
                updatedAt = remote.updatedAt,
                deletedAt = remote.deletedAt,
                createdByDeviceId = remote.createdByDeviceId,
                createdByDeviceName = remote.createdByDeviceName,
                hasUnseenMerge = false,
                lastMergePeer = null
            )
            return MergeOutcome(created, false, emptyList())
        }

        val localEditedSinceSync = if (lastSyncedAt == null) {
            existing.updatedAt > existing.createdAt || existing.bodyText.isNotEmpty() || existing.checklist.isNotEmpty()
        } else {
            existing.updatedAt > lastSyncedAt
        }
        val remoteEditedSinceSync = lastSyncedAt == null || remote.updatedAt > lastSyncedAt

        if (SyncNotePayload(existing).contentHash() == remote.contentHash()) {
            val unchanged = existing.copy(
                updatedAt = maxOf(existing.updatedAt, remote.updatedAt),
                deletedAt = existing.deletedAt ?: remote.deletedAt
            )
            return MergeOutcome(unchanged, false, emptyList())
        }

        val isConcurrent = localEditedSinceSync && remoteEditedSinceSync
        val mergedChecklist = mergeChecklists(existing.checklist, remote.checklist)
        val mergedAttachments = mergeAttachments(existing.attachments, remote.attachments)
        val mergedTags = (existing.tags + remote.tags).distinct().sorted()

        val mergedTitle: String
        val mergedBody: String
        if (isConcurrent) {
            mergedBody = mergeText3Way(
                base = baseBodyText ?: "",
                local = existing.bodyText,
                remote = remote.bodyText,
                peerName = peerName
            ).first
            mergedTitle = if (remote.updatedAt > existing.updatedAt && remote.title.isNotEmpty()) {
                remote.title
            } else {
                existing.title.ifEmpty { remote.title }
            }
        } else if (remote.updatedAt >= existing.updatedAt) {
            mergedTitle = remote.title
            mergedBody = remote.bodyText
        } else {
            mergedTitle = existing.title
            mergedBody = existing.bodyText
        }

        val mergedVisibility = if (
            (existing.visibility == NoteVisibility.SHARED || remote.visibility == NoteVisibility.SHARED) &&
            !(existing.visibility == NoteVisibility.PRIVATE && existing.updatedAt > remote.updatedAt)
        ) {
            NoteVisibility.SHARED
        } else if (remote.updatedAt > existing.updatedAt) {
            remote.visibility
        } else {
            existing.visibility
        }

        val mergedDeletedAt: Long? = when {
            existing.deletedAt != null && remote.deletedAt != null -> maxOf(existing.deletedAt, remote.deletedAt)
            existing.deletedAt != null && existing.updatedAt >= remote.updatedAt -> existing.deletedAt
            remote.deletedAt != null && remote.updatedAt >= existing.updatedAt -> remote.deletedAt
            else -> null
        }

        val mergedType = when {
            remote.updatedAt > existing.updatedAt -> remote.type
            existing.updatedAt > remote.updatedAt -> existing.type
            existing.type == NoteType.CHECKLIST || remote.type == NoteType.CHECKLIST -> NoteType.CHECKLIST
            else -> NoteType.TEXT
        }
        val mergedColor = when {
            remote.updatedAt > existing.updatedAt -> remote.color
            existing.updatedAt > remote.updatedAt -> existing.color
            existing.color.wire >= remote.color.wire -> existing.color
            else -> remote.color
        }
        val mergedArchived = when {
            remote.updatedAt > existing.updatedAt -> remote.isArchived
            existing.updatedAt > remote.updatedAt -> existing.isArchived
            else -> existing.isArchived || remote.isArchived
        }

        val merged = existing.copy(
            type = mergedType,
            title = mergedTitle,
            bodyText = mergedBody,
            checklist = mergedChecklist,
            tags = mergedTags,
            visibility = mergedVisibility,
            color = mergedColor,
            isArchived = mergedArchived,
            attachments = mergedAttachments,
            createdAt = minOf(existing.createdAt, remote.createdAt),
            updatedAt = maxOf(existing.updatedAt, remote.updatedAt),
            deletedAt = mergedDeletedAt,
            createdByDeviceId = existing.createdByDeviceId ?: remote.createdByDeviceId,
            createdByDeviceName = existing.createdByDeviceName ?: remote.createdByDeviceName,
            hasUnseenMerge = isConcurrent || existing.hasUnseenMerge,
            lastMergePeer = if (isConcurrent) peerName else existing.lastMergePeer
        )

        val revisions = if (isConcurrent) {
            listOf(
                NoteRevision(
                    noteId = existing.id,
                    kind = RevisionKind.PRE_MERGE_LOCAL,
                    peerName = peerName,
                    titleSnapshot = existing.title,
                    bodySnapshot = existing.bodyText,
                    checklistSnapshot = existing.checklist,
                    tagsSnapshot = existing.tags,
                    createdAt = now
                ),
                NoteRevision(
                    noteId = existing.id,
                    kind = RevisionKind.POST_MERGE,
                    peerName = peerName,
                    titleSnapshot = merged.title,
                    bodySnapshot = merged.bodyText,
                    checklistSnapshot = merged.checklist,
                    tagsSnapshot = merged.tags,
                    createdAt = now + 1
                )
            )
        } else {
            emptyList()
        }

        return MergeOutcome(merged, isConcurrent, revisions)
    }

    fun snapshotDiffLines(title: String, bodyText: String, checklist: List<ChecklistItem>): List<String> {
        val lines = mutableListOf<String>()
        if (title.isNotEmpty()) lines.add("# $title")
        if (bodyText.isNotEmpty()) lines.addAll(bodyText.split("\n"))
        for (item in checklist) {
            if (item.deletedAt == null) {
                lines.add("${if (item.checked) "[x]" else "[ ]"} ${item.text}")
            }
        }
        return lines
    }

    fun computeLineDiff(before: List<String>, after: List<String>): List<LineDiffEntry> {
        val m = before.size
        val n = after.size
        val dp = Array(m + 1) { IntArray(n + 1) }

        for (i in m - 1 downTo 0) {
            for (j in n - 1 downTo 0) {
                dp[i][j] = if (before[i] == after[j]) {
                    1 + dp[i + 1][j + 1]
                } else {
                    maxOf(dp[i + 1][j], dp[i][j + 1])
                }
            }
        }

        val result = mutableListOf<LineDiffEntry>()
        var i = 0
        var j = 0
        while (i < m && j < n) {
            if (before[i] == after[j]) {
                result.add(LineDiffEntry(LineDiffEntry.Kind.SAME, before[i++]))
                j++
            } else if (dp[i + 1][j] >= dp[i][j + 1]) {
                result.add(LineDiffEntry(LineDiffEntry.Kind.REMOVED, before[i++]))
            } else {
                result.add(LineDiffEntry(LineDiffEntry.Kind.ADDED, after[j++]))
            }
        }
        while (i < m) result.add(LineDiffEntry(LineDiffEntry.Kind.REMOVED, before[i++]))
        while (j < n) result.add(LineDiffEntry(LineDiffEntry.Kind.ADDED, after[j++]))
        return result
    }

    private data class LineHunk(
        val baseStart: Int,
        val baseEnd: Int,
        val replacement: List<String>
    )

    private fun hunksOverlap(a: LineHunk, b: LineHunk): Boolean {
        if (a.baseStart == a.baseEnd && b.baseStart == b.baseEnd) return a.baseStart == b.baseStart
        if (a.baseStart == a.baseEnd) return a.baseStart in b.baseStart..b.baseEnd
        if (b.baseStart == b.baseEnd) return b.baseStart in a.baseStart..a.baseEnd
        return a.baseStart < b.baseEnd && b.baseStart < a.baseEnd
    }

    private fun computeLineHunks(base: List<String>, target: List<String>): List<LineHunk> {
        val diff = computeLineDiff(base, target)
        val hunks = mutableListOf<LineHunk>()
        var basePos = 0
        var curStart: Int? = null
        var curEnd = 0
        val curReplacement = mutableListOf<String>()

        fun flush() {
            val s = curStart ?: return
            hunks.add(LineHunk(s, curEnd, curReplacement.toList()))
            curStart = null
            curReplacement.clear()
        }

        for (entry in diff) {
            when (entry.kind) {
                LineDiffEntry.Kind.SAME -> {
                    flush()
                    basePos++
                }
                LineDiffEntry.Kind.REMOVED -> {
                    if (curStart == null) curStart = basePos
                    basePos++
                    curEnd = basePos
                }
                LineDiffEntry.Kind.ADDED -> {
                    if (curStart == null) {
                        curStart = basePos
                        curEnd = basePos
                    }
                    curReplacement.add(entry.text)
                }
            }
        }
        flush()
        return hunks
    }
}

object ChecklistTree {
    const val MAX_INDENT_LEVEL = 2

    fun sortedActive(items: List<ChecklistItem>): List<ChecklistItem> {
        val active = items.filter { it.deletedAt == null }
            .map { it.copy(indentLevel = it.indentLevel.coerceIn(0, MAX_INDENT_LEVEL)) }
        return if (active.any { it.sortOrder != 0 }) {
            active.sortedWith(compareBy<ChecklistItem> { it.sortOrder }.thenBy { it.id })
        } else {
            active
        }
    }

    fun subtreeRange(items: List<ChecklistItem>, startIndex: Int): IntRange {
        if (startIndex !in items.indices) return IntRange.EMPTY
        val baseLevel = items[startIndex].indentLevel
        var end = startIndex + 1
        while (end < items.size && items[end].indentLevel > baseLevel) {
            end++
        }
        return startIndex until end
    }

    fun normalizeIndentLevels(items: MutableList<ChecklistItem>, now: Long) {
        if (items.isEmpty()) return
        if (items[0].indentLevel != 0) {
            items[0] = items[0].copy(indentLevel = 0, updatedAt = now)
        }
        for (i in 1 until items.size) {
            val maxAllowed = minOf(MAX_INDENT_LEVEL, items[i - 1].indentLevel + 1)
            val clamped = items[i].indentLevel.coerceIn(0, maxAllowed)
            if (items[i].indentLevel != clamped) {
                items[i] = items[i].copy(indentLevel = clamped, updatedAt = now)
            }
        }
    }

    fun canIndent(items: List<ChecklistItem>, index: Int): Boolean {
        if (index <= 0 || index >= items.size) return false
        val maxAllowed = minOf(MAX_INDENT_LEVEL, items[index - 1].indentLevel + 1)
        return items[index].indentLevel < maxAllowed
    }

    fun canOutdent(items: List<ChecklistItem>, index: Int): Boolean =
        index in items.indices && items[index].indentLevel > 0

    fun adjustIndent(items: List<ChecklistItem>, index: Int, delta: Int, now: Long): List<ChecklistItem> {
        if (index !in items.indices || delta == 0) return items
        if (delta > 0 && !canIndent(items, index)) return items
        if (delta < 0 && !canOutdent(items, index)) return items

        val result = items.toMutableList()
        val range = subtreeRange(result, index)
        for (i in range) {
            val next = (result[i].indentLevel + delta).coerceIn(0, MAX_INDENT_LEVEL)
            if (next != result[i].indentLevel) {
                result[i] = result[i].copy(indentLevel = next, updatedAt = now)
            }
        }
        normalizeIndentLevels(result, now)
        return result
    }

    fun canMove(items: List<ChecklistItem>, index: Int, delta: Int): Boolean {
        if (index !in items.indices || delta == 0) return false
        return if (delta < 0) index > 0 else subtreeRange(items, index).last + 1 < items.size
    }

    fun moveSubtree(items: List<ChecklistItem>, index: Int, delta: Int, now: Long): List<ChecklistItem> {
        if (!canMove(items, index, delta)) return items
        val blockRange = subtreeRange(items, index)
        val block = items.subList(blockRange.first, blockRange.last + 1)
        val blockLevel = block.first().indentLevel

        val reordered = mutableListOf<ChecklistItem>()
        if (delta < 0) {
            var targetStart = blockRange.first - 1
            while (targetStart > 0 && items[targetStart].indentLevel > blockLevel) {
                targetStart--
            }
            reordered.addAll(items.subList(0, targetStart))
            reordered.addAll(block)
            reordered.addAll(items.subList(targetStart, blockRange.first))
            reordered.addAll(items.subList(blockRange.last + 1, items.size))
        } else {
            val nextStart = blockRange.last + 1
            val jumpEndExclusive = subtreeRange(items, nextStart).last + 1
            reordered.addAll(items.subList(0, blockRange.first))
            reordered.addAll(items.subList(nextStart, jumpEndExclusive))
            reordered.addAll(block)
            reordered.addAll(items.subList(jumpEndExclusive, items.size))
        }

        normalizeIndentLevels(reordered, now)
        for (pos in reordered.indices) {
            val newOrder = (pos + 1) * 10
            if (reordered[pos].sortOrder != newOrder) {
                reordered[pos] = reordered[pos].copy(sortOrder = newOrder, updatedAt = now)
            }
        }
        return reordered
    }

    fun moveSubtreeTo(items: List<ChecklistItem>, fromIndex: Int, toIndex: Int, now: Long): List<ChecklistItem> {
        if (fromIndex !in items.indices || toIndex !in items.indices || fromIndex == toIndex) {
            return items
        }
        val blockRange = subtreeRange(items, fromIndex)
        if (toIndex in blockRange) {
            return items
        }
        val block = items.subList(blockRange.first, blockRange.last + 1)
        val remaining = items.subList(0, blockRange.first) + items.subList(blockRange.last + 1, items.size)

        val insertAt = if (toIndex < blockRange.first) {
            toIndex
        } else if (items[toIndex].indentLevel <= block.first().indentLevel) {
            val targetEnd = subtreeRange(items, toIndex).last + 1
            targetEnd - block.size
        } else {
            (toIndex - block.size) + 1
        }

        val safeInsert = insertAt.coerceIn(0, remaining.size)
        val reordered = (remaining.subList(0, safeInsert) + block + remaining.subList(safeInsert, remaining.size)).toMutableList()
        normalizeIndentLevels(reordered, now)
        for (pos in reordered.indices) {
            val newOrder = (pos + 1) * 10
            if (reordered[pos].sortOrder != newOrder) {
                reordered[pos] = reordered[pos].copy(sortOrder = newOrder, updatedAt = now)
            }
        }
        return reordered
    }

    fun toggleChecked(allItems: List<ChecklistItem>, id: String, now: Long): List<ChecklistItem> {
        val target = allItems.firstOrNull { it.id == id && it.deletedAt == null } ?: return allItems
        val newChecked = !target.checked
        val active = sortedActive(allItems)
        val affectedIds = linkedSetOf(id)

        if (newChecked) {
            val openItems = active.filter { !it.checked }
            val openIdx = openItems.indexOfFirst { it.id == id }
            if (openIdx >= 0) {
                for (i in subtreeRange(openItems, openIdx)) {
                    affectedIds.add(openItems[i].id)
                }
            }
        } else {
            val idx = active.indexOfFirst { it.id == id }
            if (idx >= 0) {
                val baseLevel = active[idx].indentLevel
                var cur = idx + 1
                while (cur < active.size && active[cur].indentLevel > baseLevel) {
                    if (active[cur].checked) affectedIds.add(active[cur].id)
                    cur++
                }
            }
        }

        return allItems.map { item ->
            if (item.id in affectedIds) item.copy(checked = newChecked, updatedAt = now) else item
        }
    }

    fun indentLevelFromLeadingWhitespace(rawLine: String): Int {
        var spaces = 0
        for (ch in rawLine) {
            when (ch) {
                '\t' -> spaces += 2
                ' ' -> spaces += 1
                else -> break
            }
        }
        return (spaces / 2).coerceIn(0, MAX_INDENT_LEVEL)
    }
}
