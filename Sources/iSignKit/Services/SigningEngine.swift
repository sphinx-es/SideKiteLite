import Foundation
import SwiftUI

struct IPADownloadItem: Identifiable {
    let id: UUID
    let sourceURL: URL
    var displayName: String
    var progress: Double = 0
    var downloadedBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var statusText: String = "正在连接服务器..."
    var isDownloading: Bool = true
    var errorMessage: String? = nil
}

/// 核心应用状态与签名流水线协调器
@MainActor
final class AppStoreState: ObservableObject {
    static let shared = AppStoreState()

    @Published var selectedTab: MainTab = .apps
    @Published var apps: [ManagedApp] = []
    @Published var activeDownloads: [IPADownloadItem] = []
    @Published var certificates: [SigningCertificate] = []
    @Published var profiles: [ProvisioningProfile] = []
    @Published var accounts: [AppleSigningAccount] = []
    @Published var signingState: SigningTaskState = .idle
    @Published var batchRenewalStatus: String?
    @Published var isBatchRenewing = false
    @Published var renewingSelf = false
    @Published var renewingAppIDs: Set<UUID> = []
    @Published var selfRenewalError: String?
    @Published var appRenewalErrors: [UUID: String] = [:]
    @Published var directPairingFileName: String?
    @Published var pairingFileName: String?
    @Published var selfExpiresAt: Date? = {
        let ts = UserDefaults.standard.double(forKey: "isignkit_self_expires_at")
        return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
    }()

    let otaInstaller = LocalOTAInstaller()
    let jitManager = JITManager()

    private let fileManager = FileManager.default
    private var downloadDelegates: [UUID: IPADownloadSessionDelegate] = [:]
    private var downloadSessions: [UUID: URLSession] = [:]
    private var downloadTasks: [UUID: URLSessionDownloadTask] = [:]

    var documentsDir: URL {
        if let groupURL = fileManager.containerURL(forSecurityApplicationGroupIdentifier: AppConstants.appGroupID) {
            return groupURL
        }
        return fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private var stateFileURL: URL {
        documentsDir.appendingPathComponent("signkit_lite_state.json")
    }

    init() {
        loadState()
    }

    func importIPA(from sourceURL: URL) throws {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        let ipaFolder = documentsDir.appendingPathComponent("IPAs", isDirectory: true)
        try fileManager.createDirectory(at: ipaFolder, withIntermediateDirectories: true)

        let targetName = "\(UUID().uuidString.prefix(8))_\(sourceURL.lastPathComponent)"
        let destURL = ipaFolder.appendingPathComponent(targetName)
        if fileManager.fileExists(atPath: destURL.path) {
            try fileManager.removeItem(at: destURL)
        }
        try fileManager.copyItem(at: sourceURL, to: destURL)

        let meta = try IPAParser.parseMetadata(from: destURL)
        let newApp = ManagedApp(
            id: UUID(),
            bundleID: meta.bundleID,
            displayName: meta.displayName,
            version: meta.version,
            buildNumber: meta.buildNumber,
            minimumOSVersion: meta.minimumOSVersion,
            ipaFileName: targetName,
            signedIPAFileName: nil,
            importedAt: Date(),
            lastSignedAt: nil,
            expiresAt: nil,
            certificateID: nil,
            profileID: nil
        )
        apps.insert(newApp, at: 0)
        saveState()
    }

    func importProfile(from sourceURL: URL) throws {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        let certFolder = documentsDir.appendingPathComponent("Certs", isDirectory: true)
        try fileManager.createDirectory(at: certFolder, withIntermediateDirectories: true)

        let targetName = "\(UUID().uuidString.prefix(8))_\(sourceURL.lastPathComponent)"
        let destURL = certFolder.appendingPathComponent(targetName)
        try fileManager.copyItem(at: sourceURL, to: destURL)

        do {
            let profile = try CertificateManager.parseProvisioningProfile(from: destURL, savedFileName: targetName)
            profiles.insert(profile, at: 0)
            saveState()
        } catch {
            try? fileManager.removeItem(at: destURL)
            throw error
        }
    }

    func importP12(from sourceURL: URL, password: String) throws {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        let certFolder = documentsDir.appendingPathComponent("Certs", isDirectory: true)
        try fileManager.createDirectory(at: certFolder, withIntermediateDirectories: true)

        let targetName = "\(UUID().uuidString.prefix(8))_\(sourceURL.lastPathComponent)"
        let destURL = certFolder.appendingPathComponent(targetName)
        try fileManager.copyItem(at: sourceURL, to: destURL)

        do {
            let cert = try CertificateManager.parseP12Certificate(from: destURL, password: password, savedFileName: targetName)
            certificates.insert(cert, at: 0)
            saveState()
        } catch {
            try? fileManager.removeItem(at: destURL)
            throw error
        }
    }

    func deleteCertificate(_ cert: SigningCertificate) {
        let certFolder = documentsDir.appendingPathComponent("Certs", isDirectory: true)
        try? fileManager.removeItem(at: certFolder.appendingPathComponent(cert.p12FileName))
        certificates.removeAll { $0.id == cert.id }
        saveState()
    }

    func deleteProfile(_ profile: ProvisioningProfile) {
        let certFolder = documentsDir.appendingPathComponent("Certs", isDirectory: true)
        try? fileManager.removeItem(at: certFolder.appendingPathComponent(profile.fileName))
        profiles.removeAll { $0.id == profile.id }
        saveState()
    }

    func fetchCertAndProfileFromAppleID(
        account: AppleSigningAccount,
        p12Password: String,
        bundleID: String = "",
        onTwoFactorRequested: @escaping () -> Void
    ) async throws {
        let certFolder = documentsDir.appendingPathComponent("Certs", isDirectory: true)
        try fileManager.createDirectory(at: certFolder, withIntermediateDirectories: true)

        let prefix = UUID().uuidString.prefix(8)
        let p12FileName = "\(prefix)_\(account.teamID).p12"
        let profileFileName = "\(prefix)_\(account.teamID).mobileprovision"
        let p12URL = certFolder.appendingPathComponent(p12FileName)
        let profileURL = certFolder.appendingPathComponent(profileFileName)

        do {
            try await AppleIDAuthService.shared.exportCertAndProfile(
                account: account,
                p12Path: p12URL.path,
                p12Password: p12Password,
                profilePath: "",
                bundleID: bundleID,
                onTwoFactorRequested: onTwoFactorRequested
            )
            let cert = try CertificateManager.parseP12Certificate(
                from: p12URL,
                password: p12Password,
                savedFileName: p12FileName
            )
            certificates.insert(cert, at: 0)
            saveState()
        } catch {
            try? fileManager.removeItem(at: p12URL)
            throw error
        }
    }

    func validateAndImportPairingFile(from sourceURL: URL, isDirect: Bool) throws {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        let data = try Data(contentsOf: sourceURL)
        let isClassicPlist: Bool = {
            guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
                return false
            }
            return plist["DeviceCertificate"] != nil && plist["HostCertificate"] != nil && plist["HostPrivateKey"] != nil
        }()

        let isRpJsonOrPlist: Bool = {
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return json["remote_unlock_host_key"] != nil
                    || json["peer_public_key"] != nil
                    || json["identifier"] != nil
                    || json["private_key"] != nil
            }
            if let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] {
                return plist["remote_unlock_host_key"] != nil || plist["ServiceID"] != nil
            }
            return false
        }()

        if isDirect {
            if !isClassicPlist {
                if isRpJsonOrPlist {
                    throw NSError(domain: "iSignKitPairing", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "导入失败：该文件是本地回环配对文件（RpPairingFile），请导入到下方「本地回环配对」。"
                    ])
                }
                throw NSError(domain: "iSignKitPairing", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "导入失败：不是有效的经典直连配对文件（缺少 DeviceCertificate / HostCertificate / HostPrivateKey）。"
                ])
            }
        } else {
            if !isRpJsonOrPlist {
                if isClassicPlist {
                    throw NSError(domain: "iSignKitPairing", code: 3, userInfo: [
                        NSLocalizedDescriptionKey: "导入失败：该文件是经典直连配对文件，请导入到上方「免 VPN 直连配对」。"
                    ])
                }
                throw NSError(domain: "iSignKitPairing", code: 4, userInfo: [
                    NSLocalizedDescriptionKey: "导入失败：不是有效的本地回环配对文件（RpPairingFile）。"
                ])
            }
        }

        let targetFileName = isDirect ? "direct_pairing.mobiledevicepairing" : "pairing.mobiledevicepairing"
        let dest = documentsDir.appendingPathComponent(targetFileName)
        try? fileManager.removeItem(at: dest)
        try data.write(to: dest, options: .atomic)

        if isDirect {
            directPairingFileName = sourceURL.lastPathComponent
        } else {
            pairingFileName = sourceURL.lastPathComponent
        }
        saveState()
    }

    func signAndInstallWithAppleID(
        app: ManagedApp,
        account: AppleSigningAccount,
        options: SigningOptions,
        onTwoFactorRequested: @escaping () -> Void
    ) async {
        let ipaFolder = documentsDir.appendingPathComponent("IPAs", isDirectory: true)
        let sourceIPA = ipaFolder.appendingPathComponent(app.ipaFileName)
        guard fileManager.fileExists(atPath: sourceIPA.path) else {
            signingState = .failed("原始 IPA 文件不存在")
            return
        }

        let directPairingURL = documentsDir.appendingPathComponent("direct_pairing.mobiledevicepairing")
        let loopbackPairingURL = documentsDir.appendingPathComponent("pairing.mobiledevicepairing")
        let pairingURL: URL
        if fileManager.fileExists(atPath: directPairingURL.path) {
            pairingURL = directPairingURL
        } else if fileManager.fileExists(atPath: loopbackPairingURL.path) {
            pairingURL = loopbackPairingURL
        } else {
            signingState = .failed("请先在「配对」页导入免 VPN 直连配对文件或本地回环配对文件")
            return
        }

        let effectiveBundleID = options.customBundleID.isEmpty ? app.bundleID : options.customBundleID
        let effectiveName = options.customDisplayName.isEmpty ? app.displayName : options.customDisplayName
        let effectiveVersion = options.customVersion.isEmpty ? app.version : options.customVersion

        signingState = .signing
        do {
            try await AppleIDAuthService.shared.installIPA(
                ipaPath: sourceIPA.path,
                pairingPath: pairingURL.path,
                account: account,
                customBundleID: options.customBundleID,
                customDisplayName: options.customDisplayName,
                onTwoFactorRequested: onTwoFactorRequested
            )
            if let idx = apps.firstIndex(where: { $0.id == app.id }) {
                apps[idx].bundleID = effectiveBundleID
                apps[idx].displayName = effectiveName
                apps[idx].version = effectiveVersion
                apps[idx].lastSignedAt = Date()
                apps[idx].expiresAt = Calendar.current.date(byAdding: .day, value: 7, to: Date())
                RenewalScheduler.shared.scheduleExpirationAlert(for: apps[idx])
            }
            let currentSelfBID = Bundle.main.bundleIdentifier ?? "com.isignkit.app"
            if effectiveBundleID == currentSelfBID || effectiveBundleID == "com.isignkit.app" || currentSelfBID.hasPrefix(effectiveBundleID + ".") {
                let newSelfExpiry = Calendar.current.date(byAdding: .day, value: 7, to: Date())
                selfExpiresAt = newSelfExpiry
                selfRenewalError = nil
                if let ts = newSelfExpiry?.timeIntervalSince1970 {
                    UserDefaults.standard.set(ts, forKey: "isignkit_self_expires_at")
                }
            }
            saveState()
            signingState = .completed("已通过 \(account.appleID) 真签名并安装到设备")
        } catch {
            signingState = .failed(error.localizedDescription)
        }
    }

    func renewSingleApp(
        _ app: ManagedApp,
        onTwoFactorRequested: @escaping () -> Void
    ) async {
        guard !isBatchRenewing, !renewingAppIDs.contains(app.id) else { return }
        renewingAppIDs.insert(app.id)
        isBatchRenewing = true
        defer {
            renewingAppIDs.remove(app.id)
            isBatchRenewing = false
        }

        if let certID = app.certificateID,
           let profID = app.profileID,
           let cert = certificates.first(where: { $0.id == certID }),
           let prof = profiles.first(where: { $0.id == profID }) {
            await signAndInstall(
                app: app,
                certificate: cert,
                profile: prof,
                options: SigningOptions()
            )
            return
        }

        appRenewalErrors[app.id] = nil

        guard let account = accounts.first else {
            let msg = "请先登录 Apple ID"
            signingState = .failed(msg)
            appRenewalErrors[app.id] = msg
            return
        }

        let directPairingURL = documentsDir.appendingPathComponent("direct_pairing.mobiledevicepairing")
        if fileManager.fileExists(atPath: directPairingURL.path) {
            signingState = .signing
            do {
                _ = try await AppleIDAuthService.shared.batchRenewProfiles(
                    account: account,
                    pairingPath: directPairingURL.path,
                    bundleIDs: [app.bundleID],
                    onTwoFactorRequested: onTwoFactorRequested
                )
                if let idx = apps.firstIndex(where: { $0.id == app.id }) {
                    apps[idx].lastSignedAt = Date()
                    apps[idx].expiresAt = Calendar.current.date(byAdding: .day, value: 7, to: Date())
                    RenewalScheduler.shared.scheduleExpirationAlert(for: apps[idx])
                }
                appRenewalErrors[app.id] = nil
                saveState()
                signingState = .completed("已通过 misagent 极速续签 7 天")
                return
            } catch {
                signingState = .failed(error.localizedDescription)
                appRenewalErrors[app.id] = error.localizedDescription
                return
            }
        }

        await signAndInstallWithAppleID(
            app: app,
            account: account,
            options: SigningOptions(),
            onTwoFactorRequested: onTwoFactorRequested
        )
    }

    func renewSelf(onTwoFactorRequested: @escaping () -> Void) async {
        guard !isBatchRenewing, !renewingSelf else { return }
        renewingSelf = true
        isBatchRenewing = true
        defer {
            renewingSelf = false
            isBatchRenewing = false
        }

        selfRenewalError = nil
        let directPairingURL = documentsDir.appendingPathComponent("direct_pairing.mobiledevicepairing")
        let loopbackPairingURL = documentsDir.appendingPathComponent("pairing.mobiledevicepairing")
        let pairingURL: URL
        let useBatchPath: Bool
        if fileManager.fileExists(atPath: directPairingURL.path) {
            pairingURL = directPairingURL
            useBatchPath = true
        } else if fileManager.fileExists(atPath: loopbackPairingURL.path) {
            pairingURL = loopbackPairingURL
            useBatchPath = false
        } else {
            let msg = "未导入配对文件"
            signingState = .failed("请先在「配对」页导入免 VPN 直连配对文件")
            selfRenewalError = msg
            return
        }

        guard let account = accounts.first else {
            let msg = "未登录 Apple ID"
            signingState = .failed("请先在「账号」页登录 Apple ID 账号")
            selfRenewalError = msg
            return
        }

        let selfBundleID = Bundle.main.bundleIdentifier ?? "com.isignkit.app"
        signingState = .signing
        do {
            if useBatchPath {
                _ = try await AppleIDAuthService.shared.batchRenewProfiles(
                    account: account,
                    pairingPath: pairingURL.path,
                    bundleIDs: [selfBundleID],
                    onTwoFactorRequested: onTwoFactorRequested
                )
            } else {
                try await AppleIDAuthService.shared.renewSelfProfile(
                    account: account,
                    pairingPath: pairingURL.path,
                    bundleID: selfBundleID,
                    onTwoFactorRequested: onTwoFactorRequested
                )
            }
            let newExpiry = Calendar.current.date(byAdding: .day, value: 7, to: Date())
            selfExpiresAt = newExpiry
            if let ts = newExpiry?.timeIntervalSince1970 {
                UserDefaults.standard.set(ts, forKey: "isignkit_self_expires_at")
            }
            selfRenewalError = nil
            signingState = .completed("iSignKit 自身续签完成（无需退出）")
        } catch {
            signingState = .failed(error.localizedDescription)
            selfRenewalError = error.localizedDescription
        }
    }

    @discardableResult
    func renewAllApps(
        onProgress: ((Int, Int) -> Void)? = nil,
        onTwoFactorRequested: @escaping () -> Void
    ) async -> (success: Bool, count: Int, message: String) {
        guard !isBatchRenewing else {
            return (false, 0, "正在续签中，请稍候")
        }
        guard let account = accounts.first else {
            let msg = "请先登录 Apple ID"
            selfRenewalError = msg
            return (false, 0, "续签失败：\(msg)")
        }
        let directPairingURL = documentsDir.appendingPathComponent("direct_pairing.mobiledevicepairing")
        guard fileManager.fileExists(atPath: directPairingURL.path) else {
            let msg = "请先导入直连配对文件"
            selfRenewalError = msg
            return (false, 0, "续签失败：\(msg)")
        }

        isBatchRenewing = true
        selfRenewalError = nil
        appRenewalErrors.removeAll()
        defer { isBatchRenewing = false }

        let signedApps = apps.filter { $0.lastSignedAt != nil && $0.certificateID == nil }
        let targets = signedApps.isEmpty ? apps.filter { $0.certificateID == nil } : signedApps
        let selfBundleID = Bundle.main.bundleIdentifier ?? "com.isignkit.app"

        var bundleIDs = targets.map { $0.bundleID }
        if !bundleIDs.contains(selfBundleID) {
            bundleIDs.append(selfBundleID)
        }

        batchRenewalStatus = "正在登录并准备续签 \(bundleIDs.count) 个应用..."
        onProgress?(0, bundleIDs.count)
        do {
            let renewedCount = try await AppleIDAuthService.shared.batchRenewProfiles(
                account: account,
                pairingPath: directPairingURL.path,
                bundleIDs: bundleIDs,
                onProgress: { [weak self] current, total, bid in
                    guard let self else { return }
                    let displayName: String
                    if bid == selfBundleID {
                        displayName = "iSignKit（自身）"
                    } else {
                        displayName = self.apps.first(where: { $0.bundleID == bid })?.displayName ?? bid
                    }
                    let msg = "正在续签第 \(current)/\(total) 个：\(displayName)"
                    self.batchRenewalStatus = msg
                    onProgress?(max(current - 1, 0), total)
                },
                onTwoFactorRequested: onTwoFactorRequested
            )
            for app in targets {
                if let idx = apps.firstIndex(where: { $0.id == app.id }) {
                    apps[idx].lastSignedAt = Date()
                    apps[idx].expiresAt = Calendar.current.date(byAdding: .day, value: 7, to: Date())
                    RenewalScheduler.shared.scheduleExpirationAlert(for: apps[idx])
                }
            }
            let selfExpiry = Calendar.current.date(byAdding: .day, value: 7, to: Date())
            selfExpiresAt = selfExpiry
            if let ts = selfExpiry?.timeIntervalSince1970 {
                UserDefaults.standard.set(ts, forKey: "isignkit_self_expires_at")
            }
            saveState()
            let doneSummary = "全部完成（共 \(renewedCount) 个）"
            onProgress?(bundleIDs.count, bundleIDs.count)
            signingState = .completed(doneSummary)
            batchRenewalStatus = "全部续签完成：共 \(renewedCount) 个应用（含自身，无需退出）"
            RenewalScheduler.shared.notifyBatchRenewalResult(
                success: true,
                statusText: "全部完成 · 已续签 \(renewedCount) 个应用（含自身）"
            )
            return (true, renewedCount, doneSummary)
        } catch {
            let errMsg = "批量续签失败：\(error.localizedDescription)"
            signingState = .failed(error.localizedDescription)
            selfRenewalError = error.localizedDescription
            for app in targets {
                appRenewalErrors[app.id] = error.localizedDescription
            }
            RenewalScheduler.shared.notifyBatchRenewalResult(
                success: false,
                statusText: errMsg
            )
            return (false, 0, errMsg)
        }
    }

    func signAndInstall(
        app: ManagedApp,
        certificate: SigningCertificate,
        profile: ProvisioningProfile,
        options: SigningOptions
    ) async {
        let ipaFolder = documentsDir.appendingPathComponent("IPAs", isDirectory: true)
        let sourceIPA = ipaFolder.appendingPathComponent(app.ipaFileName)
        guard fileManager.fileExists(atPath: sourceIPA.path) else {
            signingState = .failed("原始 IPA 文件不存在")
            return
        }

        let certFolder = documentsDir.appendingPathComponent("Certs", isDirectory: true)
        let p12URL = certFolder.appendingPathComponent(certificate.p12FileName)
        let profileURL = certFolder.appendingPathComponent(profile.fileName)
        guard fileManager.fileExists(atPath: p12URL.path),
              fileManager.fileExists(atPath: profileURL.path) else {
            signingState = .failed("所选 .p12 或 .mobileprovision 文件不存在，请重新导入")
            return
        }

        let directPairingURL = documentsDir.appendingPathComponent("direct_pairing.mobiledevicepairing")
        guard fileManager.fileExists(atPath: directPairingURL.path) else {
            signingState = .failed("请先在「配对」页导入免 VPN 直连配对文件")
            return
        }

        let effectiveBundleID = options.customBundleID.isEmpty ? app.bundleID : options.customBundleID
        let effectiveName = options.customDisplayName.isEmpty ? app.displayName : options.customDisplayName
        let effectiveVersion = options.customVersion.isEmpty ? app.version : options.customVersion

        signingState = .signing
        do {
            try await AppleIDAuthService.shared.installIPAWithP12(
                ipaPath: sourceIPA.path,
                p12Path: p12URL.path,
                p12Password: certificate.password,
                profilePath: profileURL.path,
                pairingPath: directPairingURL.path,
                customBundleID: options.customBundleID,
                customDisplayName: options.customDisplayName
            )
            if let idx = apps.firstIndex(where: { $0.id == app.id }) {
                apps[idx].bundleID = effectiveBundleID
                apps[idx].displayName = effectiveName
                apps[idx].version = effectiveVersion
                apps[idx].lastSignedAt = Date()
                apps[idx].expiresAt = Calendar.current.date(byAdding: .day, value: 7, to: Date())
                apps[idx].certificateID = certificate.id
                apps[idx].profileID = profile.id
                RenewalScheduler.shared.scheduleExpirationAlert(for: apps[idx])
            }
            let currentSelfBID = Bundle.main.bundleIdentifier ?? "com.isignkit.app"
            if effectiveBundleID == currentSelfBID || effectiveBundleID == "com.isignkit.app" || currentSelfBID.hasPrefix(effectiveBundleID + ".") {
                let newSelfExpiry = Calendar.current.date(byAdding: .day, value: 7, to: Date())
                selfExpiresAt = newSelfExpiry
                selfRenewalError = nil
                if let ts = newSelfExpiry?.timeIntervalSince1970 {
                    UserDefaults.standard.set(ts, forKey: "isignkit_self_expires_at")
                }
            }
            saveState()
            signingState = .completed("已通过 P12 证书真签名并免 VPN 安装到设备")
        } catch {
            signingState = .failed(error.localizedDescription)
        }
    }

    func deleteApp(_ app: ManagedApp) {
        let ipaFolder = documentsDir.appendingPathComponent("IPAs", isDirectory: true)
        try? fileManager.removeItem(at: ipaFolder.appendingPathComponent(app.ipaFileName))
        if let signed = app.signedIPAFileName {
            try? fileManager.removeItem(at: ipaFolder.appendingPathComponent(signed))
        }
        apps.removeAll { $0.id == app.id }
        saveState()
    }

    func clearCache() {
        let ipaFolder = documentsDir.appendingPathComponent("IPAs", isDirectory: true)
        try? fileManager.removeItem(at: ipaFolder)
        apps.removeAll()
        saveState()
    }

    private struct PersistedState: Codable {
        var apps: [ManagedApp]
        var certificates: [SigningCertificate]
        var profiles: [ProvisioningProfile]
        var accounts: [AppleSigningAccount]
        var directPairingFileName: String?
        var pairingFileName: String?
    }

    func saveState() {
        let payload = PersistedState(
            apps: apps,
            certificates: certificates,
            profiles: profiles,
            accounts: accounts,
            directPairingFileName: directPairingFileName,
            pairingFileName: pairingFileName
        )
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: stateFileURL, options: .atomic)
        }
    }

    private func loadState() {
        guard let data = try? Data(contentsOf: stateFileURL),
              let decoded = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            return
        }
        apps = decoded.apps
        certificates = decoded.certificates
        profiles = decoded.profiles
        accounts = decoded.accounts
        directPairingFileName = decoded.directPairingFileName
        pairingFileName = decoded.pairingFileName
    }

    // MARK: - URL 下载导入管理

    func startIPADownload(from url: URL) {
        let rawName = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        let cleaned = rawName
            .replacingOccurrences(of: ".ipa", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".tipa", with: "", options: .caseInsensitive)
        let displayName = cleaned.isEmpty ? "正在下载应用" : cleaned

        let item = IPADownloadItem(id: UUID(), sourceURL: url, displayName: displayName)
        activeDownloads.insert(item, at: 0)
        beginDownloadTask(for: item.id, url: url)
    }

    func retryIPADownload(id: UUID) {
        guard let idx = activeDownloads.firstIndex(where: { $0.id == id }) else { return }
        let url = activeDownloads[idx].sourceURL
        activeDownloads[idx].isDownloading = true
        activeDownloads[idx].progress = 0
        activeDownloads[idx].downloadedBytes = 0
        activeDownloads[idx].totalBytes = 0
        activeDownloads[idx].statusText = "正在重新连接..."
        activeDownloads[idx].errorMessage = nil
        beginDownloadTask(for: id, url: url)
    }

    func cancelIPADownload(id: UUID) {
        downloadTasks[id]?.cancel()
        downloadTasks.removeValue(forKey: id)
        downloadSessions[id]?.invalidateAndCancel()
        downloadSessions.removeValue(forKey: id)
        downloadDelegates.removeValue(forKey: id)
        activeDownloads.removeAll { $0.id == id }
    }

    private func beginDownloadTask(for id: UUID, url: URL) {
        downloadTasks[id]?.cancel()
        downloadSessions[id]?.invalidateAndCancel()

        let delegate = IPADownloadSessionDelegate(
            onProgress: { [weak self] written, expected in
                Task { @MainActor in
                    guard let self, let idx = self.activeDownloads.firstIndex(where: { $0.id == id }) else { return }
                    self.activeDownloads[idx].downloadedBytes = written
                    self.activeDownloads[idx].totalBytes = expected
                    let writtenStr = ByteCountFormatter.string(fromByteCount: written, countStyle: .file)
                    if expected > 0 {
                        let p = Double(written) / Double(expected)
                        self.activeDownloads[idx].progress = p
                        let expectedStr = ByteCountFormatter.string(fromByteCount: expected, countStyle: .file)
                        self.activeDownloads[idx].statusText = "正在下载 \(Int(p * 100))%（\(writtenStr) / \(expectedStr)）"
                    } else {
                        self.activeDownloads[idx].statusText = "正在下载（已接收 \(writtenStr)）"
                    }
                }
            },
            onFinished: { [weak self] tempFileURL, suggestedDisplayName in
                Task { @MainActor in
                    defer { try? FileManager.default.removeItem(at: tempFileURL) }
                    guard let self else { return }
                    self.cleanupDownloadSession(for: id)
                    if let idx = self.activeDownloads.firstIndex(where: { $0.id == id }) {
                        if let name = suggestedDisplayName, !name.isEmpty {
                            self.activeDownloads[idx].displayName = name
                        }
                        self.activeDownloads[idx].progress = 1.0
                        self.activeDownloads[idx].statusText = "正在解析并导入..."
                    }
                    do {
                        try self.importIPA(from: tempFileURL)
                        self.activeDownloads.removeAll { $0.id == id }
                    } catch {
                        if let idx = self.activeDownloads.firstIndex(where: { $0.id == id }) {
                            self.activeDownloads[idx].isDownloading = false
                            self.activeDownloads[idx].errorMessage = "导入失败：\(error.localizedDescription)"
                        }
                    }
                }
            },
            onFailed: { [weak self] errMsg in
                Task { @MainActor in
                    guard let self else { return }
                    self.cleanupDownloadSession(for: id)
                    if let idx = self.activeDownloads.firstIndex(where: { $0.id == id }) {
                        self.activeDownloads[idx].isDownloading = false
                        self.activeDownloads[idx].errorMessage = errMsg
                    }
                }
            }
        )

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        var request = URLRequest(url: url)
        request.setValue("iSignKit/1.0", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: request)

        downloadDelegates[id] = delegate
        downloadSessions[id] = session
        downloadTasks[id] = task
        task.resume()
    }

    private func cleanupDownloadSession(for id: UUID) {
        downloadTasks.removeValue(forKey: id)
        downloadSessions[id]?.finishTasksAndInvalidate()
        downloadSessions.removeValue(forKey: id)
        downloadDelegates.removeValue(forKey: id)
    }
}

private final class IPADownloadSessionDelegate: NSObject, URLSessionDownloadDelegate {
    let onProgress: (Int64, Int64) -> Void
    let onFinished: (URL, String?) -> Void
    let onFailed: (String) -> Void

    init(
        onProgress: @escaping (Int64, Int64) -> Void,
        onFinished: @escaping (URL, String?) -> Void,
        onFailed: @escaping (String) -> Void
    ) {
        self.onProgress = onProgress
        self.onFinished = onFinished
        self.onFailed = onFailed
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(http.statusCode) {
            onFailed("下载失败：服务器返回 HTTP \(http.statusCode)")
            return
        }

        let suggested = downloadTask.response?.suggestedFilename
        let fallback = downloadTask.originalRequest?.url?.lastPathComponent
        var fileName = (suggested?.isEmpty == false ? suggested : fallback) ?? "downloaded.ipa"
        if !fileName.lowercased().hasSuffix(".ipa") && !fileName.lowercased().hasSuffix(".tipa") {
            fileName += ".ipa"
        }
        let cleanedDisplay = fileName
            .replacingOccurrences(of: ".ipa", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".tipa", with: "", options: .caseInsensitive)

        let tempDest = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString.prefix(8))_\(fileName)")
        do {
            if FileManager.default.fileExists(atPath: tempDest.path) {
                try FileManager.default.removeItem(at: tempDest)
            }
            try FileManager.default.moveItem(at: location, to: tempDest)
            onFinished(tempDest, cleanedDisplay)
        } catch {
            onFailed("保存临时文件失败：\(error.localizedDescription)")
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        onFailed("下载失败：\(error.localizedDescription)")
    }
}
