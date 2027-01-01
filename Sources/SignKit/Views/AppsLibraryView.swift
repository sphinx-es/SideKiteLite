import SwiftUI
import UniformTypeIdentifiers

struct AppsLibraryView: View {
    @EnvironmentObject var store: AppStoreState

    @State private var showImporter = false
    @State private var showURLImporter = false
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
                            showURLImporter = true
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
            .sheet(isPresented: $showURLImporter) {
                URLImportSheetView()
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
                    SignKitIconBadge(systemName: "paperplane.fill", color: .blue)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("SignKit（自身）")
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        Text(Bundle.main.bundleIdentifier ?? "com.signkit.app")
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

            if store.apps.isEmpty {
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

                if !importedApps.isEmpty {
                    Section("已导入应用") {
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
    private func appRowView(app: ManagedApp, isInstalled: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            SignKitIconBadge(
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

@MainActor
private final class IPADownloader: NSObject, ObservableObject, URLSessionDownloadDelegate {
    @Published var isDownloading = false
    @Published var progress: Double = 0
    @Published var downloadedBytes: Int64 = 0
    @Published var totalBytes: Int64 = 0
    @Published var statusText = ""
    @Published var errorMessage: String?

    private var session: URLSession?
    private var downloadTask: URLSessionDownloadTask?
    private var sourceURL: URL?
    private var onDownloaded: ((URL) -> Void)?

    func start(url: URL, onDownloaded: @escaping (URL) -> Void) {
        cancel()
        self.sourceURL = url
        self.onDownloaded = onDownloaded
        self.isDownloading = true
        self.progress = 0
        self.downloadedBytes = 0
        self.totalBytes = 0
        self.errorMessage = nil
        self.statusText = "正在连接服务器..."

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        let urlSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = urlSession

        var request = URLRequest(url: url)
        request.setValue("SignKit/1.0", forHTTPHeaderField: "User-Agent")
        let task = urlSession.downloadTask(with: request)
        self.downloadTask = task
        task.resume()
    }

    func cancel() {
        downloadTask?.cancel()
        downloadTask = nil
        session?.invalidateAndCancel()
        session = nil
        isDownloading = false
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        Task { @MainActor in
            self.downloadedBytes = totalBytesWritten
            self.totalBytes = totalBytesExpectedToWrite
            if totalBytesExpectedToWrite > 0 {
                self.progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
                let percent = Int(self.progress * 100)
                self.statusText = "正在下载 \(percent)%（\(self.formatSize(totalBytesWritten)) / \(self.formatSize(totalBytesExpectedToWrite))）"
            } else {
                self.statusText = "正在下载（已接收 \(self.formatSize(totalBytesWritten))）"
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(http.statusCode) {
            Task { @MainActor in
                self.isDownloading = false
                self.errorMessage = "下载失败：服务器返回 HTTP \(http.statusCode)"
            }
            return
        }

        let suggested = downloadTask.response?.suggestedFilename
        let fallback = downloadTask.originalRequest?.url?.lastPathComponent
        var fileName = (suggested?.isEmpty == false ? suggested : fallback) ?? "downloaded.ipa"
        if !fileName.lowercased().hasSuffix(".ipa") && !fileName.lowercased().hasSuffix(".tipa") {
            fileName += ".ipa"
        }

        let tempDest = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString.prefix(8))_\(fileName)")
        do {
            if FileManager.default.fileExists(atPath: tempDest.path) {
                try FileManager.default.removeItem(at: tempDest)
            }
            try FileManager.default.moveItem(at: location, to: tempDest)
            Task { @MainActor in
                self.progress = 1.0
                self.statusText = "下载完成，正在解析并导入..."
                self.isDownloading = false
                self.onDownloaded?(tempDest)
            }
        } catch {
            Task { @MainActor in
                self.isDownloading = false
                self.errorMessage = "保存临时文件失败：\(error.localizedDescription)"
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        Task { @MainActor in
            self.isDownloading = false
            self.errorMessage = "下载失败：\(error.localizedDescription)"
        }
    }

    private func formatSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private struct URLImportSheetView: View {
    @EnvironmentObject var store: AppStoreState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var downloader = IPADownloader()
    @State private var urlText = ""

    private var trimmedURL: URL? {
        let raw = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 8) {
                        TextField("https://example.com/app.ipa", text: $urlText)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .disabled(downloader.isDownloading)
                        Button("粘贴") {
                            if let paste = UIPasteboard.general.string {
                                urlText = paste.trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(downloader.isDownloading)
                    }
                } header: {
                    Text("IPA 下载链接")
                } footer: {
                    Text("输入直链下载地址（支持 .ipa / .tipa 以及 GitHub Releases 链接），下载完成后会自动导入「已导入应用」。")
                }

                if downloader.isDownloading || !downloader.statusText.isEmpty {
                    Section("下载进度") {
                        VStack(alignment: .leading, spacing: 8) {
                            if downloader.totalBytes > 0 {
                                ProgressView(value: downloader.progress)
                            } else if downloader.isDownloading {
                                ProgressView()
                            }
                            Text(downloader.statusText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                }

                if let err = downloader.errorMessage {
                    Section("错误") {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("从 URL 下载导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(downloader.isDownloading ? "取消下载" : "关闭") {
                        downloader.cancel()
                        dismiss()
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    guard let url = trimmedURL else {
                        downloader.errorMessage = "请输入有效的 http:// 或 https:// 下载链接"
                        return
                    }
                    downloader.start(url: url) { tempFileURL in
                        defer { try? FileManager.default.removeItem(at: tempFileURL) }
                        do {
                            try store.importIPA(from: tempFileURL)
                            dismiss()
                        } catch {
                            downloader.errorMessage = "导入失败（文件可能不是有效的 IPA）：\(error.localizedDescription)"
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if downloader.isDownloading {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                            Text("正在下载...")
                        } else {
                            Text("开始下载并导入")
                        }
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .disabled(downloader.isDownloading || trimmedURL == nil)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)
            }
            .onDisappear {
                downloader.cancel()
            }
        }
    }
}
