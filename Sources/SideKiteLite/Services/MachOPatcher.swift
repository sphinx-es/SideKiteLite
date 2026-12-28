import Foundation

enum MachOPatcherError: LocalizedError {
    case fileTooSmall
    case unsupportedMagic(UInt32)
    case arm64SliceNotFound
    case notExecutableOrAlreadyDylib(UInt32)
    case noSpaceForLCIdDylib

    var errorDescription: String? {
        switch self {
        case .fileTooSmall: return "Mach-O 二进制文件体积过小或已损坏"
        case .unsupportedMagic(let m): return String(format: "不支持的 Mach-O 魔数: 0x%08X", m)
        case .arm64SliceNotFound: return "Fat 二进制中未找到 ARM64 架构切片"
        case .notExecutableOrAlreadyDylib(let t): return String(format: "目标文件类型非 MH_EXECUTE (当前: 0x%X)", t)
        case .noSpaceForLCIdDylib: return "未找到可用于写入 LC_ID_DYLIB 的 Load Command 空间"
        }
    }
}

struct MachOPatchResult {
    let wasAlreadyDylib: Bool
    let entryOffset: UInt64
    let patchedSliceOffset: Int
}

/// 将 iOS 可执行文件（MH_EXECUTE）转换为可被 dlopen 加载的动态库（MH_DYLIB + LC_ID_DYLIB）
final class MachOPatcher {
    private static let mhMagic64: UInt32 = 0xFEEDFACF
    private static let fatMagic: UInt32 = 0xCAFEBABE
    private static let fatCigam: UInt32 = 0xBEBAFECA
    private static let cpuTypeArm64: UInt32 = 0x0100000C
    private static let mhExecute: UInt32 = 0x2
    private static let mhDylib: UInt32 = 0x6
    private static let lcIdDylib: UInt32 = 0x0D
    private static let lcLoadDylinker: UInt32 = 0x0E
    private static let lcSegment64: UInt32 = 0x19
    private static let lcRpath: UInt32 = 0x8000001C
    private static let lcMain: UInt32 = 0x80000028

    static func patchExecutableToDylib(at binaryURL: URL) throws -> MachOPatchResult {
        var data = try Data(contentsOf: binaryURL)
        guard data.count >= 32 else { throw MachOPatcherError.fileTooSmall }

        let magic = readUInt32(data, at: 0)
        var sliceOffset = 0

        if magic == fatMagic || magic == fatCigam {
            let isBigEndian = (magic == fatCigam)
            let nfatArch = Int(readUInt32(data, at: 4, bigEndian: isBigEndian))
            var foundOffset: Int?
            for i in 0..<nfatArch {
                let archBase = 8 + i * 20
                guard archBase + 20 <= data.count else { break }
                let cpuType = readUInt32(data, at: archBase, bigEndian: isBigEndian)
                if cpuType == cpuTypeArm64 {
                    foundOffset = Int(readUInt32(data, at: archBase + 8, bigEndian: isBigEndian))
                    break
                }
            }
            guard let offset = foundOffset else { throw MachOPatcherError.arm64SliceNotFound }
            sliceOffset = offset
        }

        guard sliceOffset + 32 <= data.count else { throw MachOPatcherError.fileTooSmall }
        let sliceMagic = readUInt32(data, at: sliceOffset)
        guard sliceMagic == mhMagic64 else {
            throw MachOPatcherError.unsupportedMagic(sliceMagic)
        }

        let fileType = readUInt32(data, at: sliceOffset + 12)
        let wasAlreadyDylib = (fileType == mhDylib)
        guard fileType == mhExecute || fileType == mhDylib else {
            throw MachOPatcherError.notExecutableOrAlreadyDylib(fileType)
        }

        // 1. 将 mach_header_64.filetype (offset +0x0C) 修改为 MH_DYLIB (0x6)
        // 并按 LiveContainer LCMachOUtils.m 修正 flags: |= MH_NO_REEXPORTED_DYLIBS (0x100000), &= ~MH_PIE (0x200000)
        writeUInt32(mhDylib, to: &data, at: sliceOffset + 12)
        var mhFlags = readUInt32(data, at: sliceOffset + 24)
        mhFlags |= 0x0010_0000
        mhFlags &= ~0x0020_0000
        writeUInt32(mhFlags, to: &data, at: sliceOffset + 24)

        // 2. 遍历 Load Commands，修正 __PAGEZERO、检查是否已有 LC_ID_DYLIB，并定位 LC_LOAD_DYLINKER
        let ncmds = Int(readUInt32(data, at: sliceOffset + 16))
        var cmdOffset = sliceOffset + 32
        var entryOffset: UInt64 = 0
        var hasIdDylib = false
        var dylinkerOffset: Int?
        var dylinkerSize: Int = 0

        for _ in 0..<ncmds {
            guard cmdOffset + 8 <= data.count else { break }
            let cmd = readUInt32(data, at: cmdOffset)
            let cmdSize = Int(readUInt32(data, at: cmdOffset + 4))
            guard cmdSize >= 8, cmdOffset + cmdSize <= data.count else { break }

            if cmd == lcIdDylib {
                hasIdDylib = true
            } else if cmd == lcLoadDylinker && cmdSize >= 32 {
                dylinkerOffset = cmdOffset
                dylinkerSize = cmdSize
            } else if cmd == lcSegment64 && cmdSize >= 72 {
                let segNameData = data.subdata(in: (cmdOffset + 8)..<(cmdOffset + 24))
                let segName = String(data: segNameData, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\0")) ?? ""
                if segName == "__PAGEZERO" || segName == "__DYLIBZER" {
                    // 按 LiveContainer LCMachOUtils.m 将 __PAGEZERO 缩为单页 (0x4000) 位于 0xFFFFC000
                    let replacement = "__PAGEZERO\0\0\0\0\0\0".data(using: .utf8)!
                    data.replaceSubrange((cmdOffset + 8)..<(cmdOffset + 24), with: replacement)
                    writeUInt64(0x1_0000_0000 - 0x4000, to: &data, at: cmdOffset + 24) // vmaddr
                    writeUInt64(0x4000, to: &data, at: cmdOffset + 32)               // vmsize
                }
            } else if cmd == lcMain && cmdSize >= 24 {
                entryOffset = readUInt64(data, at: cmdOffset + 8)
                // 将 LC_MAIN 原地替换为 LC_RPATH ("@loader_path")，避免 dyld 拒绝含 LC_MAIN 的 MH_DYLIB
                for i in 0..<cmdSize { data[cmdOffset + i] = 0 }
                writeUInt32(lcRpath, to: &data, at: cmdOffset)
                writeUInt32(UInt32(cmdSize), to: &data, at: cmdOffset + 4)
                writeUInt32(12, to: &data, at: cmdOffset + 8)
                let rpathStr = "@loader_path\0".data(using: .utf8)!
                let len = min(rpathStr.count, cmdSize - 12)
                data.replaceSubrange((cmdOffset + 12)..<(cmdOffset + 12 + len), with: rpathStr.prefix(len))
            }

            cmdOffset += cmdSize
        }

        // 3. 若缺少 LC_ID_DYLIB，直接将 LC_LOAD_DYLINKER 原地替换为 LC_ID_DYLIB (0x0D)
        if !hasIdDylib {
            guard let targetOffset = dylinkerOffset, dylinkerSize >= 32 else {
                throw MachOPatcherError.noSpaceForLCIdDylib
            }
            // 清零整段指令
            for i in 0..<dylinkerSize {
                data[targetOffset + i] = 0
            }
            writeUInt32(lcIdDylib, to: &data, at: targetOffset)
            writeUInt32(UInt32(dylinkerSize), to: &data, at: targetOffset + 4)
            writeUInt32(24, to: &data, at: targetOffset + 8)          // name.offset = 24
            writeUInt32(0, to: &data, at: targetOffset + 12)          // timestamp = 0
            writeUInt32(0x00010000, to: &data, at: targetOffset + 16) // current_version = 1.0.0
            writeUInt32(0x00010000, to: &data, at: targetOffset + 20) // compat_version = 1.0.0

            let dylibName = "@rpath/A\0".data(using: .utf8)!
            let maxStrLen = min(dylibName.count, dylinkerSize - 24)
            data.replaceSubrange((targetOffset + 24)..<(targetOffset + 24 + maxStrLen), with: dylibName.prefix(maxStrLen))
        }

        try data.write(to: binaryURL, options: .atomic)
        return MachOPatchResult(wasAlreadyDylib: wasAlreadyDylib, entryOffset: entryOffset, patchedSliceOffset: sliceOffset)
    }

    private static func readUInt32(_ data: Data, at offset: Int, bigEndian: Bool = false) -> UInt32 {
        let b0 = UInt32(data[offset])
        let b1 = UInt32(data[offset + 1])
        let b2 = UInt32(data[offset + 2])
        let b3 = UInt32(data[offset + 3])
        return bigEndian
            ? ((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
            : (b0 | (b1 << 8) | (b2 << 16) | (b3 << 24))
    }

    private static func readUInt64(_ data: Data, at offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32(data, at: offset))
        let hi = UInt64(readUInt32(data, at: offset + 4))
        return lo | (hi << 32)
    }

    private static func writeUInt32(_ value: UInt32, to data: inout Data, at offset: Int) {
        data[offset] = UInt8(value & 0xFF)
        data[offset + 1] = UInt8((value >> 8) & 0xFF)
        data[offset + 2] = UInt8((value >> 16) & 0xFF)
        data[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    private static func writeUInt64(_ value: UInt64, to data: inout Data, at offset: Int) {
        writeUInt32(UInt32(value & 0xFFFFFFFF), to: &data, at: offset)
        writeUInt32(UInt32((value >> 32) & 0xFFFFFFFF), to: &data, at: offset + 4)
    }
}
