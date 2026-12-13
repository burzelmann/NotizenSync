package de.thomas.notizensync.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Restore
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import de.thomas.notizensync.core.HybridMerge
import de.thomas.notizensync.core.LineDiffEntry
import de.thomas.notizensync.core.NoteRecord
import de.thomas.notizensync.core.NoteRevision
import de.thomas.notizensync.core.RevisionKind
import de.thomas.notizensync.data.NotesRepository
import de.thomas.notizensync.sync.LanSyncManager
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HistoryScreen(
    noteId: String,
    repository: NotesRepository,
    lanSync: LanSyncManager,
    onBack: () -> Unit
) {
    val scope = rememberCoroutineScope()
    var note by remember { mutableStateOf<NoteRecord?>(null) }
    var revisions by remember { mutableStateOf<List<NoteRevision>>(emptyList()) }
    var selectedRev by remember { mutableStateOf<NoteRevision?>(null) }
    var loading by remember { mutableStateOf(true) }

    LaunchedEffect(noteId) {
        note = repository.getNote(noteId)
        revisions = repository.getRevisions(noteId)
        selectedRev = revisions.firstOrNull()
        loading = false
    }

    Scaffold(
        topBar = {
            TopAppBar(
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Zurück")
                    }
                },
                title = { Text("Verlauf & Diff") }
            )
        }
    ) { innerPadding ->
        if (loading) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(innerPadding),
                contentAlignment = Alignment.Center
            ) {
                CircularProgressIndicator()
            }
            return@Scaffold
        }

        val currentNote = note
        if (currentNote == null || revisions.isEmpty()) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(innerPadding)
                    .padding(24.dp),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    text = if (currentNote == null) {
                        "Notiz nicht gefunden."
                    } else {
                        "Für diese Notiz liegen noch keine Merge- oder Wiederherstellungsversionen vor."
                    },
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            return@Scaffold
        }

        val currentLines = remember(currentNote) {
            HybridMerge.snapshotDiffLines(
                title = currentNote.title,
                bodyText = currentNote.bodyText,
                checklist = currentNote.checklist
            )
        }
        val activeRev = selectedRev ?: revisions.first()
        val revLines = remember(activeRev) {
            HybridMerge.snapshotDiffLines(
                title = activeRev.titleSnapshot,
                bodyText = activeRev.bodySnapshot,
                checklist = activeRev.checklistSnapshot
            )
        }
        val diffEntries = remember(revLines, currentLines) {
            HybridMerge.computeLineDiff(before = revLines, after = currentLines)
        }

        LazyColumn(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .padding(horizontal = 16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            item {
                Text(
                    text = "Gespeicherte Versionen (${revisions.size})",
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.padding(top = 8.dp)
                )
            }

            items(revisions, key = { it.id }) { rev ->
                val isSelected = rev.id == activeRev.id
                Card(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { selectedRev = rev },
                    shape = RoundedCornerShape(12.dp),
                    colors = CardDefaults.cardColors(
                        containerColor = if (isSelected) {
                            MaterialTheme.colorScheme.primaryContainer
                        } else {
                            MaterialTheme.colorScheme.surface
                        }
                    )
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(12.dp),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = revisionLabel(rev.kind),
                                style = MaterialTheme.typography.bodyMedium,
                                fontWeight = FontWeight.SemiBold
                            )
                            Text(
                                text = "${formatTimestamp(rev.createdAt)}${rev.peerName?.let { " · Peer: $it" } ?: ""}",
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    }
                }
            }

            item {
                Spacer(Modifier.height(4.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = "Vergleich: Gewählte Version -> Aktuell",
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold
                    )
                    Button(
                        onClick = {
                            scope.launch {
                                val restored = repository.restoreRevision(noteId, activeRev.id)
                                if (restored != null) {
                                    lanSync.notifyNotesChanged()
                                    onBack()
                                }
                            }
                        }
                    ) {
                        Icon(Icons.Default.Restore, contentDescription = null)
                        Text("  Wiederherstellen")
                    }
                }
            }

            item {
                Surface(
                    color = MaterialTheme.colorScheme.surfaceVariant,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(modifier = Modifier.padding(10.dp)) {
                        diffEntries.forEach { entry ->
                            val (prefix, bg, fg) = when (entry.kind) {
                                LineDiffEntry.Kind.ADDED -> Triple("+ ", DiffAddedBg, DiffAddedFg)
                                LineDiffEntry.Kind.REMOVED -> Triple("- ", DiffRemovedBg, DiffRemovedFg)
                                LineDiffEntry.Kind.SAME -> Triple("  ", Color.Transparent, MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            Text(
                                text = "$prefix${entry.text}",
                                fontFamily = FontFamily.Monospace,
                                style = MaterialTheme.typography.bodySmall,
                                color = fg,
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .background(bg)
                                    .padding(horizontal = 6.dp, vertical = 2.dp)
                            )
                        }
                    }
                }
                Spacer(Modifier.height(24.dp))
            }
        }
    }
}

private fun revisionLabel(kind: RevisionKind): String = when (kind) {
    RevisionKind.PRE_MERGE_LOCAL -> "Vor Merge (eigener Stand)"
    RevisionKind.POST_MERGE -> "Nach automatischem Merge"
    RevisionKind.MANUAL_RESTORE -> "Vor manueller Wiederherstellung"
}
