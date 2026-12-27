import SwiftUI
import UniformTypeIdentifiers

struct ToolsView: View {
    @EnvironmentObject var store: AppStoreState
    @Environment(\.openURL) private var openURL
    @State private var showPairingImporter = false
    @State private var selectedJITBundleID = ""

    var body: some View {
        NavigationStack {
            List {
                Section("本地回环 VPN（适配免费个人 Apple ID）") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("需配合 App Store 版 LocalDevVPN 使用")
                            .font(.headline)
                        Text("免费个人账号不支持 Network Extension 权限，工程已移除内置 VPN 扩展以节省 App ID 配额。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Button("打开 LocalDevVPN") {
                        if let url = URL(string: "localdevvpn://") {
                            openURL(url)
                        }
                    }
                    .buttonStyle(.borderedProminent)

                    Toggle("我已手动开启 LocalDevVPN", isOn: $store.isVPNConnected)
                }

                Section("设备自配对（Self-Pairing）") {
                    LabeledContent("配对文件", value: store.pairingFileName ?? "未导入")
                    Button("导入 .mobiledevicepairing 配对文件") {
                        showPairingImporter = true
                    }
                }

                Section("JIT 调试与设备发现") {
                    HStack {
                        TextField("输入目标 Bundle ID", text: $selectedJITBundleID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("激活 JIT") {
                            Task {
                                await store.jitManager.enableJIT(
                                    for: selectedJITBundleID,
                                    vpnActive: store.isVPNConnected
                                )
                            }
                        }
                        .disabled(selectedJITBundleID.isEmpty)
                    }

                    Text(store.jitManager.lastJITMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Button(store.jitManager.isSearching ? "停止扫描本地设备" : "扫描 _remotepairing._tcp") {
                        if store.jitManager.isSearching {
                            store.jitManager.stopDiscovery()
                        } else {
                            store.jitManager.startDiscovery()
                        }
                    }

                    ForEach(store.jitManager.discoveredHosts, id: \.self) { host in
                        Label(host, systemImage: "iphone.radiowaves.left.and.right")
                            .font(.caption)
                    }
                }
            }
            .navigationTitle("核心工具")
            .fileImporter(
                isPresented: $showPairingImporter,
                allowedContentTypes: [UTType(filenameExtension: "mobiledevicepairing") ?? .data, .xml, .propertyList]
            ) { result in
                if case .success(let url) = result {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    let dest = store.documentsDir.appendingPathComponent("pairing.mobiledevicepairing")
                    try? FileManager.default.removeItem(at: dest)
                    if (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
                        store.pairingFileName = url.lastPathComponent
                        store.saveState()
                    }
                }
            }
        }
    }
}
