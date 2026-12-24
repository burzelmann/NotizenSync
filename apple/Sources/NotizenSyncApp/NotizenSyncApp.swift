import Foundation
import NotizenCore
import SwiftUI

#if os(macOS)
import AppKit
#endif

@main
struct NotizenSyncApp: App {
    @StateObject private var appModel = AppModel()

    var body: some Scene {
        WindowGroup("NotizenSync") {
            ContentView()
                .environmentObject(appModel)
                .environmentObject(appModel.lanSync)
                .onAppear {
                    appModel.start()
                    #if os(macOS)
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                    #endif
                }
        }
        #if os(macOS)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Neue Textnotiz") {
                    appModel.createNote(type: .text)
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("Neue Checkliste") {
                    appModel.createNote(type: .checklist)
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            }
        }
        #endif
    }
}

public enum VisibilityFilter: Hashable {
    case all
    case `private`
    case shared
}

public enum NoteViewMode: String, Hashable {
    case grid
    case list
}

@MainActor
final class AppModel: ObservableObject {
    let db: NotesDatabase
    let peerStore: PeerStore
    let attachmentStore: AttachmentStore
    let lanSync: LanSyncManager

    @Published var notes: [NoteRecord] = []
    @Published var tags: [(tag: String, count: Int)] = []
    @Published var selectedNoteId: String?
    @Published var scope: NoteListScope = .active
    @Published var visibilityFilter: VisibilityFilter = .all
    @Published var selectedTag: String?
    @Published var searchQuery: String = ""
    @Published var viewMode: NoteViewMode = .grid
    @Published var syncingManual = false
    @Published var syncFeedback: String?
    @Published var attachmentRefreshTick: Int = 0

    private var debouncedSyncTask: Task<Void, Never>?
    private var syncFeedbackClearTask: Task<Void, Never>?
    private var activeEditorFlush: (id: String, flush: () -> Void)?

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("NotizenSync", isDirectory: true)
        let dbPath = dir.appendingPathComponent("notizensync.sqlite").path
        let peerUrl = dir.appendingPathComponent("peers.json")

        let database = try! NotesDatabase(path: dbPath)
        let store = PeerStore(fallbackUrl: peerUrl)
        let attachments = AttachmentStore(directory: dir.appendingPathComponent("attachments", isDirectory: true))
        try? database.seedWelcomeNotesIfEmpty(creator: store.getIdentity())

        self.db = database
        self.peerStore = store
        self.attachmentStore = attachments
        self.lanSync = LanSyncManager(db: database, peerStore: store, attachmentStore: attachments)
        reloadNotes()
    }

    func start() {
        lanSync.start()
        reloadNotes()
    }

    func reloadNotes() {
        let vis: NoteVisibility? = {
            guard scope == .active else { return nil }
            switch visibilityFilter {
            case .all: return nil
            case .private: return .private
            case .shared: return .shared
            }
        }()
        let filter = NoteFilter(
            visibility: vis,
            tag: scope == .active ? selectedTag : nil,
            search: searchQuery,
            scope: scope
        )
        notes = (try? db.listNotes(filter: filter)) ?? []
        tags = (try? db.listAllTags()) ?? []
        attachmentRefreshTick &+= 1
        if let sel = selectedNoteId, !notes.contains(where: { $0.id == sel }) {
            selectedNoteId = notes.first?.id
        } else if selectedNoteId == nil {
            selectedNoteId = notes.first?.id
        }
    }

    var selectedNote: NoteRecord? {
        guard let selectedNoteId else { return nil }
        return notes.first { $0.id == selectedNoteId }
    }

    func createNote(type: NoteType) {
        scope = .active
        let creator = peerStore.getIdentity()
        let vis: NoteVisibility = visibilityFilter == .shared ? .shared : .private
        if let created = try? db.createNote(type: type, visibility: vis, creator: creator) {
            reloadNotes()
            selectedNoteId = created.id
        }
    }

    @discardableResult
    func saveNote(_ note: NoteRecord, triggerSync: Bool = false, immediate: Bool = false) -> NoteRecord? {
        guard let saved = try? db.saveNote(note) else { return nil }
        if let idx = notes.firstIndex(where: { $0.id == saved.id }) {
            notes[idx] = saved
        } else {
            reloadNotes()
        }
        tags = (try? db.listAllTags()) ?? []
        if triggerSync && (saved.visibility == .shared || peerStore.listPeers().contains(where: { $0.role == .own })) {
            scheduleAutoSync(immediate: immediate)
        }
        return saved
    }

    func syncAfterExplicitSave(visibility: NoteVisibility) async {
        debouncedSyncTask?.cancel()
        guard lanSync.hasOnlineSyncPeer else { return }
        if visibility == .shared || peerStore.listPeers().contains(where: { $0.role == .own }) {
            await triggerSyncNow()
        }
    }

    func saveAndSyncNow(_ note: NoteRecord) async {
        saveNote(note, triggerSync: false)
        await syncAfterExplicitSave(visibility: note.visibility)
    }

    private func scheduleAutoSync(immediate: Bool) {
        debouncedSyncTask?.cancel()
        guard lanSync.hasOnlineSyncPeer else { return }
        debouncedSyncTask = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            }
            guard !Task.isCancelled, let self, self.lanSync.hasOnlineSyncPeer else { return }
            _ = await self.lanSync.syncAllPeers()
        }
    }

    func setArchived(id: String, archived: Bool) {
        _ = try? db.setArchived(id: id, archived: archived)
        reloadNotes()
        scheduleAutoSync(immediate: true)
    }

    func deleteNote(id: String) {
        try? db.deleteNote(id: id)
        reloadNotes()
        scheduleAutoSync(immediate: true)
    }

    func restoreFromTrash(id: String) {
        _ = try? db.restoreFromTrash(id: id)
        reloadNotes()
        scheduleAutoSync(immediate: true)
    }

    func deletePermanently(id: String) {
        try? db.deletePermanently(id: id)
        reloadNotes()
    }

    func emptyTrash() {
        try? db.emptyTrash()
        reloadNotes()
    }

    func acknowledgeMerge(id: String) {
        _ = try? db.acknowledgeMerge(id: id)
        reloadNotes()
    }

    func registerFlushActiveEditor(id: String, flush: @escaping () -> Void) {
        activeEditorFlush = (id, flush)
    }

    func clearFlushActiveEditor(id: String) {
        if activeEditorFlush?.id == id {
            activeEditorFlush = nil
        }
    }

    func dismissSyncFeedback() {
        syncFeedbackClearTask?.cancel()
        syncFeedbackClearTask = nil
        syncFeedback = nil
    }

    func triggerSyncNow(deviceId: String? = nil) async {
        syncFeedbackClearTask?.cancel()
        syncFeedbackClearTask = nil
        if let deviceId {
            guard lanSync.syncStatus.peers.contains(where: { $0.deviceId == deviceId && $0.online }) else {
                syncFeedback = "Gerät ist aktuell nicht im WLAN online."
                return
            }
        } else {
            guard lanSync.hasOnlineSyncPeer else {
                syncFeedback = "Kein sync-fähiges Gerät im WLAN online."
                return
            }
        }
        activeEditorFlush?.flush()
        syncingManual = true
        syncFeedback = nil
        let res = if let deviceId {
            await lanSync.syncPeer(deviceId: deviceId)
        } else {
            await lanSync.syncAllPeers()
        }
        syncingManual = false
        reloadNotes()
        if let firstErr = res.errors.first {
            syncFeedback = firstErr
        } else {
            let msg: String
            if res.sentNotes > 0 || res.receivedNotes > 0 {
                msg = "✓ Sync OK (↑\(res.sentNotes) gesendet, ↓\(res.receivedNotes) empfangen)"
            } else if let recent = lanSync.recentTransferSummary(peerId: deviceId, maxAgeMs: 10_000) {
                msg = "✓ Bereits aktuell (gerade gesynct: ↑\(recent.sentNotes) ↓\(recent.receivedNotes))"
            } else {
                msg = "✓ Alles aktuell"
            }
            syncFeedback = msg
            syncFeedbackClearTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                self?.syncFeedback = nil
                self?.syncFeedbackClearTask = nil
            }
        }
    }

    func triggerPostImportSync() {
        reloadNotes()
        guard lanSync.hasOnlineSyncPeer else { return }
        if peerStore.listPeers().contains(where: { $0.role == .own }) {
            scheduleAutoSync(immediate: true)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showPairing = false
    @State private var showBackupImport = false

    var body: some View {
        RootSplitView(showPairing: $showPairing, showBackupImport: $showBackupImport)
            .onReceive(model.lanSync.$changeTick) { _ in
                model.reloadNotes()
            }
            .onChange(of: model.scope) { _, _ in model.reloadNotes() }
            .onChange(of: model.visibilityFilter) { _, _ in model.reloadNotes() }
            .onChange(of: model.selectedTag) { _, _ in model.reloadNotes() }
            .onChange(of: model.searchQuery) { _, _ in model.reloadNotes() }
            .sheet(isPresented: $showPairing) {
                PairingView()
                    .environmentObject(model)
                    .environmentObject(model.lanSync)
            }
            .sheet(isPresented: $showBackupImport) {
                BackupImportView()
                    .environmentObject(model)
            }
    }
}

struct RootSplitView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var showPairing: Bool
    @Binding var showBackupImport: Bool

    var body: some View {
        #if os(macOS)
        NavigationSplitView {
            SidebarView(showPairing: $showPairing, showBackupImport: $showBackupImport)
                .environmentObject(model.lanSync)
                .navigationSplitViewColumnWidth(min: 220, ideal: 240, max: 270)
        } content: {
            NotesListColumn()
                .navigationSplitViewColumnWidth(min: 330, ideal: 400, max: 520)
        } detail: {
            if let note = model.selectedNote {
                NoteEditorView(note: note)
                    .id(note.id)
            } else {
                ContentUnavailableView(
                    "Keine Notiz ausgewählt",
                    systemImage: "note.text",
                    description: Text("Erstelle eine neue private Notiz oder Checkliste.")
                )
            }
        }
        .frame(minWidth: 1120, minHeight: 680)
        #else
        NavigationStack {
            NotesListColumn(
                showPairingButton: true,
                onOpenPairing: { showPairing = true },
                onOpenBackupImport: { showBackupImport = true }
            )
                .navigationTitle(iosTitle)
                .navigationDestination(for: String.self) { noteId in
                    if let note = model.notes.first(where: { $0.id == noteId }) {
                        NoteEditorView(note: note)
                    }
                }
        }
        #endif
    }

    private var iosTitle: String {
        switch model.scope {
        case .active: return "Notizen"
        case .archived: return "Archiv"
        case .trash: return "Papierkorb"
        }
    }
}

struct SidebarView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var lanSync: LanSyncManager
    @Binding var showPairing: Bool
    @Binding var showBackupImport: Bool

    var body: some View {
        VStack(spacing: 0) {
            List {
                Section("Notizen") {
                    filterButton(title: "Alle Notizen", systemImage: "tray.full", vis: .all)
                    filterButton(title: "Privat (Meine Geräte)", systemImage: "lock", vis: .private)
                    filterButton(title: "Geteilt (Familie)", systemImage: "person.2", vis: .shared)
                }

                Section("Ablage") {
                    scopeButton(title: "Archiv", systemImage: "archivebox", scope: .archived)
                    scopeButton(title: "Papierkorb", systemImage: "trash", scope: .trash)
                    Button {
                        showBackupImport = true
                    } label: {
                        Label("Backup & Import", systemImage: "externaldrive.badge.plus")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if !model.tags.isEmpty {
                    Section("Tags") {
                        ForEach(model.tags, id: \.tag) { item in
                            Button {
                                model.scope = .active
                                model.selectedTag = (model.selectedTag == item.tag) ? nil : item.tag
                            } label: {
                                HStack {
                                    Label("#\(item.tag)", systemImage: "number")
                                    Spacer()
                                    Text("\(item.count)")
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(.quaternary)
                                        .clipShape(Capsule())
                                }
                            }
                            .buttonStyle(.plain)
                            .fontWeight(model.scope == .active && model.selectedTag == item.tag ? .semibold : .regular)
                        }
                    }
                }
            }
            .listStyle(.sidebar)

            LanSyncCard(showPairing: $showPairing)
                .padding(12)
        }
    }

    private func filterButton(title: String, systemImage: String, vis: VisibilityFilter) -> some View {
        let isSelected = model.scope == .active && model.visibilityFilter == vis && model.selectedTag == nil
        return Button {
            model.scope = .active
            model.visibilityFilter = vis
            model.selectedTag = nil
        } label: {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fontWeight(isSelected ? .semibold : .regular)
        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
    }

    private func scopeButton(title: String, systemImage: String, scope: NoteListScope) -> some View {
        let isSelected = model.scope == scope
        return Button {
            model.scope = scope
            model.selectedTag = nil
        } label: {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fontWeight(isSelected ? .semibold : .regular)
        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
    }
}

struct LanSyncCard: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var lanSync: LanSyncManager
    @Binding var showPairing: Bool

    var body: some View {
        let onlinePeers = lanSync.syncStatus.peers.filter(\.online)
        let unpairedOnline = lanSync.syncStatus.discoveredDevices.filter { !$0.isPaired }
        let isSyncing = model.syncingManual || lanSync.syncStatus.state == .syncing

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("LAN-Sync").font(.caption.bold())
                Spacer()
                if isSyncing {
                    Text("Synchronisiert…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if !onlinePeers.isEmpty {
                    HStack(spacing: 4) {
                        Circle().fill(Color.green).frame(width: 6, height: 6)
                        Text("\(onlinePeers.count) online")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.green)
                    }
                } else {
                    Text("Kein Gerät online")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if lanSync.syncStatus.peers.isEmpty && unpairedOnline.isEmpty {
                Text("Noch keine Geräte gekoppelt")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(lanSync.syncStatus.peers) { peer in
                    VStack(alignment: .leading, spacing: 2) {
                        Button {
                            Task { await model.triggerSyncNow(deviceId: peer.deviceId) }
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(peer.online ? Color.green : Color.secondary.opacity(0.45))
                                    .frame(width: 7, height: 7)
                                Text(peer.name)
                                    .font(.caption)
                                    .foregroundStyle(peer.online ? .primary : .secondary)
                                    .lineLimit(1)
                                Spacer()
                                if peer.syncing {
                                    Text("Sync…")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(Color.accentColor)
                                } else {
                                    Text(peer.online ? (peer.role == .own ? "Eigenes" : "Partner") : "Offline")
                                        .font(.system(size: 10))
                                        .foregroundStyle(peer.online ? .primary : .secondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(.quaternary)
                                        .clipShape(Capsule())
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(peer.syncing || !peer.online)

                        if let err = peer.lastError {
                            Text(err)
                                .font(.system(size: 10))
                                .foregroundStyle(.red)
                                .lineLimit(2)
                        }
                    }
                }

                if !unpairedOnline.isEmpty {
                    Divider().padding(.vertical, 2)
                    Text("Im WLAN entdeckt")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach(unpairedOnline) { dev in
                        Button {
                            showPairing = true
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(Color.blue)
                                    .frame(width: 7, height: 7)
                                Text(dev.name)
                                    .font(.caption)
                                    .lineLimit(1)
                                Spacer()
                                Text("Koppeln")
                                    .font(.system(size: 10, weight: .medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.15))
                                    .foregroundStyle(Color.accentColor)
                                    .clipShape(Capsule())
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 6) {
                let hasOnline = !onlinePeers.isEmpty
                Button {
                    Task { await model.triggerSyncNow() }
                } label: {
                    Label(model.syncingManual ? "Sync…" : "Sync", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity)
                }
                .disabled(model.syncingManual || !hasOnline)
                .help(hasOnline ? "Jetzt synchronisieren" : "Kein sync-fähiges Gerät im WLAN online")

                Button {
                    showPairing = true
                } label: {
                    Label("Koppeln", systemImage: "qrcode")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(.background.secondary)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(.separator, lineWidth: 1)
        )
    }
}

struct NotesListColumn: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var lanSync: LanSyncManager
    @Environment(\.colorScheme) private var colorScheme
    var showPairingButton = false
    var onOpenPairing: (() -> Void)?
    var onOpenBackupImport: (() -> Void)?

    private var pinnedNotes: [NoteRecord] { model.notes.filter(\.isPinned) }
    private var regularNotes: [NoteRecord] { model.notes.filter { !$0.isPinned } }

    var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            iosScopeBar
            iosOnlineDevicesBar
            iosSyncFeedbackBanner
                .animation(.easeInOut(duration: 0.2), value: model.syncingManual)
                .animation(.easeInOut(duration: 0.2), value: model.syncFeedback)
            #endif

            if model.scope == .trash {
                trashHeaderBanner
            } else {
                keepQuickCaptureBar
            }

            if model.viewMode == .grid {
                masonryBody
            } else {
                listBody
            }
        }
        .searchable(text: $model.searchQuery, prompt: "Notizen durchsuchen…")
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Button {
                    model.viewMode = (model.viewMode == .grid) ? .list : .grid
                } label: {
                    Image(systemName: model.viewMode == .grid ? "list.bullet" : "square.grid.2x2")
                }
                .help(model.viewMode == .grid ? "Listenansicht" : "Kachelansicht (Keep)")

                if showPairingButton, let onOpenPairing {
                    if let onOpenBackupImport {
                        Button(action: onOpenBackupImport) {
                            Label("Backup", systemImage: "externaldrive.badge.plus")
                        }
                    }
                    let isSyncing = model.syncingManual || lanSync.syncStatus.state == .syncing
                    Button {
                        Task { await model.triggerSyncNow() }
                    } label: {
                        if isSyncing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                    }
                    .disabled(isSyncing || !lanSync.hasOnlineSyncPeer)
                    Button(action: onOpenPairing) {
                        Label("Geräte", systemImage: "qrcode")
                    }
                }
            }
        }
    }

    private var keepQuickCaptureBar: some View {
        HStack(spacing: 8) {
            Button {
                model.createNote(type: .text)
            } label: {
                HStack {
                    Image(systemName: "square.and.pencil")
                    Text("Notiz schreiben…")
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.background.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator, lineWidth: 1))
            }
            .buttonStyle(.plain)

            Button {
                model.createNote(type: .checklist)
            } label: {
                Image(systemName: "checklist")
                    .padding(9)
                    .background(.background.secondary)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("Neue Checkliste")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    #if os(iOS)
    private var iosScopeBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                scopePill("Alle", active: model.scope == .active && model.visibilityFilter == .all && model.selectedTag == nil) {
                    model.scope = .active
                    model.visibilityFilter = .all
                    model.selectedTag = nil
                }
                scopePill("Privat", active: model.scope == .active && model.visibilityFilter == .private) {
                    model.scope = .active
                    model.visibilityFilter = .private
                    model.selectedTag = nil
                }
                scopePill("Geteilt", active: model.scope == .active && model.visibilityFilter == .shared) {
                    model.scope = .active
                    model.visibilityFilter = .shared
                    model.selectedTag = nil
                }
                scopePill("Archiv", active: model.scope == .archived) {
                    model.scope = .archived
                    model.selectedTag = nil
                }
                scopePill("Papierkorb", active: model.scope == .trash) {
                    model.scope = .trash
                    model.selectedTag = nil
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
        }
    }

    private func scopePill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(active ? Color.accentColor : Color.secondary.opacity(0.14))
                .foregroundStyle(active ? Color.white : Color.primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var iosOnlineDevicesBar: some View {
        let onlinePeers = lanSync.syncStatus.peers.filter(\.online)
        let unpairedOnline = lanSync.syncStatus.discoveredDevices.filter { !$0.isPaired }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if onlinePeers.isEmpty && unpairedOnline.isEmpty {
                    Button {
                        onOpenPairing?()
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(Color.secondary.opacity(0.5)).frame(width: 7, height: 7)
                            Text("Kein Gerät im WLAN online")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.10))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    ForEach(onlinePeers) { peer in
                        Button {
                            Task { await model.triggerSyncNow(deviceId: peer.deviceId) }
                        } label: {
                            HStack(spacing: 6) {
                                Circle().fill(Color.green).frame(width: 7, height: 7)
                                Text(peer.syncing ? "\(peer.name) (Sync…)" : peer.name)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.green)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.green.opacity(0.14))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(peer.syncing || !peer.online)
                    }

                    ForEach(unpairedOnline) { dev in
                        Button {
                            onOpenPairing?()
                        } label: {
                            HStack(spacing: 6) {
                                Circle().fill(Color.blue).frame(width: 7, height: 7)
                                Text("\(dev.name) · Koppeln")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(Color.accentColor)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.accentColor.opacity(0.12))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
        }
    }

    @ViewBuilder
    private var iosSyncFeedbackBanner: some View {
        let isSyncing = model.syncingManual || lanSync.syncStatus.state == .syncing
        if isSyncing {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Synchronisiere mit WLAN-Geräten…")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.accentColor.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 12)
            .padding(.top, 6)
        } else if let feedback = model.syncFeedback {
            let isOk = feedback.hasPrefix("✓")
            HStack(spacing: 8) {
                Image(systemName: isOk ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(isOk ? Color.green : Color.orange)
                Text(feedback)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer()
                Button {
                    model.dismissSyncFeedback()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(4)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background((isOk ? Color.green : Color.orange).opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 12)
            .padding(.top, 6)
        }
    }
    #endif

    private var trashHeaderBanner: some View {
        HStack {
            Image(systemName: "trash")
                .foregroundStyle(.secondary)
            Text("Gelöschte Notizen werden nach 30 Tagen endgültig entfernt.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if !model.notes.isEmpty {
                Button("Papierkorb leeren", role: .destructive) {
                    model.emptyTrash()
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.background.secondary)
    }

    private var masonryBody: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if model.notes.isEmpty {
                    emptyStateView
                } else {
                    if !pinnedNotes.isEmpty && model.scope == .active {
                        Text("ANGEPINNT")
                            .font(.caption2.bold())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                        masonryTwoColumns(pinnedNotes)
                    }
                    if !regularNotes.isEmpty {
                        if !pinnedNotes.isEmpty && model.scope == .active {
                            Text("WEITERE NOTIZEN")
                                .font(.caption2.bold())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                                .padding(.top, 4)
                        }
                        masonryTwoColumns(model.scope == .active ? regularNotes : model.notes)
                    }
                }
            }
            .padding(12)
        }
        #if os(iOS)
        .refreshable {
            if lanSync.hasOnlineSyncPeer {
                await model.triggerSyncNow()
            } else {
                model.reloadNotes()
            }
        }
        #endif
    }

    private func masonryTwoColumns(_ items: [NoteRecord]) -> some View {
        let left = items.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
        let right = items.enumerated().filter { $0.offset % 2 == 1 }.map(\.element)

        return HStack(alignment: .top, spacing: 10) {
            LazyVStack(spacing: 10) {
                ForEach(left) { note in
                    noteGridItem(note)
                }
            }
            LazyVStack(spacing: 10) {
                ForEach(right) { note in
                    noteGridItem(note)
                }
            }
        }
    }

    @ViewBuilder
    private func noteGridItem(_ note: NoteRecord) -> some View {
        let isSelected = model.selectedNoteId == note.id
        #if os(iOS)
        NavigationLink(value: note.id) {
            KeepGridCard(note: note, isSelected: false, scope: model.scope)
        }
        .buttonStyle(.plain)
        #else
        KeepGridCard(note: note, isSelected: isSelected, scope: model.scope)
            .contentShape(Rectangle())
            .onTapGesture {
                model.selectedNoteId = note.id
            }
            .contextMenu {
                noteContextMenu(note)
            }
        #endif
    }

    private var listBody: some View {
        List(selection: $model.selectedNoteId) {
            if !pinnedNotes.isEmpty && model.scope == .active {
                Section("Angepinnt") {
                    ForEach(pinnedNotes) { note in
                        noteRowLink(note)
                    }
                }
            }
            Section(pinnedNotes.isEmpty || model.scope != .active ? "Notizen" : "Weitere Notizen") {
                if model.notes.isEmpty {
                    Text("Keine passenden Notizen gefunden.")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                } else {
                    ForEach(model.scope == .active ? regularNotes : model.notes) { note in
                        noteRowLink(note)
                    }
                }
            }
        }
        #if os(iOS)
        .refreshable {
            if lanSync.hasOnlineSyncPeer {
                await model.triggerSyncNow()
            } else {
                model.reloadNotes()
            }
        }
        #endif
    }

    private var emptyStateView: some View {
        VStack(spacing: 8) {
            Image(systemName: model.scope == .trash ? "trash" : (model.scope == .archived ? "archivebox" : "note.text"))
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(model.scope == .trash ? "Papierkorb ist leer" : (model.scope == .archived ? "Archiv ist leer" : "Noch keine Notizen"))
                .font(.headline)
            Text(model.scope == .active ? "Neue Notizen sind standardmäßig privat und erscheinen hier als Kacheln." : "")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    @ViewBuilder
    private func noteContextMenu(_ note: NoteRecord) -> some View {
        if model.scope == .trash {
            Button("Wiederherstellen") { model.restoreFromTrash(id: note.id) }
            Button("Endgültig löschen", role: .destructive) { model.deletePermanently(id: note.id) }
        } else {
            Button(note.isPinned ? "Lösen" : "Anpinnen") {
                var copy = note
                copy.isPinned.toggle()
                model.saveNote(copy, triggerSync: false)
            }
            Button(note.isArchived ? "Aus Archiv holen" : "Archivieren") {
                model.setArchived(id: note.id, archived: !note.isArchived)
            }
            Button("In Papierkorb", role: .destructive) {
                model.deleteNote(id: note.id)
            }
        }
    }

    @ViewBuilder
    private func noteRowLink(_ note: NoteRecord) -> some View {
        #if os(iOS)
        NavigationLink(value: note.id) {
            NoteRowCard(note: note)
        }
        #else
        NoteRowCard(note: note)
            .tag(note.id)
            .contextMenu { noteContextMenu(note) }
        #endif
    }
}

struct KeepGridCard: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    let note: NoteRecord
    let isSelected: Bool
    let scope: NoteListScope

    var body: some View {
        let _ = model.attachmentRefreshTick
        VStack(alignment: .leading, spacing: 8) {
            let activeImages = note.activeAttachments
            if let firstImage = activeImages.first {
                let imageUrl = model.attachmentStore.fileUrl(sha256: firstImage.sha256)
                ZStack(alignment: .bottomTrailing) {
                    PlatformAttachmentImage(
                        url: imageUrl,
                        contentMode: .fill,
                        fileExists: FileManager.default.fileExists(atPath: imageUrl.path)
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: 112)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    if activeImages.count > 1 {
                        Text("+\(activeImages.count - 1)")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.65))
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                            .padding(6)
                    }
                }
            }

            HStack(alignment: .top, spacing: 4) {
                Text(note.title.isEmpty ? "Unbenannte Notiz" : note.title)
                    .font(.subheadline.bold())
                    .lineLimit(2)
                    .foregroundStyle(.primary)
                Spacer(minLength: 2)
                if note.hasUnseenMerge {
                    Circle().fill(.orange).frame(width: 7, height: 7)
                }
                if note.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                }
            }

            if note.type == .checklist {
                let sorted = ChecklistTree.sortedActive(note.checklist)
                let open = sorted.filter { !$0.checked }
                let doneCount = sorted.filter(\.checked).count
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(open.prefix(4)) { item in
                        HStack(spacing: 4) {
                            Image(systemName: "square")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(item.text)
                                .font(.caption)
                                .lineLimit(1)
                                .foregroundStyle(.primary)
                        }
                        .padding(.leading, CGFloat(item.indentLevel) * 12)
                    }
                    if open.count > 4 {
                        Text("+\(open.count - 4) weitere")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if doneCount > 0 {
                        Text("\(doneCount) erledigt")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                let cleaned = note.bodyText
                    .replacingOccurrences(of: "#", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                Text(cleaned.isEmpty ? "Leere Notiz" : cleaned)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(6)
            }

            if !note.tags.isEmpty {
                HStack(spacing: 4) {
                    ForEach(note.tags.prefix(2), id: \.self) { tag in
                        Text("#\(tag)")
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.08))
                            .clipShape(Capsule())
                    }
                }
            }

            HStack(spacing: 4) {
                Image(systemName: note.visibility == .private ? "lock.fill" : "person.2.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(note.visibility == .shared ? .green : .secondary)
                Text(note.visibility == .private ? "Privat" : "Geteilt")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(note.visibility == .shared ? .green : .secondary)
                Spacer()
                if let creator = note.createdByDeviceName {
                    Text(creator)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if scope == .trash {
                HStack(spacing: 6) {
                    Button("Wiederherstellen") {
                        model.restoreFromTrash(id: note.id)
                    }
                    .controlSize(.mini)
                    Button("Löschen", role: .destructive) {
                        model.deletePermanently(id: note.id)
                    }
                    .controlSize(.mini)
                }
                .padding(.top, 2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(KeepTheme.cardBackground(for: note.color, scheme: colorScheme))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(
                    KeepTheme.cardBorder(for: note.color, scheme: colorScheme, isSelected: isSelected),
                    lineWidth: isSelected ? 2 : 1
                )
        )
    }
}

struct NoteRowCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let note: NoteRecord

    private var previewText: String {
        if note.type == .checklist {
            let active = note.activeChecklist
            let done = active.filter(\.checked).count
            let names = active.map(\.text).filter { !$0.isEmpty }.joined(separator: ", ")
            return "\(done)/\(active.count) erledigt" + (names.isEmpty ? "" : " · \(names)")
        }
        let cleaned = note.bodyText.replacingOccurrences(of: "#", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Leere Notiz" : cleaned
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle()
                    .fill(KeepTheme.swatchColor(for: note.color, scheme: colorScheme))
                    .frame(width: 9, height: 9)
                Image(systemName: note.type == .checklist ? "checklist" : "doc.text")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(note.title.isEmpty ? "Unbenannte Notiz" : note.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                if note.hasUnseenMerge {
                    Circle().fill(.orange).frame(width: 8, height: 8)
                }
                if note.isPinned {
                    Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.blue)
                }
            }

            Text(previewText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            HStack(spacing: 6) {
                Label(
                    note.visibility == .private ? "Privat" : "Geteilt",
                    systemImage: note.visibility == .private ? "lock.fill" : "person.2.fill"
                )
                .font(.caption2.weight(.medium))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(note.visibility == .shared ? Color.green.opacity(0.16) : Color.secondary.opacity(0.15))
                .foregroundStyle(note.visibility == .shared ? Color.green : Color.secondary)
                .clipShape(Capsule())

                if let creator = note.createdByDeviceName {
                    Text(creator)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                ForEach(note.tags.prefix(2), id: \.self) { tag in
                    Text("#\(tag)")
                        .font(.caption2)
                        .foregroundStyle(.blue)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 3)
    }
}
