import SwiftUI
import UniformTypeIdentifiers

struct ToolsView: View {
    @EnvironmentObject var store: AppStoreState
    @Environment(\.openURL) private var openURL
    @StateObject private var selfPairing = SelfPairingManager()
    @State private var showPairingImporter = false
    @State private var selectedJITBundleID = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        SideKiteIconBadge(systemName: "person.badge.key.fill", color: .blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("iOS 27+ 本机自我配对")
                                .font(.body.weight(.semibold))
                            Text(selfPairing.statusText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(selfPairing.isPairing ? "停止" : "开始配对") {
                            if selfPairing.isPairing {
                                selfPairing.stopSelfPairing()
                            } else {
                                let dest = store.documentsDir.appendingPathComponent("pairing.mobiledevicepairing")
                                selfPairing.startSelfPairing(saveDestination: dest) { fileName in
                                    store.pairingFileName = fileName
                                    store.saveState()
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                    }

                    if selfPairing.isPairing && !selfPairing.pairingCode.isEmpty {
                        HStack {
                            Text("配对验证码")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(selfPairing.pairingCode)
                                .font(.system(size: 22, weight: .bold, design: .monospaced))
                                .foregroundStyle(.tint)
                        }
                    }

                    HStack(spacing: 12) {
                        SideKiteIconBadge(systemName: "iphone.and.arrow.forward", color: .indigo)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("配对文件 (.plist / .mobiledevicepairing)")
                                .font(.body.weight(.medium))
                            Text(store.pairingFileName ?? "未导入配对文件")
                                .font(.caption)
                                .foregroundStyle(store.pairingFileName == nil ? Color.secondary : Color.green)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button(store.pairingFileName == nil ? "导入文件" : "重新导入") {
                            showPairingImporter = true
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                    }

                    if let udid = readSavedUDID(), !udid.isEmpty {
                        HStack(spacing: 12) {
                            SideKiteIconBadge(systemName: "cpu", color: .teal)
                            Text("本机 UDID")
                            Spacer()
                            Text(udid)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    if store.pairingFileName != nil {
                        Button(role: .destructive) {
                            let dest = store.documentsDir.appendingPathComponent("pairing.mobiledevicepairing")
                            try? FileManager.default.removeItem(at: dest)
                            store.pairingFileName = nil
                            store.saveState()
                        } label: {
                            HStack(spacing: 12) {
                                SideKiteIconBadge(systemName: "trash", color: .red)
                                Text("清除当前配对文件")
                            }
                        }
                    }
                } header: {
                    Text("设备配对（免电脑 / 文件导入）")
                } footer: {
                    Text("已导入经典配对文件（.mobiledevicepairing / .plist）时，连接 Wi-Fi 或开启个人热点即可免 VPN 直连安装/续签；若使用 iOS 27+ 本机自我配对文件，仍需开启 LocalDevVPN。iOS 27+ 本机配对请点击「开始配对」，前往「设置 → 隐私与安全性 → 开发者模式」选择 SideKiteLite 并输入验证码。")
                }

                Section("本地回环（可选回退 / 自我配对专用）") {
                    HStack(spacing: 12) {
                        SideKiteIconBadge(systemName: "link.circle.fill", color: .teal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("LocalDevVPN")
                                .font(.body.weight(.medium))
                            Text("经典配对文件在 Wi-Fi 或热点下免 VPN 直连；仅自我配对或无 Wi-Fi/热点时需开启")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("打开") {
                            if let url = URL(string: "localdevvpn://") {
                                openURL(url)
                            }
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                    }

                    Toggle(isOn: $store.isVPNConnected) {
                        HStack(spacing: 12) {
                            SideKiteIconBadge(systemName: "checkmark.shield.fill", color: .green)
                            Text("已开启 LocalDevVPN")
                        }
                    }
                }

                Section("JIT 调试") {
                    HStack(spacing: 12) {
                        SideKiteIconBadge(systemName: "bolt.fill", color: .orange)
                        TextField("输入目标 Bundle ID", text: $selectedJITBundleID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("激活") {
                            Task {
                                await store.jitManager.enableJIT(
                                    for: selectedJITBundleID,
                                    vpnActive: store.isVPNConnected
                                )
                            }
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .disabled(selectedJITBundleID.isEmpty)
                    }

                    Button {
                        if store.jitManager.isSearching {
                            store.jitManager.stopDiscovery()
                        } else {
                            store.jitManager.startDiscovery()
                        }
                    } label: {
                        HStack(spacing: 12) {
                            SideKiteIconBadge(systemName: "dot.radiowaves.left.and.right", color: .purple)
                            Text(store.jitManager.isSearching ? "停止扫描本地设备" : "扫描 _remotepairing._tcp")
                                .foregroundStyle(.primary)
                        }
                    }

                    if !store.jitManager.lastJITMessage.isEmpty && store.jitManager.lastJITMessage != "未激活" {
                        Text(store.jitManager.lastJITMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(store.jitManager.discoveredHosts, id: \.self) { host in
                        Label(host, systemImage: "iphone")
                            .font(.caption)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("工具")
            .navigationBarTitleDisplayMode(.inline)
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

    private func readSavedUDID() -> String? {
        let udidURL = store.documentsDir.appendingPathComponent("pairing.udid")
        return try? String(contentsOf: udidURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
