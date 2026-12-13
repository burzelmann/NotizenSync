import Compression
import Foundation

public struct ZipEntry: Sendable, Equatable {
    public let path: String
    public let data: Data

    public init(path: String, data: Data) {
        self.path = path
        self.data = data
    }
}

public enum MiniZipError: LocalizedError {
    case invalidArchive
    case unsupportedCompression(UInt16)
    case compressionFailed
    case crcMismatch(String)
    case unsafePath(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArchive:
            return "Ungültige oder beschädigte ZIP-Datei."
        case .unsupportedCompression(let method):
            return "Nicht unterstützte ZIP-Komprimierung (Methode \(method))."
        case .compressionFailed:
            return "ZIP-Komprimierung oder -Entpacken fehlgeschlagen."
        case .crcMismatch(let path):
            return "Prüfsummenfehler (CRC-32) bei Eintrag: \(path)."
        case .unsafePath(let path):
            return "Unsicherer Pfad in ZIP-Archiv abgelehnt: \(path)."
        }
    }
}

public enum MiniZip {
    private static let localHeaderSig: UInt32 = 0x04034b50
    private static let centralHeaderSig: UInt32 = 0x02014b50
    private static let eocdSig: UInt32 = 0x06054b50
    private static let utf8Flag: UInt16 = 0x0800
    private static let methodStored: UInt16 = 0
    private static let methodDeflate: UInt16 = 8

    public static func createArchive(entries: [ZipEntry]) throws -> Data {
        var output = Data()
        var centralDir = Data()

        for entry in entries {
            let cleanPath = try sanitizeEntryPath(entry.path)
            let nameData = Data(cleanPath.utf8)
            let crc = crc32(entry.data)
            let uncompressedSize = UInt32(clamping: entry.data.count)

            let shouldCompress = !cleanPath.lowercased().hasSuffix(".jpg")
                && !cleanPath.lowercased().hasSuffix(".jpeg")
                && !cleanPath.lowercased().hasSuffix(".png")
                && entry.data.count > 64

            let method: UInt16
            let payload: Data
            if shouldCompress, let deflated = try? rawDeflate(entry.data), deflated.count < entry.data.count {
                method = methodDeflate
                payload = deflated
            } else {
                method = methodStored
                payload = entry.data
            }

            let compressedSize = UInt32(clamping: payload.count)
            let localOffset = UInt32(clamping: output.count)

            // Local File Header (30 bytes + filename)
            output.appendLE(localHeaderSig)
            output.appendLE(UInt16(20)) // version needed: 2.0
            output.appendLE(utf8Flag)
            output.appendLE(method)
            output.appendLE(UInt16(0)) // mod time
            output.appendLE(UInt16(0x5421)) // mod date
            output.appendLE(crc)
            output.appendLE(compressedSize)
            output.appendLE(uncompressedSize)
            output.appendLE(UInt16(clamping: nameData.count))
            output.appendLE(UInt16(0)) // extra field length
            output.append(nameData)
            output.append(payload)

            // Central Directory Header (46 bytes + filename)
            centralDir.appendLE(centralHeaderSig)
            centralDir.appendLE(UInt16(0x031e)) // version made by: Unix
            centralDir.appendLE(UInt16(20)) // version needed
            centralDir.appendLE(utf8Flag)
            centralDir.appendLE(method)
            centralDir.appendLE(UInt16(0)) // mod time
            centralDir.appendLE(UInt16(0x5421)) // mod date
            centralDir.appendLE(crc)
            centralDir.appendLE(compressedSize)
            centralDir.appendLE(uncompressedSize)
            centralDir.appendLE(UInt16(clamping: nameData.count))
            centralDir.appendLE(UInt16(0)) // extra len
            centralDir.appendLE(UInt16(0)) // comment len
            centralDir.appendLE(UInt16(0)) // disk number start
            centralDir.appendLE(UInt16(0)) // internal attrs
            centralDir.appendLE(UInt32(0)) // external attrs
            centralDir.appendLE(localOffset)
            centralDir.append(nameData)
        }

        let centralOffset = UInt32(clamping: output.count)
        let centralSize = UInt32(clamping: centralDir.count)
        output.append(centralDir)

        // End of Central Directory (22 bytes)
        output.appendLE(eocdSig)
        output.appendLE(UInt16(0)) // disk number
        output.appendLE(UInt16(0)) // central dir disk
        output.appendLE(UInt16(clamping: entries.count))
        output.appendLE(UInt16(clamping: entries.count))
        output.appendLE(centralSize)
        output.appendLE(centralOffset)
        output.appendLE(UInt16(0)) // comment len

        return output
    }

    public static func extractArchive(_ data: Data) throws -> [ZipEntry] {
        guard data.count >= 22 else { throw MiniZipError.invalidArchive }

        guard let eocdOffset = findEocdOffset(in: data) else {
            throw MiniZipError.invalidArchive
        }
        let totalEntries = Int(data.readUInt16LE(at: eocdOffset + 10))
        let centralOffset = Int(data.readUInt32LE(at: eocdOffset + 16))
        guard centralOffset >= 0, centralOffset <= eocdOffset else {
            throw MiniZipError.invalidArchive
        }

        var cursor = centralOffset
        var entries: [ZipEntry] = []
        entries.reserveCapacity(totalEntries)

        for _ in 0..<totalEntries {
            guard cursor + 46 <= eocdOffset,
                  data.readUInt32LE(at: cursor) == centralHeaderSig else {
                throw MiniZipError.invalidArchive
            }

            let flags = data.readUInt16LE(at: cursor + 8)
            let method = data.readUInt16LE(at: cursor + 10)
            let expectedCrc = data.readUInt32LE(at: cursor + 16)
            let compressedSize = Int(data.readUInt32LE(at: cursor + 20))
            let uncompressedSize = Int(data.readUInt32LE(at: cursor + 24))
            let nameLen = Int(data.readUInt16LE(at: cursor + 28))
            let extraLen = Int(data.readUInt16LE(at: cursor + 30))
            let commentLen = Int(data.readUInt16LE(at: cursor + 32))
            let localOffset = Int(data.readUInt32LE(at: cursor + 42))

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd + extraLen + commentLen <= eocdOffset else {
                throw MiniZipError.invalidArchive
            }

            let nameData = data.subdata(in: nameStart..<nameEnd)
            let rawName = String(data: nameData, encoding: (flags & utf8Flag) != 0 ? .utf8 : .isoLatin1)
                ?? String(decoding: nameData, as: UTF8.self)
            cursor = nameEnd + extraLen + commentLen

            if rawName.hasSuffix("/") || rawName.hasPrefix("__MACOSX/") || rawName.contains("/__MACOSX/") {
                continue
            }

            let safePath = try sanitizeEntryPath(rawName)
            guard !safePath.isEmpty else { continue }

            guard localOffset + 30 <= centralOffset,
                  data.readUInt32LE(at: localOffset) == localHeaderSig else {
                throw MiniZipError.invalidArchive
            }

            let lfhNameLen = Int(data.readUInt16LE(at: localOffset + 26))
            let lfhExtraLen = Int(data.readUInt16LE(at: localOffset + 28))
            let payloadStart = localOffset + 30 + lfhNameLen + lfhExtraLen
            let payloadEnd = payloadStart + compressedSize
            guard payloadStart >= 0, payloadEnd <= centralOffset else {
                throw MiniZipError.invalidArchive
            }

            let compressedPayload = data.subdata(in: payloadStart..<payloadEnd)
            let uncompressed: Data
            switch method {
            case methodStored:
                uncompressed = compressedPayload
            case methodDeflate:
                uncompressed = try rawInflate(compressedPayload, expectedSizeHint: uncompressedSize)
            default:
                throw MiniZipError.unsupportedCompression(method)
            }

            if crc32(uncompressed) != expectedCrc {
                throw MiniZipError.crcMismatch(safePath)
            }
            entries.append(ZipEntry(path: safePath, data: uncompressed))
        }

        return entries
    }

    public static func extractDirectory(_ folderUrl: URL) throws -> [ZipEntry] {
        let fm = FileManager.default
        let resolvedRoot = folderUrl.standardizedFileURL
        guard let enumerator = fm.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw MiniZipError.invalidArchive
        }

        let rootPath = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"
        var entries: [ZipEntry] = []
        for case let fileUrl as URL in enumerator {
            let values = try? fileUrl.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            let stdPath = fileUrl.standardizedFileURL.path
            let relPath: String
            if stdPath.hasPrefix(rootPath) {
                relPath = String(stdPath.dropFirst(rootPath.count))
            } else {
                relPath = fileUrl.lastPathComponent
            }
            if let data = try? Data(contentsOf: fileUrl) {
                entries.append(ZipEntry(path: relPath, data: data))
            }
        }
        return entries
    }

    private static func sanitizeEntryPath(_ raw: String) throws -> String {
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        let trimmed = normalized.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let parts = trimmed.split(separator: "/").map(String.init)
        for part in parts {
            if part == ".." || part == "." {
                throw MiniZipError.unsafePath(raw)
            }
        }
        return parts.joined(separator: "/")
    }

    private static func findEocdOffset(in data: Data) -> Int? {
        let minOffset = max(0, data.count - (22 + 65535))
        var idx = data.count - 22
        while idx >= minOffset {
            if data.readUInt32LE(at: idx) == eocdSig {
                return idx
            }
            idx -= 1
        }
        return nil
    }

    private static func rawDeflate(_ input: Data) throws -> Data {
        try processStream(input, operation: COMPRESSION_STREAM_ENCODE, expectedSizeHint: max(input.count, 1024))
    }

    private static func rawInflate(_ input: Data, expectedSizeHint: Int) throws -> Data {
        try processStream(input, operation: COMPRESSION_STREAM_DECODE, expectedSizeHint: max(expectedSizeHint, input.count * 2, 1024))
    }

    private static func processStream(
        _ input: Data,
        operation: compression_stream_operation,
        expectedSizeHint: Int
    ) throws -> Data {
        let dummy = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummy.deallocate() }
        var stream = compression_stream(
            dst_ptr: dummy,
            dst_size: 0,
            src_ptr: UnsafePointer(dummy),
            src_size: 0,
            state: nil
        )
        let initStatus = compression_stream_init(&stream, operation, COMPRESSION_ZLIB)
        guard initStatus != COMPRESSION_STATUS_ERROR else {
            throw MiniZipError.compressionFailed
        }
        defer { compression_stream_destroy(&stream) }

        let bufferSize = max(4096, min(65536, expectedSizeHint))
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { dstBuffer.deallocate() }

        var result = Data()
        if expectedSizeHint > 0 {
            result.reserveCapacity(expectedSizeHint)
        }

        let flags: Int32 = operation == COMPRESSION_STREAM_ENCODE
            ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue)
            : 0

        return try input.withUnsafeBytes { rawBuf in
            let basePtr = rawBuf.bindMemory(to: UInt8.self).baseAddress
            stream.src_ptr = basePtr ?? UnsafePointer(dummy)
            stream.src_size = rawBuf.count

            while true {
                stream.dst_ptr = dstBuffer
                stream.dst_size = bufferSize

                let status = compression_stream_process(&stream, flags)
                let produced = bufferSize - stream.dst_size
                if produced > 0 {
                    result.append(dstBuffer, count: produced)
                }

                switch status {
                case COMPRESSION_STATUS_OK:
                    continue
                case COMPRESSION_STATUS_END:
                    return result
                default:
                    throw MiniZipError.compressionFailed
                }
            }
        }
    }

    private static let crcTable: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xedb88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    public static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in data {
            let idx = Int((crc ^ UInt32(byte)) & 0xff)
            crc = crcTable[idx] ^ (crc >> 8)
        }
        return crc ^ 0xffffffff
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    func readUInt16LE(at offset: Int) -> UInt16 {
        UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func readUInt32LE(at offset: Int) -> UInt32 {
        UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }
}
