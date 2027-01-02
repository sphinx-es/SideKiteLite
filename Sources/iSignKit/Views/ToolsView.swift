import SwiftUI
import UniformTypeIdentifiers

private enum PairingImportTarget: Identifiable {
    case direct

    var id: Int { hashValue }
}

struct ToolsView: View {
    @EnvironmentObject var store: AppStoreState
    @State private var activePairingImporter: PairingImportTarget?
    @State private var pairingErrorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        iSignKitIconBadge(systemName: "bolt.horizontal.fill", color: .blue)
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
                                iSignKitIconBadge(systemName: "trash", color: .red)
                                Text("移除直连配对")
                            }
                        }
                    }
                } header: {
                    Text("免 VPN 直连配对")
                } footer: {
                    Text("导入电脑端工具（如 iloader）导出的配对文件（.plist 或 .mobiledevicepairing）。连接 Wi-Fi 或个人热点即可免 VPN 直接签名安装与续签。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("配对")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $activePairingImporter) { _ in
                DocumentPickerSheet(allowedTypes: [.data, .xml, .propertyList]) { urls in
                    guard let url = urls.first else { return }
                    do {
                        try store.validateAndImportPairingFile(from: url, isDirect: true)
                    } catch {
                        pairingErrorMessage = error.localizedDescription
                    }
                }
            }
            .alert("配对文件校验失败", isPresented: Binding(
                get: { pairingErrorMessage != nil },
                set: { if !$0 { pairingErrorMessage = nil } }
            )) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(pairingErrorMessage ?? "")
            }
        }
    }
}
