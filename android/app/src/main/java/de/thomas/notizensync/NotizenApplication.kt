package de.thomas.notizensync

import android.app.Application
import de.thomas.notizensync.data.AttachmentStore
import de.thomas.notizensync.data.NotesRepository
import de.thomas.notizensync.data.PeerStore
import de.thomas.notizensync.sync.LanSyncManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob

class NotizenApplication : Application() {
    val appScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    lateinit var repository: NotesRepository
        private set
    lateinit var peerStore: PeerStore
        private set
    lateinit var attachmentStore: AttachmentStore
        private set
    lateinit var lanSync: LanSyncManager
        private set

    override fun onCreate() {
        super.onCreate()
        repository = NotesRepository(this)
        peerStore = PeerStore(this)
        attachmentStore = AttachmentStore.forContext(this)
        lanSync = LanSyncManager(this, repository, peerStore, attachmentStore)
    }
}
