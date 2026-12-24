package de.thomas.notizensync.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.staggeredgrid.LazyVerticalStaggeredGrid
import androidx.compose.foundation.lazy.staggeredgrid.StaggeredGridCells
import androidx.compose.foundation.lazy.staggeredgrid.StaggeredGridItemSpan
import androidx.compose.foundation.lazy.staggeredgrid.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ViewList
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.CheckBox
import androidx.compose.material.icons.filled.CheckBoxOutlineBlank
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.DeleteForever
import androidx.compose.material.icons.filled.Devices
import androidx.compose.material.icons.filled.GridView
import androidx.compose.material.icons.filled.Group
import androidx.compose.material.icons.filled.ImportExport
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.MergeType
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.filled.Restore
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import de.thomas.notizensync.core.ChecklistTree
import de.thomas.notizensync.core.NoteListScope
import de.thomas.notizensync.core.NoteRecord
import de.thomas.notizensync.core.NoteType
import de.thomas.notizensync.core.NoteVisibility
import de.thomas.notizensync.core.SyncConnectionState
import de.thomas.notizensync.data.AttachmentStore
import de.thomas.notizensync.data.NotesRepository
import de.thomas.notizensync.data.PeerStore
import de.thomas.notizensync.sync.LanSyncManager
import kotlinx.coroutines.launch
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

private enum class VisibilityFilter(val label: String, val value: NoteVisibility?) {
    ALL("Alle", null),
    PRIVATE("Privat", NoteVisibility.PRIVATE),
    SHARED("Geteilt", NoteVisibility.SHARED)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NotesListScreen(
    repository: NotesRepository,
    peerStore: PeerStore,
    attachmentStore: AttachmentStore,
    lanSync: LanSyncManager,
    onOpenNote: (String) -> Unit,
    onOpenPairing: () -> Unit,
    onOpenBackup: () -> Unit
) {
    val scope = rememberCoroutineScope()
    val snackbarHostState = remember { SnackbarHostState() }
    val syncStatus by lanSync.syncStatus.collectAsState()
    val dataTick by lanSync.dataTick.collectAsState()
    val lastTransfer by lanSync.lastTransfer.collectAsState()

    var searchQuery by remember { mutableStateOf("") }
    var listScope by remember { mutableStateOf(NoteListScope.ACTIVE) }
    var visibilityFilter by remember { mutableStateOf(VisibilityFilter.ALL) }
    var selectedTag by remember { mutableStateOf<String?>(null) }
    var gridMode by remember { mutableStateOf(true) }
    var notes by remember { mutableStateOf<List<NoteRecord>>(emptyList()) }
    var allTags by remember { mutableStateOf<List<Pair<String, Int>>>(emptyList()) }
    var manualSyncing by remember { mutableStateOf(false) }
    var lastShownTransferTs by remember { mutableStateOf(0L) }

    LaunchedEffect(lastTransfer) {
        val transfer = lastTransfer ?: return@LaunchedEffect
        if (transfer.timestampMs > lastShownTransferTs && !manualSyncing) {
            lastShownTransferTs = transfer.timestampMs
            snackbarHostState.showSnackbar(
                "Synchronisiert (${transfer.peerName}): ↑${transfer.sentNotes} ↓${transfer.receivedNotes}"
            )
        }
    }

    LaunchedEffect(searchQuery, listScope, visibilityFilter, selectedTag, dataTick) {
        notes = repository.listNotes(
            visibility = if (listScope == NoteListScope.ACTIVE) visibilityFilter.value else null,
            tag = if (listScope == NoteListScope.ACTIVE) selectedTag else null,
            search = searchQuery,
            scope = listScope
        )
        allTags = repository.listAllTags()
    }

    val onlinePairedPeers = syncStatus.peers.filter { it.online }
    val unpairedOnlineDevices = syncStatus.discoveredDevices.filter { !it.isPaired }
    val hasOnlineSyncPeer = onlinePairedPeers.isNotEmpty()
    val isSyncing = manualSyncing || syncStatus.state == SyncConnectionState.SYNCING
    val screenTitle = when (listScope) {
        NoteListScope.ACTIVE -> "Notizen"
        NoteListScope.ARCHIVED -> "Archiv"
        NoteListScope.TRASH -> "Papierkorb"
    }

    fun formatSyncResultMessage(
        res: de.thomas.notizensync.core.SyncRunSummary,
        peerName: String? = null,
        peerId: String? = null
    ): String {
        if (res.errors.isNotEmpty()) {
            return res.errors.joinToString("; ")
        }
        if (res.sentNotes > 0 || res.receivedNotes > 0) {
            return if (peerName != null) {
                "$peerName: ↑${res.sentNotes} ↓${res.receivedNotes}"
            } else {
                "Sync OK: ↑${res.sentNotes} ↓${res.receivedNotes}"
            }
        }
        val recent = lanSync.recentTransferSummary(peerId = peerId, maxAgeMs = 10_000L)
        if (recent != null) {
            return "Bereits aktuell (gerade synchronisiert: ↑${recent.sentNotes} ↓${recent.receivedNotes})"
        }
        return if (peerName != null) {
            "$peerName: Alles aktuell"
        } else {
            "Alles aktuell (${res.syncedPeers} Gerät(e) synchronisiert)"
        }
    }

    fun triggerSync(showResultSnackbar: Boolean = true) {
        if (manualSyncing || !hasOnlineSyncPeer) return
        scope.launch {
            manualSyncing = true
            val res = lanSync.syncAllPeers()
            manualSyncing = false
            lastShownTransferTs = lanSync.lastTransfer.value?.timestampMs ?: lastShownTransferTs
            if (showResultSnackbar) {
                snackbarHostState.showSnackbar(formatSyncResultMessage(res))
            }
        }
    }

    Scaffold(
        snackbarHost = { SnackbarHost(snackbarHostState) },
        topBar = {
            TopAppBar(
                title = {
                    Column {
                        Text(screenTitle, fontWeight = FontWeight.SemiBold)
                        val subtitle = when {
                            isSyncing -> "Synchronisiere über LAN..."
                            onlinePairedPeers.isNotEmpty() -> "Online: ${onlinePairedPeers.joinToString(", ") { it.name }}"
                            unpairedOnlineDevices.isNotEmpty() -> "Im WLAN entdeckt: ${unpairedOnlineDevices.joinToString(", ") { it.name }}"
                            syncStatus.peers.isEmpty() -> "Lokal (${syncStatus.localIp ?: "Kein WLAN"})"
                            else -> "Kein Gerät im WLAN online"
                        }
                        Text(
                            text = subtitle,
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                },
                actions = {
                    IconButton(onClick = { gridMode = !gridMode }) {
                        Icon(
                            imageVector = if (gridMode) Icons.AutoMirrored.Filled.ViewList else Icons.Default.GridView,
                            contentDescription = if (gridMode) "Listenansicht" else "Kachelansicht"
                        )
                    }
                    IconButton(
                        onClick = { triggerSync(true) },
                        enabled = !isSyncing && hasOnlineSyncPeer
                    ) {
                        if (isSyncing) {
                            CircularProgressIndicator(modifier = Modifier.size(20.dp), strokeWidth = 2.dp)
                        } else {
                            Icon(Icons.Default.Sync, contentDescription = "Jetzt synchronisieren")
                        }
                    }
                    IconButton(onClick = onOpenBackup) {
                        Icon(Icons.Default.ImportExport, contentDescription = "Backup & Import")
                    }
                    IconButton(onClick = onOpenPairing) {
                        Icon(Icons.Default.Devices, contentDescription = "Geräte & Sync")
                    }
                }
            )
        },
        bottomBar = {
            if (listScope != NoteListScope.TRASH) {
                Surface(
                    tonalElevation = 3.dp,
                    shadowElevation = 6.dp
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .navigationBarsPadding()
                            .padding(horizontal = 14.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Surface(
                            shape = RoundedCornerShape(24.dp),
                            color = MaterialTheme.colorScheme.surfaceVariant,
                            modifier = Modifier
                                .weight(1f)
                                .clickable {
                                    scope.launch {
                                        listScope = NoteListScope.ACTIVE
                                        val note = repository.createNote(
                                            type = NoteType.TEXT,
                                            visibility = if (visibilityFilter == VisibilityFilter.SHARED) NoteVisibility.SHARED else NoteVisibility.PRIVATE,
                                            creator = peerStore.getIdentity()
                                        )
                                        lanSync.notifyNotesChanged(triggerSync = false)
                                        onOpenNote(note.id)
                                    }
                                }
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Icon(Icons.Default.Add, contentDescription = null, modifier = Modifier.size(18.dp))
                                Text(
                                    text = "Notiz schreiben…",
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                        }

                        Surface(
                            shape = RoundedCornerShape(16.dp),
                            color = MaterialTheme.colorScheme.primaryContainer,
                            modifier = Modifier.clickable {
                                scope.launch {
                                    listScope = NoteListScope.ACTIVE
                                    val note = repository.createNote(
                                        type = NoteType.CHECKLIST,
                                        checklist = emptyList(),
                                        visibility = if (visibilityFilter == VisibilityFilter.SHARED) NoteVisibility.SHARED else NoteVisibility.PRIVATE,
                                        creator = peerStore.getIdentity()
                                    )
                                    lanSync.notifyNotesChanged(triggerSync = false)
                                    onOpenNote(note.id)
                                }
                            }
                        ) {
                            IconButton(onClick = {
                                scope.launch {
                                    listScope = NoteListScope.ACTIVE
                                    val note = repository.createNote(
                                        type = NoteType.CHECKLIST,
                                        checklist = emptyList(),
                                        visibility = if (visibilityFilter == VisibilityFilter.SHARED) NoteVisibility.SHARED else NoteVisibility.PRIVATE,
                                        creator = peerStore.getIdentity()
                                    )
                                    lanSync.notifyNotesChanged(triggerSync = false)
                                    onOpenNote(note.id)
                                }
                            }) {
                                Icon(
                                    Icons.Default.CheckBox,
                                    contentDescription = "Neue Checkliste",
                                    tint = MaterialTheme.colorScheme.onPrimaryContainer
                                )
                            }
                        }
                    }
                }
            }
        }
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
        ) {
            OutlinedTextField(
                value = searchQuery,
                onValueChange = { searchQuery = it },
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 14.dp, vertical = 6.dp),
                placeholder = { Text("Notizen durchsuchen...") },
                leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                trailingIcon = {
                    if (searchQuery.isNotEmpty()) {
                        IconButton(onClick = { searchQuery = "" }) {
                            Icon(Icons.Default.Close, contentDescription = "Suche leeren")
                        }
                    }
                },
                singleLine = true,
                shape = RoundedCornerShape(24.dp)
            )

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 14.dp, vertical = 2.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                if (onlinePairedPeers.isEmpty() && unpairedOnlineDevices.isEmpty()) {
                    Surface(
                        shape = RoundedCornerShape(16.dp),
                        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.7f),
                        modifier = Modifier.clickable { onOpenPairing() }
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(7.dp)
                                    .clip(CircleShape)
                                    .background(MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.5f))
                            )
                            Text(
                                text = "Kein Gerät im WLAN online",
                                style = MaterialTheme.typography.labelMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    }
                } else {
                    onlinePairedPeers.forEach { peer ->
                        Surface(
                            shape = RoundedCornerShape(16.dp),
                            color = SharedEmerald.copy(alpha = 0.16f),
                            border = BorderStroke(1.dp, SharedEmerald.copy(alpha = 0.4f)),
                            modifier = Modifier.clickable(enabled = !peer.syncing) {
                                scope.launch {
                                    manualSyncing = true
                                    val res = lanSync.syncPeer(peer.deviceId)
                                    manualSyncing = false
                                    lastShownTransferTs = lanSync.lastTransfer.value?.timestampMs ?: lastShownTransferTs
                                    snackbarHostState.showSnackbar(
                                        formatSyncResultMessage(res, peerName = peer.name, peerId = peer.deviceId)
                                    )
                                }
                            }
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                if (peer.syncing) {
                                    CircularProgressIndicator(
                                        modifier = Modifier.size(10.dp),
                                        strokeWidth = 1.5.dp,
                                        color = SharedEmerald
                                    )
                                } else {
                                    Box(
                                        modifier = Modifier
                                            .size(8.dp)
                                            .clip(CircleShape)
                                            .background(SharedEmerald)
                                    )
                                }
                                Text(
                                    text = if (peer.syncing) "${peer.name} (Sync…)" else peer.name,
                                    style = MaterialTheme.typography.labelMedium,
                                    fontWeight = FontWeight.SemiBold,
                                    color = SharedEmerald
                                )
                            }
                        }
                    }
                    unpairedOnlineDevices.forEach { dev ->
                        Surface(
                            shape = RoundedCornerShape(16.dp),
                            color = MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.7f),
                            modifier = Modifier.clickable { onOpenPairing() }
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                Box(
                                    modifier = Modifier
                                        .size(8.dp)
                                        .clip(CircleShape)
                                        .background(MaterialTheme.colorScheme.primary)
                                )
                                Text(
                                    text = "${dev.name} · Koppeln",
                                    style = MaterialTheme.typography.labelMedium,
                                    fontWeight = FontWeight.Medium,
                                    color = MaterialTheme.colorScheme.onPrimaryContainer
                                )
                            }
                        }
                    }
                }
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 14.dp, vertical = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                VisibilityFilter.entries.forEach { filter ->
                    FilterChip(
                        selected = listScope == NoteListScope.ACTIVE && visibilityFilter == filter && selectedTag == null,
                        onClick = {
                            listScope = NoteListScope.ACTIVE
                            visibilityFilter = filter
                            selectedTag = null
                        },
                        label = { Text(filter.label) }
                    )
                }
                FilterChip(
                    selected = listScope == NoteListScope.ARCHIVED,
                    onClick = {
                        listScope = NoteListScope.ARCHIVED
                        selectedTag = null
                    },
                    label = { Text("Archiv") }
                )
                FilterChip(
                    selected = listScope == NoteListScope.TRASH,
                    onClick = {
                        listScope = NoteListScope.TRASH
                        selectedTag = null
                    },
                    label = { Text("Papierkorb") }
                )
                allTags.forEach { (tag, count) ->
                    FilterChip(
                        selected = listScope == NoteListScope.ACTIVE && selectedTag == tag,
                        onClick = {
                            listScope = NoteListScope.ACTIVE
                            selectedTag = if (selectedTag == tag) null else tag
                        },
                        label = { Text("#$tag ($count)") }
                    )
                }
            }

            if (listScope == NoteListScope.TRASH) {
                Surface(
                    color = MaterialTheme.colorScheme.surfaceVariant,
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 4.dp),
                    shape = RoundedCornerShape(10.dp)
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            text = "Endgültige Löschung nach 30 Tagen.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.weight(1f)
                        )
                        if (notes.isNotEmpty()) {
                            TextButton(onClick = {
                                scope.launch {
                                    repository.emptyTrash()
                                    lanSync.notifyNotesChanged(triggerSync = false)
                                }
                            }) {
                                Text("Leeren")
                            }
                        }
                    }
                }
            }

            if (syncStatus.lastError != null) {
                Surface(
                    color = MaterialTheme.colorScheme.errorContainer,
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 4.dp)
                        .clickable { onOpenPairing() },
                    shape = RoundedCornerShape(10.dp)
                ) {
                    Text(
                        text = "Sync-Hinweis: ${syncStatus.lastError}",
                        color = MaterialTheme.colorScheme.onErrorContainer,
                        style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp)
                    )
                }
            }

            PullToRefreshBox(
                isRefreshing = isSyncing,
                onRefresh = {
                    if (hasOnlineSyncPeer) {
                        triggerSync(true)
                    } else {
                        lanSync.notifyNotesChanged(triggerSync = false)
                    }
                },
                modifier = Modifier.fillMaxSize()
            ) {
                if (notes.isEmpty()) {
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(32.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                            Icon(
                                imageVector = Icons.Default.Add,
                                contentDescription = null,
                                modifier = Modifier.size(48.dp),
                                tint = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                            Spacer(Modifier.height(12.dp))
                            Text(
                                text = when (listScope) {
                                    NoteListScope.ACTIVE -> "Noch keine Notizen"
                                    NoteListScope.ARCHIVED -> "Archiv ist leer"
                                    NoteListScope.TRASH -> "Papierkorb ist leer"
                                },
                                style = MaterialTheme.typography.titleMedium
                            )
                            if (listScope == NoteListScope.ACTIVE) {
                                Spacer(Modifier.height(4.dp))
                                Text(
                                    text = "Neue Notizen sind standardmäßig privat und erscheinen hier im Kachel-Board.",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                        }
                    }
                } else {
                    val pinned = if (listScope == NoteListScope.ACTIVE) notes.filter { it.isPinned } else emptyList()
                    val regular = if (listScope == NoteListScope.ACTIVE) notes.filter { !it.isPinned } else notes

                    if (gridMode) {
                        LazyVerticalStaggeredGrid(
                            columns = StaggeredGridCells.Fixed(2),
                            modifier = Modifier.fillMaxSize(),
                            contentPadding = PaddingValues(start = 12.dp, end = 12.dp, top = 8.dp, bottom = 24.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalItemSpacing = 8.dp
                        ) {
                            if (pinned.isNotEmpty()) {
                                item(span = StaggeredGridItemSpan.FullLine) {
                                    Text(
                                        text = "ANGEPINNT",
                                        style = MaterialTheme.typography.labelSmall,
                                        color = MaterialTheme.colorScheme.primary,
                                        modifier = Modifier.padding(horizontal = 4.dp, vertical = 2.dp)
                                    )
                                }
                                items(pinned, key = { it.id }) { note ->
                                    KeepNoteCard(
                                        note = note,
                                        attachmentStore = attachmentStore,
                                        compactGrid = true,
                                        trashMode = false,
                                        onClick = { onOpenNote(note.id) },
                                        onRestore = {},
                                        onDeleteForever = {}
                                    )
                                }
                            }
                            if (regular.isNotEmpty()) {
                                if (pinned.isNotEmpty()) {
                                    item(span = StaggeredGridItemSpan.FullLine) {
                                        Text(
                                            text = "WEITERE NOTIZEN",
                                            style = MaterialTheme.typography.labelSmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                            modifier = Modifier.padding(start = 4.dp, top = 8.dp, bottom = 2.dp)
                                        )
                                    }
                                }
                                items(regular, key = { it.id }) { note ->
                                    KeepNoteCard(
                                        note = note,
                                        attachmentStore = attachmentStore,
                                        compactGrid = true,
                                        trashMode = listScope == NoteListScope.TRASH,
                                        onClick = { onOpenNote(note.id) },
                                        onRestore = {
                                            scope.launch {
                                                repository.restoreFromTrash(note.id)
                                                lanSync.notifyNotesChanged(triggerSync = true, immediate = true)
                                            }
                                        },
                                        onDeleteForever = {
                                            scope.launch {
                                                repository.deletePermanently(note.id)
                                                lanSync.notifyNotesChanged(triggerSync = false)
                                            }
                                        }
                                    )
                                }
                            }
                        }
                    } else {
                        LazyColumn(
                            modifier = Modifier.fillMaxSize(),
                            contentPadding = PaddingValues(start = 14.dp, end = 14.dp, top = 8.dp, bottom = 24.dp),
                            verticalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            if (pinned.isNotEmpty()) {
                                item {
                                    Text(
                                        text = "ANGEPINNT",
                                        style = MaterialTheme.typography.labelSmall,
                                        color = MaterialTheme.colorScheme.primary
                                    )
                                }
                                items(pinned, key = { it.id }) { note ->
                                    KeepNoteCard(
                                        note = note,
                                        attachmentStore = attachmentStore,
                                        compactGrid = false,
                                        trashMode = false,
                                        onClick = { onOpenNote(note.id) },
                                        onRestore = {},
                                        onDeleteForever = {}
                                    )
                                }
                            }
                            if (regular.isNotEmpty()) {
                                if (pinned.isNotEmpty()) {
                                    item {
                                        Text(
                                            text = "WEITERE NOTIZEN",
                                            style = MaterialTheme.typography.labelSmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                            modifier = Modifier.padding(top = 6.dp)
                                        )
                                    }
                                }
                                items(regular, key = { it.id }) { note ->
                                    KeepNoteCard(
                                        note = note,
                                        attachmentStore = attachmentStore,
                                        compactGrid = false,
                                        trashMode = listScope == NoteListScope.TRASH,
                                        onClick = { onOpenNote(note.id) },
                                        onRestore = {
                                            scope.launch {
                                                repository.restoreFromTrash(note.id)
                                                lanSync.notifyNotesChanged(triggerSync = true, immediate = true)
                                            }
                                        },
                                        onDeleteForever = {
                                            scope.launch {
                                                repository.deletePermanently(note.id)
                                                lanSync.notifyNotesChanged(triggerSync = false)
                                            }
                                        }
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun KeepNoteCard(
    note: NoteRecord,
    attachmentStore: AttachmentStore,
    compactGrid: Boolean,
    trashMode: Boolean,
    onClick: () -> Unit,
    onRestore: () -> Unit,
    onDeleteForever: () -> Unit
) {
    val bg = KeepColors.cardBackground(note.color)
    val border = KeepColors.cardBorder(note.color)

    Card(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick),
        shape = RoundedCornerShape(14.dp),
        colors = CardDefaults.cardColors(containerColor = bg),
        border = BorderStroke(1.dp, border),
        elevation = CardDefaults.cardElevation(defaultElevation = 0.dp)
    ) {
        Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            val activeImages = note.activeAttachments
            val firstImage = activeImages.firstOrNull()
            if (firstImage != null) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(if (compactGrid) 115.dp else 140.dp)
                        .clip(RoundedCornerShape(10.dp))
                ) {
                    AttachmentBitmapImage(
                        attachmentStore = attachmentStore,
                        sha256 = firstImage.sha256,
                        contentDescription = null,
                        modifier = Modifier.fillMaxSize(),
                        contentScale = ContentScale.Crop
                    )
                    if (activeImages.size > 1) {
                        Surface(
                            color = Color.Black.copy(alpha = 0.65f),
                            shape = RoundedCornerShape(12.dp),
                            modifier = Modifier
                                .align(Alignment.BottomEnd)
                                .padding(6.dp)
                        ) {
                            Text(
                                text = "+${activeImages.size - 1}",
                                style = MaterialTheme.typography.labelSmall,
                                color = Color.White,
                                modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp)
                            )
                        }
                    }
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.Top,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text(
                    text = note.title.ifBlank { "Unbenannte Notiz" },
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
                if (note.isPinned) {
                    Spacer(Modifier.width(4.dp))
                    Icon(
                        imageVector = Icons.Default.PushPin,
                        contentDescription = "Angeheftet",
                        modifier = Modifier.size(14.dp),
                        tint = MaterialTheme.colorScheme.primary
                    )
                }
            }

            if (note.hasUnseenMerge) {
                Surface(
                    color = MaterialTheme.colorScheme.tertiaryContainer,
                    shape = RoundedCornerShape(6.dp)
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        Icon(
                            Icons.Default.MergeType,
                            contentDescription = null,
                            modifier = Modifier.size(12.dp),
                            tint = MaterialTheme.colorScheme.onTertiaryContainer
                        )
                        Text(
                            text = "Merge${note.lastMergePeer?.let { " · $it" } ?: ""}",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onTertiaryContainer
                        )
                    }
                }
            }

            if (note.type == NoteType.CHECKLIST) {
                val active = ChecklistTree.sortedActive(note.checklist)
                val open = active.filter { !it.checked }
                val doneCount = active.count { it.checked }
                if (active.isEmpty()) {
                    Text(
                        text = "Leere Checkliste",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                } else {
                    open.take(if (compactGrid) 4 else 3).forEach { item ->
                        Row(
                            modifier = Modifier.padding(start = (item.indentLevel * 12).dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp)
                        ) {
                            Icon(
                                Icons.Default.CheckBoxOutlineBlank,
                                contentDescription = null,
                                modifier = Modifier.size(14.dp),
                                tint = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                            Text(
                                text = item.text,
                                style = MaterialTheme.typography.bodySmall,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                    if (doneCount > 0) {
                        Text(
                            text = "+$doneCount erledigt",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
            } else {
                Text(
                    text = note.bodyText.ifBlank { "Leere Notiz" },
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = if (compactGrid) 6 else 2,
                    overflow = TextOverflow.Ellipsis
                )
            }

            if (note.tags.isNotEmpty()) {
                Row(
                    modifier = Modifier.horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    note.tags.take(3).forEach { tag ->
                        Surface(
                            color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.08f),
                            shape = RoundedCornerShape(12.dp)
                        ) {
                            Text(
                                text = "#$tag",
                                style = MaterialTheme.typography.labelSmall,
                                modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp)
                            )
                        }
                    }
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                VisibilityPill(visibility = note.visibility)
                Text(
                    text = note.createdByDeviceName ?: "Lokal",
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }

            if (trashMode) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    OutlinedButton(
                        onClick = onRestore,
                        modifier = Modifier.weight(1f),
                        contentPadding = PaddingValues(horizontal = 6.dp, vertical = 4.dp)
                    ) {
                        Icon(Icons.Default.Restore, contentDescription = null, modifier = Modifier.size(14.dp))
                        Spacer(Modifier.width(4.dp))
                        Text("Retten", style = MaterialTheme.typography.labelSmall)
                    }
                    IconButton(onClick = onDeleteForever, modifier = Modifier.size(32.dp)) {
                        Icon(
                            Icons.Default.DeleteForever,
                            contentDescription = "Endgültig löschen",
                            tint = MaterialTheme.colorScheme.error
                        )
                    }
                }
            }
        }
    }
}

@Composable
fun VisibilityPill(visibility: NoteVisibility) {
    val isShared = visibility == NoteVisibility.SHARED
    val fg = if (isShared) SharedEmerald else PrivateAmber
    val bg = fg.copy(alpha = 0.14f)
    Surface(color = bg, shape = RoundedCornerShape(20.dp)) {
        Row(
            modifier = Modifier.padding(horizontal = 7.dp, vertical = 3.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(3.dp)
        ) {
            Icon(
                imageVector = if (isShared) Icons.Default.Group else Icons.Default.Lock,
                contentDescription = null,
                modifier = Modifier.size(11.dp),
                tint = fg
            )
            Text(
                text = if (isShared) "Geteilt" else "Privat",
                style = MaterialTheme.typography.labelSmall,
                color = fg,
                fontWeight = FontWeight.Medium
            )
        }
    }
}

fun formatTimestamp(ms: Long): String {
    val fmt = SimpleDateFormat("dd.MM.yy HH:mm", Locale.GERMANY)
    return fmt.format(Date(ms))
}
