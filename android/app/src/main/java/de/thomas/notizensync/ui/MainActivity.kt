package de.thomas.notizensync.ui

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import de.thomas.notizensync.NotizenApplication

class MainActivity : ComponentActivity() {
    private var pendingPairUri by mutableStateOf<String?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        handlePairIntent(intent)

        val app = application as NotizenApplication
        setContent {
            NotizenSyncTheme {
                val navController = rememberNavController()
                val startDest = if (pendingPairUri != null) "pairing" else "list"

                NavHost(
                    navController = navController,
                    startDestination = startDest
                ) {
                    composable("list") {
                        NotesListScreen(
                            repository = app.repository,
                            peerStore = app.peerStore,
                            attachmentStore = app.attachmentStore,
                            lanSync = app.lanSync,
                            onOpenNote = { noteId ->
                                navController.navigate("editor/$noteId")
                            },
                            onOpenPairing = {
                                navController.navigate("pairing")
                            },
                            onOpenBackup = {
                                navController.navigate("backup")
                            }
                        )
                    }

                    composable(
                        route = "editor/{noteId}",
                        arguments = listOf(navArgument("noteId") { type = NavType.StringType })
                    ) { entry ->
                        val noteId = entry.arguments?.getString("noteId") ?: return@composable
                        NoteEditorScreen(
                            noteId = noteId,
                            repository = app.repository,
                            attachmentStore = app.attachmentStore,
                            lanSync = app.lanSync,
                            appScope = app.appScope,
                            onBack = { navController.popBackStack() },
                            onOpenHistory = { id -> navController.navigate("history/$id") }
                        )
                    }

                    composable(
                        route = "history/{noteId}",
                        arguments = listOf(navArgument("noteId") { type = NavType.StringType })
                    ) { entry ->
                        val noteId = entry.arguments?.getString("noteId") ?: return@composable
                        HistoryScreen(
                            noteId = noteId,
                            repository = app.repository,
                            lanSync = app.lanSync,
                            onBack = { navController.popBackStack() }
                        )
                    }

                    composable("pairing") {
                        PairingScreen(
                            peerStore = app.peerStore,
                            lanSync = app.lanSync,
                            initialPairUri = pendingPairUri,
                            onConsumeInitialUri = { pendingPairUri = null },
                            onBack = { navController.popBackStack() }
                        )
                    }

                    composable("backup") {
                        BackupImportScreen(
                            repository = app.repository,
                            peerStore = app.peerStore,
                            attachmentStore = app.attachmentStore,
                            lanSync = app.lanSync,
                            onBack = { navController.popBackStack() }
                        )
                    }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handlePairIntent(intent)
    }

    override fun onStart() {
        super.onStart()
        (application as NotizenApplication).lanSync.start()
    }

    override fun onStop() {
        (application as NotizenApplication).lanSync.stop()
        super.onStop()
    }

    private fun handlePairIntent(intent: Intent?) {
        val data = intent?.data ?: return
        if (data.scheme == "notizensync" && data.host == "pair") {
            pendingPairUri = data.toString()
        }
    }
}
