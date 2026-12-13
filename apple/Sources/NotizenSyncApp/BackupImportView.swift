import NotizenCore
import SwiftUI
import UniformTypeIdentifiers

struct ZipBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.zip] }
    var data: Data

    init(data: Data = Data()) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct BackupImportView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var exportDocument: ZipBackupDocument?
    @State private var showExporter = false
    @State private var showBackupImporter = false
    @State private var showKeepImporter = false
    @State private var isWorking = false
    @State private var statusMessage: String?
    @State private var isError = false
    @State private var warnings: [String] = []

    private var defaultBackupFilename: String {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmm"
        return "notizensync-backup-\(df.string(from: Date()))"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    backupSection
                    keepImportSection

                    if isWorking {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Verarbeite Archiv…")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .padding(12)
                    }

                    if let statusMessage {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(statusMessage)
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(isError ? .red : .green)
                            if !warnings.isEmpty {
                                ForEach(Array(warnings.prefix(8).enumerated()), id: \.offset) { _, w in
                                    Text("• \(w)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if warnings.count > 8 {
                                    Text("… und \(warnings.count - 8) weitere Hinweise")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background((isError ? Color.red : Color.green).opacity(0.10))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
                .padding(20)
            }
            .navigationTitle("Backup & Google-Keep-Import")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Schließen") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 460)
        #endif
        .fileExporter(
            isPresented: $showExporter,
            document: exportDocument ?? ZipBackupDocument(),
            contentType: .zip,
            defaultFilename: defaultBackupFilename
        ) { result in
            switch result {
            case .success(let url):
                isError = false
                statusMessage = "✓ Backup gespeichert unter \(url.lastPathComponent)"
                warnings = []
            case .failure(let err):
                isError = true
                statusMessage = "Export fehlgeschlagen: \(err.localizedDescription)"
            }
        }
        .fileImporter(
            isPresented: $showBackupImporter,
            allowedContentTypes: [.zip],
            allowsMultipleSelection: false
        ) { result in
            handleBackupImport(result)
        }
        .fileImporter(
            isPresented: $showKeepImporter,
            allowedContentTypes: [.zip, .folder],
            allowsMultipleSelection: false
        ) { result in
            handleKeepImport(result)
        }
    }

    private var backupSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Portables Backup (.zip)", systemImage: "externaldrive.badge.timemachine")
                .font(.headline)
            Text("Sichert alle privaten und geteilten Notizen inkl. Checklisten, Farben, Archiv/Papierkorb und komprimierter Bilder in ein plattformübergreifendes ZIP-Archiv (macOS, iOS & Android).")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Button {
                    startBackupExport()
                } label: {
                    Label("Backup exportieren (.zip)", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isWorking)

                Button {
                    showBackupImporter = true
                } label: {
                    Label("Backup importieren (.zip)", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
                .disabled(isWorking)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.background.secondary)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var keepImportSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Google Keep Takeout-Import", systemImage: "tray.and.arrow.down.fill")
                .font(.headline)
            Text("Importiert einen Google-Takeout-Export (ZIP-Archiv oder entpackten Keep-Ordner) inkl. Textnotizen, Checklisten, Keep-Farben, Labels, Archiv/Papierkorb und Fotos. Aus Datenschutzgründen starten alle importierten Notizen als „Privat“.")
                .font(.callout)
                .foregroundStyle(.secondary)

            Button {
                showKeepImporter = true
            } label: {
                Label("Google Keep importieren (.zip / Ordner)", systemImage: "doc.zipper")
            }
            .buttonStyle(.borderedProminent)
            .disabled(isWorking)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.background.secondary)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func startBackupExport() {
        isWorking = true
        statusMessage = nil
        warnings = []
        do {
            let result = try BackupArchiveManager.exportBackupZip(
                db: model.db,
                attachmentStore: model.attachmentStore,
                deviceName: model.peerStore.getIdentity().deviceName
            )
            exportDocument = ZipBackupDocument(data: result.data)
            isWorking = false
            showExporter = true
        } catch {
            isWorking = false
            isError = true
            statusMessage = error.localizedDescription
        }
    }

    private func handleBackupImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let err):
            isError = true
            statusMessage = err.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            isWorking = true
            statusMessage = nil
            warnings = []
            Task {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let data = try Data(contentsOf: url)
                    let summary = try BackupArchiveManager.importBackupZip(
                        data,
                        db: model.db,
                        attachmentStore: model.attachmentStore
                    )
                    isWorking = false
                    isError = false
                    warnings = summary.warnings
                    statusMessage = "✓ Backup importiert: \(summary.importedNotes) neu, \(summary.updatedNotes) aktualisiert, \(summary.skippedNotes) unverändert, \(summary.importedAttachments) Bilder."
                    model.triggerPostImportSync()
                } catch {
                    isWorking = false
                    isError = true
                    statusMessage = error.localizedDescription
                }
            }
        }
    }

    private func handleKeepImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let err):
            isError = true
            statusMessage = err.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            isWorking = true
            statusMessage = nil
            warnings = []
            Task {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let summary: ImportSummary
                    if url.hasDirectoryPath {
                        summary = try GoogleKeepImporter.importFromFolderUrl(
                            url,
                            db: model.db,
                            attachmentStore: model.attachmentStore
                        )
                    } else {
                        let data = try Data(contentsOf: url)
                        summary = try GoogleKeepImporter.importFromZipData(
                            data,
                            db: model.db,
                            attachmentStore: model.attachmentStore
                        )
                    }
                    isWorking = false
                    isError = false
                    warnings = summary.warnings
                    statusMessage = "✓ Google Keep Import abgeschlossen: \(summary.importedNotes) Notizen (\(summary.checklistCount) Checklisten), \(summary.importedAttachments) Bilder, \(summary.skippedNotes) bereits vorhanden."
                    model.triggerPostImportSync()
                } catch {
                    isWorking = false
                    isError = true
                    statusMessage = error.localizedDescription
                }
            }
        }
    }
}
