import SwiftUI
import UniformTypeIdentifiers

struct SigningView: View {
    @EnvironmentObject var store: AppStoreState
    @State private var showP12Importer = false
    @State private var showProfileImporter = false
    @State private var pendingP12URL: URL?
    @State private var p12Password = ""
    @State private var showPasswordAlert = false
    @State private var errorMessage: String?

    @State private var showAppleIDSheet = false
    @State private var appleIDInput = ""
    @State private var applePasswordInput = ""
    @State private var anisetteInput = "https://ani.iloader.app"
    @State private var twoFactorCode = ""
    @State private var needsTwoFactor = false
    @State private var isAuthenticating = false
    @State private var authStatusText = ""
    @State private var showFetchCertAlert = false
    @State private var fetchP12Password = ""
    @State private var isFetchingCerts = false
    @State private var showFetch2FAAlert = false
    @State private var fetch2FACode = ""

    var body: some View {
        NavigationStack {
            List {
                Section("账号与证书") {
                    Button {
                        authStatusText = ""
                        needsTwoFactor = false
                        twoFactorCode = ""
                        showAppleIDSheet = true
                    } label: {
                        HStack(spacing: 12) {
                            SideKiteIconBadge(systemName: "person.crop.circle.badge.checkmark", color: .indigo)
                            Text("登录 Apple ID 账号")
                                .foregroundStyle(.primary)
                            Spacer()
                            Text("\(store.accounts.count)")
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        showP12Importer = true
                    } label: {
                        HStack(spacing: 12) {
                            SideKiteIconBadge(systemName: "key.fill", color: .blue)
                            Text("导入 P12 签名证书")
                                .foregroundStyle(.primary)
                            Spacer()
                            Text("\(store.certificates.count)")
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        showProfileImporter = true
                    } label: {
                        HStack(spacing: 12) {
                            SideKiteIconBadge(systemName: "doc.badge.gearshape.fill", color: .teal)
                            Text("导入描述文件 (.mobileprovision)")
                                .foregroundStyle(.primary)
                            Spacer()
                            Text("\(store.profiles.count)")
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        fetchP12Password = ""
                        showFetchCertAlert = true
                    } label: {
                        HStack(spacing: 12) {
                            SideKiteIconBadge(systemName: "arrow.down.doc.fill", color: .orange)
                            Text(isFetchingCerts ? "正在从 Apple ID 拉取..." : "从已登录 Apple ID 拉取 .p12 与描述文件")
                                .foregroundStyle(.primary)
                            Spacer()
                            if isFetchingCerts {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(store.accounts.isEmpty || isFetchingCerts)
                }

                if !store.accounts.isEmpty {
                    Section("已登录 Apple ID") {
                        ForEach(store.accounts) { acc in
                            HStack(spacing: 12) {
                                SideKiteIconBadge(systemName: "checkmark.seal.fill", color: .green)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(acc.appleID)
                                        .font(.body.weight(.semibold))
                                    Text("\(acc.teamName) (\(acc.teamID))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    if let date = acc.lastAuthenticatedAt {
                                        Text("已验证：\(date.formatted(date: .abbreviated, time: .shortened))")
                                            .font(.caption2)
                                            .foregroundStyle(.green)
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .onDelete { offsets in
                            for idx in offsets {
                                AppleIDAuthService.shared.deletePasswordFromKeychain(account: store.accounts[idx].appleID)
                            }
                            store.accounts.remove(atOffsets: offsets)
                            store.saveState()
                        }
                    }
                }

                if !store.certificates.isEmpty {
                    Section("已导入 P12 证书") {
                        ForEach(store.certificates) { cert in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(cert.commonName)
                                        .font(.body.weight(.medium))
                                    Text("Team: \(cert.teamID) · \(cert.serialNumber)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                let certURL = store.documentsDir.appendingPathComponent("Certs/\(cert.p12FileName)")
                                if FileManager.default.fileExists(atPath: certURL.path) {
                                    ShareLink(item: certURL) {
                                        Image(systemName: "square.and.arrow.up")
                                    }
                                    .buttonStyle(.bordered)
                                    .buttonBorderShape(.capsule)
                                    .controlSize(.small)
                                }
                                Button("删除", role: .destructive) {
                                    store.deleteCertificate(cert)
                                }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .controlSize(.small)
                            }
                        }
                        .onDelete { offsets in
                            offsets.map { store.certificates[$0] }.forEach(store.deleteCertificate)
                        }
                    }
                }

                if !store.profiles.isEmpty {
                    Section("已导入描述文件") {
                        ForEach(store.profiles) { prof in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(prof.name)
                                        .font(.body.weight(.medium))
                                    Text("Team: \(prof.teamIdentifier) · \(prof.bundleIDPattern)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                let profURL = store.documentsDir.appendingPathComponent("Certs/\(prof.fileName)")
                                if FileManager.default.fileExists(atPath: profURL.path) {
                                    ShareLink(item: profURL) {
                                        Image(systemName: "square.and.arrow.up")
                                    }
                                    .buttonStyle(.bordered)
                                    .buttonBorderShape(.capsule)
                                    .controlSize(.small)
                                }
                                Button("删除", role: .destructive) {
                                    store.deleteProfile(prof)
                                }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .controlSize(.small)
                            }
                        }
                        .onDelete { offsets in
                            offsets.map { store.profiles[$0] }.forEach(store.deleteProfile)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("账号")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showP12Importer) {
                DocumentPickerSheet(allowedTypes: [UTType(filenameExtension: "p12") ?? .data, .data]) { urls in
                    guard let url = urls.first else { return }
                    pendingP12URL = url
                    p12Password = ""
                    showPasswordAlert = true
                }
            }
            .sheet(isPresented: $showProfileImporter) {
                DocumentPickerSheet(allowedTypes: [UTType(filenameExtension: "mobileprovision") ?? .data, .data]) { urls in
                    guard let url = urls.first else { return }
                    do {
                        try store.importProfile(from: url)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
            .alert("输入 P12 密码", isPresented: $showPasswordAlert) {
                SecureField("无密码可留空", text: $p12Password)
                Button("取消", role: .cancel) { pendingP12URL = nil }
                Button("导入") {
                    guard let url = pendingP12URL else { return }
                    do {
                        try store.importP12(from: url, password: p12Password)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                    pendingP12URL = nil
                }
            }
            .sheet(isPresented: $showAppleIDSheet) {
                NavigationStack {
                    Form {
                        Section("Apple ID 凭据（iloader 引擎）") {
                            TextField("Apple ID 邮箱", text: $appleIDInput)
                                .keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            SecureField("Apple ID 密码", text: $applePasswordInput)
                        }

                        Section("Anisette v3 服务器") {
                            TextField("Anisette URL", text: $anisetteInput)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            HStack(spacing: 8) {
                                Button("ani.iloader.app") {
                                    anisetteInput = "https://ani.iloader.app"
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                Button("ani.sidestore.io") {
                                    anisetteInput = "https://ani.sidestore.io"
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        if needsTwoFactor {
                            Section("双重认证（2FA）") {
                                TextField("输入 6 位验证码", text: $twoFactorCode)
                                    .keyboardType(.numberPad)
                                Button("提交验证码") {
                                    AppleIDAuthService.shared.submitTwoFactorCode(twoFactorCode)
                                    authStatusText = "正在验证 6 位验证码..."
                                    needsTwoFactor = false
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(twoFactorCode.trimmingCharacters(in: .whitespaces).count < 6)
                            }
                        }

                        if !authStatusText.isEmpty {
                            Section("登录状态") {
                                HStack(spacing: 8) {
                                    if isAuthenticating && !needsTwoFactor {
                                        ProgressView()
                                    }
                                    Text(authStatusText)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .navigationTitle("登录 Apple ID")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") {
                                AppleIDAuthService.shared.cancelTwoFactor()
                                showAppleIDSheet = false
                            }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button(isAuthenticating ? "登录中..." : "登录") {
                                Task {
                                    await performAppleIDLogin()
                                }
                            }
                            .disabled(appleIDInput.isEmpty || applePasswordInput.isEmpty || isAuthenticating)
                        }
                    }
                }
            }
            .alert("提示", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .alert("拉取 .p12 与描述文件", isPresented: $showFetchCertAlert) {
                SecureField("设置导出 .p12 密码（可留空）", text: $fetchP12Password)
                Button("取消", role: .cancel) {}
                Button("开始拉取") {
                    guard let account = store.accounts.first else { return }
                    Task {
                        isFetchingCerts = true
                        defer { isFetchingCerts = false }
                        do {
                            try await store.fetchCertAndProfileFromAppleID(
                                account: account,
                                p12Password: fetchP12Password
                            ) {
                                fetch2FACode = ""
                                showFetch2FAAlert = true
                            }
                            errorMessage = "已成功从 \(account.appleID) 拉取并保存 .p12 证书与 .mobileprovision 描述文件。"
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
            } message: {
                Text("将使用当前已登录的 Apple ID 申请/读取开发证书与描述文件，并保存到本地列表（可点击右侧分享按钮导出）。")
            }
            .alert("输入 Apple ID 双重认证码", isPresented: $showFetch2FAAlert) {
                TextField("6 位验证码", text: $fetch2FACode)
                    .keyboardType(.numberPad)
                Button("取消", role: .cancel) {
                    AppleIDAuthService.shared.cancelTwoFactor()
                }
                Button("提交") {
                    AppleIDAuthService.shared.submitTwoFactorCode(fetch2FACode)
                }
            } message: {
                Text("请输入受信任设备弹窗显示的 6 位验证码以完成证书拉取")
            }
        }
    }

    private func performAppleIDLogin() async {
        isAuthenticating = true
        needsTwoFactor = false
        authStatusText = "正在通过 iloader 引擎连接 Anisette v3 与 Apple GSA..."
        defer { isAuthenticating = false }

        do {
            let account = try await AppleIDAuthService.shared.authenticate(
                appleID: appleIDInput,
                password: applePasswordInput,
                anisetteServerURL: anisetteInput
            ) {
                needsTwoFactor = true
                authStatusText = "请在上方输入手机/受信任设备收到的 6 位验证码并点击「提交验证码」"
            }
            store.accounts.removeAll { $0.appleID == account.appleID }
            store.accounts.insert(account, at: 0)
            store.saveState()
            appleIDInput = ""
            applePasswordInput = ""
            twoFactorCode = ""
            needsTwoFactor = false
            authStatusText = "登录成功"
            showAppleIDSheet = false
        } catch {
            authStatusText = error.localizedDescription
        }
    }
}
