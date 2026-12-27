import SwiftUI
import UniformTypeIdentifiers

struct AppsLibraryView: View {
    @EnvironmentObject var store: AppStoreState
    @State private var showImporter = false
    @State private var errorMessage: String?
    @State private var selectedAppForSigning: ManagedApp?

    private let ipaTypes: [UTType] = [
        UTType(filenameExtension: "ipa") ?? .data,
        UTType(filenameExtension: "tipa") ?? .data
    ]

    var body: some View {
        NavigationStack {
            Group {
                if store.apps.isEmpty {
                    ContentUnavailableView(
                        "暂无本地应用",
                        systemImage: "tray.and.arrow.down",
                        description: Text("点击右上角 + 导入本地 .ipa 文件进行签名与安装。\n已移除软件源、越狱源、App Store、TestFlight 与小莺助手。")
                    )
                } else {
                    List {
                        ForEach(store.apps) { app in
                            AppRowView(app: app) {
                                selectedAppForSigning = app
                            }
                        }
                        .onDelete { offsets in
                            offsets.map { store.apps[$0] }.forEach(store.deleteApp)
                        }
                    }
                }
            }
            .navigationTitle("本地应用")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showImporter = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: ipaTypes,
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    for url in urls {
                        do {
                            try store.importIPA(from: url)
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
            .sheet(item: $selectedAppForSigning) { app in
                SignSheetView(app: app)
            }
            .alert("导入提示", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }
}

private struct AppRowView: View {
    let app: ManagedApp
    let onSignTap: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.accentColor.opacity(0.15))
                .frame(width: 48, height: 48)
                .overlay {
                    Image(systemName: "app.badge.checkmark")
                        .foregroundStyle(.tint)
                }

            VStack(alignment: .leading, spacing: 4) {
                Text(app.displayName)
                    .font(.headline)
                Text("\(app.bundleID) · v\(app.version)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if let _ = app.expiresAt {
                    Text(app.isExpired ? "签名已过期，请重新签名" : "剩余有效期：\(app.remainingDays) 天")
                        .font(.caption2)
                        .foregroundStyle(app.isExpired ? .red : .green)
                } else {
                    Text("未签名（仅本地导入）")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            Spacer()

            Button(app.lastSignedAt == nil ? "签名" : "重签") {
                onSignTap()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }
}

private struct SignSheetView: View {
    @EnvironmentObject var store: AppStoreState
    @Environment(\.dismiss) private var dismiss

    let app: ManagedApp

    @State private var selectedCertID: UUID?
    @State private var selectedProfileID: UUID?
    @State private var options = SigningOptions()

    var body: some View {
        NavigationStack {
            Form {
                Section("目标应用") {
                    LabeledContent("名称", value: app.displayName)
                    LabeledContent("Bundle ID", value: app.bundleID)
                    LabeledContent("版本", value: "\(app.version) (\(app.buildNumber))")
                }

                Section("签名凭据") {
                    if store.certificates.isEmpty || store.profiles.isEmpty {
                        Text("请先在「签名」页导入 .p12 证书与 .mobileprovision 描述文件")
                            .foregroundStyle(.red)
                    } else {
                        Picker("P12 证书", selection: $selectedCertID) {
                            ForEach(store.certificates) { cert in
                                Text(cert.commonName).tag(Optional(cert.id))
                            }
                        }
                        Picker("描述文件", selection: $selectedProfileID) {
                            ForEach(store.profiles) { prof in
                                Text("\(prof.name) (\(prof.teamIdentifier))").tag(Optional(prof.id))
                            }
                        }
                    }
                }

                Section("自定义参数（可选）") {
                    TextField("修改显示名称（留空保持原样）", text: $options.customDisplayName)
                    TextField("修改 Bundle ID（留空保持原样）", text: $options.customBundleID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Toggle("启用文件共享（UIFileSharingEnabled）", isOn: $options.enableFileSharing)
                    Toggle("签名后自动唤醒系统 OTA 安装", isOn: $options.autoInstallAfterSign)
                }

                Section("任务状态") {
                    Text(store.signingState.descriptionText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("配置签名")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("开始签名") {
                        guard let cert = store.certificates.first(where: { $0.id == selectedCertID }),
                              let prof = store.profiles.first(where: { $0.id == selectedProfileID }) else {
                            return
                        }
                        Task {
                            await store.signAndInstall(app: app, certificate: cert, profile: prof, options: options)
                        }
                    }
                    .disabled(selectedCertID == nil || selectedProfileID == nil)
                }
            }
            .onAppear {
                selectedCertID = store.certificates.first?.id
                selectedProfileID = store.profiles.first?.id
            }
        }
    }
}
