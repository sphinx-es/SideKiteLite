import SwiftUI
import UniformTypeIdentifiers

struct AppsLibraryView: View {
    @EnvironmentObject var store: AppStoreState

    @State private var showImporter = false
    @State private var showURLAlert = false
    @State private var urlInputText = ""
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
                    Menu {
                        Button {
                            showImporter = true
                        } label: {
                            Label("从本地文件导入", systemImage: "folder")
                        }
                        Button {
                            if let paste = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                               let u = URL(string: paste),
                               let scheme = u.scheme?.lowercased(),
                               (scheme == "http" || scheme == "https") {
                                urlInputText = paste
                            } else {
                                urlInputText = ""
                            }
                            showURLAlert = true
                        } label: {
                            Label("从 URL 链接下载导入", systemImage: "link.badge.plus")
                        }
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
            .alert("从 URL 下载导入", isPresented: $showURLAlert) {
                TextField("https://example.com/app.ipa", text: $urlInputText)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("取消", role: .cancel) {}
                Button("开始下载") {
                    let raw = urlInputText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let url = URL(string: raw),
                       let scheme = url.scheme?.lowercased(),
                       (scheme == "http" || scheme == "https") {
                        store.startIPADownload(from: url)
                    } else {
                        errorMessage = "请输入有效的 http:// 或 https:// 下载链接"
                    }
                }
            } message: {
                Text("输入 IPA 直链地址，下载进度将直接显示在应用列表中")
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
            Section("本应用") {
                HStack(alignment: .center, spacing: 12) {
                    iSignKitIconBadge(systemName: "paperplane.fill", color: .blue)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("iSignKit（自身）")
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        Text(Bundle.main.bundleIdentifier ?? "com.isignkit.app")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: 6) {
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
                        if let err = store.selfRenewalError {
                            Text("续签失败：\(err)")
                                .font(.caption2)
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 8)
                    Button {
                        Task {
                            await store.renewSelf {
                                renew2FACode = ""
                                showRenew2FAAlert = true
                            }
                        }
                    } label: {
                        if store.renewingSelf {
                            HStack(spacing: 4) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("续签中")
                            }
                        } else {
                            Text("续签")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .disabled(store.isBatchRenewing)
                }
                .padding(.vertical, 4)
            }

            let installedApps = store.apps.filter { $0.lastSignedAt != nil }
            let importedApps = store.apps.filter { $0.lastSignedAt == nil }

            if store.apps.isEmpty && store.activeDownloads.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "square.stack.3d.up")
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("暂无其他应用")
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
                if !installedApps.isEmpty {
                    Section("已安装应用") {
                        ForEach(installedApps) { app in
                            appRowView(app: app, isInstalled: true)
                        }
                        .onDelete { offsets in
                            offsets.map { installedApps[$0] }.forEach(store.deleteApp)
                        }
                    }
                }

                if !importedApps.isEmpty || !store.activeDownloads.isEmpty {
                    Section("已导入应用") {
                        ForEach(store.activeDownloads) { item in
                            downloadingRowView(item: item)
                        }
                        .onDelete { offsets in
                            offsets.map { store.activeDownloads[$0].id }.forEach(store.cancelIPADownload)
                        }

                        ForEach(importedApps) { app in
                            appRowView(app: app, isInstalled: false)
                        }
                        .onDelete { offsets in
                            offsets.map { importedApps[$0] }.forEach(store.deleteApp)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    @ViewBuilder
    private func downloadingRowView(item: IPADownloadItem) -> some View {
        HStack(alignment: .center, spacing: 12) {
            iSignKitIconBadge(
                systemName: item.errorMessage != nil ? "exclamationmark.arrow.circlepath" : "arrow.down.circle.fill",
                color: item.errorMessage != nil ? .red : .blue
            )
            VStack(alignment: .leading, spacing: 5) {
                Text(item.displayName)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)

                if let err = item.errorMessage {
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    if item.totalBytes > 0 {
                        ProgressView(value: item.progress)
                            .tint(.blue)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(item.statusText)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if item.errorMessage != nil {
                Button {
                    store.retryIPADownload(id: item.id)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .accessibilityLabel("重新下载")
            } else {
                Button("取消") {
                    store.cancelIPADownload(id: item.id)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            if item.errorMessage != nil {
                Button {
                    store.retryIPADownload(id: item.id)
                } label: {
                    Label("重新下载", systemImage: "arrow.clockwise")
                }
            }
            Button(role: .destructive) {
                store.cancelIPADownload(id: item.id)
            } label: {
                Label("移除", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func appRowView(app: ManagedApp, isInstalled: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            iSignKitIconBadge(
                systemName: isInstalled ? "app.badge.checkmark" : "doc.zipper",
                color: isInstalled ? .indigo : .orange
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(app.displayName)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text("\(app.bundleID) · v\(app.version)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 6) {
                    if let expiresAt = app.expiresAt {
                        TimelineView(.periodic(from: .now, by: 1.0)) { context in
                            Text(formatRemainingTime(until: expiresAt, now: context.date))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(expiresAt <= context.date ? .red : .green)
                        }
                    } else if !isInstalled {
                        Text("已导入 · 待签名安装")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                if let err = store.appRenewalErrors[app.id] {
                    Text("续签失败：\(err)")
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            if isInstalled {
                Button {
                    Task {
                        await store.renewSingleApp(app) {
                            renew2FACode = ""
                            showRenew2FAAlert = true
                        }
                    }
                } label: {
                    if store.renewingAppIDs.contains(app.id) {
                        HStack(spacing: 4) {
                            ProgressView()
                                .controlSize(.small)
                            Text("续签中")
                        }
                    } else {
                        Text("续签")
                    }
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .disabled(store.isBatchRenewing)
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
        .contextMenu {
            Button {
                selectedAppForSigning = app
            } label: {
                Label("重新签名 / 修改配置", systemImage: "signature")
            }
            Button(role: .destructive) {
                store.deleteApp(app)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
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
    @State private var selectedAccountID: UUID?
    @State private var options = SigningOptions()
    @State private var show2FAAlert = false
    @State private var twoFactorCode = ""

    private var isSigningInProgress: Bool {
        switch store.signingState {
        case .unpacking, .patchingPlist, .signing, .repacking, .installing:
            return true
        default:
            return false
        }
    }

    private var canStartSigning: Bool {
        selectedAccountID != nil && !isSigningInProgress
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("目标应用") {
                    LabeledContent("名称", value: app.displayName)
                    LabeledContent("Bundle ID", value: app.bundleID)
                    LabeledContent("版本", value: "\(app.version) (\(app.buildNumber))")
                }

                Section("签名账号") {
                    if store.accounts.isEmpty {
                        Text("请先在「账号」页登录 Apple ID 账号")
                            .foregroundStyle(.red)
                    } else {
                        Picker("Apple ID 账号", selection: $selectedAccountID) {
                            ForEach(store.accounts) { acc in
                                Text("\(acc.appleID) (\(acc.teamID))").tag(Optional(acc.id))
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
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    Task {
                        if let acc = store.accounts.first(where: { $0.id == selectedAccountID }) {
                            await store.signAndInstallWithAppleID(app: app, account: acc, options: options) {
                                twoFactorCode = ""
                                show2FAAlert = true
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if isSigningInProgress {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                            Text("正在签名安装...")
                        } else {
                            Text("开始签名安装")
                        }
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .disabled(!canStartSigning)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)
            }
            .onAppear {
                selectedAccountID = store.accounts.first?.id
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
