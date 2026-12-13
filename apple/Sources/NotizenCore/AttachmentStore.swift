import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum AttachmentError: LocalizedError {
    case invalidImageData
    case compressionFailed
    case hashMismatch

    public var errorDescription: String? {
        switch self {
        case .invalidImageData: return "Die Bilddatei konnte nicht gelesen werden."
        case .compressionFailed: return "Das Bild konnte nicht komprimiert werden."
        case .hashMismatch: return "Anhang-Prüfsumme (SHA-256) stimmt nicht überein."
        }
    }
}

public final class AttachmentStore: @unchecked Sendable {
    public let directory: URL
    private let maxPixelSize = 1600
    private let jpegQuality: Double = 0.80

    public init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.directory = appSupport.appendingPathComponent("NotizenSync/attachments", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    public func fileUrl(sha256: String) -> URL {
        directory.appendingPathComponent("\(Self.sanitizedHash(sha256)).jpg")
    }

    public func hasAttachment(sha256: String) -> Bool {
        FileManager.default.fileExists(atPath: fileUrl(sha256: sha256).path)
    }

    public func readAttachment(sha256: String) -> Data? {
        try? Data(contentsOf: fileUrl(sha256: sha256))
    }

    public func saveRawAttachment(sha256: String, data: Data) throws {
        let computed = Self.sha256Hex(data)
        guard computed == Self.sanitizedHash(sha256) else {
            throw AttachmentError.hashMismatch
        }
        let target = fileUrl(sha256: computed)
        if !FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
        }
    }

    public func importImageData(_ rawData: Data) throws -> NoteAttachment {
        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil) else {
            throw AttachmentError.invalidImageData
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw AttachmentError.invalidImageData
        }

        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw AttachmentError.compressionFailed
        }
        let destOpts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: jpegQuality]
        CGImageDestinationAddImage(dest, cgImage, destOpts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw AttachmentError.compressionFailed
        }

        let jpegData = mutableData as Data
        let hash = Self.sha256Hex(jpegData)
        let target = fileUrl(sha256: hash)
        if !FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try jpegData.write(to: target, options: .atomic)
        }

        return NoteAttachment(
            sha256: hash,
            mimeType: "image/jpeg",
            width: cgImage.width,
            height: cgImage.height,
            sizeBytes: jpegData.count
        )
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func sanitizedHash(_ raw: String) -> String {
        String(raw.lowercased().filter { $0.isHexDigit })
    }
}
