import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: AppStoreState
    @State private var showClearConfirm = false

    var body: some View {
        NavigationStack {
            List {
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
