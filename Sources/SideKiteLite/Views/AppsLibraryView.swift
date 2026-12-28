import SwiftUI
import UniformTypeIdentifiers

struct AppsLibraryView: View {
    @EnvironmentObject var store: AppStoreState

    @State private var showImporter = false
    @State private var errorMessage: String?
    @State private var selectedAppForSigning: ManagedApp?
    @State private var showRenew2FAAlert = false
    @State private var renew2FACode = ""

    private let ipaTypes: [UTType] = [
        UTType(filenameExtension: "ipa") ?? .data,
        UTType(filenameExtension: "tipa") ?? .data
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                localAppsContent
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("应用")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task {
                            await store.renewAllApps {
                                renew2FACode = ""
                                showRenew2FAAlert = true
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if store.isBatchRenewing {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                            Text(store.isBatchRenewing ? "续签中" : "全部续签")
                        }
                        .font(.subheadline.weight(.medium))
                    }
                    .disabled(store.isBatchRenewing)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showImporter = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 32, height: 32)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
                    }
                }
            }
            .sheet(isPresented: $showImporter) {
                DocumentPickerSheet(allowedTypes: [.data, .archive]) { urls in
                    guard let url = urls.first else { return }
                    do {
                        try store.importIPA(from: url)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
            .sheet(item: $selectedAppForSigning) { app in
                SignSheetView(app: app)
            }
            .alert("提示", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .alert("输入 Apple ID 双重认证码", isPresented: $showRenew2FAAlert) {
                TextField("6 位验证码", text: $renew2FACode)
                    .keyboardType(.numberPad)
                Button("取消", role: .cancel) {
                    AppleIDAuthService.shared.cancelTwoFactor()
                }
                Button("提交") {
                    AppleIDAuthService.shared.submitTwoFactorCode(renew2FACode)
                }
            } message: {
                Text("请输入受信任设备弹窗显示的 6 位验证码以继续续签")
            }
        }
    }

    @ViewBuilder
    private var localAppsContent: some View {
        List {
            if let status = store.batchRenewalStatus {
                Section {
                    HStack(spacing: 10) {
                        if store.isBatchRenewing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                                .foregroundStyle(.blue)
                        }
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(.primary)
                        Spacer()
                        if !store.isBatchRenewing {
                            Button {
                                store.batchRenewalStatus = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Section("本应用") {
                HStack(alignment: .center, spacing: 12) {
                    SideKiteIconBadge(systemName: "paperplane.fill", color: .blue)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("SideKite Lite（自身）")
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        Text(Bundle.main.bundleIdentifier ?? "com.zhosix.sidekite.lite")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let selfExpiresAt = store.selfExpiresAt {
                            TimelineView(.periodic(from: .now, by: 1.0)) { context in
                                Text(formatRemainingTime(until: selfExpiresAt, now: context.date))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(selfExpiresAt <= context.date ? .red : .green)
                            }
                        } else {
                            Text("点击右侧「续签」刷新 7 天有效期")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    Button("续签") {
                        Task {
                            await store.renewSelf {
                                renew2FACode = ""
                                showRenew2FAAlert = true
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .disabled(store.isBatchRenewing)
                }
                .padding(.vertical, 4)
            }

            if store.apps.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "square.stack.3d.up")
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("暂无其他导入应用")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text("点击右上角 + 导入 .ipa 进行本地签名安装")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                }
            } else {
                Section("已导入应用") {
                    ForEach(store.apps) { app in
                        HStack(alignment: .center, spacing: 12) {
                            SideKiteIconBadge(systemName: "app.badge.checkmark", color: .indigo)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(app.displayName)
                                    .font(.body.weight(.semibold))
                                    .lineLimit(1)
                                Text("\(app.bundleID) · v\(app.version)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                if let expiresAt = app.expiresAt {
                                    TimelineView(.periodic(from: .now, by: 1.0)) { context in
                                        Text(formatRemainingTime(until: expiresAt, now: context.date))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(expiresAt <= context.date ? .red : .green)
                                    }
                                }
                            }

                            Spacer(minLength: 8)

                            if app.lastSignedAt != nil {
                                HStack(spacing: 6) {
                                    Button {
                                        selectedAppForSigning = app
                                    } label: {
                                        Image(systemName: "slider.horizontal.3")
                                    }
                                    .buttonStyle(.bordered)
                                    .buttonBorderShape(.capsule)
                                    .controlSize(.small)
                                    .disabled(store.isBatchRenewing)

                                    Button("续签") {
                                        Task {
                                            store.batchRenewalStatus = "正在续签：\(app.displayName)..."
                                            await store.renewSingleApp(app) {
                                                renew2FACode = ""
                                                showRenew2FAAlert = true
                                            }
                                            if case .completed(let msg) = store.signingState {
                                                store.batchRenewalStatus = "\(app.displayName)：\(msg)"
                                            } else if case .failed(let msg) = store.signingState {
                                                store.batchRenewalStatus = "\(app.displayName) 续签失败：\(msg)"
                                            }
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .buttonBorderShape(.capsule)
                                    .controlSize(.small)
                                    .disabled(store.isBatchRenewing)
                                }
                            } else {
                                Button("签名") {
                                    selectedAppForSigning = app
                                }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.capsule)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .onDelete { offsets in
                        offsets.map { store.apps[$0] }.forEach(store.deleteApp)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func formatRemainingTime(until expiresAt: Date, now: Date) -> String {
        let diff = Int(expiresAt.timeIntervalSince(now))
        if diff <= 0 {
            return "已过期"
        }
        let days = diff / 86400
        let hours = (diff % 86400) / 3600
        let minutes = (diff % 3600) / 60
        let seconds = diff % 60
        if days > 0 {
            return String(format: "剩余 %d 天 %02d:%02d:%02d", days, hours, minutes, seconds)
        }
        return String(format: "剩余 %02d:%02d:%02d", hours, minutes, seconds)
    }
}

private struct SignSheetView: View {
    @EnvironmentObject var store: AppStoreState
    @Environment(\.dismiss) private var dismiss

    let app: ManagedApp
    @State private var useAppleID = true
    @State private var selectedAccountID: UUID?
    @State private var selectedCertID: UUID?
    @State private var selectedProfileID: UUID?
    @State private var options = SigningOptions()
    @State private var show2FAAlert = false
    @State private var twoFactorCode = ""

    private var canStartSigning: Bool {
        if useAppleID {
            return selectedAccountID != nil
        } else {
            return selectedCertID != nil && selectedProfileID != nil
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("目标应用") {
                    LabeledContent("名称", value: app.displayName)
                    LabeledContent("Bundle ID", value: app.bundleID)
                    LabeledContent("版本", value: "\(app.version) (\(app.buildNumber))")
                }

                Section("签名方式") {
                    Picker("凭据类型", selection: $useAppleID) {
                        Text("已登录 Apple ID（免 P12）").tag(true)
                        Text("手动 P12 + 描述文件").tag(false)
                    }
                    .pickerStyle(.segmented)

                    if useAppleID {
                        if store.accounts.isEmpty {
                            Text("请先在「签名」页登录 Apple ID 账号")
                                .foregroundStyle(.red)
                        } else {
                            Picker("Apple ID 账号", selection: $selectedAccountID) {
                                ForEach(store.accounts) { acc in
                                    Text("\(acc.appleID) (\(acc.teamID))").tag(Optional(acc.id))
                                }
                            }
                        }
                    } else {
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
                }

                Section("自定义参数") {
                    TextField("修改显示名称（留空保持原样）", text: $options.customDisplayName)
                    TextField("修改 Bundle ID（留空保持原样）", text: $options.customBundleID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Toggle("启用文件共享", isOn: $options.enableFileSharing)
                    Toggle("签名后自动唤醒 OTA 安装", isOn: $options.autoInstallAfterSign)
                }

                Section("状态") {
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
                    Button("开始") {
                        Task {
                            if useAppleID, let acc = store.accounts.first(where: { $0.id == selectedAccountID }) {
                                await store.signAndInstallWithAppleID(app: app, account: acc, options: options) {
                                    twoFactorCode = ""
                                    show2FAAlert = true
                                }
                            } else if let cert = store.certificates.first(where: { $0.id == selectedCertID }),
                                      let prof = store.profiles.first(where: { $0.id == selectedProfileID }) {
                                await store.signAndInstall(app: app, certificate: cert, profile: prof, options: options)
                            }
                        }
                    }
                    .disabled(!canStartSigning)
                }
            }
            .onAppear {
                selectedAccountID = store.accounts.first?.id
                selectedCertID = store.certificates.first?.id
                selectedProfileID = store.profiles.first?.id
                useAppleID = !store.accounts.isEmpty || (store.certificates.isEmpty && store.profiles.isEmpty)
            }
            .alert("输入 Apple ID 双重认证码", isPresented: $show2FAAlert) {
                TextField("6 位验证码", text: $twoFactorCode)
                    .keyboardType(.numberPad)
                Button("取消", role: .cancel) {
                    AppleIDAuthService.shared.cancelTwoFactor()
                }
                Button("提交") {
                    AppleIDAuthService.shared.submitTwoFactorCode(twoFactorCode)
                }
            } message: {
                Text("请输入受信任设备上收到的 6 位验证码以继续签名")
            }
        }
    }
}
