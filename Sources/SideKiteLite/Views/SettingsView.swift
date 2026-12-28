import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: AppStoreState
    @AppStorage("autoRenewalEnabled") private var autoRenewalEnabled = true
    @State private var showClearConfirm = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        SideKiteIconBadge(systemName: "shield.lefthalf.filled", color: .blue)
                        Text("证书")
                        Spacer()
                        Text("\(store.certificates.count)")
                            .foregroundStyle(.secondary)
                    }

                    Toggle(isOn: $autoRenewalEnabled) {
                        HStack(spacing: 12) {
                            SideKiteIconBadge(systemName: "clock.arrow.circlepath", color: .purple)
                            Text("后台自动续期")
                        }
                    }
                    .onChange(of: autoRenewalEnabled) { _, enabled in
                        if enabled {
                            RenewalScheduler.shared.scheduleNextRenewal(afterHours: 12)
                        }
                    }

                    HStack(spacing: 12) {
                        SideKiteIconBadge(systemName: "arrow.down.circle.fill", color: .teal)
                        Text("本地 OTA 端口")
                        Spacer()
                        Text("\(AppConstants.defaultOTAPort)")
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        HStack(spacing: 12) {
                            SideKiteIconBadge(systemName: "trash.fill", color: .orange)
                            Text("清理本地 IPA 缓存")
                                .foregroundStyle(.primary)
                            Spacer()
                            Text("\(store.apps.count) 个")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    HStack(spacing: 12) {
                        SideKiteIconBadge(systemName: "info.circle.fill", color: .gray)
                        Text("版本")
                        Spacer()
                        Text("2.3.2-lite")
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("已彻底精简：移除软件源、越狱源、App Store、TestFlight、小莺助手、LocalDevVPN 与 LiveContainer 容器。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("确认清空所有 IPA 缓存？", isPresented: $showClearConfirm) {
                Button("确认清空", role: .destructive) {
                    store.clearCache()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }
}
