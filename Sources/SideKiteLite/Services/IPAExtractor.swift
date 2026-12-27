import Foundation
import Compression

/// 纯 Swift 实现的 IPA 完整解压器（支持 Stored 0 与 Deflate 8），用于将应用解包至 LiveContainer 沙盒
final class IPAExtractor {
    static func extractIPA(at ipaURL: URL, to destinationDir: URL) throws -> URL {
        let data = try Data(contentsOf: ipaURL, options: .mappedIfSafe)
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationDir.path) {
            try fm.removeItem(at: destinationDir)
        }
        try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)

        let minOffset = max(0, data.count - 65557)
        var eocdOffset: Int?
        for offset in stride(from: data.count - 22, through: minOffset, by: -1) {
            if data[offset] == 0x50 && data[offset + 1] == 0x4b
                && data[offset + 2] == 0x05 && data[offset + 3] == 0x06 {
                eocdOffset = offset
                break
            }
        }
        guard let eocd = eocdOffset else { throw IPAParserError.invalidArchive }

        let totalEntries = Int(readUInt16(data, at: eocd + 10))
        var cursor = Int(readUInt32(data, at: eocd + 16))
        var appBundleURL: URL?

        for _ in 0..<totalEntries {
            guard cursor + 46 <= data.count, readUInt32(data, at: cursor) == 0x02014b50 else { break }
            let method = readUInt16(data, at: cursor + 10)
            let compSize = Int(readUInt32(data, at: cursor + 20))
            let uncompSize = Int(readUInt32(data, at: cursor + 24))
            let nameLen = Int(readUInt16(data, at: cursor + 28))
            let extraLen = Int(readUInt16(data, at: cursor + 30))
            let commentLen = Int(readUInt16(data, at: cursor + 32))
            let localOffset = Int(readUInt32(data, at: cursor + 42))

            let nameEnd = cursor + 46 + nameLen
            guard nameEnd <= data.count else { break }
            let entryName = String(data: data.subdata(in: (cursor + 46)..<nameEnd), encoding: .utf8) ?? ""
            cursor = nameEnd + extraLen + commentLen

            // 防止路径穿越
            guard !entryName.contains(".."), !entryName.isEmpty else { continue }
            let targetURL = destinationDir.appendingPathComponent(entryName)

            if entryName.hasSuffix("/") {
                try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
                let parts = entryName.split(separator: "/")
                if parts.count == 2 && parts[0] == "Payload" && parts[1].hasSuffix(".app") {
                    appBundleURL = targetURL
                }
                continue
            }

            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)

            guard localOffset + 30 <= data.count, readUInt32(data, at: localOffset) == 0x04034b50 else { continue }
            let localNameLen = Int(readUInt16(data, at: localOffset + 26))
            let localExtraLen = Int(readUInt16(data, at: localOffset + 28))
            let payloadStart = localOffset + 30 + localNameLen + localExtraLen
            let payloadEnd = payloadStart + compSize
            guard payloadEnd <= data.count else { continue }

            let compressed = data.subdata(in: payloadStart..<payloadEnd)
            let extracted: Data
            if method == 0 {
                extracted = compressed
            } else if method == 8 {
                extracted = try inflate(compressed, expectedSize: uncompSize)
            } else {
                continue
            }
            try extracted.write(to: targetURL, options: .atomic)

            let parts = entryName.split(separator: "/")
            if parts.count >= 2 && parts[0] == "Payload" && parts[1].hasSuffix(".app") && appBundleURL == nil {
                appBundleURL = destinationDir.appendingPathComponent("Payload").appendingPathComponent(String(parts[1]))
            }
        }

        guard let foundApp = appBundleURL else {
            throw IPAParserError.missingInfoPlist
        }
        return foundApp
    }

    private static func inflate(_ data: Data, expectedSize: Int) throws -> Data {
        if expectedSize == 0 { return Data() }
        let capacity = max(expectedSize, 65536)
        var output = Data(count: capacity)
        let decoded = output.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_decode_buffer(
                    dst.bindMemory(to: UInt8.self).baseAddress!,
                    capacity,
                    src.bindMemory(to: UInt8.self).baseAddress!,
                    data.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decoded > 0 else { throw IPAParserError.decompressionFailed }
        output.count = decoded
        return output
    }

    private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
