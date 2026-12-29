import Foundation
import Network

/// 设备调试镜像（DDI）与真实 idevice JIT 激活管理器
@MainActor
final class JITManager: ObservableObject {
    @Published var discoveredHosts: [String] = []
    @Published var isSearching = false
    @Published var isRunningJIT = false
    @Published var isCheckingDDI = false
    @Published var ddiMounted: Bool?
    @Published var lastJITMessage = "未激活"
    @Published var lastJITSuccess = false

    @Published var hasImageDmg = false
    @Published var hasBuildManifest = false
    @Published var hasTrustCache = false

    private var browser: NWBrowser?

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
        refreshLocalDDIFiles()
    }

    func refreshLocalDDIFiles() {
        let fm = FileManager.default
        hasImageDmg = fm.fileExists(atPath: ddiDirectory.appendingPathComponent("Image.dmg").path)
        hasBuildManifest = fm.fileExists(atPath: ddiDirectory.appendingPathComponent("BuildManifest.plist").path)
        hasTrustCache = fm.fileExists(atPath: ddiDirectory.appendingPathComponent("Image.dmg.trustcache").path)
    }

    func importDDIFile(from sourceURL: URL, targetName: String) throws {
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessing { sourceURL.stopAccessingSecurityScopedResource() } }

        let destURL = ddiDirectory.appendingPathComponent(targetName)
        if FileManager.default.fileExists(atPath: destURL.path) {
            try FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.copyItem(at: sourceURL, to: destURL)
        refreshLocalDDIFiles()
    }

    func clearDDIFiles() {
        try? FileManager.default.removeItem(at: ddiDirectory)
        refreshLocalDDIFiles()
    }

    func startDiscovery() {
        stopDiscovery()
        isSearching = true
        discoveredHosts.removeAll()

        let descriptor = NWBrowser.Descriptor.bonjour(type: "_remotepairing._tcp", domain: nil)
        let newBrowser = NWBrowser(for: descriptor, using: .tcp)
        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            let names = results.compactMap { result -> String? in
                if case let .service(name, _, _, _) = result.endpoint {
                    return name
                }
                return nil
            }
            Task { @MainActor in
                self?.discoveredHosts = Array(Set(names)).sorted()
            }
        }
        newBrowser.start(queue: .global(qos: .utility))
        browser = newBrowser
    }

    func stopDiscovery() {
        browser?.cancel()
        browser = nil
        isSearching = false
    }

    func checkDDIMounted(pairingPath: String) async {
        guard FileManager.default.fileExists(atPath: pairingPath) else {
            ddiMounted = nil
            lastJITMessage = "请先在「工具」页导入免 VPN 直连配对文件"
            lastJITSuccess = false
            return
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
        } else {
            ddiMounted = result.0
            lastJITMessage = result.0 ? "设备已挂载开发者镜像 (DDI)" : "设备尚未挂载开发者镜像 (DDI)"
            lastJITSuccess = result.0
        }
    }

    func enableJIT(for bundleID: String, pairingPath: String) async {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            lastJITMessage = "请输入或选择目标 Bundle ID"
            lastJITSuccess = false
            return
        }
        guard FileManager.default.fileExists(atPath: pairingPath) else {
            lastJITMessage = "请先在「工具」页导入免 VPN 直连配对文件"
            lastJITSuccess = false
            return
        }

        isRunningJIT = true
        lastJITSuccess = false
        lastJITMessage = "正在通过 CoreDeviceProxy 建立隧道并附加调试器..."
        defer { isRunningJIT = false }

        let ddiPath = ddiDirectory.path
        let result: Result<String, String> = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var errPtr: UnsafeMutablePointer<CChar>?
                let outPtr = pairingPath.withCString { pairC in
                    trimmed.withCString { bidC in
                        ddiPath.withCString { ddiC in
                            sidekite_enable_jit(pairC, bidC, ddiC, &errPtr)
                        }
                    }
                }
                if let outPtr {
                    let msg = String(cString: outPtr)
                    sidekite_free_cstr(outPtr)
                    continuation.resume(returning: .success(msg))
                } else {
                    let err = errPtr.map { String(cString: $0) } ?? "开启 JIT 失败"
                    if let errPtr { sidekite_free_cstr(errPtr) }
                    continuation.resume(returning: .failure(err))
                }
            }
        }

        switch result {
        case .success(let msg):
            ddiMounted = true
            lastJITSuccess = true
            lastJITMessage = msg
        case .failure(let err):
            lastJITSuccess = false
            lastJITMessage = err
        }
    }
}
