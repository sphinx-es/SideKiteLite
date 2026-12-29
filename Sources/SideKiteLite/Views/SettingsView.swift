import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: AppStoreState
    @ObservedObject private var jitManager = AppStoreState.shared.jitManager
    @State private var manualBundleID = ""
    @State private var activeTargetID: String?

    private var pairingPath: String {
        store.documentsDir.appendingPathComponent("direct_pairing.mobiledevicepairing").path
    }

    var body: some View {
        NavigationStack {
            List {
                if !jitManager.lastJITMessage.isEmpty && jitManager.lastJITMessage != "未激活" {
                    Section {
                        HStack(spacing: 10) {
                            if jitManager.isRunningJIT {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: jitManager.lastJITSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(jitManager.lastJITSuccess ? .green : .orange)
                            }
                            Text(jitManager.lastJITMessage)
                                .font(.footnote)
                                .foregroundStyle(.primary)
                        }
                    }
                }

                Section {
                    if jitManager.isLoadingApps && jitManager.jitCapableApps.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在自动扫描支持 JIT 的应用...")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } else if jitManager.jitCapableApps.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("暂未发现支持 JIT 的应用")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                            Text("仅通过个人/开发证书安装且包含 get-task-allow 权限的应用支持 JIT。请确认已导入免 VPN 配对文件、开启 Wi-Fi 或个人热点后点右上角刷新。")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 4)
                    } else {
                        ForEach(jitManager.jitCapableApps) { app in
                            HStack(spacing: 12) {
                                SideKiteIconBadge(systemName: "bolt.fill", color: .orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.name)
                                        .font(.body.weight(.semibold))
                                        .lineLimit(1)
                                    Text(app.bundleID)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 8)
                                Button {
                                    activeTargetID = app.bundleID
                                    Task {
                                        await jitManager.enableJIT(
                                            for: app.bundleID,
                                            pairingPath: pairingPath
                                        )
                                        activeTargetID = nil
                                    }
                                } label: {
                                    if jitManager.isRunningJIT && activeTargetID == app.bundleID {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Text("开启 JIT")
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.capsule)
                                .controlSize(.small)
                                .disabled(jitManager.isRunningJIT)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } header: {
                    Text("支持 JIT 的应用")
                }

                Section("手动指定 Bundle ID") {
                    HStack(spacing: 12) {
                        TextField("输入目标 Bundle ID", text: $manualBundleID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("开启 JIT") {
                            let target = manualBundleID
                            activeTargetID = target
                            Task {
                                await jitManager.enableJIT(
                                    for: target,
                                    pairingPath: pairingPath
                                )
                                activeTargetID = nil
                            }
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .disabled(manualBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || jitManager.isRunningJIT)
                    }
                }

                Section {
                    HStack(spacing: 12) {
                        SideKiteIconBadge(systemName: "externaldrive.connected.to.line.below.fill", color: .blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("开发者镜像 (DDI)")
                            Text(ddiStatusSummary)
                                .font(.caption)
                                .foregroundStyle(jitManager.ddiMounted == true ? .green : .secondary)
                        }
                        Spacer()
                        Button {
                            Task {
                                _ = await jitManager.checkDDIMounted(pairingPath: pairingPath)
                            }
                        } label: {
                            if jitManager.isCheckingDDI {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Text("检测")
                            }
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .disabled(jitManager.isCheckingDDI)
                    }
                } footer: {
                    Text("已内置通用 Personalized DDI：点击「开启 JIT」时若设备尚未挂载，程序会直接使用内置镜像自动完成挂载。\n\nLiveContainer 联动：在 LiveContainer「设置 → JIT → JIT 启用工具」中选择 StikDebug（勿同时安装原版 StikDebug），在容器内启动需 JIT 的应用时即可自动跳转本程序激活 JIT 并切回。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("加速")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task {
                            await jitManager.fetchJITCapableApps(pairingPath: pairingPath)
                        }
                    } label: {
                        if jitManager.isLoadingApps {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(jitManager.isLoadingApps)
                }
            }
            .task {
                if jitManager.jitCapableApps.isEmpty {
                    await jitManager.fetchJITCapableApps(pairingPath: pairingPath)
                }
            }
        }
    }

    private var ddiStatusSummary: String {
        switch jitManager.ddiMounted {
        case .some(true):
            return "已挂载"
        case .some(false):
            return jitManager.hasLocalDDICache ? "未挂载（已缓存 DDI，点开启 JIT 自动挂载）" : "未挂载（点开启 JIT 将自动下载并挂载）"
        case .none:
            return jitManager.hasLocalDDICache ? "已缓存通用 DDI 文件" : "点击右侧「检测」或直接点「开启 JIT」"
        }
    }
}
