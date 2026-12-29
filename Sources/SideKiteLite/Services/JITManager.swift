import Foundation
import UIKit

struct JITCapableApp: Identifiable, Codable, Hashable {
    let name: String
    let bundleID: String
    var id: String { bundleID }

    enum CodingKeys: String, CodingKey {
        case name
        case bundleID = "bundleId"
    }
}

/// 设备调试镜像（DDI）自动获取与真实 idevice JIT 激活管理器
@MainActor
final class JITManager: ObservableObject {
    @Published var jitCapableApps: [JITCapableApp] = []
    @Published var isLoadingApps = false
    @Published var isRunningJIT = false
    @Published var isCheckingDDI = false
    @Published var ddiMounted: Bool?
    @Published var lastJITMessage = "未激活"
    @Published var lastJITSuccess = false

    @Published var hasLocalDDICache = false

    private let ddiFileNames = ["BuildManifest.plist", "Image.dmg.trustcache", "Image.dmg"]
    private let ddiBasePaths = [
        "https://cdn.jsdelivr.net/gh/doronz88/DeveloperDiskImage@main/PersonalizedImages/Xcode_iOS_DDI_Personalized/",
        "https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/main/PersonalizedImages/Xcode_iOS_DDI_Personalized/",
        "https://ghfast.top/https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/main/PersonalizedImages/Xcode_iOS_DDI_Personalized/"
    ]

    var ddiDirectory: URL {
        let base: URL
        if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppConstants.appGroupID) {
            base = groupURL
        } else {
            base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        }
        let dir = base.appendingPathComponent("DDI", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    init() {
        copyBundledDDIIfPresent()
        refreshLocalDDIFiles()
    }

    func refreshLocalDDIFiles() {
        refreshLocalDDICacheState()
    }

    private func copyBundledDDIIfPresent() {
        guard let resURL = Bundle.main.resourceURL else { return }
        let fm = FileManager.default
        let candidateDirs = [
            resURL.appendingPathComponent("DDI", isDirectory: true),
            resURL
        ]
        for fileName in ddiFileNames {
            let destURL = ddiDirectory.appendingPathComponent(fileName)
            if fm.fileExists(atPath: destURL.path) { continue }
            for dir in candidateDirs {
                let srcURL = dir.appendingPathComponent(fileName)
                if fm.fileExists(atPath: srcURL.path) {
                    try? fm.copyItem(at: srcURL, to: destURL)
                    break
                }
            }
        }
    }

    func refreshLocalDDICacheState() {
        let fm = FileManager.default
        hasLocalDDICache = ddiFileNames.allSatisfy {
            fm.fileExists(atPath: ddiDirectory.appendingPathComponent($0).path)
        }
    }

    func fetchJITCapableApps(pairingPath: String) async {
        guard FileManager.default.fileExists(atPath: pairingPath) else {
            jitCapableApps = []
            return
        }
        isLoadingApps = true
        defer { isLoadingApps = false }

        let result: (String?, String?) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var errPtr: UnsafeMutablePointer<CChar>?
                let outPtr = pairingPath.withCString { pairC in
                    sidekite_list_jit_capable_apps(pairC, &errPtr)
                }
                if let outPtr {
                    let json = String(cString: outPtr)
                    sidekite_free_cstr(outPtr)
                    continuation.resume(returning: (json, nil))
                } else {
                    let err = errPtr.map { String(cString: $0) } ?? "获取支持 JIT 应用列表失败"
                    if let errPtr { sidekite_free_cstr(errPtr) }
                    continuation.resume(returning: (nil, err))
                }
            }
        }

        if let json = result.0, let data = json.data(using: .utf8) {
            do {
                let decoded = try JSONDecoder().decode([JITCapableApp].self, from: data)
                let selfBID = Bundle.main.bundleIdentifier ?? ""
                jitCapableApps = decoded.filter { $0.bundleID != selfBID }
                lastJITSuccess = !jitCapableApps.isEmpty
                lastJITMessage = jitCapableApps.isEmpty
                    ? "已连接设备但未发现符合条件的应用"
                    : "已扫描到 \(jitCapableApps.count) 个支持 JIT 的应用"
            } catch {
                lastJITSuccess = false
                lastJITMessage = "解析应用列表失败：\(error.localizedDescription)"
            }
        } else if let err = result.1 {
            lastJITSuccess = false
            lastJITMessage = err
        }
    }

    func checkDDIMounted(pairingPath: String) async -> Bool {
        guard FileManager.default.fileExists(atPath: pairingPath) else {
            ddiMounted = nil
            lastJITMessage = "请先在「工具」页导入免 VPN 直连配对文件"
            lastJITSuccess = false
            return false
        }
        isCheckingDDI = true
        defer { isCheckingDDI = false }

        let result: (Bool, String?) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var errPtr: UnsafeMutablePointer<CChar>?
                let mounted = pairingPath.withCString { pairC in
                    sidekite_check_ddi_mounted(pairC, &errPtr)
                }
                let errStr = errPtr.map { String(cString: $0) }
                if let errPtr { sidekite_free_cstr(errPtr) }
                continuation.resume(returning: (mounted, errStr))
            }
        }

        if let err = result.1 {
            ddiMounted = nil
            lastJITMessage = err
            lastJITSuccess = false
            return false
        } else {
            ddiMounted = result.0
            lastJITSuccess = result.0
            lastJITMessage = result.0
                ? "检测完成：设备已挂载开发者镜像 (DDI)"
                : "检测完成：设备尚未挂载开发者镜像 (DDI)"
            return result.0
        }
    }

    private func ensureDDIFilesDownloaded() async throws {
        refreshLocalDDICacheState()
        if hasLocalDDICache { return }

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 180
        let session = URLSession(configuration: config)

        for fileName in ddiFileNames {
            let destURL = ddiDirectory.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: destURL.path) { continue }

            lastJITMessage = "正在自动下载开发者镜像：\(fileName)..."
            var downloadedData: Data?
            var lastErr: Error?

            for base in ddiBasePaths {
                guard let url = URL(string: base + fileName) else { continue }
                do {
                    let (data, resp) = try await session.data(from: url)
                    if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode), !data.isEmpty {
                        downloadedData = data
                        break
                    }
                } catch {
                    lastErr = error
                }
            }

            guard let data = downloadedData else {
                throw lastErr ?? NSError(domain: "DDI", code: -1, userInfo: [NSLocalizedDescriptionKey: "下载 \(fileName) 失败，请检查网络连接"])
            }
            try data.write(to: destURL, options: .atomic)
        }
        refreshLocalDDICacheState()
    }

    private var bgTaskID: UIBackgroundTaskIdentifier = .invalid

    @discardableResult
    func enableJIT(for bundleID: String, pid targetPID: UInt64 = 0, pairingPath: String) async -> Bool {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || targetPID > 0 else {
            lastJITMessage = "请输入或选择目标 Bundle ID"
            lastJITSuccess = false
            return false
        }
        guard FileManager.default.fileExists(atPath: pairingPath) else {
            lastJITMessage = "请先在「工具」页导入免 VPN 直连配对文件"
            lastJITSuccess = false
            return false
        }

        if bgTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(bgTaskID)
            bgTaskID = .invalid
        }
        bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "SideKiteJITDebugLoop") { [weak self] in
            Task { @MainActor in
                if let id = self?.bgTaskID, id != .invalid {
                    UIApplication.shared.endBackgroundTask(id)
                    self?.bgTaskID = .invalid
                }
            }
        }

        isRunningJIT = true
        lastJITSuccess = false
        defer { isRunningJIT = false }

        // 先检测设备是否已挂载 DDI；若未挂载则自动下载通用 Personalized DDI 到本地缓存
        let alreadyMounted = await checkDDIMounted(pairingPath: pairingPath)
        if !alreadyMounted {
            do {
                try await ensureDDIFilesDownloaded()
            } catch {
                lastJITSuccess = false
                lastJITMessage = "自动获取 DDI 失败：\(error.localizedDescription)"
                return false
            }
        }

        lastJITMessage = "正在挂载 DDI 并通过 CoreDeviceProxy 开启 JIT..."
        let ddiPath = ddiDirectory.path
        let result: (String?, String?) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var errPtr: UnsafeMutablePointer<CChar>?
                let outPtr = pairingPath.withCString { pairC in
                    trimmed.withCString { bidC in
                        ddiPath.withCString { ddiC in
                            sidekite_enable_jit(pairC, bidC, targetPID, ddiC, &errPtr)
                        }
                    }
                }
                if let outPtr {
                    let msg = String(cString: outPtr)
                    sidekite_free_cstr(outPtr)
                    continuation.resume(returning: (msg, nil))
                } else {
                    let err = errPtr.map { String(cString: $0) } ?? "开启 JIT 失败"
                    if let errPtr { sidekite_free_cstr(errPtr) }
                    continuation.resume(returning: (nil, err))
                }
            }
        }

        if let msg = result.0 {
            ddiMounted = true
            lastJITSuccess = true
            lastJITMessage = msg
            return true
        } else {
            lastJITSuccess = false
            lastJITMessage = result.1 ?? "开启 JIT 失败"
            return false
        }
    }
}
