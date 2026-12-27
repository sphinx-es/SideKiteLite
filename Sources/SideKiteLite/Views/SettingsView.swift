import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: AppStoreState
    @AppStorage("autoRenewalEnabled") private var autoRenewalEnabled = true
    @State private var showClearConfirm = false

    var body: some View {
        NavigationStack {
            Form {
                Section("后台自动续期") {
                    Toggle("启用 7 天证书自动续期任务", isOn: $autoRenewalEnabled)
                        .onChange(of: autoRenewalEnabled) { _, enabled in
                            if enabled {
                                RenewalScheduler.shared.scheduleNextRenewal(afterHours: 12)
                            }
                        }
                }

                Section("本地 OTA 安装服务") {
                    LabeledContent("监听端口", value: "\(AppConstants.defaultOTAPort)")
                    LabeledContent("服务状态", value: store.otaInstaller.isRunning ? "运行中" : "空闲")
                    if store.otaInstaller.isRunning {
                        Button("停止 OTA HTTP 服务", role: .destructive) {
                            store.otaInstaller.stop()
                        }
                    }
                }

                Section("存储管理") {
                    LabeledContent("已管理应用数", value: "\(store.apps.count)")
                    Button("清理所有导入与已签名 IPA 缓存", role: .destructive) {
                        showClearConfirm = true
                    }
                }

                Section("精简版说明") {
                    Text("版本：SideKite Lite 2.3.2-lite")
                    Text("本重构版仅保留本地 IPA 导入、P12/描述文件签名、本地 OTA 安装、7 天续期、LocalLoopbackVPN 与 JIT 调试功能。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("已彻底移除：软件源、越狱源、App Store、TestFlight 推荐、小莺助手（AI Agent）及赞助弹窗。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置")
            .confirmationDialog("确认清空所有 IPA 缓存？", isPresented: $showClearConfirm) {
                Button("确认清空", role: .destructive) {
                    store.clearCache()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }
}
