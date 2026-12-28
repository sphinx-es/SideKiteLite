import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: AppStoreState
    @AppStorage("autoRenewalEnabled") private var autoRenewalEnabled = true
    @State private var showClearConfirm = false
    @State private var copiedShortcutURL = false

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

                    Button {
                        UIPasteboard.general.string = "sidekitelite://renew-all"
                        copiedShortcutURL = true
                    } label: {
                        HStack(spacing: 12) {
                            SideKiteIconBadge(systemName: "link", color: .teal)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("复制快捷指令续签链接")
                                    .foregroundStyle(.primary)
                                Text("sidekitelite://renew-all")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if copiedShortcutURL {
                                Text("已复制")
                                    .font(.caption)
                                    .foregroundStyle(.green)
                            }
                        }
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
                        Text("1")
                            .foregroundStyle(.secondary)
                    }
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
