import SwiftUI
import UniformTypeIdentifiers

private enum PairingImportTarget: Identifiable {
    case direct
    case loopback

    var id: Int { hashValue }
}

struct ToolsView: View {
    @EnvironmentObject var store: AppStoreState
    @Environment(\.openURL) private var openURL
    @StateObject private var selfPairing = SelfPairingManager()
    @State private var activePairingImporter: PairingImportTarget?
    @State private var selectedJITBundleID = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        SideKiteIconBadge(systemName: "bolt.horizontal.fill", color: .blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("免 VPN 直连配对文件")
                                .font(.body.weight(.semibold))
                            Text(store.directPairingFileName ?? "未导入（支持 .plist / .mobiledevicepairing）")
                                .font(.caption)
                                .foregroundStyle(store.directPairingFileName == nil ? Color.secondary : Color.green)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button(store.directPairingFileName == nil ? "导入" : "更换") {
                            activePairingImporter = .direct
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                    }

                    if store.directPairingFileName != nil {
                        Button(role: .destructive) {
                            let dest = store.documentsDir.appendingPathComponent("direct_pairing.mobiledevicepairing")
                            try? FileManager.default.removeItem(at: dest)
                            store.directPairingFileName = nil
                            store.saveState()
                        } label: {
                            HStack(spacing: 12) {
                                SideKiteIconBadge(systemName: "trash", color: .red)
                                Text("移除直连配对")
                            }
                        }
                    }
                } header: {
                    Text("免 VPN 直连配对")
                } footer: {
                    Text("导入经典直连配对文件（UDID 命名的 .plist 或 .mobiledevicepairing）。连接 Wi-Fi 或个人热点即可免 VPN 直接签名安装与续签。")
                }

                Section {
                    HStack(spacing: 12) {
                        SideKiteIconBadge(systemName: "person.badge.key.fill", color: .indigo)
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
                        SideKiteIconBadge(systemName: "globe", color: .teal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("本地回环配对文件")
                                .font(.body.weight(.medium))
                            Text(store.pairingFileName ?? "未导入（UUID 命名 RpPairingFile）")
                                .font(.caption)
                                .foregroundStyle(store.pairingFileName == nil ? Color.secondary : Color.green)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button(store.pairingFileName == nil ? "导入" : "更换") {
                            activePairingImporter = .loopback
                        }
                        .buttonStyle(.bordered)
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
                                Text("移除回环配对")
                            }
                        }
                    }
                } header: {
                    Text("本地回环配对")
                } footer: {
                    Text("用于 RemotePairing / 本机自我配对文件。若同时导入了「免 VPN 直连配对文件」，签名安装时将优先使用免 VPN 直连通道。")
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
                                    for: selectedJITBundleID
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
            .sheet(item: $activePairingImporter) { target in
                DocumentPickerSheet(allowedTypes: [.data, .xml, .propertyList]) { urls in
                    guard let url = urls.first else { return }
                    let fileName = (target == .direct) ? "direct_pairing.mobiledevicepairing" : "pairing.mobiledevicepairing"
                    let dest = store.documentsDir.appendingPathComponent(fileName)
                    try? FileManager.default.removeItem(at: dest)
                    if (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
                        if target == .direct {
                            store.directPairingFileName = url.lastPathComponent
                        } else {
                            store.pairingFileName = url.lastPathComponent
                        }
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
