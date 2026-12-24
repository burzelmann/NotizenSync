import NotizenCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#endif

struct NoteEditorView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var note: NoteRecord
    @State private var hasUnsavedChanges = false
    @State private var justSavedFeedback = false
    @State private var suppressSaveOnDisappear = false
    @State private var previewMode = false
    @State private var showCompletedItems = false
    @State private var newTagText = ""
    @State private var newItemText = ""
    @State private var draggingChecklistItemId: String?
    @State private var showHistory = false
    @State private var confirmDowngradeToPrivate = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showFileImporter = false
    @State private var lightboxAttachment: NoteAttachment?
    @State private var attachmentError: String?

    init(note: NoteRecord) {
        _note = State(initialValue: note)
    }

    private var titleBinding: Binding<String> {
        Binding(
            get: { note.title },
            set: { next in
                guard next != note.title else { return }
                note.title = next
                markDirtyOnly()
            }
        )
    }

    private var bodyTextBinding: Binding<String> {
        Binding(
            get: { note.bodyText },
            set: { next in
                guard next != note.bodyText else { return }
                note.bodyText = next
                markDirtyOnly()
            }
        )
    }

    private var sortedActiveChecklist: [ChecklistItem] {
        ChecklistTree.sortedActive(note.checklist)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            colorPaletteBar
            Divider()

            if note.hasUnseenMerge {
                mergeBanner
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TextField("Titel der Notiz…", text: titleBinding)
                        .font(.title.bold())
                        .textFieldStyle(.plain)

                    Text(creatorSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    tagsBar

                    if !note.activeAttachments.isEmpty {
                        attachmentsStrip
                    }

                    if let attachmentError {
                        Text(attachmentError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    if note.type == .text {
                        textEditorSection
                    } else {
                        checklistEditorSection
                    }
                }
                .padding(20)
            }
        }
        .background(
            note.color == .default
                ? Color.clear
                : KeepTheme.cardBackground(for: note.color, scheme: colorScheme).opacity(colorScheme == .dark ? 0.45 : 0.55)
        )
        .onAppear {
            syncFromModel(model.notes)
            model.registerFlushActiveEditor(id: note.id) {
                saveOnFocusLoss(triggerSync: false)
            }
        }
        .onChange(of: model.notes) { _, updatedList in
            syncFromModel(updatedList)
        }
        .onDisappear {
            draggingChecklistItemId = nil
            saveOnFocusLoss(triggerSync: true)
            model.clearFlushActiveEditor(id: note.id)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                saveOnFocusLoss(triggerSync: true)
            }
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            saveOnFocusLoss(triggerSync: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            saveOnFocusLoss(triggerSync: false)
        }
        #endif
        .onDrop(of: [.image, .fileURL], isTargeted: nil) { providers in
            handleDroppedProviders(providers)
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                do {
                    if let data = try await newItem.loadTransferable(type: Data.self) {
                        importAndAttachImage(data)
                    }
                } catch {
                    attachmentError = error.localizedDescription
                }
                selectedPhotoItem = nil
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.image],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                for url in urls {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url) {
                        importAndAttachImage(data)
                    }
                }
            case .failure(let err):
                attachmentError = err.localizedDescription
            }
        }
        .sheet(item: $lightboxAttachment) { att in
            AttachmentLightboxSheet(
                attachment: att,
                url: model.attachmentStore.fileUrl(sha256: att.sha256),
                onDelete: {
                    removeAttachment(id: att.id)
                    lightboxAttachment = nil
                }
            )
        }
        .sheet(isPresented: $showHistory) {
            HistoryDiffView(note: note) { restored in
                note = restored
                hasUnsavedChanges = false
                justSavedFeedback = false
                model.reloadNotes()
            }
            .environmentObject(model)
        }
        .alert("Synchronisation mit Partner beenden?", isPresented: $confirmDowngradeToPrivate) {
            Button("Abbrechen", role: .cancel) {}
            Button("Auf Privat stellen") {
                note.visibility = .private
                markDirtyOnly()
            }
        } message: {
            Text("Wenn du diese Notiz wieder auf Privat stellst, wird sie nicht mehr mit dem Partner-Gerät synchronisiert. Deine lokale Kopie bleibt komplett erhalten.")
        }
    }

    private func syncFromModel(_ updatedList: [NoteRecord]) {
        guard !hasUnsavedChanges else { return }
        if let fresh = updatedList.first(where: { $0.id == note.id }), fresh != note {
            note = fresh
        }
    }

    private func markDirtyOnly() {
        hasUnsavedChanges = true
        justSavedFeedback = false
    }

    private func saveOnFocusLoss(triggerSync: Bool = true) {
        guard hasUnsavedChanges, !suppressSaveOnDisappear else { return }
        hasUnsavedChanges = false
        justSavedFeedback = true
        if let saved = model.saveNote(note, triggerSync: triggerSync, immediate: true) {
            note.updatedAt = saved.updatedAt
            note.tags = saved.tags
        }
    }

    private func explicitSave() {
        draggingChecklistItemId = nil
        hasUnsavedChanges = false
        justSavedFeedback = true
        if let saved = model.saveNote(note, triggerSync: false) {
            note.updatedAt = saved.updatedAt
            note.tags = saved.tags
        }
        let visibility = note.visibility
        Task {
            await model.syncAfterExplicitSave(visibility: visibility)
        }
    }

    private var creatorSubtitle: String {
        let date = Date(timeIntervalSince1970: Double(note.createdAt) / 1000.0)
        let formatted = date.formatted(date: .abbreviated, time: .shortened)
        if let creator = note.createdByDeviceName {
            return "Erstellt auf \(creator) · \(formatted)"
        }
        return "Erstellt am \(formatted)"
    }

    private var headerBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    if note.visibility == .private {
                        note.visibility = .shared
                        markDirtyOnly()
                    } else {
                        confirmDowngradeToPrivate = true
                    }
                } label: {
                    Label(
                        note.visibility == .private ? "Privat" : "Geteilt",
                        systemImage: note.visibility == .private ? "lock.fill" : "person.2.fill"
                    )
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(note.visibility == .shared ? Color.green.opacity(0.18) : Color.secondary.opacity(0.15))
                    .foregroundStyle(note.visibility == .shared ? Color.green : Color.primary)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                if hasUnsavedChanges {
                    Button {
                        explicitSave()
                    } label: {
                        Label("Speichern", systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    #if os(macOS)
                    .keyboardShortcut("s", modifiers: .command)
                    #endif
                } else {
                    Button {
                        explicitSave()
                    } label: {
                        Label(justSavedFeedback ? "Gespeichert ✓" : "Speichern", systemImage: "checkmark.circle")
                    }
                    .buttonStyle(.bordered)
                    .foregroundStyle(justSavedFeedback ? .green : .secondary)
                    #if os(macOS)
                    .keyboardShortcut("s", modifiers: .command)
                    #endif
                }

                Button {
                    note.isPinned.toggle()
                    markDirtyOnly()
                } label: {
                    Label(note.isPinned ? "Angepinnt" : "Anpinnen", systemImage: note.isPinned ? "pin.fill" : "pin")
                }
                .buttonStyle(.bordered)

                Button {
                    let nextArchived = !note.isArchived
                    note.isArchived = nextArchived
                    if nextArchived { note.isPinned = false }
                    suppressSaveOnDisappear = true
                    hasUnsavedChanges = false
                    justSavedFeedback = true
                    if let saved = model.saveNote(note, triggerSync: true, immediate: true) {
                        note = saved
                    }
                    model.reloadNotes()
                } label: {
                    Label(note.isArchived ? "Dearchivieren" : "Archiv", systemImage: note.isArchived ? "tray.and.arrow.up" : "archivebox")
                }
                .buttonStyle(.bordered)

                Button {
                    convertNoteType()
                } label: {
                    Label(note.type == .text ? "-> Checkliste" : "-> Text", systemImage: note.type == .text ? "checklist" : "doc.text")
                }
                .buttonStyle(.bordered)

                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    Label("Foto", systemImage: "photo.badge.plus")
                }
                .buttonStyle(.bordered)

                Button {
                    showFileImporter = true
                } label: {
                    Label("Datei", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.bordered)

                Button {
                    showHistory = true
                } label: {
                    Label("Verlauf", systemImage: "clock.arrow.circlepath")
                }
                .buttonStyle(.bordered)

                if note.deletedAt != nil {
                    Button("Wiederherstellen") {
                        suppressSaveOnDisappear = true
                        hasUnsavedChanges = false
                        model.restoreFromTrash(id: note.id)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button(role: .destructive) {
                        suppressSaveOnDisappear = true
                        hasUnsavedChanges = false
                        model.deleteNote(id: note.id)
                    } label: {
                        Label("Papierkorb", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private var colorPaletteBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Text("Farbe:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(NoteColor.allCases, id: \.self) { noteColor in
                    let selected = note.color == noteColor
                    Button {
                        note.color = noteColor
                        markDirtyOnly()
                    } label: {
                        ZStack {
                            Circle()
                                .fill(KeepTheme.swatchColor(for: noteColor, scheme: colorScheme))
                                .frame(width: 22, height: 22)
                                .overlay(
                                    Circle().stroke(
                                        selected ? Color.accentColor : Color.primary.opacity(0.25),
                                        lineWidth: selected ? 2.5 : 1
                                    )
                                )
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .help(KeepTheme.label(for: noteColor))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
        }
    }

    private var attachmentsStrip: some View {
        let _ = model.attachmentRefreshTick
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(note.activeAttachments) { att in
                    let imageUrl = model.attachmentStore.fileUrl(sha256: att.sha256)
                    ZStack(alignment: .topTrailing) {
                        PlatformAttachmentImage(
                            url: imageUrl,
                            contentMode: .fill,
                            fileExists: FileManager.default.fileExists(atPath: imageUrl.path)
                        )
                        .frame(width: 112, height: 112)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(Color.primary.opacity(0.15), lineWidth: 1)
                        )
                        .onTapGesture {
                            lightboxAttachment = att
                        }

                        Button {
                            removeAttachment(id: att.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.body)
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.black.opacity(0.7))
                        }
                        .buttonStyle(.plain)
                        .padding(4)
                    }
                }
            }
        }
    }

    private func importAndAttachImage(_ data: Data) {
        do {
            let att = try model.attachmentStore.importImageData(data)
            attachmentError = nil
            note.attachments.append(att)
            markDirtyOnly()
        } catch {
            attachmentError = error.localizedDescription
        }
    }

    private func removeAttachment(id: String) {
        guard let idx = note.attachments.firstIndex(where: { $0.id == id }) else { return }
        note.attachments[idx].deletedAt = Int64(Date().timeIntervalSince1970 * 1000)
        markDirtyOnly()
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                handled = true
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, err in
                    DispatchQueue.main.async {
                        if let data {
                            importAndAttachImage(data)
                        } else if let err {
                            attachmentError = err.localizedDescription
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    guard let urlData = item as? Data,
                          let url = URL(dataRepresentation: urlData, relativeTo: nil),
                          let data = try? Data(contentsOf: url) else { return }
                    DispatchQueue.main.async {
                        importAndAttachImage(data)
                    }
                }
            }
        }
        return handled
    }

    private func convertNoteType() {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        if note.type == .text {
            let parsedLines: [(text: String, indent: Int)] = note.bodyText
                .components(separatedBy: "\n")
                .compactMap { rawLine in
                    let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                    guard !trimmed.isEmpty else { return nil }
                    let indent = ChecklistTree.indentLevelFromLeadingWhitespace(rawLine)
                    return (trimmed, indent)
                }
            var items = parsedLines.enumerated().map { idx, entry in
                ChecklistItem(
                    text: entry.text,
                    checked: false,
                    sortOrder: (idx + 1) * 10,
                    indentLevel: entry.indent,
                    updatedAt: now
                )
            }
            ChecklistTree.normalizeIndentLevels(&items, now: now)
            note.type = .checklist
            note.checklist = items
            note.bodyText = ""
        } else {
            let active = sortedActiveChecklist
            note.type = .text
            note.bodyText = active.map { item in
                let prefix = String(repeating: "  ", count: item.indentLevel)
                return item.checked ? "\(prefix)✓ \(item.text)" : "\(prefix)\(item.text)"
            }.joined(separator: "\n")
        }
        markDirtyOnly()
    }

    private var mergeBanner: some View {
        HStack {
            Image(systemName: "arrow.triangle.merge")
            Text("Automatisch mit gleichzeitigen Änderungen von \(note.lastMergePeer ?? "einem Gerät") zusammengeführt.")
                .font(.callout)
            Spacer()
            Button("Verlauf") { showHistory = true }
            Button("OK") {
                model.acknowledgeMerge(id: note.id)
                note.hasUnseenMerge = false
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(12)
        .background(Color.orange.opacity(0.16))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .padding([.horizontal, .top], 16)
    }

    private var tagsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(note.tags, id: \.self) { tag in
                    HStack(spacing: 4) {
                        Text("#\(tag)").font(.caption)
                        Button {
                            note.tags.removeAll { $0 == tag }
                            markDirtyOnly()
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 9))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.blue.opacity(0.14))
                    .foregroundStyle(.blue)
                    .clipShape(Capsule())
                }

                TextField("+ Tag (Enter)", text: $newTagText)
                    .textFieldStyle(.plain)
                    .font(.caption)
                    .frame(width: 110)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .overlay(Capsule().strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4])).foregroundStyle(.secondary.opacity(0.5)))
                    .onSubmit {
                        let t = newTagText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !t.isEmpty && !note.tags.contains(t) {
                            note.tags.append(t)
                            markDirtyOnly()
                        }
                        newTagText = ""
                    }
            }
        }
    }

    private var textEditorSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("H2") { appendSnippet("## Überschrift") }
                Button("Fett") { appendSnippet("**Fett**") }
                Button("Liste") { appendSnippet("- Listenpunkt") }
                Button("Zitat") { appendSnippet("> Hinweis") }
                Spacer()
                Button {
                    previewMode.toggle()
                } label: {
                    Label(previewMode ? "Bearbeiten" : "Vorschau", systemImage: "eye")
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.small)

            Divider()

            if previewMode {
                let attributed = (try? AttributedString(
                    markdown: note.bodyText.isEmpty ? "*Noch kein Inhalt*" : note.bodyText,
                    options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
                )) ?? AttributedString(note.bodyText)
                Text(attributed)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextEditor(text: bodyTextBinding)
                    .font(.body)
                    .frame(minHeight: 340)
                    .scrollContentBackground(.hidden)
            }
        }
    }

    private func appendSnippet(_ snippet: String) {
        note.bodyText = note.bodyText.isEmpty ? snippet : "\(note.bodyText)\n\(snippet)"
        markDirtyOnly()
    }

    private var checklistEditorSection: some View {
        let activeItems = sortedActiveChecklist
        let openItems = activeItems.filter { !$0.checked }
        let doneItems = activeItems.filter(\.checked)
        let draggedSubtreeIds: Set<String> = {
            guard let dragId = draggingChecklistItemId,
                  let dragIdx = openItems.firstIndex(where: { $0.id == dragId }) else {
                return []
            }
            let range = ChecklistTree.subtreeRange(in: openItems, startIndex: dragIdx)
            return Set(openItems[range].map(\.id))
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("\(openItems.count) offen · \(doneItems.count) erledigt")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if !doneItems.isEmpty {
                    Button("Alle Häkchen entfernen") {
                        uncheckAllItems()
                    }
                    .controlSize(.small)
                    Button("Erledigte löschen", role: .destructive) {
                        deleteCheckedItems()
                    }
                    .controlSize(.small)
                }
            }

            ForEach(Array(openItems.enumerated()), id: \.element.id) { idx, item in
                checklistRow(
                    item: item,
                    canIndent: ChecklistTree.canIndent(in: openItems, index: idx),
                    canOutdent: ChecklistTree.canOutdent(in: openItems, index: idx),
                    isDraggable: openItems.count > 1,
                    draggedSubtreeIds: draggedSubtreeIds,
                    openItems: openItems
                )
            }

            HStack(spacing: 8) {
                Image(systemName: "plus").foregroundStyle(.secondary)
                TextField("Neuen Punkt hinzufügen (Enter)…", text: $newItemText)
                    .textFieldStyle(.plain)
                    .onSubmit {
                        let trimmed = newItemText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        let maxOrder = (note.activeChecklist.map(\.sortOrder).max() ?? 0) + 10
                        note.checklist.append(ChecklistItem(text: trimmed, checked: false, sortOrder: maxOrder, indentLevel: 0))
                        newItemText = ""
                        markDirtyOnly()
                    }
            }
            .padding(9)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4])).foregroundStyle(.secondary.opacity(0.5)))

            if !doneItems.isEmpty {
                DisclosureGroup(
                    isExpanded: $showCompletedItems,
                    content: {
                        VStack(spacing: 6) {
                            ForEach(doneItems) { item in
                                checklistRow(
                                    item: item,
                                    canIndent: false,
                                    canOutdent: false,
                                    isDraggable: false,
                                    draggedSubtreeIds: [],
                                    openItems: openItems
                                )
                            }
                        }
                        .padding(.top, 6)
                    },
                    label: {
                        Text("\(doneItems.count) erledigte Einträge")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                )
                .padding(.top, 4)
            }
        }
    }

    @ViewBuilder
    private func checklistRow(
        item: ChecklistItem,
        canIndent: Bool,
        canOutdent: Bool,
        isDraggable: Bool,
        draggedSubtreeIds: Set<String>,
        openItems: [ChecklistItem]
    ) -> some View {
        #if os(macOS)
        let indentStep: CGFloat = 22
        #else
        let indentStep: CGFloat = 16
        #endif
        let isBeingDragged = draggedSubtreeIds.contains(item.id)

        let rowContent = HStack(spacing: 6) {
            if item.indentLevel > 0 {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.secondary.opacity(0.28))
                    .frame(width: 2, height: 18)
                    .padding(.trailing, 2)
            }

            if isDraggable {
                Image(systemName: "line.3.horizontal")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.trailing, 2)
                    .help("Ziehen zum Sortieren")
            }

            Button {
                let now = Int64(Date().timeIntervalSince1970 * 1000)
                note.checklist = ChecklistTree.toggleChecked(in: note.checklist, id: item.id, now: now)
                markDirtyOnly()
            } label: {
                Image(systemName: item.checked ? "checkmark.square.fill" : "square")
                    .font(.title3)
                    .foregroundStyle(item.checked ? .blue : .secondary)
            }
            .buttonStyle(.plain)

            TextField("Eintrag…", text: bindingForItemText(id: item.id))
                .textFieldStyle(.plain)
                .strikethrough(item.checked)
                .foregroundStyle(item.checked ? .secondary : .primary)

            if canOutdent {
                Button {
                    adjustOpenItemIndent(openItems: openItems, id: item.id, delta: -1)
                } label: {
                    Image(systemName: "decrease.indent").font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Ausrücken")
            }
            if canIndent {
                Button {
                    adjustOpenItemIndent(openItems: openItems, id: item.id, delta: 1)
                } label: {
                    Image(systemName: "increase.indent").font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Einrücken")
            }

            Button {
                deleteChecklistItem(id: item.id)
            } label: {
                Image(systemName: "xmark").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(8)
        .background(.background.secondary)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isBeingDragged ? Color.accentColor : Color.clear, lineWidth: 1.5)
        )
        .opacity(isBeingDragged ? 0.65 : 1.0)
        .padding(.leading, CGFloat(item.indentLevel) * indentStep)

        if isDraggable {
            rowContent
                .onDrag {
                    draggingChecklistItemId = item.id
                    return NSItemProvider(object: item.id as NSString)
                }
                .onDrop(
                    of: [.text],
                    delegate: ChecklistItemDropDelegate(
                        targetItemId: item.id,
                        draggingItemId: $draggingChecklistItemId,
                        onMove: { fromId, toId in
                            reorderOpenItem(fromId: fromId, toId: toId)
                        }
                    )
                )
        } else {
            rowContent
        }
    }

    private func applyUpdatedOpenItems(_ updatedOpen: [ChecklistItem]) {
        for updated in updatedOpen {
            if let masterIdx = note.checklist.firstIndex(where: { $0.id == updated.id }) {
                note.checklist[masterIdx] = updated
            }
        }
        markDirtyOnly()
    }

    private func adjustOpenItemIndent(openItems: [ChecklistItem], id: String, delta: Int) {
        guard let idx = openItems.firstIndex(where: { $0.id == id }) else { return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let updated = ChecklistTree.adjustIndent(in: openItems, index: idx, delta: delta, now: now)
        applyUpdatedOpenItems(updated)
    }

    private func reorderOpenItem(fromId: String, toId: String) {
        let openItems = sortedActiveChecklist.filter { !$0.checked }
        guard let fromIdx = openItems.firstIndex(where: { $0.id == fromId }),
              let toIdx = openItems.firstIndex(where: { $0.id == toId }),
              fromIdx != toIdx else { return }
        let blockRange = ChecklistTree.subtreeRange(in: openItems, startIndex: fromIdx)
        guard !(toIdx >= blockRange.lowerBound && toIdx < blockRange.upperBound) else { return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        withAnimation(.easeInOut(duration: 0.15)) {
            applyUpdatedOpenItems(ChecklistTree.moveSubtree(in: openItems, fromIndex: fromIdx, toIndex: toIdx, now: now))
        }
    }

    private func deleteChecklistItem(id: String) {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        if let idx = note.checklist.firstIndex(where: { $0.id == id }) {
            note.checklist[idx].deletedAt = now
            note.checklist[idx].updatedAt = now
        }
        var remainingOpen = ChecklistTree.sortedActive(note.checklist).filter { !$0.checked }
        ChecklistTree.normalizeIndentLevels(&remainingOpen, now: now)
        applyUpdatedOpenItems(remainingOpen)
    }

    private func uncheckAllItems() {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        for idx in note.checklist.indices where note.checklist[idx].deletedAt == nil && note.checklist[idx].checked {
            note.checklist[idx].checked = false
            note.checklist[idx].updatedAt = now
        }
        markDirtyOnly()
    }

    private func deleteCheckedItems() {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        for idx in note.checklist.indices where note.checklist[idx].deletedAt == nil && note.checklist[idx].checked {
            note.checklist[idx].deletedAt = now
            note.checklist[idx].updatedAt = now
        }
        markDirtyOnly()
    }

    private func bindingForItemText(id: String) -> Binding<String> {
        Binding(
            get: { note.checklist.first(where: { $0.id == id })?.text ?? "" },
            set: { next in
                mutateItem(id: id) { $0.text = next }
            }
        )
    }

    private func mutateItem(id: String, _ transform: (inout ChecklistItem) -> Void) {
        guard let idx = note.checklist.firstIndex(where: { $0.id == id }) else { return }
        transform(&note.checklist[idx])
        note.checklist[idx].updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
        markDirtyOnly()
    }
}

private struct ChecklistItemDropDelegate: DropDelegate {
    let targetItemId: String
    @Binding var draggingItemId: String?
    let onMove: (String, String) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        draggingItemId != nil
    }

    func dropEntered(info: DropInfo) {
        guard let fromId = draggingItemId, fromId != targetItemId else { return }
        onMove(fromId, targetItemId)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingItemId = nil
        return true
    }
}
