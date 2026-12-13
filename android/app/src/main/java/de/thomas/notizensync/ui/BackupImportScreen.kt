package de.thomas.notizensync.ui

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.CloudDownload
import androidx.compose.material.icons.filled.FolderZip
import androidx.compose.material.icons.filled.UploadFile
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import de.thomas.notizensync.data.AttachmentStore
import de.thomas.notizensync.data.BackupArchiveManager
import de.thomas.notizensync.data.GoogleKeepImporter
import de.thomas.notizensync.data.NotesRepository
import de.thomas.notizensync.data.PeerStore
import de.thomas.notizensync.sync.LanSyncManager
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BackupImportScreen(
    repository: NotesRepository,
    peerStore: PeerStore,
    attachmentStore: AttachmentStore,
    lanSync: LanSyncManager,
    onBack: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val snackbarHostState = remember { SnackbarHostState() }

    var busy by remember { mutableStateOf(false) }
    var statusMessage by remember { mutableStateOf<String?>(null) }
    var isError by remember { mutableStateOf(false) }
    var warnings by remember { mutableStateOf<List<String>>(emptyList()) }

    val exportLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.CreateDocument("application/zip")
    ) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            busy = true
            statusMessage = null
            warnings = emptyList()
            runCatching {
                withContext(Dispatchers.IO) {
                    context.contentResolver.openOutputStream(uri)?.use { out ->
                        BackupArchiveManager.exportBackupZip(
                            repository = repository,
                            attachmentStore = attachmentStore,
                            deviceName = peerStore.getIdentity().deviceName,
                            output = out
                        )
                    } ?: error("Zieldatei konnte nicht zum Schreiben geöffnet werden.")
                }
            }.onSuccess { manifest ->
                busy = false
                isError = false
                statusMessage = "✓ Backup exportiert: ${manifest.noteCount} Notizen, ${manifest.attachmentCount} Bilder."
                snackbarHostState.showSnackbar("Backup gespeichert ✓")
            }.onFailure { err ->
                busy = false
                isError = true
                statusMessage = "Export fehlgeschlagen: ${err.message}"
            }
        }
    }

    val importBackupLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            busy = true
            statusMessage = null
            warnings = emptyList()
            runCatching {
                withContext(Dispatchers.IO) {
                    context.contentResolver.openInputStream(uri)?.use { input ->
                        BackupArchiveManager.importBackupZip(input, repository, attachmentStore)
                    } ?: error("Backup-Datei konnte nicht geöffnet werden.")
                }
            }.onSuccess { summary ->
                busy = false
                isError = false
                warnings = summary.warnings
                statusMessage = "✓ Backup importiert: ${summary.importedNotes} neu, ${summary.updatedNotes} aktualisiert, ${summary.skippedNotes} unverändert, ${summary.importedAttachments} Bilder."
                lanSync.notifyNotesChanged(triggerSync = true, immediate = true)
            }.onFailure { err ->
                busy = false
                isError = true
                statusMessage = "Backup-Import fehlgeschlagen: ${err.message}"
            }
        }
    }

    val importKeepLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            busy = true
            statusMessage = null
            warnings = emptyList()
            runCatching {
                withContext(Dispatchers.IO) {
                    context.contentResolver.openInputStream(uri)?.use { input ->
                        GoogleKeepImporter.importFromZipStream(input, repository, attachmentStore)
                    } ?: error("Google-Takeout-Datei konnte nicht geöffnet werden.")
                }
            }.onSuccess { summary ->
                busy = false
                isError = false
                warnings = summary.warnings
                statusMessage = "✓ Google Keep Import: ${summary.importedNotes} Notizen (${summary.checklistCount} Checklisten), ${summary.importedAttachments} Bilder, ${summary.skippedNotes} bereits vorhanden."
                lanSync.notifyNotesChanged(triggerSync = true, immediate = true)
            }.onFailure { err ->
                busy = false
                isError = true
                statusMessage = "Google-Keep-Import fehlgeschlagen: ${err.message}"
            }
        }
    }

    Scaffold(
        snackbarHost = { SnackbarHost(snackbarHostState) },
        topBar = {
            TopAppBar(
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Zurück")
                    }
                },
                title = { Text("Backup & Google-Keep-Import") }
            )
        }
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .verticalScroll(rememberScrollState())
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Card(
                shape = RoundedCornerShape(14.dp),
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
            ) {
                Column(
                    modifier = Modifier.padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Text("Portables Backup (.zip)", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                    Text(
                        text = "Sichert alle privaten und geteilten Notizen inkl. Checklisten, Farben, Archiv/Papierkorb und Fotos in eine ZIP-Datei (kompatibel mit macOS & iPhone SE).",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Button(
                            enabled = !busy,
                            onClick = {
                                val stamp = SimpleDateFormat("yyyyMMdd-HHmm", Locale.GERMANY).format(Date())
                                exportLauncher.launch("notizensync-backup-$stamp.zip")
                            }
                        ) {
                            Icon(Icons.Default.UploadFile, contentDescription = null, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(6.dp))
                            Text("Exportieren")
                        }
                        OutlinedButton(
                            enabled = !busy,
                            onClick = { importBackupLauncher.launch(arrayOf("application/zip", "application/octet-stream")) }
                        ) {
                            Icon(Icons.Default.CloudDownload, contentDescription = null, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(6.dp))
                            Text("Importieren")
                        }
                    }
                }
            }

            Card(
                shape = RoundedCornerShape(14.dp),
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
            ) {
                Column(
                    modifier = Modifier.padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Text("Google Keep Takeout-Import", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                    Text(
                        text = "Importiert dein Google-Takeout-ZIP-Archiv inkl. Textnotizen, Checklisten, Farben, Labels, Archiv/Papierkorb und Bildern. Alle importierten Notizen starten als „Privat“.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Button(
                        enabled = !busy,
                        onClick = { importKeepLauncher.launch(arrayOf("application/zip", "application/octet-stream")) }
                    ) {
                        Icon(Icons.Default.FolderZip, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text("Google Keep (.zip) wählen")
                    }
                }
            }

            if (busy) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    CircularProgressIndicator(modifier = Modifier.size(20.dp), strokeWidth = 2.dp)
                    Text("Verarbeite Archiv…", style = MaterialTheme.typography.bodyMedium)
                }
            }

            val msg = statusMessage
            if (msg != null) {
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = if (isError) MaterialTheme.colorScheme.errorContainer else MaterialTheme.colorScheme.secondaryContainer,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(
                        modifier = Modifier.padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Text(
                            text = msg,
                            style = MaterialTheme.typography.bodyMedium,
                            fontWeight = FontWeight.Medium,
                            color = if (isError) MaterialTheme.colorScheme.onErrorContainer else MaterialTheme.colorScheme.onSecondaryContainer
                        )
                        warnings.take(8).forEach { w ->
                            Text(
                                text = "• $w",
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                        if (warnings.size > 8) {
                            Text(
                                text = "… und ${warnings.size - 8} weitere Hinweise",
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    }
                }
            }
            Spacer(Modifier.height(16.dp))
        }
    }
}
