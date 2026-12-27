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
    @State private var anisetteInput = "https://ani.sidestore.io"

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if store.certificates.isEmpty {
                        Text("未导入 .p12 证书")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.certificates) { cert in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(cert.commonName)
                                    .font(.headline)
                                Text("Team ID: \(cert.teamID) · 序列号: \(cert.serialNumber)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .onDelete { offsets in
                            store.certificates.remove(atOffsets: offsets)
                            store.saveState()
                        }
                    }
                } header: {
                    HStack {
                        Text("P12 签名证书")
                        Spacer()
                        Button("导入 P12") { showP12Importer = true }
                            .font(.caption)
                    }
                }

                Section {
                    if store.profiles.isEmpty {
                        Text("未导入 .mobileprovision 描述文件")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.profiles) { prof in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(prof.name)
                                    .font(.headline)
                                Text("Team: \(prof.teamIdentifier) · 匹配: \(prof.bundleIDPattern)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(prof.isExpired ? "已过期" : "有效期至：\(prof.expirationDate.formatted(date: .abbreviated, time: .omitted))")
                                    .font(.caption2)
                                    .foregroundStyle(prof.isExpired ? .red : .green)
                            }
                        }
                        .onDelete { offsets in
                            store.profiles.remove(atOffsets: offsets)
                            store.saveState()
                        }
                    }
                } header: {
                    HStack {
                        Text("描述文件 (.mobileprovision)")
                        Spacer()
                        Button("导入描述文件") { showProfileImporter = true }
                            .font(.caption)
                    }
                }

                Section {
                    if store.accounts.isEmpty {
                        Text("未添加 Apple ID 自签账号")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.accounts) { acc in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(acc.appleID)
                                    .font(.headline)
                                Text("Anisette: \(acc.anisetteServerURL)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .onDelete { offsets in
                            store.accounts.remove(atOffsets: offsets)
                            store.saveState()
                        }
                    }
                } header: {
                    HStack {
                        Text("Apple ID 自动续期账号")
                        Spacer()
                        Button("添加账号") { showAppleIDSheet = true }
                            .font(.caption)
                    }
                }
            }
            .navigationTitle("证书与账号")
            .fileImporter(
                isPresented: $showP12Importer,
                allowedContentTypes: [UTType(filenameExtension: "p12") ?? .data]
            ) { result in
                if case .success(let url) = result {
                    pendingP12URL = url
                    p12Password = ""
                    showPasswordAlert = true
                }
            }
            .fileImporter(
                isPresented: $showProfileImporter,
                allowedContentTypes: [UTType(filenameExtension: "mobileprovision") ?? .data]
            ) { result in
                if case .success(let url) = result {
                    do {
                        try store.importProfile(from: url)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
            .alert("输入 P12 证书密码", isPresented: $showPasswordAlert) {
                SecureField("证书密码（无密码可留空）", text: $p12Password)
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
                        TextField("Apple ID 邮箱", text: $appleIDInput)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                        TextField("Anisette 服务器地址", text: $anisetteInput)
                            .textInputAutocapitalization(.never)
                    }
                    .navigationTitle("添加签名账号")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { showAppleIDSheet = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("保存") {
                                let acc = AppleSigningAccount(
                                    id: UUID(),
                                    appleID: appleIDInput,
                                    teamID: "PERSONAL",
                                    teamName: "Personal Team",
                                    anisetteServerURL: anisetteInput,
                                    lastAuthenticatedAt: Date(),
                                    isFreeAccount: true
                                )
                                store.accounts.append(acc)
                                store.saveState()
                                appleIDInput = ""
                                showAppleIDSheet = false
                            }
                            .disabled(appleIDInput.isEmpty)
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
        }
    }
}
