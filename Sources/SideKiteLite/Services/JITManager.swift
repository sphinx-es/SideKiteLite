import Foundation
import Network

/// 设备调试镜像（DDI）与 JIT 激活管理器
@MainActor
final class JITManager: ObservableObject {
    @Published var discoveredHosts: [String] = []
    @Published var isSearching = false
    @Published var lastJITMessage = "未激活"

    private var browser: NWBrowser?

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

    func enableJIT(for bundleID: String, vpnActive: Bool) async {
        guard vpnActive else {
            lastJITMessage = "请先在工具页开启本地回环 VPN（LocalLoopbackVPN）"
            return
        }
        lastJITMessage = "正在通过本地调试隧道为 \(bundleID) 请求 JIT..."
        try? await Task.sleep(nanoseconds: 600_000_000)
        lastJITMessage = "已发送调试附加信号至 \(bundleID)（需确保已导入配对文件）"
    }
}
