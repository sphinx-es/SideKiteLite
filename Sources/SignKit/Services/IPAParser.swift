import Foundation
import Compression

/// 解析后的 IPA 基础元数据
struct ParsedIPAMetadata {
    let bundleID: String
    let displayName: String
    let version: String
    let buildNumber: String
    let minimumOSVersion: String
    let appFolderName: String
}

enum IPAParserError: LocalizedError {
    case invalidArchive
    case missingInfoPlist
    case invalidInfoPlist
    case decompressionFailed

    var errorDescription: String? {
        switch self {
        case .invalidArchive: return "无效的 IPA 压缩包结构"
        case .missingInfoPlist: return "未在 Payload/*.app 中找到 Info.plist"
        case .invalidInfoPlist: return "Info.plist 解析失败"
        case .decompressionFailed: return "ZIP 条目解压失败"
        }
    }
}

/// 纯 Swift 实现的轻量级 ZIP 中央目录解析器，用于读取 IPA 内的 Info.plist
final class IPAParser {
    private struct CentralDirectoryEntry {
        let fileName: String
        let compressionMethod: UInt16
        let compressedSize: UInt32
        let uncompressedSize: UInt32
        let localHeaderOffset: UInt32
    }

    static func parseMetadata(from ipaURL: URL) throws -> ParsedIPAMetadata {
        let data = try Data(contentsOf: ipaURL, options: .mappedIfSafe)
        let entries = try readCentralDirectory(from: data)

        // 匹配 Payload/<AppName>.app/Info.plist
        guard let infoEntry = entries.first(where: { entry in
            let parts = entry.fileName.split(separator: "/")
            return parts.count == 3
                && parts[0] == "Payload"
                && parts[1].hasSuffix(".app")
                && parts[2] == "Info.plist"
        }) else {
            throw IPAParserError.missingInfoPlist
        }

        let appFolderName = String(infoEntry.fileName.split(separator: "/")[1])
        let plistData = try extractEntryData(infoEntry, from: data)

        guard let plistObj = try PropertyListSerialization.propertyList(
            from: plistData,
            options: [],
            format: nil
        ) as? [String: Any] else {
            throw IPAParserError.invalidInfoPlist
        }

        let bundleID = plistObj["CFBundleIdentifier"] as? String ?? "unknown.bundle.id"
        let displayName = (plistObj["CFBundleDisplayName"] as? String)
            ?? (plistObj["CFBundleName"] as? String)
            ?? appFolderName.replacingOccurrences(of: ".app", with: "")
        let version = plistObj["CFBundleShortVersionString"] as? String ?? "1.0"
        let buildNumber = plistObj["CFBundleVersion"] as? String ?? "1"
        let minOS = plistObj["MinimumOSVersion"] as? String ?? "15.0"

        return ParsedIPAMetadata(
            bundleID: bundleID,
            displayName: displayName,
            version: version,
            buildNumber: buildNumber,
            minimumOSVersion: minOS,
            appFolderName: appFolderName
        )
    }

    private static func readCentralDirectory(from data: Data) throws -> [CentralDirectoryEntry] {
        // 查找 End of Central Directory (0x06054b50)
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
        let cdOffset = Int(readUInt32(data, at: eocd + 16))
        guard cdOffset < data.count else { throw IPAParserError.invalidArchive }

        var cursor = cdOffset
        var result: [CentralDirectoryEntry] = []
        result.reserveCapacity(totalEntries)

        for _ in 0..<totalEntries {
            guard cursor + 46 <= data.count,
                  readUInt32(data, at: cursor) == 0x02014b50 else {
                break
            }
            let method = readUInt16(data, at: cursor + 10)
            let compSize = readUInt32(data, at: cursor + 20)
            let uncompSize = readUInt32(data, at: cursor + 24)
            let nameLen = Int(readUInt16(data, at: cursor + 28))
            let extraLen = Int(readUInt16(data, at: cursor + 30))
            let commentLen = Int(readUInt16(data, at: cursor + 32))
            let localOffset = readUInt32(data, at: cursor + 42)

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= data.count else { break }

            let nameData = data.subdata(in: nameStart..<nameEnd)
            let fileName = String(data: nameData, encoding: .utf8) ?? ""

            result.append(CentralDirectoryEntry(
                fileName: fileName,
                compressionMethod: method,
                compressedSize: compSize,
                uncompressedSize: uncompSize,
                localHeaderOffset: localOffset
            ))
            cursor = nameEnd + extraLen + commentLen
        }
        return result
    }

    private static func extractEntryData(_ entry: CentralDirectoryEntry, from data: Data) throws -> Data {
        let localOffset = Int(entry.localHeaderOffset)
        guard localOffset + 30 <= data.count,
              readUInt32(data, at: localOffset) == 0x04034b50 else {
            throw IPAParserError.invalidArchive
        }
        let nameLen = Int(readUInt16(data, at: localOffset + 26))
        let extraLen = Int(readUInt16(data, at: localOffset + 28))
        let payloadStart = localOffset + 30 + nameLen + extraLen
        let payloadEnd = payloadStart + Int(entry.compressedSize)
        guard payloadEnd <= data.count else { throw IPAParserError.invalidArchive }

        let compressed = data.subdata(in: payloadStart..<payloadEnd)
        if entry.compressionMethod == 0 {
            return compressed
        } else if entry.compressionMethod == 8 {
            return try inflateRawDeflate(compressed, expectedSize: Int(entry.uncompressedSize))
        } else {
            throw IPAParserError.decompressionFailed
        }
    }

    private static func inflateRawDeflate(_ data: Data, expectedSize: Int) throws -> Data {
        let capacity = max(expectedSize, 65536)
        var output = Data(count: capacity)
        let decodedSize = output.withUnsafeMutableBytes { dstPtr in
            data.withUnsafeBytes { srcPtr in
                compression_decode_buffer(
                    dstPtr.bindMemory(to: UInt8.self).baseAddress!,
                    capacity,
                    srcPtr.bindMemory(to: UInt8.self).baseAddress!,
                    data.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decodedSize > 0 else { throw IPAParserError.decompressionFailed }
        output.count = decodedSize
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
