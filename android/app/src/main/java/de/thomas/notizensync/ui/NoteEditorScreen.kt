package de.thomas.notizensync.ui

import android.Manifest
import android.content.pm.PackageManager
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.verticalDrag
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.FormatIndentDecrease
import androidx.compose.material.icons.automirrored.filled.FormatIndentIncrease
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.AddPhotoAlternate
import androidx.compose.material.icons.filled.Archive
import androidx.compose.material.icons.filled.CameraAlt
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.DragIndicator
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Group
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.MergeType
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.filled.Restore
import androidx.compose.material.icons.filled.Save
import androidx.compose.material.icons.filled.Unarchive
import androidx.compose.material.icons.outlined.PushPin
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.InputChip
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
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.zIndex
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import de.thomas.notizensync.core.ChecklistItem
import de.thomas.notizensync.core.ChecklistTree
import de.thomas.notizensync.core.NoteAttachment
import de.thomas.notizensync.core.NoteColor
import de.thomas.notizensync.core.NoteRecord
import de.thomas.notizensync.core.NoteType
import de.thomas.notizensync.core.NoteVisibility
import de.thomas.notizensync.data.AttachmentStore
import de.thomas.notizensync.data.NotesRepository
import de.thomas.notizensync.sync.LanSyncManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NoteEditorScreen(
    noteId: String,
    repository: NotesRepository,
    attachmentStore: AttachmentStore,
    lanSync: LanSyncManager,
    appScope: CoroutineScope,
    onBack: () -> Unit,
    onOpenHistory: (String) -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val snackbarHostState = remember { SnackbarHostState() }
    val dataTick by lanSync.dataTick.collectAsState()
    val isDark = isSystemInDarkTheme()

    var note by remember { mutableStateOf<NoteRecord?>(null) }
    var loaded by remember { mutableStateOf(false) }

    var title by remember { mutableStateOf("") }
    var bodyText by remember { mutableStateOf("") }
    var checklist by remember { mutableStateOf<List<ChecklistItem>>(emptyList()) }
    var tags by remember { mutableStateOf<List<String>>(emptyList()) }
    var visibility by remember { mutableStateOf(NoteVisibility.PRIVATE) }
    var color by remember { mutableStateOf(NoteColor.DEFAULT) }
    var isPinned by remember { mutableStateOf(false) }
    var isArchived by remember { mutableStateOf(false) }
    var attachments by remember { mutableStateOf<List<NoteAttachment>>(emptyList()) }
    var noteType by remember { mutableStateOf(NoteType.TEXT) }
    var dirty by remember { mutableStateOf(false) }
    var justSaved by remember { mutableStateOf(false) }
    var suppressSaveOnLeave by remember { mutableStateOf(false) }

    fun markDirty() {
        dirty = true
        justSaved = false
    }

    var newTagText by remember { mutableStateOf("") }
    var newItemText by remember { mutableStateOf("") }
    var showPreview by remember { mutableStateOf(false) }
    var showCompletedItems by remember { mutableStateOf(false) }
    var showOverflowMenu by remember { mutableStateOf(false) }
    var showShareConfirm by remember { mutableStateOf(false) }
    var showDeleteConfirm by remember { mutableStateOf(false) }
    var lightboxAttachment by remember { mutableStateOf<NoteAttachment?>(null) }
    var pendingCameraUri by remember { mutableStateOf<Uri?>(null) }

    fun applyRecord(record: NoteRecord) {
        note = record
        title = record.title
        bodyText = record.bodyText
        checklist = record.checklist
        tags = record.tags
        visibility = record.visibility
        color = record.color
        isPinned = record.isPinned
        isArchived = record.isArchived
        attachments = record.attachments
        noteType = record.type
        dirty = false
    }

    LaunchedEffect(noteId, dataTick) {
        val fetched = repository.getNote(noteId)
        if (fetched != null) {
            if (!loaded || !dirty) {
                applyRecord(fetched)
            } else {
                note = fetched
            }
        }
        loaded = true
    }

    suspend fun persistNow(touchUpdatedAt: Boolean = true, immediateSync: Boolean = false) {
        val base = note ?: return
        if (!dirty && !immediateSync) return
        val updated = base.copy(
            type = noteType,
            title = title,
            bodyText = bodyText,
            checklist = checklist,
            tags = tags,
            visibility = visibility,
            color = color,
            isPinned = isPinned,
            isArchived = isArchived,
            attachments = attachments
        )
        val saved = repository.saveNote(updated, touchUpdatedAt = touchUpdatedAt)
        note = saved
        dirty = false
        justSaved = true
        lanSync.notifyNotesChanged(triggerSync = true, immediate = immediateSync)
    }

    val pickPhotoLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.PickVisualMedia()
    ) { uri ->
        if (uri != null) {
            scope.launch {
                runCatching {
                    withContext(Dispatchers.IO) {
                        context.contentResolver.openInputStream(uri)?.use { stream ->
                            attachmentStore.importImageStream(stream)
                        } ?: error("Bild konnte nicht geöffnet werden.")
                    }
                }.onSuccess { att ->
                    attachments = attachments + att
                    markDirty()
                }.onFailure { err ->
                    snackbarHostState.showSnackbar(err.message ?: "Bild-Import fehlgeschlagen")
                }
            }
        }
    }

    val takePictureLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.TakePicture()
    ) { saved ->
        val uri = pendingCameraUri
        pendingCameraUri = null
        if (saved && uri != null) {
            scope.launch {
                runCatching {
                    withContext(Dispatchers.IO) {
                        context.contentResolver.openInputStream(uri)?.use { stream ->
                            attachmentStore.importImageStream(stream)
                        } ?: error("Foto konnte nicht gelesen werden.")
                    }
                }.onSuccess { att ->
                    attachments = attachments + att
                    markDirty()
                }.onFailure { err ->
                    snackbarHostState.showSnackbar(err.message ?: "Kamera-Import fehlgeschlagen")
                }
            }
        }
    }

    fun launchCameraCapture() {
        val camDir = File(context.cacheDir, "camera").apply { mkdirs() }
        val tmpFile = File(camDir, "capture_${System.currentTimeMillis()}.jpg")
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", tmpFile)
        pendingCameraUri = uri
        takePictureLauncher.launch(uri)
    }

    val cameraPermissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (granted) {
            launchCameraCapture()
        } else {
            scope.launch { snackbarHostState.showSnackbar("Kameraberechtigung wird für Fotos benötigt.") }
        }
    }

    fun saveSnapshotOnFocusLoss() {
        val base = note ?: return
        if (!dirty || suppressSaveOnLeave) return
        val snapshot = base.copy(
            type = noteType,
            title = title,
            bodyText = bodyText,
            checklist = checklist,
            tags = tags,
            visibility = visibility,
            color = color,
            isPinned = isPinned,
            isArchived = isArchived,
            attachments = attachments
        )
        dirty = false
        justSaved = true
        appScope.launch {
            repository.saveNote(snapshot, touchUpdatedAt = true)
            lanSync.notifyNotesChanged(triggerSync = true, immediate = true)
        }
    }

    val latestSaveOnFocusLoss by rememberUpdatedState(::saveSnapshotOnFocusLoss)

    BackHandler(enabled = dirty && !suppressSaveOnLeave) {
        scope.launch {
            persistNow(touchUpdatedAt = true, immediateSync = true)
            onBack()
        }
    }

    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_PAUSE || event == Lifecycle.Event.ON_STOP) {
                latestSaveOnFocusLoss()
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
        }
    }

    DisposableEffect(noteId) {
        onDispose {
            latestSaveOnFocusLoss()
        }
    }

    val containerBg = if (color == NoteColor.DEFAULT) {
        MaterialTheme.colorScheme.background
    } else {
        KeepColors.cardBackground(color, isDark).copy(alpha = if (isDark) 0.55f else 0.72f)
    }

    Scaffold(
        containerColor = containerBg,
        snackbarHost = { SnackbarHost(snackbarHostState) },
        topBar = {
            TopAppBar(
                colors = TopAppBarDefaults.topAppBarColors(containerColor = Color.Transparent),
                navigationIcon = {
                    IconButton(onClick = {
                        scope.launch {
                            if (dirty && !suppressSaveOnLeave) {
                                persistNow(touchUpdatedAt = true, immediateSync = true)
                            }
                            onBack()
                        }
                    }) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Zurück")
                    }
                },
                title = {
                    if (note != null) {
                        val isShared = visibility == NoteVisibility.SHARED
                        Surface(
                            color = (if (isShared) SharedEmerald else PrivateAmber).copy(alpha = 0.16f),
                            shape = RoundedCornerShape(20.dp),
                            modifier = Modifier.clickable {
                                if (isShared) {
                                    visibility = NoteVisibility.PRIVATE
                                    markDirty()
                                } else {
                                    showShareConfirm = true
                                }
                            }
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Icon(
                                    imageVector = if (isShared) Icons.Default.Group else Icons.Default.Lock,
                                    contentDescription = null,
                                    modifier = Modifier.size(14.dp),
                                    tint = if (isShared) SharedEmerald else PrivateAmber
                                )
                                Text(
                                    text = if (isShared) "Geteilt" else "Privat",
                                    style = MaterialTheme.typography.labelMedium,
                                    color = if (isShared) SharedEmerald else PrivateAmber,
                                    fontWeight = FontWeight.SemiBold
                                )
                            }
                        }
                    }
                },
                actions = {
                    if (dirty) {
                        Button(
                            onClick = {
                                scope.launch {
                                    persistNow(touchUpdatedAt = true, immediateSync = true)
                                    snackbarHostState.showSnackbar("Gespeichert ✓")
                                }
                            },
                            contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp)
                        ) {
                            Icon(Icons.Default.Save, contentDescription = null, modifier = Modifier.size(16.dp))
                            Spacer(Modifier.width(4.dp))
                            Text("Speichern", style = MaterialTheme.typography.labelMedium)
                        }
                    } else {
                        FilledTonalButton(
                            onClick = {
                                scope.launch {
                                    persistNow(touchUpdatedAt = true, immediateSync = true)
                                    snackbarHostState.showSnackbar("Gespeichert & synchronisiert ✓")
                                }
                            },
                            contentPadding = PaddingValues(horizontal = 10.dp, vertical = 6.dp),
                            colors = ButtonDefaults.filledTonalButtonColors(
                                containerColor = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.7f)
                            )
                        ) {
                            Text(
                                text = if (justSaved) "Gespeichert ✓" else "Speichern",
                                style = MaterialTheme.typography.labelMedium
                            )
                        }
                    }

                    IconButton(onClick = {
                        isPinned = !isPinned
                        markDirty()
                    }) {
                        Icon(
                            imageVector = if (isPinned) Icons.Filled.PushPin else Icons.Outlined.PushPin,
                            contentDescription = "Anheften",
                            tint = if (isPinned) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface
                        )
                    }

                    Box {
                        IconButton(onClick = { showOverflowMenu = true }) {
                            Icon(Icons.Default.MoreVert, contentDescription = "Weitere Aktionen")
                        }
                        DropdownMenu(
                            expanded = showOverflowMenu,
                            onDismissRequest = { showOverflowMenu = false }
                        ) {
                            DropdownMenuItem(
                                text = { Text("Foto aus Galerie") },
                                leadingIcon = { Icon(Icons.Default.AddPhotoAlternate, contentDescription = null) },
                                onClick = {
                                    showOverflowMenu = false
                                    pickPhotoLauncher.launch(
                                        PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)
                                    )
                                }
                            )
                            DropdownMenuItem(
                                text = { Text("Foto aufnehmen") },
                                leadingIcon = { Icon(Icons.Default.CameraAlt, contentDescription = null) },
                                onClick = {
                                    showOverflowMenu = false
                                    val granted = ContextCompat.checkSelfPermission(
                                        context,
                                        Manifest.permission.CAMERA
                                    ) == PackageManager.PERMISSION_GRANTED
                                    if (granted) {
                                        launchCameraCapture()
                                    } else {
                                        cameraPermissionLauncher.launch(Manifest.permission.CAMERA)
                                    }
                                }
                            )
                            DropdownMenuItem(
                                text = { Text(if (isArchived) "Aus Archiv holen" else "Archivieren") },
                                leadingIcon = {
                                    Icon(if (isArchived) Icons.Default.Unarchive else Icons.Default.Archive, contentDescription = null)
                                },
                                onClick = {
                                    showOverflowMenu = false
                                    scope.launch {
                                        val next = !isArchived
                                        isArchived = next
                                        if (next) isPinned = false
                                        dirty = true
                                        persistNow(touchUpdatedAt = true, immediateSync = true)
                                        snackbarHostState.showSnackbar(if (next) "Archiviert" else "Aus Archiv geholt")
                                    }
                                }
                            )
                            DropdownMenuItem(
                                text = { Text(if (noteType == NoteType.TEXT) "In Checkliste umwandeln" else "In Textnotiz umwandeln") },
                                onClick = {
                                    showOverflowMenu = false
                                    val now = System.currentTimeMillis()
                                    if (noteType == NoteType.TEXT) {
                                        val parsed = bodyText.split("\n").mapNotNull { rawLine ->
                                            val trimmed = rawLine.trim()
                                            if (trimmed.isEmpty()) null else trimmed to ChecklistTree.indentLevelFromLeadingWhitespace(rawLine)
                                        }
                                        val built = parsed.mapIndexed { idx, (text, indent) ->
                                            ChecklistItem(
                                                text = text,
                                                checked = false,
                                                sortOrder = (idx + 1) * 10,
                                                indentLevel = indent,
                                                updatedAt = now
                                            )
                                        }.toMutableList()
                                        ChecklistTree.normalizeIndentLevels(built, now)
                                        noteType = NoteType.CHECKLIST
                                        checklist = built
                                        bodyText = ""
                                    } else {
                                        val active = ChecklistTree.sortedActive(checklist)
                                        noteType = NoteType.TEXT
                                        bodyText = active.joinToString("\n") {
                                            val prefix = "  ".repeat(it.indentLevel)
                                            if (it.checked) "${prefix}✓ ${it.text}" else "$prefix${it.text}"
                                        }
                                    }
                                    markDirty()
                                }
                            )
                            DropdownMenuItem(
                                text = { Text("Verlauf & Diff") },
                                leadingIcon = { Icon(Icons.Default.History, contentDescription = null) },
                                onClick = {
                                    showOverflowMenu = false
                                    onOpenHistory(noteId)
                                }
                            )
                            if (note?.deletedAt != null) {
                                DropdownMenuItem(
                                    text = { Text("Wiederherstellen") },
                                    leadingIcon = { Icon(Icons.Default.Restore, contentDescription = null) },
                                    onClick = {
                                        showOverflowMenu = false
                                        suppressSaveOnLeave = true
                                        dirty = false
                                        scope.launch {
                                            repository.restoreFromTrash(noteId)
                                            lanSync.notifyNotesChanged(triggerSync = true, immediate = true)
                                            onBack()
                                        }
                                    }
                                )
                            } else {
                                DropdownMenuItem(
                                    text = { Text("In Papierkorb") },
                                    leadingIcon = { Icon(Icons.Default.Delete, contentDescription = null) },
                                    onClick = {
                                        showOverflowMenu = false
                                        showDeleteConfirm = true
                                    }
                                )
                            }
                        }
                    }
                }
            )
        }
    ) { innerPadding ->
        val current = note
        if (!loaded) {
            Box(
                modifier = Modifier.fillMaxSize().padding(innerPadding),
                contentAlignment = Alignment.Center
            ) {
                CircularProgressIndicator()
            }
            return@Scaffold
        }
        if (current == null) {
            Box(
                modifier = Modifier.fillMaxSize().padding(innerPadding),
                contentAlignment = Alignment.Center
            ) {
                Text("Notiz nicht gefunden oder gelöscht.")
            }
            return@Scaffold
        }

        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .imePadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            val creatorText = current.createdByDeviceName?.let { "Erstellt auf $it" } ?: "Lokal erstellt"
            Text(
                text = "$creatorText · ${formatTimestamp(current.createdAt)} · Bearbeitet ${formatTimestamp(current.updatedAt)}",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Text("Farbe:", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                NoteColor.entries.forEach { c ->
                    val selected = color == c
                    Box(
                        modifier = Modifier
                            .size(28.dp)
                            .clip(CircleShape)
                            .background(KeepColors.swatch(c, isDark))
                            .border(
                                width = if (selected) 2.5.dp else 1.dp,
                                color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface.copy(alpha = 0.25f),
                                shape = CircleShape
                            )
                            .clickable {
                                color = c
                                markDirty()
                            },
                        contentAlignment = Alignment.Center
                    ) {
                        if (selected) {
                            Icon(
                                Icons.Default.Check,
                                contentDescription = KeepColors.label(c),
                                modifier = Modifier.size(16.dp),
                                tint = MaterialTheme.colorScheme.onSurface
                            )
                        }
                    }
                }
            }

            if (current.hasUnseenMerge) {
                Surface(
                    color = MaterialTheme.colorScheme.tertiaryContainer,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(modifier = Modifier.padding(12.dp)) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Icon(
                                Icons.Default.MergeType,
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.onTertiaryContainer
                            )
                            Text(
                                text = "Automatisch zusammengeführt${current.lastMergePeer?.let { " mit $it" } ?: ""}",
                                style = MaterialTheme.typography.titleSmall,
                                color = MaterialTheme.colorScheme.onTertiaryContainer
                            )
                        }
                        Spacer(Modifier.height(8.dp))
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            OutlinedButton(onClick = { onOpenHistory(noteId) }) {
                                Text("Diff ansehen")
                            }
                            Button(onClick = {
                                scope.launch {
                                    repository.acknowledgeMerge(noteId)?.let { applyRecord(it) }
                                }
                            }) {
                                Text("Verstanden")
                            }
                        }
                    }
                }
            }

            OutlinedTextField(
                value = title,
                onValueChange = {
                    title = it
                    markDirty()
                },
                label = { Text("Titel") },
                modifier = Modifier.fillMaxWidth(),
                singleLine = true,
                shape = RoundedCornerShape(12.dp)
            )

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                tags.forEach { tag ->
                    InputChip(
                        selected = true,
                        onClick = {
                            tags = tags - tag
                            markDirty()
                        },
                        label = { Text("#$tag") },
                        trailingIcon = {
                            Icon(Icons.Default.Close, contentDescription = "Tag entfernen", modifier = Modifier.size(14.dp))
                        }
                    )
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                OutlinedTextField(
                    value = newTagText,
                    onValueChange = { newTagText = it },
                    placeholder = { Text("Neuer Tag...") },
                    modifier = Modifier.weight(1f),
                    singleLine = true,
                    shape = RoundedCornerShape(12.dp)
                )
                OutlinedButton(
                    onClick = {
                        val cleaned = newTagText.trim().removePrefix("#").lowercase()
                        if (cleaned.isNotEmpty() && cleaned !in tags) {
                            tags = tags + cleaned
                            markDirty()
                        }
                        newTagText = ""
                    }
                ) {
                    Text("+ Tag")
                }
            }

            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(
                    onClick = {
                        pickPhotoLauncher.launch(
                            PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)
                        )
                    }
                ) {
                    Icon(Icons.Default.AddPhotoAlternate, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("Foto")
                }
                OutlinedButton(
                    onClick = {
                        val granted = ContextCompat.checkSelfPermission(
                            context,
                            Manifest.permission.CAMERA
                        ) == PackageManager.PERMISSION_GRANTED
                        if (granted) {
                            launchCameraCapture()
                        } else {
                            cameraPermissionLauncher.launch(Manifest.permission.CAMERA)
                        }
                    }
                ) {
                    Icon(Icons.Default.CameraAlt, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("Kamera")
                }
            }

            val activeAtts = attachments.filter { it.deletedAt == null }
            if (activeAtts.isNotEmpty()) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    activeAtts.forEach { att ->
                        Box(
                            modifier = Modifier
                                .size(110.dp)
                                .clip(RoundedCornerShape(12.dp))
                                .border(1.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.3f), RoundedCornerShape(12.dp))
                                .clickable { lightboxAttachment = att }
                        ) {
                            AttachmentBitmapImage(
                                attachmentStore = attachmentStore,
                                sha256 = att.sha256,
                                contentDescription = "Bildanhang",
                                modifier = Modifier.fillMaxSize(),
                                contentScale = ContentScale.Crop
                            )
                            Surface(
                                color = Color.Black.copy(alpha = 0.65f),
                                shape = CircleShape,
                                modifier = Modifier
                                    .align(Alignment.TopEnd)
                                    .padding(4.dp)
                                    .size(24.dp)
                                    .clickable {
                                        val now = System.currentTimeMillis()
                                        attachments = attachments.map {
                                            if (it.id == att.id) it.copy(deletedAt = now) else it
                                        }
                                        markDirty()
                                    }
                            ) {
                                Icon(
                                    Icons.Default.Close,
                                    contentDescription = "Anhang entfernen",
                                    tint = Color.White,
                                    modifier = Modifier.padding(4.dp)
                                )
                            }
                        }
                    }
                }
            }

            if (noteType == NoteType.TEXT) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    FilterChip(selected = !showPreview, onClick = { showPreview = false }, label = { Text("Bearbeiten") })
                    FilterChip(selected = showPreview, onClick = { showPreview = true }, label = { Text("Vorschau") })
                }

                if (showPreview) {
                    Surface(
                        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.75f),
                        shape = RoundedCornerShape(12.dp),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(
                            modifier = Modifier.padding(14.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            val lines = bodyText.ifBlank { "(Leere Notiz)" }.split("\n")
                            lines.forEach { line ->
                                when {
                                    line.startsWith("# ") -> Text(
                                        line.removePrefix("# "),
                                        style = MaterialTheme.typography.headlineSmall,
                                        fontWeight = FontWeight.Bold
                                    )
                                    line.startsWith("## ") -> Text(
                                        line.removePrefix("## "),
                                        style = MaterialTheme.typography.titleMedium,
                                        fontWeight = FontWeight.SemiBold
                                    )
                                    line.startsWith("- ") -> Text("• ${line.removePrefix("- ")}", style = MaterialTheme.typography.bodyLarge)
                                    line.startsWith("```") -> Text(line, fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall)
                                    else -> Text(line, style = MaterialTheme.typography.bodyLarge)
                                }
                            }
                        }
                    }
                } else {
                    OutlinedTextField(
                        value = bodyText,
                        onValueChange = {
                            bodyText = it
                            markDirty()
                        },
                        label = { Text("Notiztext (Markdown unterstützt)") },
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(300.dp),
                        shape = RoundedCornerShape(12.dp)
                    )
                }
            } else {
                val activeSorted = remember(checklist) {
                    ChecklistTree.sortedActive(checklist)
                }
                val openItems = activeSorted.filter { !it.checked }
                val doneItems = activeSorted.filter { it.checked }

                var draggedItemId by remember { mutableStateOf<String?>(null) }
                var dragOffsetY by remember { mutableFloatStateOf(0f) }
                val itemHeights = remember { mutableStateMapOf<String, Int>() }
                val handleBounds = remember { mutableStateMapOf<String, Rect>() }
                var listCoordinates by remember { mutableStateOf<LayoutCoordinates?>(null) }
                val spacingPx = with(LocalDensity.current) { 8.dp.toPx() }
                val haptic = LocalHapticFeedback.current

                LaunchedEffect(openItems) {
                    val activeIds = openItems.map { it.id }.toSet()
                    itemHeights.keys.retainAll(activeIds)
                    handleBounds.keys.retainAll(activeIds)
                }

                fun applyOpenItemsUpdate(updatedOpen: List<ChecklistItem>) {
                    val byId = updatedOpen.associateBy { it.id }
                    checklist = checklist.map { byId[it.id] ?: it }
                    markDirty()
                }

                val latestOpenItems by rememberUpdatedState(openItems)
                val latestApplyOpen by rememberUpdatedState(::applyOpenItemsUpdate)

                val draggedSubtreeIds = remember(draggedItemId, openItems) {
                    val id = draggedItemId ?: return@remember emptySet()
                    val startIdx = openItems.indexOfFirst { it.id == id }
                    if (startIdx < 0) return@remember emptySet()
                    val range = ChecklistTree.subtreeRange(openItems, startIdx)
                    openItems.subList(range.first, range.last + 1).map { it.id }.toSet()
                }

                fun deleteItemAndNormalize(targetId: String) {
                    val now = System.currentTimeMillis()
                    val afterDelete = checklist.map {
                        if (it.id == targetId) it.copy(deletedAt = now, updatedAt = now) else it
                    }
                    val remainingOpen = ChecklistTree.sortedActive(afterDelete).filter { !it.checked }.toMutableList()
                    ChecklistTree.normalizeIndentLevels(remainingOpen, now)
                    val byId = remainingOpen.associateBy { it.id }
                    checklist = afterDelete.map { byId[it.id] ?: it }
                    markDirty()
                }

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = "${openItems.size} offen · ${doneItems.size} erledigt",
                        style = MaterialTheme.typography.labelLarge
                    )
                    if (doneItems.isNotEmpty()) {
                        Row {
                            TextButton(onClick = {
                                val now = System.currentTimeMillis()
                                checklist = checklist.map {
                                    if (it.deletedAt == null && it.checked) it.copy(checked = false, updatedAt = now) else it
                                }
                                markDirty()
                            }) {
                                Text("Häkchen ab", style = MaterialTheme.typography.labelSmall)
                            }
                            TextButton(onClick = {
                                val now = System.currentTimeMillis()
                                checklist = checklist.map {
                                    if (it.deletedAt == null && it.checked) it.copy(deletedAt = now, updatedAt = now) else it
                                }
                                markDirty()
                            }) {
                                Text("Erledigte weg", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.error)
                            }
                        }
                    }
                }

                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .onGloballyPositioned { listCoordinates = it }
                        .pointerInput(Unit) {
                            awaitEachGesture {
                                val down = awaitFirstDown(requireUnconsumed = false)
                                if (latestOpenItems.size <= 1) return@awaitEachGesture
                                val hitEntry = handleBounds.entries.firstOrNull { (id, rect) ->
                                    latestOpenItems.any { it.id == id } && rect.inflate(8f).contains(down.position)
                                } ?: return@awaitEachGesture
                                val targetId = hitEntry.key
                                down.consume()
                                try {
                                    draggedItemId = targetId
                                    dragOffsetY = 0f
                                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                    var lastY = down.position.y
                                    verticalDrag(down.id) { change ->
                                        val dy = change.position.y - lastY
                                        lastY = change.position.y
                                        change.consume()
                                        dragOffsetY += dy
                                        val current = latestOpenItems
                                        val curIdx = current.indexOfFirst { it.id == targetId }
                                        if (curIdx < 0) return@verticalDrag
                                        val blockRange = ChecklistTree.subtreeRange(current, curIdx)

                                        if (dragOffsetY > 0f && blockRange.last + 1 < current.size) {
                                            val nextRange = ChecklistTree.subtreeRange(current, blockRange.last + 1)
                                            val nextHeight = nextRange.sumOf { itemHeights[current[it].id] ?: 110 } +
                                                nextRange.count() * spacingPx
                                            if (dragOffsetY > nextHeight / 2f) {
                                                val now = System.currentTimeMillis()
                                                latestApplyOpen(ChecklistTree.moveSubtree(current, curIdx, 1, now))
                                                dragOffsetY -= nextHeight
                                                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                            }
                                        } else if (dragOffsetY < 0f && blockRange.first > 0) {
                                            var prevStart = blockRange.first - 1
                                            val blockLevel = current[blockRange.first].indentLevel
                                            while (prevStart > 0 && current[prevStart].indentLevel > blockLevel) {
                                                prevStart--
                                            }
                                            val prevCount = blockRange.first - prevStart
                                            val prevHeight = (prevStart until blockRange.first).sumOf { itemHeights[current[it].id] ?: 110 } +
                                                prevCount * spacingPx
                                            if (-dragOffsetY > prevHeight / 2f) {
                                                val now = System.currentTimeMillis()
                                                latestApplyOpen(ChecklistTree.moveSubtree(current, curIdx, -1, now))
                                                dragOffsetY += prevHeight
                                                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                            }
                                        }
                                    }
                                } finally {
                                    draggedItemId = null
                                    dragOffsetY = 0f
                                }
                            }
                        },
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    openItems.forEachIndexed { idx, item ->
                        key(item.id) {
                            val isDragged = item.id in draggedSubtreeIds
                            val rowModifier = Modifier
                                .onGloballyPositioned { coords ->
                                    itemHeights[item.id] = coords.size.height
                                }
                                .zIndex(if (isDragged) 10f else 0f)
                                .graphicsLayer {
                                    translationY = if (isDragged) dragOffsetY else 0f
                                }
                            ChecklistItemRow(
                                item = item,
                                canIndent = ChecklistTree.canIndent(openItems, idx),
                                canOutdent = ChecklistTree.canOutdent(openItems, idx),
                                showDragHandle = openItems.size > 1,
                                isDragged = isDragged,
                                onHandlePositioned = { coords ->
                                    if (draggedItemId == null) {
                                        val parent = listCoordinates
                                        if (parent != null && parent.isAttached && coords.isAttached) {
                                            handleBounds[item.id] = parent.localBoundingBoxOf(coords, clipBounds = false)
                                        }
                                    }
                                },
                                rowModifier = rowModifier,
                                onToggle = {
                                    val now = System.currentTimeMillis()
                                    checklist = ChecklistTree.toggleChecked(checklist, item.id, now)
                                    markDirty()
                                },
                                onTextChange = { text ->
                                    val now = System.currentTimeMillis()
                                    checklist = checklist.map {
                                        if (it.id == item.id) it.copy(text = text, updatedAt = now) else it
                                    }
                                    markDirty()
                                },
                                onIndent = { delta ->
                                    val now = System.currentTimeMillis()
                                    applyOpenItemsUpdate(ChecklistTree.adjustIndent(openItems, idx, delta, now))
                                },
                                onDelete = { deleteItemAndNormalize(item.id) }
                            )
                        }
                    }
                }

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    OutlinedTextField(
                        value = newItemText,
                        onValueChange = { newItemText = it },
                        placeholder = { Text("Neuer Checklistenpunkt...") },
                        modifier = Modifier.weight(1f),
                        singleLine = true,
                        shape = RoundedCornerShape(12.dp)
                    )
                    Button(
                        onClick = {
                            val txt = newItemText.trim()
                            if (txt.isNotEmpty()) {
                                val maxOrd = (activeSorted.maxOfOrNull { it.sortOrder } ?: 0) + 10
                                val item = ChecklistItem(text = txt, sortOrder = maxOrd)
                                checklist = checklist + item
                                markDirty()
                                newItemText = ""
                            }
                        }
                    ) {
                        Icon(Icons.Default.Add, contentDescription = "Punkt hinzufügen")
                    }
                }

                if (doneItems.isNotEmpty()) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { showCompletedItems = !showCompletedItems }
                            .padding(vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Icon(
                            imageVector = if (showCompletedItems) Icons.Default.ExpandLess else Icons.Default.ExpandMore,
                            contentDescription = null
                        )
                        Text(
                            text = "${doneItems.size} erledigte Einträge",
                            style = MaterialTheme.typography.titleSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    AnimatedVisibility(visible = showCompletedItems) {
                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            doneItems.forEach { item ->
                                ChecklistItemRow(
                                    item = item,
                                    canIndent = false,
                                    canOutdent = false,
                                    showDragHandle = false,
                                    isDragged = false,
                                    onHandlePositioned = {},
                                    rowModifier = Modifier,
                                    onToggle = {
                                        val now = System.currentTimeMillis()
                                        checklist = ChecklistTree.toggleChecked(checklist, item.id, now)
                                        markDirty()
                                    },
                                    onTextChange = { text ->
                                        val now = System.currentTimeMillis()
                                        checklist = checklist.map {
                                            if (it.id == item.id) it.copy(text = text, updatedAt = now) else it
                                        }
                                        markDirty()
                                    },
                                    onIndent = {},
                                    onDelete = { deleteItemAndNormalize(item.id) }
                                )
                            }
                        }
                    }
                }
            }
            Spacer(Modifier.height(32.dp))
        }
    }

    if (showShareConfirm) {
        AlertDialog(
            onDismissRequest = { showShareConfirm = false },
            title = { Text("Notiz freigeben?") },
            text = {
                Text(
                    "Geteilte Notizen werden bei der nächsten WLAN-Synchronisation auch mit gekoppelten Partner-Geräten (z. B. iPhone SE) geteilt."
                )
            },
            confirmButton = {
                Button(onClick = {
                    visibility = NoteVisibility.SHARED
                    markDirty()
                    showShareConfirm = false
                }) {
                    Text("Freigeben")
                }
            },
            dismissButton = {
                TextButton(onClick = { showShareConfirm = false }) {
                    Text("Abbrechen")
                }
            }
        )
    }

    if (showDeleteConfirm) {
        AlertDialog(
            onDismissRequest = { showDeleteConfirm = false },
            title = { Text("In den Papierkorb verschieben?") },
            text = { Text("Die Notiz bleibt 30 Tage im Papierkorb und kann wiederhergestellt werden.") },
            confirmButton = {
                Button(onClick = {
                    showDeleteConfirm = false
                    suppressSaveOnLeave = true
                    dirty = false
                    scope.launch {
                        repository.deleteNote(noteId)
                        lanSync.notifyNotesChanged(triggerSync = true, immediate = true)
                        onBack()
                    }
                }) {
                    Text("In Papierkorb")
                }
            },
            dismissButton = {
                TextButton(onClick = { showDeleteConfirm = false }) {
                    Text("Abbrechen")
                }
            }
        )
    }

    val lightboxTarget = lightboxAttachment
    if (lightboxTarget != null) {
        Dialog(onDismissRequest = { lightboxAttachment = null }) {
            Surface(
                shape = RoundedCornerShape(16.dp),
                color = MaterialTheme.colorScheme.surface,
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    AttachmentBitmapImage(
                        attachmentStore = attachmentStore,
                        sha256 = lightboxTarget.sha256,
                        contentDescription = "Vollbild-Vorschau",
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(360.dp)
                            .clip(RoundedCornerShape(12.dp)),
                        contentScale = ContentScale.Fit
                    )
                    Text(
                        text = "${lightboxTarget.width} × ${lightboxTarget.height} px · ${lightboxTarget.sizeBytes / 1024} KB · JPEG",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        TextButton(onClick = {
                            val now = System.currentTimeMillis()
                            attachments = attachments.map {
                                if (it.id == lightboxTarget.id) it.copy(deletedAt = now) else it
                            }
                            markDirty()
                            lightboxAttachment = null
                        }) {
                            Text("Entfernen", color = MaterialTheme.colorScheme.error)
                        }
                        Button(onClick = { lightboxAttachment = null }) {
                            Text("Schließen")
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ChecklistItemRow(
    item: ChecklistItem,
    canIndent: Boolean,
    canOutdent: Boolean,
    showDragHandle: Boolean,
    isDragged: Boolean,
    onHandlePositioned: (LayoutCoordinates) -> Unit,
    rowModifier: Modifier,
    onToggle: () -> Unit,
    onTextChange: (String) -> Unit,
    onIndent: (Int) -> Unit,
    onDelete: () -> Unit
) {
    val indentPadding = (item.indentLevel.coerceIn(0, ChecklistTree.MAX_INDENT_LEVEL) * 18).dp
    Row(
        modifier = rowModifier
            .fillMaxWidth()
            .padding(start = indentPadding),
        verticalAlignment = Alignment.CenterVertically
    ) {
        if (item.indentLevel > 0) {
            Box(
                modifier = Modifier
                    .padding(end = 4.dp)
                    .width(2.dp)
                    .height(22.dp)
                    .clip(RoundedCornerShape(1.dp))
                    .background(MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.3f))
            )
        }
        Surface(
            modifier = Modifier.weight(1f),
            shape = RoundedCornerShape(10.dp),
            color = if (isDragged) {
                MaterialTheme.colorScheme.surface
            } else {
                MaterialTheme.colorScheme.surface.copy(alpha = 0.72f)
            },
            tonalElevation = if (isDragged) 4.dp else 0.dp,
            shadowElevation = if (isDragged) 6.dp else 0.dp,
            border = BorderStroke(
                width = if (isDragged) 1.5.dp else 1.dp,
                color = if (isDragged) {
                    MaterialTheme.colorScheme.primary
                } else {
                    MaterialTheme.colorScheme.outline.copy(alpha = 0.24f)
                }
            )
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 4.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                if (showDragHandle) {
                    Box(
                        modifier = Modifier
                            .size(32.dp)
                            .onGloballyPositioned(onHandlePositioned),
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            imageVector = Icons.Default.DragIndicator,
                            contentDescription = "Ziehen zum Sortieren",
                            tint = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.55f),
                            modifier = Modifier.size(20.dp)
                        )
                    }
                }
                Checkbox(
                    checked = item.checked,
                    onCheckedChange = { onToggle() },
                    modifier = Modifier.size(36.dp)
                )
                BasicTextField(
                    value = item.text,
                    onValueChange = onTextChange,
                    modifier = Modifier
                        .weight(1f)
                        .padding(horizontal = 4.dp, vertical = 6.dp),
                    maxLines = 4,
                    cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
                    textStyle = MaterialTheme.typography.bodyLarge.copy(
                        color = if (item.checked) {
                            MaterialTheme.colorScheme.onSurfaceVariant
                        } else {
                            MaterialTheme.colorScheme.onSurface
                        },
                        textDecoration = if (item.checked) TextDecoration.LineThrough else TextDecoration.None
                    ),
                    decorationBox = { innerTextField ->
                        if (item.text.isEmpty()) {
                            Text(
                                text = "Eintrag…",
                                style = MaterialTheme.typography.bodyLarge,
                                color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.6f)
                            )
                        }
                        innerTextField()
                    }
                )
                if (canOutdent) {
                    IconButton(onClick = { onIndent(-1) }, modifier = Modifier.size(26.dp)) {
                        Icon(Icons.AutoMirrored.Filled.FormatIndentDecrease, contentDescription = "Ausrücken", modifier = Modifier.size(16.dp))
                    }
                }
                if (canIndent) {
                    IconButton(onClick = { onIndent(1) }, modifier = Modifier.size(26.dp)) {
                        Icon(Icons.AutoMirrored.Filled.FormatIndentIncrease, contentDescription = "Einrücken", modifier = Modifier.size(16.dp))
                    }
                }
                IconButton(onClick = onDelete, modifier = Modifier.size(26.dp)) {
                    Icon(Icons.Default.Close, contentDescription = "Punkt entfernen", modifier = Modifier.size(16.dp))
                }
            }
        }
    }
}
