import Combine
import CoreImage.CIFilterBuiltins
import NotizenCore
import SwiftUI

#if os(macOS)
import AppKit
#else
import AVFoundation
import CoreNFC
import UIKit
#endif

struct PairingView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var lanSync: LanSyncManager
    @Environment(\.dismiss) private var dismiss

    @State private var deviceName = ""
    @State private var roleForQr: PeerRole = .own
    @State private var qrUri = ""
    @State private var expiresAt: Int64 = 0
    @State private var secondsLeft = 300
    @State private var pasteUri = ""
    @State private var manualHost = ""
    @State private var manualPort = "47831"
    @State private var manualPeerId = ""
    @State private var feedback: String?
    @State private var showScanner = false

    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    deviceIdentitySection
                    qrPairingSection
                    pairedPeersSection
                    discoveredUnpairedSection
                    if !lanSync.syncStatus.peers.isEmpty {
                        manualFallbackSection
                    }
                    if let feedback {
                        Text(feedback)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(feedback.hasPrefix("✓") ? .green : .orange)
                    }
                }
                .padding(20)
            }
            .navigationTitle("Geräte koppeln & LAN-Sync")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Schließen") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 700, minHeight: 600)
        #endif
        .onAppear {
            deviceName = lanSync.identity.deviceName
            manualPeerId = lanSync.syncStatus.peers.first?.deviceId ?? ""
            regenerateQr()
        }
        .onChange(of: lanSync.syncStatus.listeningPort) { _, _ in
            regenerateQr()
        }
        .onReceive(timer) { _ in
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            secondsLeft = max(0, Int((expiresAt - nowMs) / 1000))
        }
        #if os(iOS)
        .sheet(isPresented: $showScanner) {
            QRScannerSheet { scanned in
                showScanner = false
                Task { await pairUri(scanned) }
            }
        }
        #endif
    }

    private var deviceIdentitySection: some View {
        #if os(iOS)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Dieses Gerät:")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                TextField("Gerätename", text: $deviceName)
                    .textFieldStyle(.roundedBorder)
                Button("Speichern") {
                    lanSync.setDeviceName(deviceName)
                    regenerateQr()
                    feedback = "✓ Gerätename gespeichert."
                }
            }
            Text("\(lanSync.syncStatus.localIp ?? "LAN"):\(lanSync.syncStatus.listeningPort ?? 47831)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
        }
        #else
        HStack {
            Text("Dieses Gerät:")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField("Gerätename", text: $deviceName)
                .textFieldStyle(.roundedBorder)
            Button("Speichern") {
                lanSync.setDeviceName(deviceName)
                regenerateQr()
                feedback = "✓ Gerätename gespeichert."
            }
            Spacer()
            Text("\(lanSync.syncStatus.localIp ?? "LAN"):\(lanSync.syncStatus.listeningPort ?? 47831)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
        }
        #endif
    }

    private var qrPairingSection: some View {
        Group {
            #if os(iOS)
            VStack(alignment: .leading, spacing: 16) {
                qrCodeBlock
                    .frame(maxWidth: .infinity)
                qrControlsBlock
            }
            #else
            HStack(alignment: .top, spacing: 20) {
                qrCodeBlock
                qrControlsBlock
            }
            #endif
        }
        .padding(14)
        .background(.background.secondary)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var qrCodeBlock: some View {
        VStack(spacing: 8) {
            if let image = generateQrImage(from: qrUri) {
                image
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 210, height: 210)
                    .padding(10)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            Text("Gültig noch \(secondsLeft / 60):\(String(format: "%02d", secondsLeft % 60)) min")
                .font(.caption.bold())
            VStack(spacing: 6) {
                Button {
                    regenerateQr()
                } label: {
                    Label("Neuen QR-Code erzeugen", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)

                Button {
                    copyQrLink()
                } label: {
                    Label("Link kopieren", systemImage: "doc.on.doc")
                }
                .controlSize(.small)
                .disabled(qrUri.isEmpty)
            }
        }
    }

    private var qrControlsBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("1. Rolle für das gekoppelte Gerät").font(.headline)
            Picker("Rolle", selection: $roleForQr) {
                Text("Eigenes Gerät (Privat + Geteilt)").tag(PeerRole.own)
                Text("Partner-Gerät (Nur Geteilt)").tag(PeerRole.partner)
            }
            .pickerStyle(.segmented)
            .onChange(of: roleForQr) { _, _ in
                regenerateQr()
            }

            Text(roleForQr == .own
                 ? "Für dein Google Pixel 9 / MacBook: Synchronisiert private UND geteilte Notizen."
                 : "Für das iPhone SE deiner Frau: Synchronisiert ausschließlich geteilte Notizen.")
                .font(.caption)
                .foregroundStyle(.secondary)

            #if os(iOS)
            Button {
                showScanner = true
            } label: {
                Label("QR-Code mit Kamera scannen", systemImage: "camera")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            #endif

            Text("Oder Kopplungs-Link einfügen").font(.subheadline.bold())
            HStack {
                TextField("notizensync://pair?...", text: $pasteUri)
                    .textFieldStyle(.roundedBorder)
                Button("Koppeln") {
                    let uri = pasteUri
                    pasteUri = ""
                    Task { await pairUri(uri) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(pasteUri.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private var pairedPeersSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Gekoppelte Geräte (\(lanSync.syncStatus.peers.count))").font(.headline)
                Spacer()
                Button {
                    Task { await model.triggerSyncNow() }
                } label: {
                    Label("Alle syncen", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(model.syncingManual || !lanSync.hasOnlineSyncPeer)
            }

            if lanSync.syncStatus.peers.isEmpty {
                Text("Noch kein Gerät gekoppelt. Scanne den QR-Code oben.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(lanSync.syncStatus.peers) { peer in
                    peerRow(peer)
                }
            }
        }
    }

    @ViewBuilder
    private var discoveredUnpairedSection: some View {
        let unpaired = lanSync.syncStatus.discoveredDevices.filter { !$0.isPaired }
        if !unpaired.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Weitere Geräte im WLAN online (\(unpaired.count))")
                    .font(.headline)
                ForEach(unpaired) { dev in
                    HStack(spacing: 12) {
                        Circle()
                            .fill(Color.blue)
                            .frame(width: 9, height: 9)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(dev.name).font(.callout.bold())
                            Text("Online im WLAN · Noch nicht gekoppelt (QR-Code oben scannen)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(10)
                    .background(.background.secondary)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    private var manualFallbackSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Manueller LAN-Fallback (IP:Port)").font(.caption.bold())
            #if os(iOS)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Picker("Gerät", selection: $manualPeerId) {
                        ForEach(lanSync.syncStatus.peers) { peer in
                            Text(peer.name).tag(peer.deviceId)
                        }
                    }
                    Spacer()
                    Button("Verbinden") {
                        triggerManualConnect()
                    }
                }
                HStack {
                    TextField("IP z. B. 192.168.178.107", text: $manualHost)
                        .textFieldStyle(.roundedBorder)
                    TextField("Port", text: $manualPort)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)
                }
            }
            #else
            HStack {
                Picker("Gerät", selection: $manualPeerId) {
                    ForEach(lanSync.syncStatus.peers) { peer in
                        Text(peer.name).tag(peer.deviceId)
                    }
                }
                TextField("IP z. B. 192.168.178.107", text: $manualHost)
                    .textFieldStyle(.roundedBorder)
                TextField("Port", text: $manualPort)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
                Button("Verbinden") {
                    triggerManualConnect()
                }
            }
            #endif
        }
    }

    private func triggerManualConnect() {
        guard !manualPeerId.isEmpty, !manualHost.isEmpty, let p = Int(manualPort) else { return }
        Task {
            let res = await lanSync.syncPeer(deviceId: manualPeerId, overrideHost: manualHost.trimmingCharacters(in: .whitespaces), overridePort: p)
            model.reloadNotes()
            feedback = res.errors.first ?? "✓ Manueller Sync OK (\(res.receivedNotes) empfangen, \(res.sentNotes) gesendet)."
        }
    }

    @ViewBuilder
    private func peerRow(_ peer: SyncPeerStatus) -> some View {
        Group {
            #if os(iOS)
            VStack(alignment: .leading, spacing: 8) {
                peerInfoView(peer)
                HStack(spacing: 12) {
                    peerControlsView(peer)
                }
            }
            #else
            HStack(spacing: 12) {
                peerInfoView(peer)
                Spacer()
                peerControlsView(peer)
            }
            #endif
        }
        .padding(10)
        .background(.background.secondary)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func peerInfoView(_ peer: SyncPeerStatus) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(peer.online ? Color.green : Color.secondary)
                .frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text(peer.name).font(.callout.bold())
                Text(peerSubtitle(peer))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let err = peer.lastError {
                    Text(err).font(.caption2).foregroundStyle(.red)
                }
            }
        }
    }

    @ViewBuilder
    private func peerControlsView(_ peer: SyncPeerStatus) -> some View {
        Picker("Rolle", selection: Binding(
            get: { peer.role },
            set: { newRole in lanSync.setPeerRole(deviceId: peer.deviceId, role: newRole) }
        )) {
            Text("Eigenes Gerät").tag(PeerRole.own)
            Text("Partner").tag(PeerRole.partner)
        }
        #if os(macOS)
        .frame(width: 145)
        #endif

        #if os(iOS)
        Spacer()
        #endif

        Button {
            Task {
                await model.triggerSyncNow(deviceId: peer.deviceId)
                feedback = model.syncFeedback
            }
        } label: {
            Label(peer.syncing ? "Sync…" : "Sync", systemImage: "arrow.triangle.2.circlepath")
        }
        .disabled(peer.syncing || !peer.online)

        Button(role: .destructive) {
            lanSync.removePeer(deviceId: peer.deviceId)
        } label: {
            Image(systemName: "trash")
        }
    }

    private func peerSubtitle(_ peer: SyncPeerStatus) -> String {
        let status = peer.online ? "Online im WLAN" : "Offline"
        var parts = [status]
        if let h = peer.host, let p = peer.port {
            parts.append("\(h):\(p)")
        }
        if let synced = peer.lastSyncedAt {
            let t = Date(timeIntervalSince1970: Double(synced) / 1000.0).formatted(date: .omitted, time: .shortened)
            parts.append("Letzter Sync \(t)")
        }
        return parts.joined(separator: " · ")
    }

    private func regenerateQr() {
        let session = lanSync.createPairingQr(role: roleForQr)
        qrUri = session.uri
        expiresAt = session.expiresAt
    }

    private func copyQrLink() {
        guard !qrUri.isEmpty else { return }
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(qrUri, forType: .string)
        #else
        UIPasteboard.general.string = qrUri
        #endif
        feedback = "✓ Kopplungs-Link in die Zwischenablage kopiert."
    }

    private func pairUri(_ uri: String) async {
        do {
            let res = try await lanSync.pairFromUri(uri, role: roleForQr)
            model.reloadNotes()
            if let err = res.errors.first {
                feedback = err
            } else {
                feedback = "✓ Gerät gekoppelt & synchronisiert (\(res.receivedNotes) empfangen, \(res.sentNotes) gesendet)."
            }
        } catch {
            feedback = error.localizedDescription
        }
    }

    private func generateQrImage(from string: String) -> Image? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        #if os(macOS)
        return Image(nsImage: NSImage(cgImage: cgImage, size: NSSize(width: 210, height: 210)))
        #else
        return Image(uiImage: UIImage(cgImage: cgImage))
        #endif
    }
}

#if os(iOS)
private struct QRScannerSheet: View {
    let onScanned: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            QRScannerRepresentable(onScanned: onScanned)
                .ignoresSafeArea()
                .navigationTitle("QR-Code scannen")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Abbrechen") { dismiss() }
                    }
                }
        }
    }
}

private struct QRScannerRepresentable: UIViewControllerRepresentable {
    let onScanned: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerVC {
        let vc = ScannerVC()
        vc.onScanned = onScanned
        return vc
    }

    func updateUIViewController(_ uiViewController: ScannerVC, context: Context) {}

    final class ScannerVC: UIViewController {
        var onScanned: ((String) -> Void)?
        private let session = AVCaptureSession()
        private let metadataDelegate = MetadataDelegate()

        override func viewDidLoad() {
            super.viewDidLoad()
            metadataDelegate.onScanned = { [weak self] str in
                self?.session.stopRunning()
                self?.onScanned?(str)
            }
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device) else { return }
            if session.canAddInput(input) { session.addInput(input) }
            let output = AVCaptureMetadataOutput()
            if session.canAddOutput(output) {
                session.addOutput(output)
                output.setMetadataObjectsDelegate(metadataDelegate, queue: .main)
                output.metadataObjectTypes = [.qr]
            }
            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.frame = view.bounds
            preview.videoGravity = .resizeAspectFill
            view.layer.addSublayer(preview)
            DispatchQueue.global(qos: .userInitiated).async { [session] in
                session.startRunning()
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if session.isRunning {
                DispatchQueue.global(qos: .userInitiated).async { [session] in
                    session.stopRunning()
                }
            }
        }
    }

    private final class MetadataDelegate: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        var onScanned: ((String) -> Void)?
        private var didEmit = false

        func metadataOutput(
            _ output: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            guard !didEmit,
                  let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let str = obj.stringValue,
                  str.starts(with: "notizensync://pair?") else { return }
            didEmit = true
            onScanned?(str)
        }
    }
}
#endif
