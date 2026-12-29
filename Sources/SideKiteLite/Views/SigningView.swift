import SwiftUI
import UniformTypeIdentifiers

struct SigningView: View {
    @EnvironmentObject var store: AppStoreState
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
                        fetchP12Password = ""
                        showFetchCertAlert = true
                    } label: {
                        HStack(spacing: 12) {
                            SideKiteIconBadge(systemName: "arrow.down.doc.fill", color: .orange)
                            Text(isFetchingCerts ? "正在从 Apple ID 拉取 .p12..." : "从已登录 Apple ID 拉取 .p12 证书")
                                .foregroundStyle(.primary)
                            Spacer()
                            if isFetchingCerts {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(store.accounts.isEmpty || isFetchingCerts)
                } header: {
                    Text("账号与证书")
                } footer: {
                    Text("拉取的 .p12 证书可分享导入到 LiveContainer，用于开启 LiveContainer 的免 JIT 模式（容器内普通应用无需 JIT 即可直接启动）。")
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
                    Section {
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
                    } header: {
                        Text("已拉取 P12 证书")
                    } footer: {
                        Text("点击右侧分享按钮即可将 .p12 导出导入到 LiveContainer，用于开启 LiveContainer 的免 JIT 模式。")
                    }
                }

            }
            .listStyle(.insetGrouped)
            .navigationTitle("账号")
            .navigationBarTitleDisplayMode(.inline)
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
            .alert("拉取 .p12 证书", isPresented: $showFetchCertAlert) {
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
                            errorMessage = "已成功从 \(account.appleID) 拉取并保存 .p12 证书。"
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
            } message: {
                Text("将使用当前已登录的 Apple ID 申请/读取开发证书并保存为 .p12（可点击右侧分享按钮导出给 LiveContainer 使用）。")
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
