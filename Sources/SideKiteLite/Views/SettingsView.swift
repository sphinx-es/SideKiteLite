import SwiftUI
import UniformTypeIdentifiers

private enum DDIImportTarget: String, Identifiable {
    case imageDmg = "Image.dmg"
    case buildManifest = "BuildManifest.plist"
    case trustCache = "Image.dmg.trustcache"

    var id: String { rawValue }
}

struct SettingsView: View {
    @EnvironmentObject var store: AppStoreState
    @State private var targetBundleID = ""
    @State private var activeDDIImporter: DDIImportTarget?
    @State private var importError: String?

    private var pairingPath: String {
        store.documentsDir.appendingPathComponent("direct_pairing.mobiledevicepairing").path
    }

    var body: some View {
        NavigationStack {
            List {
                Section("JIT 调试与加速") {
                    let installedApps = store.apps.filter { $0.lastSignedAt != nil }
                    if !installedApps.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(installedApps) { app in
                                    Button(app.displayName) {
                                        targetBundleID = app.bundleID
                                    }
                                    .buttonStyle(.bordered)
                                    .buttonBorderShape(.capsule)
                                    .controlSize(.small)
                                    .tint(targetBundleID == app.bundleID ? .blue : .secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    HStack(spacing: 12) {
                        SideKiteIconBadge(systemName: "bolt.fill", color: .orange)
                        TextField("输入目标 Bundle ID", text: $targetBundleID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button {
                            Task {
                                await store.jitManager.enableJIT(
                                    for: targetBundleID,
                                    pairingPath: pairingPath
                                )
                            }
                        } label: {
                            if store.jitManager.isRunningJIT {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Text("开启 JIT")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .disabled(targetBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.jitManager.isRunningJIT)
                    }

                    if !store.jitManager.lastJITMessage.isEmpty && store.jitManager.lastJITMessage != "未激活" {
                        Text(store.jitManager.lastJITMessage)
                            .font(.caption)
                            .foregroundStyle(store.jitManager.lastJITSuccess ? .green : .secondary)
                    }
                }

                Section {
                    HStack(spacing: 12) {
                        SideKiteIconBadge(systemName: "externaldrive.connected.to.line.below.fill", color: .blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("开发者镜像 (DDI)")
                            Text(ddiStatusSummary)
                                .font(.caption)
                                .foregroundStyle(store.jitManager.ddiMounted == true ? .green : .secondary)
                        }
                        Spacer()
                        Button {
                            Task {
                                await store.jitManager.checkDDIMounted(pairingPath: pairingPath)
                            }
                        } label: {
                            if store.jitManager.isCheckingDDI {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Text("检测")
                            }
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .disabled(store.jitManager.isCheckingDDI)
                    }

                    ddiImportRow(title: "Image.dmg", imported: store.jitManager.hasImageDmg, target: .imageDmg)
                    ddiImportRow(title: "BuildManifest.plist", imported: store.jitManager.hasBuildManifest, target: .buildManifest)
                    ddiImportRow(title: "Image.dmg.trustcache", imported: store.jitManager.hasTrustCache, target: .trustCache)

                    if store.jitManager.hasImageDmg || store.jitManager.hasBuildManifest || store.jitManager.hasTrustCache {
                        Button("清除本地 DDI 文件", role: .destructive) {
                            store.jitManager.clearDDIFiles()
                        }
                    }
                } header: {
                    Text("开发者镜像挂载")
                } footer: {
                    Text("需要开启系统「开发者模式」、连接 Wi-Fi 或个人热点并导入免 VPN 直连配对文件。若设备已通过电脑或 StikDebug 挂载过 DDI，可直接点击上方「开启 JIT」。")
                }

                Section("本地设备扫描") {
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

                    ForEach(store.jitManager.discoveredHosts, id: \.self) { host in
                        Label(host, systemImage: "iphone")
                            .font(.caption)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("加速")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $activeDDIImporter) { target in
                DocumentPickerSheet(allowedTypes: [.item, .data, .propertyList]) { urls in
                    guard let url = urls.first else { return }
                    do {
                        try store.jitManager.importDDIFile(from: url, targetName: target.rawValue)
                    } catch {
                        importError = error.localizedDescription
                    }
                }
            }
            .alert("导入 DDI 文件失败", isPresented: Binding(
                get: { importError != nil },
                set: { if !$0 { importError = nil } }
            )) {
                Button("确定", role: .cancel) { importError = nil }
            } message: {
                Text(importError ?? "")
            }
        }
    }

    private var ddiStatusSummary: String {
        switch store.jitManager.ddiMounted {
        case .some(true): return "已挂载（可直接开启 JIT）"
        case .some(false): return "未挂载（可导入下方 3 个文件自动挂载）"
        case .none: return "点击右侧「检测」查询挂载状态"
        }
    }

    @ViewBuilder
    private func ddiImportRow(title: String, imported: Bool, target: DDIImportTarget) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
            Spacer()
            Text(imported ? "已导入" : "未导入")
                .font(.caption)
                .foregroundStyle(imported ? .green : .secondary)
            Button(imported ? "替换" : "导入") {
                activeDDIImporter = target
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        }
    }
}
