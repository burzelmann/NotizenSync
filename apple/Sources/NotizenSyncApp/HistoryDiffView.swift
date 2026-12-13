import NotizenCore
import SwiftUI

struct HistoryDiffView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let note: NoteRecord
    let onRestored: (NoteRecord) -> Void

    @State private var revisions: [NoteRevision] = []
    @State private var selectedRevisionId: String?

    private var selectedRevision: NoteRevision? {
        revisions.first(where: { $0.id == selectedRevisionId }) ?? revisions.first
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                if revisions.isEmpty {
                    ContentUnavailableView(
                        "Noch keine Revisionen",
                        systemImage: "clock",
                        description: Text("Wenn gleichzeitige Änderungen zweier Geräte zusammengeführt werden, erscheint hier automatisch ein Vergleich.")
                    )
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(revisions) { rev in
                                Button {
                                    selectedRevisionId = rev.id
                                } label: {
                                    Text(labelFor(rev))
                                        .font(.caption.weight(.medium))
                                }
                                .buttonStyle(.bordered)
                                .tint(selectedRevision?.id == rev.id ? .blue : .secondary)
                            }
                        }
                    }

                    if let rev = selectedRevision {
                        HStack {
                            Text("Vergleich: − Gewählte Revision vs. + Aktuelle Notiz")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                if let restored = try? model.db.restoreRevision(noteId: note.id, revisionId: rev.id) {
                                    onRestored(restored)
                                    Task { _ = await model.lanSync.syncAllPeers() }
                                    dismiss()
                                }
                            } label: {
                                Label("Diese Version wiederherstellen", systemImage: "arrow.uturn.backward")
                            }
                            .buttonStyle(.borderedProminent)
                        }

                        let diff = HybridMerge.computeLineDiff(
                            before: HybridMerge.snapshotDiffLines(
                                title: rev.titleSnapshot,
                                bodyText: rev.bodySnapshot,
                                checklist: rev.checklistSnapshot
                            ),
                            after: HybridMerge.snapshotDiffLines(
                                title: note.title,
                                bodyText: note.bodyText,
                                checklist: note.activeChecklist
                            )
                        )

                        ScrollView {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(diff) { entry in
                                    Text("\(prefix(entry.kind))\(entry.text.isEmpty ? " " : entry.text)")
                                        .font(.system(.caption, design: .monospaced))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 3)
                                        .background(bgColor(entry.kind))
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .background(.background.secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator, lineWidth: 1))
                    }
                }
            }
            .padding(18)
            .navigationTitle("Hybrid-Merge Verlauf")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Schließen") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 680, minHeight: 480)
        #endif
        .onAppear {
            revisions = (try? model.db.getRevisions(noteId: note.id)) ?? []
            selectedRevisionId = revisions.first(where: { $0.kind == .preMergeLocal })?.id ?? revisions.first?.id
        }
    }

    private func labelFor(_ rev: NoteRevision) -> String {
        let time = Date(timeIntervalSince1970: Double(rev.createdAt) / 1000.0)
            .formatted(date: .omitted, time: .shortened)
        switch rev.kind {
        case .preMergeLocal:
            return "Vor Merge (\(rev.peerName ?? "Peer")) · \(time)"
        case .postMerge:
            return "Nach Merge (\(rev.peerName ?? "Peer")) · \(time)"
        case .manualRestore:
            return "Wiederherstellung · \(time)"
        }
    }

    private func prefix(_ kind: LineDiffEntry.Kind) -> String {
        switch kind {
        case .same: return "  "
        case .added: return "+ "
        case .removed: return "− "
        }
    }

    private func bgColor(_ kind: LineDiffEntry.Kind) -> Color {
        switch kind {
        case .same: return .clear
        case .added: return Color.green.opacity(0.18)
        case .removed: return Color.red.opacity(0.18)
        }
    }
}
