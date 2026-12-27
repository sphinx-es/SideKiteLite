import SwiftUI
import UniformTypeIdentifiers

struct ContainerView: View {
    @EnvironmentObject var store: AppStoreState
    @StateObject private var containerManager = LiveContainerManager()
    @State private var showIPAImporter = false
    @State private var errorMessage: String?

    private let ipaTypes: [UTType] = [
        UTType(filenameExtension: "ipa") ?? .data,
        UTType(filenameExtension: "tipa") ?? .data
    ]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("内置 LiveContainer 运行时")
                                .font(.headline)
                            Text(containerManager.statusMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if containerManager.isProcessing {
                            ProgressView()
                        }
                    }
                } footer: {
                    Text("装入容器的应用会自动执行 MH_EXECUTE → MH_DYLIB 转换并分配独立沙盒，不占用免费个人 Apple ID 的 3 个 App 激活名额。")
                }

                Section("容器内应用（\(containerManager.containers.count)）") {
                    if containerManager.containers.isEmpty {
                        ContentUnavailableView(
                            "容器为空",
                            systemImage: "shippingbox",
                            description: Text("点击右上角 + 将 .ipa 直接装入内置 LiveContainer 容器运行。")
                        )
                    } else {
                        ForEach(containerManager.containers) { app in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(app.displayName)
                                            .font(.headline)
                                        Text("\(app.bundleID) · v\(app.version)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("启动") {
                                        containerManager.launchContainer(app)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }

                                HStack(spacing: 8) {
                                    Label(app.isPatchedForDylib ? "MH_DYLIB 已转换" : "未转换", systemImage: "cpu")
                                        .font(.caption2)
                                        .foregroundStyle(app.isPatchedForDylib ? .green : .orange)
                                    Text("·")
                                        .foregroundStyle(.secondary)
                                    Text("独立沙盒已隔离")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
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
                    }
                }
            }
            .navigationTitle("容器运行")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showIPAImporter = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .fileImporter(
                isPresented: $showIPAImporter,
                allowedContentTypes: ipaTypes,
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    for url in urls {
                        do {
                            try containerManager.installIPAIntoContainer(from: url)
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
            .alert("容器操作失败", isPresented: Binding(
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
