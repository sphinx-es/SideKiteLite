import Foundation
import SwiftUI

/// LiveContainer 容器内应用数据模型
struct ContainerApp: Identifiable, Codable, Hashable {
    let id: UUID
    var bundleID: String
    var displayName: String
    var version: String
    var appFolderRelativePath: String
    var executableName: String
    var isPatchedForDylib: Bool
    var preferJIT: Bool
    var installedAt: Date
    var lastLaunchedAt: Date?
}

/// 内置 LiveContainer 管理器：负责 IPA 解包入容器、Mach-O 头部转换、沙盒隔离与拉起运行
@MainActor
final class LiveContainerManager: ObservableObject {
    @Published var containers: [ContainerApp] = []
    @Published var statusMessage: String = "容器引擎就绪"
    @Published var isProcessing: Bool = false

    private let fm = FileManager.default

    private var baseDir: URL {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("LiveContainers", isDirectory: true)
    }

    private var appsDir: URL {
        baseDir.appendingPathComponent("Apps", isDirectory: true)
    }

    private var dataDir: URL {
        baseDir.appendingPathComponent("Data", isDirectory: true)
    }

    private var stateURL: URL {
        baseDir.appendingPathComponent("livecontainer_state.json")
    }

    init() {
        try? fm.createDirectory(at: appsDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        loadState()
    }

    func installIPAIntoContainer(from sourceURL: URL) throws {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        isProcessing = true
        defer { isProcessing = false }

        let containerID = UUID()
        let extractRoot = appsDir.appendingPathComponent(containerID.uuidString, isDirectory: true)
        let appBundleURL = try IPAExtractor.extractIPA(at: sourceURL, to: extractRoot)

        let infoPlistURL = appBundleURL.appendingPathComponent("Info.plist")
        let plistData = try Data(contentsOf: infoPlistURL)
        guard let info = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any] else {
            throw IPAParserError.invalidInfoPlist
        }

        let bundleID = info["CFBundleIdentifier"] as? String ?? "com.livecontainer.unknown"
        let displayName = (info["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleName"] as? String)
            ?? appBundleURL.deletingPathExtension().lastPathComponent
        let version = info["CFBundleShortVersionString"] as? String ?? "1.0"
        let executableName = info["CFBundleExecutable"] as? String ?? displayName

        let execURL = appBundleURL.appendingPathComponent(executableName)
        let patchResult = try MachOPatcher.patchExecutableToDylib(at: execURL)

        // 创建独立隔离沙盒目录
        let sandboxURL = dataDir.appendingPathComponent(containerID.uuidString, isDirectory: true)
        try fm.createDirectory(at: sandboxURL.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        try fm.createDirectory(at: sandboxURL.appendingPathComponent("Library/Caches"), withIntermediateDirectories: true)
        try fm.createDirectory(at: sandboxURL.appendingPathComponent("tmp"), withIntermediateDirectories: true)

        let relPath = "\(containerID.uuidString)/Payload/\(appBundleURL.lastPathComponent)"
        let item = ContainerApp(
            id: containerID,
            bundleID: bundleID,
            displayName: displayName,
            version: version,
            appFolderRelativePath: relPath,
            executableName: executableName,
            isPatchedForDylib: !patchResult.wasAlreadyDylib || true,
            preferJIT: true,
            installedAt: Date(),
            lastLaunchedAt: nil
        )
        containers.insert(item, at: 0)
        saveState()
        statusMessage = "已将 \(displayName) 装入容器并完成 MH_DYLIB 转换"
    }

    func launchContainer(
        _ app: ContainerApp,
        account: AppleSigningAccount? = nil,
        pairingUDID: String? = nil,
        onTwoFactorRequested: @escaping () -> Void = {}
    ) {
        let appBundleURL = appsDir.appendingPathComponent(app.appFolderRelativePath)
        let sandboxURL = dataDir.appendingPathComponent(app.id.uuidString)
        let execURL = appBundleURL.appendingPathComponent(app.executableName)

        // 自动补齐旧容器缺失的 LC_ID_DYLIB 并确保可执行权限 0755
        _ = try? MachOPatcher.patchExecutableToDylib(at: execURL)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)

        Task {
            var launchBundleURL = appBundleURL
            if let account {
                statusMessage = "正在使用 \(account.appleID) 为容器应用补签..."
                do {
                    let signedPath = try await AppleIDAuthService.shared.signContainerBundle(
                        appBundlePath: appBundleURL.path,
                        udid: pairingUDID,
                        account: account,
                        onTwoFactorRequested: onTwoFactorRequested
                    )
                    let signedURL = URL(fileURLWithPath: signedPath)
                    if fm.fileExists(atPath: signedURL.path),
                       signedURL.standardizedFileURL != appBundleURL.standardizedFileURL {
                        try? fm.removeItem(at: appBundleURL)
                        try fm.copyItem(at: signedURL, to: appBundleURL)
                    }
                    launchBundleURL = appBundleURL
                } catch {
                    statusMessage = "容器补签失败：\(error.localizedDescription)"
                    return
                }
            }

            do {
                try ContainerRuntimeBridge.launchContainer(
                    withAppBundlePath: launchBundleURL.path,
                    executableRelPath: app.executableName,
                    dataSandboxPath: sandboxURL.path,
                    containerID: app.id.uuidString
                )
                if let idx = containers.firstIndex(where: { $0.id == app.id }) {
                    containers[idx].lastLaunchedAt = Date()
                    saveState()
                }
                statusMessage = "容器 \(app.displayName) 已拉起"
            } catch {
                let diag = Self.inspectBinaryHeader(at: execURL)
                statusMessage = "\(error.localizedDescription)\n[Mach-O 诊断: \(diag)]"
            }
        }
    }

    private static func inspectBinaryHeader(at url: URL) -> String {
        guard let fh = try? FileHandle(forReadingFrom: url),
              let head = try? fh.read(upToCount: 32),
              head.count >= 28 else {
            return "无法读取文件头"
        }
        let attrs = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
        let fsize = attrs[.size] as? Int64 ?? -1
        func u32(_ off: Int) -> UInt32 {
            UInt32(head[off]) | (UInt32(head[off+1]) << 8) | (UInt32(head[off+2]) << 16) | (UInt32(head[off+3]) << 24)
        }
        return String(format: "magic=0x%08X type=%u flags=0x%08X size=%lld", u32(0), u32(12), u32(24), fsize)
    }

    func resetContainerData(_ app: ContainerApp) {
        let sandboxURL = dataDir.appendingPathComponent(app.id.uuidString)
        try? fm.removeItem(at: sandboxURL)
        try? fm.createDirectory(at: sandboxURL.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: sandboxURL.appendingPathComponent("Library/Caches"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: sandboxURL.appendingPathComponent("tmp"), withIntermediateDirectories: true)
        UserDefaults.standard.removePersistentDomain(forName: "livecontainer.\(app.id.uuidString)")
        statusMessage = "已清空 \(app.displayName) 的独立沙盒数据"
    }

    func deleteContainer(_ app: ContainerApp) {
        try? fm.removeItem(at: appsDir.appendingPathComponent(app.id.uuidString))
        try? fm.removeItem(at: dataDir.appendingPathComponent(app.id.uuidString))
        UserDefaults.standard.removePersistentDomain(forName: "livecontainer.\(app.id.uuidString)")
        containers.removeAll { $0.id == app.id }
        saveState()
        statusMessage = "已移除容器应用 \(app.displayName)"
    }

    func sandboxPath(for app: ContainerApp) -> String {
        dataDir.appendingPathComponent(app.id.uuidString).path
    }

    private func saveState() {
        if let data = try? JSONEncoder().encode(containers) {
            try? data.write(to: stateURL, options: .atomic)
        }
    }

    private func loadState() {
        guard let data = try? Data(contentsOf: stateURL),
              let decoded = try? JSONDecoder().decode([ContainerApp].self, from: data) else {
            return
        }
        containers = decoded
    }
}
