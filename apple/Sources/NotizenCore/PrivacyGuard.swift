import Foundation

public enum PrivacyGuard {
    /// Hard privacy boundary:
    /// - `own` peers (e.g. Pixel 9 <-> MacBook) sync both private and shared notes.
    /// - `partner` peers (e.g. <-> iPhone SE) ONLY ever sync notes with visibility == .shared.
    public static func canSync(visibility: NoteVisibility, to role: PeerRole) -> Bool {
        switch role {
        case .own:
            return true
        case .partner:
            return visibility == .shared
        }
    }

    public static func filterSyncable(_ notes: [NoteRecord], for role: PeerRole) -> [NoteRecord] {
        notes.filter { canSync(visibility: $0.visibility, to: role) }
    }
}
