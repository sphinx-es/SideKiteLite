import SwiftUI
import UniformTypeIdentifiers

private enum AppsSegment: String {
    case localSigned
    case liveContainer
}

struct AppsLibraryView: View {
    @EnvironmentObject var store: AppStoreState
    @ObservedObject var containerManager: LiveContainerManager

    @State private var segment: AppsSegment = .liveContainer
    @State private var showImporter = false
    @State private var errorMessage: String?
    @State private var selectedAppForSigning: ManagedApp?
    @State private var showContainer2FAAlert = false
    @State private var container2FACode = ""

    private let ipaTypes: [UTType] = [
        UTType(filenameExtension: "ipa") ?? .data,
        UTType(filenameExtension: "tipa") ?? .data
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                TopCapsulePicker(
                    items: [
                        ("LiveContainer 容器", .liveContainer),
                        ("本地签名安装", .localSigned)
                    ],
                    selection: $segment
                )
                .padding(.horizontal, 16)
                .padding(.top, 4)

                if segment == .liveContainer {
                    containerContent
                } else {
                    localAppsContent
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("应用")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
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
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: ipaTypes,
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    for url in urls {
                        do {
                            if segment == .liveContainer {
                                try containerManager.installIPAIntoContainer(from: url)
                            } else {
                                try store.importIPA(from: url)
                            }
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
            .alert("提示", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .alert("输入 Apple ID 双重认证码", isPresented: $showContainer2FAAlert) {
                TextField("6 位验证码", text: $container2FACode)
                    .keyboardType(.numberPad)
                Button("取消", role: .cancel) {
                    AppleIDAuthService.shared.cancelTwoFactor()
                }
                Button("提交") {
                    AppleIDAuthService.shared.submitTwoFactorCode(container2FACode)
                }
            } message: {
                Text("请输入刚才弹窗显示的 6 位验证码以完成容器补签")
            }
        }
    }

    @ViewBuilder
    private var containerContent: some View {
        if containerManager.containers.isEmpty {
            Spacer()
            VStack(spacing: 12) {
                Image(systemName: "shippingbox")
                    .font(.system(size: 46, weight: .light))
                    .foregroundStyle(.secondary)
                Text("暂无容器应用")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(.secondary)
                Text("点击右上角 + 导入 .ipa，免名额直接运行")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
        } else {
            List {
                Section {
                    ForEach(containerManager.containers) { app in
                        HStack(spacing: 12) {
                            SideKiteIconBadge(systemName: "shippingbox.fill", color: .blue)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(app.displayName)
                                    .font(.body.weight(.semibold))
                                Text("\(app.bundleID) · v\(app.version)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer()

                            Button("启动") {
                                let udidPath = store.documentsDir.appendingPathComponent("pairing.udid")
                                let udid = try? String(contentsOf: udidPath, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
                                containerManager.launchContainer(app, account: store.accounts.first, pairingUDID: udid) {
                                    container2FACode = ""
                                    showContainer2FAAlert = true
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                        }
                        .padding(.vertical, 4)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("删除", role: .destructive) {
                                containerManager.deleteContainer(app)
                            }
                            Button("清数据") {
                                containerManager.resetContainerData(app)
                            }
                            .tint(.orange)
                        }
                    }
                } footer: {
                    Text(containerManager.statusMessage)
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    @ViewBuilder
    private var localAppsContent: some View {
        if store.apps.isEmpty {
            Spacer()
            VStack(spacing: 12) {
                Image(systemName: "square.stack.3d.up")
                    .font(.system(size: 46, weight: .light))
                    .foregroundStyle(.secondary)
                Text("暂无本地应用")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(.secondary)
                Text("点击右上角 + 导入 .ipa 进行本地签名安装")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
        } else {
            List {
                ForEach(store.apps) { app in
                    HStack(spacing: 12) {
                        SideKiteIconBadge(systemName: "app.badge.checkmark", color: .indigo)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.displayName)
                                .font(.body.weight(.semibold))
                            Text("\(app.bundleID) · v\(app.version)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)

                            if app.expiresAt != nil {
                                Text(app.isExpired ? "已过期" : "剩余 \(app.remainingDays) 天")
                                    .font(.caption2)
                                    .foregroundStyle(app.isExpired ? .red : .green)
                            }
                        }

                        Spacer()

                        Button(app.lastSignedAt == nil ? "签名" : "重签") {
                            selectedAppForSigning = app
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                }
                .onDelete { offsets in
                    offsets.map { store.apps[$0] }.forEach(store.deleteApp)
                }
            }
            .listStyle(.insetGrouped)
        }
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
