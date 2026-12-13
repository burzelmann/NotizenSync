package de.thomas.notizensync.core

object PrivacyGuard {
    /**
     * Hard privacy boundary:
     * - OWN peers (e.g. Pixel 9 <-> MacBook) sync both private and shared notes.
     * - PARTNER peers (e.g. <-> iPhone SE) ONLY ever sync notes with visibility == SHARED.
     */
    fun canSync(visibility: NoteVisibility, role: PeerRole): Boolean = when (role) {
        PeerRole.OWN -> true
        PeerRole.PARTNER -> visibility == NoteVisibility.SHARED
    }

    fun filterSyncable(notes: List<NoteRecord>, role: PeerRole): List<NoteRecord> =
        notes.filter { canSync(it.visibility, role) }
}
