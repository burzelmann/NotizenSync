import NotizenCore
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct PlatformAttachmentImage: View {
    let url: URL
    var contentMode: ContentMode = .fill
    var fileExists: Bool? = nil

    var body: some View {
        let available = fileExists ?? FileManager.default.fileExists(atPath: url.path)
        #if os(macOS)
        if available, let nsImage = NSImage(contentsOf: url) {
            Image(nsImage: nsImage)
                .resizable()
                .aspectRatio(contentMode: contentMode)
        } else {
            placeholder
        }
        #else
        if available, let uiImage = UIImage(contentsOfFile: url.path) {
            Image(uiImage: uiImage)
                .resizable()
                .aspectRatio(contentMode: contentMode)
        } else {
            placeholder
        }
        #endif
    }

    private var placeholder: some View {
        ZStack {
            Color.secondary.opacity(0.14)
            Image(systemName: "photo")
                .foregroundStyle(.secondary)
        }
    }
}

struct AttachmentLightboxSheet: View {
    @Environment(\.dismiss) private var dismiss
    let attachment: NoteAttachment
    let url: URL
    let onDelete: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                PlatformAttachmentImage(url: url, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(12)

                let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(attachment.sizeBytes), countStyle: .file)
                Text("\(attachment.width) × \(attachment.height) px · \(sizeStr) · JPEG")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 8)
            }
            .navigationTitle("Bildanhang")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Schließen") { dismiss() }
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button("Entfernen", role: .destructive) { onDelete() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 640, minHeight: 500)
        #endif
    }
}

enum KeepTheme {
    static func label(for color: NoteColor) -> String {
        switch color {
        case .default: return "Standard"
        case .coral: return "Koralle"
        case .peach: return "Pfirsich"
        case .sand: return "Sand"
        case .sage: return "Salbei"
        case .mint: return "Minze"
        case .fog: return "Nebel"
        case .lavender: return "Lavendel"
        case .blossom: return "Blüte"
        }
    }

    static func cardBackground(for noteColor: NoteColor, scheme: ColorScheme) -> Color {
        switch (noteColor, scheme) {
        case (.default, .light): return Color.white
        case (.default, .dark): return Color(red: 0.13, green: 0.15, blue: 0.19)
        case (.coral, .light): return Color(red: 0.98, green: 0.69, blue: 0.66)
        case (.coral, .dark): return Color(red: 0.44, green: 0.11, blue: 0.17)
        case (.peach, .light): return Color(red: 0.96, green: 0.68, blue: 0.50)
        case (.peach, .dark): return Color(red: 0.41, green: 0.18, blue: 0.09)
        case (.sand, .light): return Color(red: 1.00, green: 0.96, blue: 0.72)
        case (.sand, .dark): return Color(red: 0.44, green: 0.30, blue: 0.05)
        case (.sage, .light): return Color(red: 0.88, green: 0.96, blue: 0.83)
        case (.sage, .dark): return Color(red: 0.15, green: 0.31, blue: 0.23)
        case (.mint, .light): return Color(red: 0.71, green: 0.87, blue: 0.83)
        case (.mint, .dark): return Color(red: 0.06, green: 0.36, blue: 0.34)
        case (.fog, .light): return Color(red: 0.83, green: 0.89, blue: 0.93)
        case (.fog, .dark): return Color(red: 0.14, green: 0.34, blue: 0.43)
        case (.lavender, .light): return Color(red: 0.84, green: 0.76, blue: 0.88)
        case (.lavender, .dark): return Color(red: 0.28, green: 0.19, blue: 0.36)
        case (.blossom, .light): return Color(red: 0.96, green: 0.88, blue: 0.87)
        case (.blossom, .dark): return Color(red: 0.41, green: 0.22, blue: 0.31)
        @unknown default: return Color.clear
        }
    }

    static func cardBorder(for noteColor: NoteColor, scheme: ColorScheme, isSelected: Bool = false) -> Color {
        if isSelected {
            return Color.accentColor
        }
        if noteColor == .default {
            return scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12)
        }
        return scheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.10)
    }

    static func swatchColor(for noteColor: NoteColor, scheme: ColorScheme) -> Color {
        if noteColor == .default {
            return scheme == .dark ? Color(red: 0.20, green: 0.22, blue: 0.27) : Color(red: 0.94, green: 0.95, blue: 0.97)
        }
        return cardBackground(for: noteColor, scheme: scheme)
    }
}
