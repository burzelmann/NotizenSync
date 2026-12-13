package de.thomas.notizensync.ui

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Color as AndroidColor
import android.util.Size
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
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
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Lan
import androidx.compose.material.icons.filled.Nfc
import androidx.compose.material.icons.filled.QrCode2
import androidx.compose.material.icons.filled.QrCodeScanner
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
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
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import com.google.zxing.qrcode.QRCodeWriter
import de.thomas.notizensync.core.PeerRole
import de.thomas.notizensync.core.SyncPeerStatus
import de.thomas.notizensync.data.PeerStore
import de.thomas.notizensync.sync.LanSyncManager
import de.thomas.notizensync.sync.NfcPairingHelper
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.util.concurrent.Executors

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PairingScreen(
    peerStore: PeerStore,
    lanSync: LanSyncManager,
    initialPairUri: String? = null,
    onConsumeInitialUri: () -> Unit = {},
    onBack: () -> Unit
) {
    val context = LocalContext.current
    val activity = context as? Activity
    val clipboard = LocalClipboardManager.current
    val scope = rememberCoroutineScope()
    val snackbarHostState = remember { SnackbarHostState() }
    val syncStatus by lanSync.syncStatus.collectAsState()

    var deviceName by remember { mutableStateOf(peerStore.getIdentity().deviceName) }
    val deviceId = remember { peerStore.getIdentity().deviceId }
    var selectedRole by remember { mutableStateOf(PeerRole.PARTNER) }

    var activeQrUri by remember { mutableStateOf<String?>(null) }
    var activeQrExpiresAt by remember { mutableLongStateOf(0L) }
    var remainingSeconds by remember { mutableLongStateOf(0L) }
    var manualUri by remember { mutableStateOf("") }
    var showScanner by remember { mutableStateOf(false) }
    var nfcModeLabel by remember { mutableStateOf<String?>(null) }
    var manualEndpointPeer by remember { mutableStateOf<SyncPeerStatus?>(null) }
    var manualHost by remember { mutableStateOf("") }
    var manualPort by remember { mutableStateOf(LanSyncManager.DEFAULT_SYNC_PORT.toString()) }
    var pairingBusy by remember { mutableStateOf(false) }

    val nfcSupported = remember(activity) { activity != null && NfcPairingHelper.isSupported(activity) }

    LaunchedEffect(initialPairUri) {
        if (!initialPairUri.isNullOrBlank()) {
            manualUri = initialPairUri
            onConsumeInitialUri()
            snackbarHostState.showSnackbar("Kopplungs-Link übernommen. Rolle wählen und koppeln.")
        }
    }

    LaunchedEffect(activeQrExpiresAt) {
        while (activeQrUri != null && activeQrExpiresAt > 0L) {
            val left = ((activeQrExpiresAt - System.currentTimeMillis()) / 1000L).coerceAtLeast(0L)
            remainingSeconds = left
            if (left == 0L) {
                activeQrUri = null
                break
            }
            delay(1000)
        }
    }

    DisposableEffect(activity) {
        onDispose {
            if (activity != null) {
                NfcPairingHelper.disable(activity)
            }
        }
    }

    val cameraPermissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (granted) {
            showScanner = true
        } else {
            scope.launch {
                snackbarHostState.showSnackbar("Kameraberechtigung wird für den QR-Scanner benötigt.")
            }
        }
    }

    fun startQrPairing(uri: String) {
        if (pairingBusy) return
        scope.launch {
            pairingBusy = true
            val res = lanSync.pairFromUri(uri, selectedRole)
            pairingBusy = false
            val msg = if (res.errors.isEmpty()) {
                manualUri = ""
                "Kopplung erfolgreich: ↑${res.sentNotes} ↓${res.receivedNotes}"
            } else {
                res.errors.joinToString("; ")
            }
            snackbarHostState.showSnackbar(msg)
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
                title = { Text("Geräte & Sync") }
            )
        }
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Card(
                shape = RoundedCornerShape(14.dp),
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
            ) {
                Column(
                    modifier = Modifier.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Text("Dieses Gerät", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        OutlinedTextField(
                            value = deviceName,
                            onValueChange = { deviceName = it },
                            label = { Text("Gerätename") },
                            modifier = Modifier.weight(1f),
                            singleLine = true
                        )
                        Button(onClick = {
                            lanSync.setDeviceName(deviceName.trim().ifEmpty { "Pixel 9" })
                            scope.launch { snackbarHostState.showSnackbar("Gerätename gespeichert") }
                        }) {
                            Text("Speichern")
                        }
                    }
                    Text(
                        text = "ID: $deviceId · WLAN: ${syncStatus.localIp ?: "Offline"}:${syncStatus.listeningPort ?: "-"}",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    if (syncStatus.lastError != null) {
                        Text(
                            text = syncStatus.lastError ?: "",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.error
                        )
                    }
                }
            }

            Card(
                shape = RoundedCornerShape(14.dp),
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
            ) {
                Column(
                    modifier = Modifier.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Text("Neues Gerät koppeln", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                    Text("Rolle für das zu koppelnde Gerät:", style = MaterialTheme.typography.labelMedium)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        FilterChip(
                            selected = selectedRole == PeerRole.PARTNER,
                            onClick = { selectedRole = PeerRole.PARTNER },
                            label = { Text("Partner (Nur Geteilt)") }
                        )
                        FilterChip(
                            selected = selectedRole == PeerRole.OWN,
                            onClick = { selectedRole = PeerRole.OWN },
                            label = { Text("Eigenes Gerät (Alles)") }
                        )
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Button(
                            onClick = {
                                val (uri, exp) = lanSync.createPairingQr(selectedRole)
                                activeQrUri = uri
                                activeQrExpiresAt = exp
                            },
                            modifier = Modifier.weight(1f)
                        ) {
                            Icon(Icons.Default.QrCode2, contentDescription = null, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(6.dp))
                            Text("QR erzeugen")
                        }
                        OutlinedButton(
                            onClick = {
                                val hasCam = ContextCompat.checkSelfPermission(
                                    context,
                                    Manifest.permission.CAMERA
                                ) == PackageManager.PERMISSION_GRANTED
                                if (hasCam) {
                                    showScanner = true
                                } else {
                                    cameraPermissionLauncher.launch(Manifest.permission.CAMERA)
                                }
                            },
                            modifier = Modifier.weight(1f)
                        ) {
                            Icon(Icons.Default.QrCodeScanner, contentDescription = null, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(6.dp))
                            Text("QR scannen")
                        }
                    }

                    if (nfcSupported && activity != null) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            OutlinedButton(
                                onClick = {
                                    nfcModeLabel = "NFC-Tag an das Pixel 9 halten (Lesen)..."
                                    NfcPairingHelper.enableReadMode(
                                        activity = activity,
                                        onUri = { uri ->
                                            activity.runOnUiThread {
                                                NfcPairingHelper.disable(activity)
                                                nfcModeLabel = null
                                                startQrPairing(uri)
                                            }
                                        },
                                        onError = { err ->
                                            activity.runOnUiThread {
                                                NfcPairingHelper.disable(activity)
                                                nfcModeLabel = null
                                                scope.launch { snackbarHostState.showSnackbar(err) }
                                            }
                                        }
                                    )
                                },
                                modifier = Modifier.weight(1f)
                            ) {
                                Icon(Icons.Default.Nfc, contentDescription = null, modifier = Modifier.size(18.dp))
                                Spacer(Modifier.width(6.dp))
                                Text("NFC lesen")
                            }

                            if (activeQrUri != null) {
                                OutlinedButton(
                                    onClick = {
                                        val uri = activeQrUri ?: return@OutlinedButton
                                        nfcModeLabel = "NFC-Tag zum Beschreiben anhalten..."
                                        NfcPairingHelper.enableWriteMode(
                                            activity = activity,
                                            uri = uri,
                                            onSuccess = {
                                                activity.runOnUiThread {
                                                    NfcPairingHelper.disable(activity)
                                                    nfcModeLabel = null
                                                    scope.launch {
                                                        snackbarHostState.showSnackbar("NFC-Tag erfolgreich beschrieben")
                                                    }
                                                }
                                            },
                                            onError = { err ->
                                                activity.runOnUiThread {
                                                    NfcPairingHelper.disable(activity)
                                                    nfcModeLabel = null
                                                    scope.launch { snackbarHostState.showSnackbar(err) }
                                                }
                                            }
                                        )
                                    },
                                    modifier = Modifier.weight(1f)
                                ) {
                                    Text("Auf NFC schreiben")
                                }
                            }
                        }
                    }

                    val qrUri = activeQrUri
                    if (qrUri != null) {
                        val bmp = remember(qrUri) { generateQrBitmap(qrUri) }
                        if (bmp != null) {
                            Column(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalAlignment = Alignment.CenterHorizontally
                            ) {
                                Surface(
                                    color = Color.White,
                                    shape = RoundedCornerShape(12.dp),
                                    modifier = Modifier.padding(4.dp)
                                ) {
                                    Image(
                                        bitmap = bmp.asImageBitmap(),
                                        contentDescription = "Kopplungs-QR-Code",
                                        modifier = Modifier
                                            .size(220.dp)
                                            .padding(8.dp)
                                    )
                                }
                                Text(
                                    text = "Gültig noch ${remainingSeconds / 60}:${(remainingSeconds % 60).toString().padStart(2, '0')} · Einmalig scannen genügt",
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                                TextButton(onClick = {
                                    clipboard.setText(AnnotatedString(qrUri))
                                    scope.launch { snackbarHostState.showSnackbar("Kopplungs-Link kopiert") }
                                }) {
                                    Icon(Icons.Default.ContentCopy, contentDescription = null, modifier = Modifier.size(16.dp))
                                    Spacer(Modifier.width(6.dp))
                                    Text("Link kopieren")
                                }
                            }
                        }
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        OutlinedTextField(
                            value = manualUri,
                            onValueChange = { manualUri = it },
                            label = { Text("notizensync://pair?...") },
                            modifier = Modifier.weight(1f),
                            singleLine = true,
                            textStyle = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace)
                        )
                        Button(
                            enabled = manualUri.isNotBlank() && !pairingBusy,
                            onClick = { startQrPairing(manualUri.trim()) }
                        ) {
                            if (pairingBusy) {
                                CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                            } else {
                                Text("Koppeln")
                            }
                        }
                    }
                }
            }

            Text(
                text = "Gekoppelte Geräte (${syncStatus.peers.size})",
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold
            )

            if (syncStatus.peers.isEmpty()) {
                Text(
                    text = "Noch keine Geräte gekoppelt. Erzeuge einen QR-Code auf deinem MacBook oder iPhone SE und scanne ihn hier.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            } else {
                syncStatus.peers.forEach { peer ->
                    Card(
                        shape = RoundedCornerShape(14.dp),
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
                    ) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(14.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(
                                        text = "${if (peer.online) "● " else "○ "}${peer.name}",
                                        style = MaterialTheme.typography.titleSmall,
                                        fontWeight = FontWeight.SemiBold,
                                        color = if (peer.online) SharedEmerald else MaterialTheme.colorScheme.onSurface
                                    )
                                    val statusLabel = if (peer.online) "Online im WLAN" else "Offline"
                                    val endpointPart = peer.host?.let { " · $it:${peer.port ?: "-"}" } ?: ""
                                    val syncedPart = peer.lastSyncedAt?.let { " · Letzter Sync: ${formatTimestamp(it)}" } ?: ""
                                    Text(
                                        text = "$statusLabel$endpointPart$syncedPart",
                                        style = MaterialTheme.typography.labelSmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                }
                                FilterChip(
                                    selected = peer.role == PeerRole.OWN,
                                    onClick = {
                                        val next = if (peer.role == PeerRole.OWN) PeerRole.PARTNER else PeerRole.OWN
                                        lanSync.setPeerRole(peer.deviceId, next)
                                    },
                                    label = {
                                        Text(if (peer.role == PeerRole.OWN) "Eigenes" else "Partner")
                                    }
                                )
                            }

                            if (peer.lastError != null) {
                                Text(
                                    text = peer.lastError,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.error
                                )
                            }

                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Button(
                                    enabled = !peer.syncing && peer.online,
                                    onClick = {
                                        scope.launch {
                                            val res = lanSync.syncPeer(peer.deviceId)
                                            val msg = if (res.errors.isEmpty()) {
                                                "${peer.name}: ↑${res.sentNotes} ↓${res.receivedNotes}"
                                            } else {
                                                res.errors.joinToString("; ")
                                            }
                                            snackbarHostState.showSnackbar(msg)
                                        }
                                    }
                                ) {
                                    if (peer.syncing) {
                                        CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                                    } else {
                                        Icon(Icons.Default.Sync, contentDescription = null, modifier = Modifier.size(16.dp))
                                    }
                                    Spacer(Modifier.width(6.dp))
                                    Text("Sync")
                                }
                                OutlinedButton(onClick = {
                                    manualEndpointPeer = peer
                                    manualHost = peer.host ?: ""
                                    manualPort = (peer.port ?: LanSyncManager.DEFAULT_SYNC_PORT).toString()
                                }) {
                                    Icon(Icons.Default.Lan, contentDescription = null, modifier = Modifier.size(16.dp))
                                    Spacer(Modifier.width(4.dp))
                                    Text("IP/Port")
                                }
                                Spacer(Modifier.weight(1f))
                                IconButton(onClick = { lanSync.removePeer(peer.deviceId) }) {
                                    Icon(Icons.Default.Delete, contentDescription = "Entfernen")
                                }
                            }
                        }
                    }
                }
            }
            val unpairedOnline = syncStatus.discoveredDevices.filter { !it.isPaired }
            if (unpairedOnline.isNotEmpty()) {
                Text(
                    text = "Im WLAN entdeckte Geräte (${unpairedOnline.size})",
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold
                )
                unpairedOnline.forEach { dev ->
                    Card(
                        shape = RoundedCornerShape(14.dp),
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(14.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(9.dp)
                                    .clip(CircleShape)
                                    .background(MaterialTheme.colorScheme.primary)
                            )
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = dev.name,
                                    style = MaterialTheme.typography.titleSmall,
                                    fontWeight = FontWeight.SemiBold
                                )
                                Text(
                                    text = "Online im WLAN" + (dev.host?.let { " · $it:${dev.port ?: "-"}" } ?: "") + " · Noch nicht gekoppelt",
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                        }
                    }
                }
            }
            Spacer(Modifier.height(24.dp))
        }
    }

    if (showScanner) {
        QrScannerDialog(
            onScanned = { scannedUri ->
                showScanner = false
                startQrPairing(scannedUri)
            },
            onDismiss = { showScanner = false }
        )
    }

    if (nfcModeLabel != null) {
        AlertDialog(
            onDismissRequest = {
                if (activity != null) NfcPairingHelper.disable(activity)
                nfcModeLabel = null
            },
            title = { Text("NFC aktiv") },
            text = { Text(nfcModeLabel ?: "") },
            confirmButton = {
                TextButton(onClick = {
                    if (activity != null) NfcPairingHelper.disable(activity)
                    nfcModeLabel = null
                }) {
                    Text("Abbrechen")
                }
            }
        )
    }

    val endpointTarget = manualEndpointPeer
    if (endpointTarget != null) {
        AlertDialog(
            onDismissRequest = { manualEndpointPeer = null },
            title = { Text("IP & Port für ${endpointTarget.name}") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        value = manualHost,
                        onValueChange = { manualHost = it },
                        label = { Text("IP-Adresse (z. B. 192.168.178.x)") },
                        singleLine = true
                    )
                    OutlinedTextField(
                        value = manualPort,
                        onValueChange = { manualPort = it },
                        label = { Text("Port (Standard 47831)") },
                        singleLine = true
                    )
                }
            },
            confirmButton = {
                Button(onClick = {
                    val host = manualHost.trim()
                    val port = manualPort.trim().toIntOrNull() ?: LanSyncManager.DEFAULT_SYNC_PORT
                    manualEndpointPeer = null
                    if (host.isNotEmpty()) {
                        scope.launch {
                            val res = lanSync.syncPeer(endpointTarget.deviceId, host, port)
                            val msg = if (res.errors.isEmpty()) {
                                "${endpointTarget.name}: ↑${res.sentNotes} ↓${res.receivedNotes}"
                            } else {
                                res.errors.joinToString("; ")
                            }
                            snackbarHostState.showSnackbar(msg)
                        }
                    }
                }) {
                    Text("Verbinden & Sync")
                }
            },
            dismissButton = {
                TextButton(onClick = { manualEndpointPeer = null }) {
                    Text("Abbrechen")
                }
            }
        )
    }
}

@Composable
private fun QrScannerDialog(
    onScanned: (String) -> Unit,
    onDismiss: () -> Unit
) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val analyzerExecutor = remember { Executors.newSingleThreadExecutor() }
    val reader = remember {
        QRCodeReader().also {
            // Configure hints per decode below
        }
    }
    var alreadyHandled by remember { mutableStateOf(false) }

    DisposableEffect(Unit) {
        onDispose {
            analyzerExecutor.shutdown()
        }
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("QR-Code scannen") },
        text = {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(280.dp)
            ) {
                AndroidView(
                    factory = { ctx ->
                        val previewView = PreviewView(ctx)
                        val future = ProcessCameraProvider.getInstance(ctx)
                        future.addListener({
                            val provider = future.get()
                            val preview = Preview.Builder().build().also {
                                it.surfaceProvider = previewView.surfaceProvider
                            }
                            val analysis = ImageAnalysis.Builder()
                                .setTargetResolution(Size(1280, 720))
                                .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                                .build()
                            analysis.setAnalyzer(analyzerExecutor) { proxy ->
                                try {
                                    if (!alreadyHandled) {
                                        val buffer = proxy.planes[0].buffer
                                        val bytes = ByteArray(buffer.remaining())
                                        buffer.get(bytes)
                                        val source = PlanarYUVLuminanceSource(
                                            bytes,
                                            proxy.width,
                                            proxy.height,
                                            0,
                                            0,
                                            proxy.width,
                                            proxy.height,
                                            false
                                        )
                                        val bitmap = BinaryBitmap(HybridBinarizer(source))
                                        val hints = mapOf(DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE))
                                        val decoded = reader.decode(bitmap, hints).text
                                        if (decoded.startsWith("notizensync://pair")) {
                                            alreadyHandled = true
                                            ContextCompat.getMainExecutor(ctx).execute {
                                                onScanned(decoded)
                                            }
                                        }
                                    }
                                } catch (_: Exception) {
                                } finally {
                                    reader.reset()
                                    proxy.close()
                                }
                            }
                            try {
                                provider.unbindAll()
                                provider.bindToLifecycle(
                                    lifecycleOwner,
                                    CameraSelector.DEFAULT_BACK_CAMERA,
                                    preview,
                                    analysis
                                )
                            } catch (_: Exception) {
                            }
                        }, ContextCompat.getMainExecutor(ctx))
                        previewView
                    },
                    modifier = Modifier.fillMaxSize()
                )
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) {
                Text("Schließen")
            }
        }
    )
}

private fun generateQrBitmap(content: String, size: Int = 512): Bitmap? {
    return try {
        val matrix = QRCodeWriter().encode(content, BarcodeFormat.QR_CODE, size, size)
        val bmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        for (x in 0 until size) {
            for (y in 0 until size) {
                bmp.setPixel(x, y, if (matrix[x, y]) AndroidColor.BLACK else AndroidColor.WHITE)
            }
        }
        bmp
    } catch (_: Exception) {
        null
    }
}
