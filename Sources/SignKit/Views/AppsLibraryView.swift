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
            .navigationTitle("搴旂敤")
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
                            Text(store.isBatchRenewing ? "缁涓? : "鍏ㄩ儴缁")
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
                            Label("浠庢湰鍦版枃浠跺鍏?, systemImage: "folder")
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
                            Label("浠?URL 閾炬帴涓嬭浇瀵煎叆", systemImage: "link.badge.plus")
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
            .alert("浠?URL 涓嬭浇瀵煎叆", isPresented: $showURLAlert) {
                TextField("https://example.com/app.ipa", text: $urlInputText)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("鍙栨秷", role: .cancel) {}
                Button("寮€濮嬩笅杞?) {
                    let raw = urlInputText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let url = URL(string: raw),
                       let scheme = url.scheme?.lowercased(),
                       (scheme == "http" || scheme == "https") {
                        store.startIPADownload(from: url)
                    } else {
                        errorMessage = "璇疯緭鍏ユ湁鏁堢殑 http:// 鎴?https:// 涓嬭浇閾炬帴"
                    }
                }
            } message: {
                Text("杈撳叆 IPA 鐩撮摼鍦板潃锛屼笅杞借繘搴﹀皢鐩存帴鏄剧ず鍦ㄥ簲鐢ㄥ垪琛ㄤ腑")
            }
            .sheet(item: $selectedAppForSigning) { app in
                SignSheetView(app: app)
            }
            .alert("鎻愮ず", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("纭畾", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .alert("杈撳叆 Apple ID 鍙岄噸璁よ瘉鐮?, isPresented: $showRenew2FAAlert) {
                TextField("6 浣嶉獙璇佺爜", text: $renew2FACode)
                    .keyboardType(.numberPad)
                Button("鍙栨秷", role: .cancel) {
                    AppleIDAuthService.shared.cancelTwoFactor()
                }
                Button("鎻愪氦") {
                    AppleIDAuthService.shared.submitTwoFactorCode(renew2FACode)
                }
            } message: {
                Text("璇疯緭鍏ュ彈淇′换璁惧寮圭獥鏄剧ず鐨?6 浣嶉獙璇佺爜浠ョ户缁画绛?)
            }
        }
    }

    @ViewBuilder
    private var localAppsContent: some View {
        List {
            Section("鏈簲鐢?) {
                HStack(alignment: .center, spacing: 12) {
                    SignKitIconBadge(systemName: "paperplane.fill", color: .blue)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("SignKit锛堣嚜韬級")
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
                                Text("鐐瑰嚮鍙充晶銆岀画绛俱€嶅埛鏂?7 澶╂湁鏁堟湡")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                        }
                        if let err = store.selfRenewalError {
                            Text("缁澶辫触锛歕(err)")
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
                                Text("缁涓?)
                            }
                        } else {
                            Text("缁")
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
                        Text("鏆傛棤鍏朵粬搴旂敤")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text("鐐瑰嚮鍙充笂瑙?+ 瀵煎叆 .ipa 杩涜鏈湴绛惧悕瀹夎")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                }
            } else {
                if !installedApps.isEmpty {
                    Section("宸插畨瑁呭簲鐢?) {
                        ForEach(installedApps) { app in
                            appRowView(app: app, isInstalled: true)
                        }
                        .onDelete { offsets in
                            offsets.map { installedApps[$0] }.forEach(store.deleteApp)
                        }
                    }
                }

                if !importedApps.isEmpty || !store.activeDownloads.isEmpty {
                    Section("宸插鍏ュ簲鐢?) {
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
            SignKitIconBadge(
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
                .accessibilityLabel("閲嶆柊涓嬭浇")
            } else {
                Button("鍙栨秷") {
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
                    Label("閲嶆柊涓嬭浇", systemImage: "arrow.clockwise")
                }
            }
            Button(role: .destructive) {
                store.cancelIPADownload(id: item.id)
            } label: {
                Label("绉婚櫎", systemImage: "trash")
            }
        }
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
                Text("\(app.bundleID) 路 v\(app.version)")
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
                        Text("宸插鍏?路 寰呯鍚嶅畨瑁?)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                if let err = store.appRenewalErrors[app.id] {
                    Text("缁澶辫触锛歕(err)")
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
                            Text("缁涓?)
                        }
                    } else {
                        Text("缁")
                    }
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .disabled(store.isBatchRenewing)
            } else {
                Button("绛惧悕") {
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
                Label("閲嶆柊绛惧悕 / 淇敼閰嶇疆", systemImage: "signature")
            }
            Button(role: .destructive) {
                store.deleteApp(app)
            } label: {
                Label("鍒犻櫎", systemImage: "trash")
            }
        }
    }

    private func formatRemainingTime(until expiresAt: Date, now: Date) -> String {
        let diff = Int(expiresAt.timeIntervalSince(now))
        if diff <= 0 {
            return "宸茶繃鏈?
        }
        let days = diff / 86400
        let hours = (diff % 86400) / 3600
        let minutes = (diff % 3600) / 60
        let seconds = diff % 60
        if days > 0 {
            return String(format: "鍓╀綑 %d 澶?%02d:%02d:%02d", days, hours, minutes, seconds)
        }
        return String(format: "鍓╀綑 %02d:%02d:%02d", hours, minutes, seconds)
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
                Section("鐩爣搴旂敤") {
                    LabeledContent("鍚嶇О", value: app.displayName)
                    LabeledContent("Bundle ID", value: app.bundleID)
                    LabeledContent("鐗堟湰", value: "\(app.version) (\(app.buildNumber))")
                }

                Section("绛惧悕璐﹀彿") {
                    if store.accounts.isEmpty {
                        Text("璇峰厛鍦ㄣ€岃处鍙枫€嶉〉鐧诲綍 Apple ID 璐﹀彿")
                            .foregroundStyle(.red)
                    } else {
                        Picker("Apple ID 璐﹀彿", selection: $selectedAccountID) {
                            ForEach(store.accounts) { acc in
                                Text("\(acc.appleID) (\(acc.teamID))").tag(Optional(acc.id))
                            }
                        }
                    }
                }

                Section("鑷畾涔夊弬鏁?) {
                    TextField("淇敼鏄剧ず鍚嶇О锛堢暀绌轰繚鎸佸師鏍凤級", text: $options.customDisplayName)
                    TextField("淇敼 Bundle ID锛堢暀绌轰繚鎸佸師鏍凤級", text: $options.customBundleID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Toggle("鍚敤鏂囦欢鍏变韩", isOn: $options.enableFileSharing)
                    Toggle("绛惧悕鍚庤嚜鍔ㄥ敜閱?OTA 瀹夎", isOn: $options.autoInstallAfterSign)
                }

                Section("鐘舵€?) {
                    Text(store.signingState.descriptionText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("閰嶇疆绛惧悕")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("鍏抽棴") { dismiss() }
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
                            Text("姝ｅ湪绛惧悕瀹夎...")
                        } else {
                            Text("寮€濮嬬鍚嶅畨瑁?)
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
            .alert("杈撳叆 Apple ID 鍙岄噸璁よ瘉鐮?, isPresented: $show2FAAlert) {
                TextField("6 浣嶉獙璇佺爜", text: $twoFactorCode)
                    .keyboardType(.numberPad)
                Button("鍙栨秷", role: .cancel) {
                    AppleIDAuthService.shared.cancelTwoFactor()
                }
                Button("鎻愪氦") {
                    AppleIDAuthService.shared.submitTwoFactorCode(twoFactorCode)
                }
            } message: {
                Text("璇疯緭鍏ュ彈淇′换璁惧涓婃敹鍒扮殑 6 浣嶉獙璇佺爜浠ョ户缁鍚?)
            }
        }
    }
}
