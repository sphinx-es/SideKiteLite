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
                Section("快捷导入") {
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
                        showAppleIDSheet = true
                    } label: {
                        HStack(spacing: 12) {
                            SideKiteIconBadge(systemName: "person.crop.circle.badge.checkmark", color: .indigo)
                            Text("添加 Apple ID 续期账号")
                                .foregroundStyle(.primary)
                            Spacer()
                            Text("\(store.accounts.count)")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !store.certificates.isEmpty {
                    Section("已导入证书") {
                        ForEach(store.certificates) { cert in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(cert.commonName)
                                    .font(.body.weight(.medium))
                                Text("Team: \(cert.teamID) · \(cert.serialNumber)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .onDelete { offsets in
                            store.certificates.remove(atOffsets: offsets)
                            store.saveState()
                        }
                    }
                }

                if !store.profiles.isEmpty {
                    Section("已导入描述文件") {
                        ForEach(store.profiles) { prof in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(prof.name)
                                    .font(.body.weight(.medium))
                                Text("Team: \(prof.teamIdentifier) · \(prof.bundleIDPattern)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .onDelete { offsets in
                            store.profiles.remove(atOffsets: offsets)
                            store.saveState()
                        }
                    }
                }

                if !store.accounts.isEmpty {
                    Section("Apple ID 账号") {
                        ForEach(store.accounts) { acc in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(acc.appleID)
                                    .font(.body.weight(.medium))
                                Text(acc.anisetteServerURL)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .onDelete { offsets in
                            store.accounts.remove(atOffsets: offsets)
                            store.saveState()
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("签名")
            .navigationBarTitleDisplayMode(.inline)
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
