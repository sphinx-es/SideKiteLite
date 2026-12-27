import Foundation

/// 共享常量配置（已移除软件源、越狱源、App Store、TestFlight 及小莺助手相关配置）
enum AppConstants {
    static let appGroupID = "group.com.zhosix.sidekite.lite"
    static let urlScheme = "sidekitelite"
    static let vpnExtensionBundleID = "com.zhosix.sidekite.lite.vpn"
    static let renewalTaskID = "com.zhosix.sidekite.lite.appleid.renewal"
    static let defaultOTAPort: UInt16 = 8089
}

/// 已导入或已签名的本地应用记录
struct ManagedApp: Identifiable, Codable, Hashable {
    let id: UUID
    var bundleID: String
    var displayName: String
    var version: String
    var buildNumber: String
    var minimumOSVersion: String
    var ipaFileName: String
    var signedIPAFileName: String?
    var importedAt: Date
    var lastSignedAt: Date?
    var expiresAt: Date?
    var certificateID: UUID?
    var profileID: UUID?

    var remainingDays: Int {
        guard let expiresAt else { return 0 }
        let seconds = expiresAt.timeIntervalSinceNow
        return max(0, Int(ceil(seconds / 86400.0)))
    }

    var isExpired: Bool {
        guard let expiresAt else { return false }
        return expiresAt <= Date()
    }
}

/// PKCS#12 签名证书信息
struct SigningCertificate: Identifiable, Codable, Hashable {
    let id: UUID
    var commonName: String
    var teamName: String
    var teamID: String
    var serialNumber: String
    var p12FileName: String
    var password: String
    var expiresAt: Date
    var createdAt: Date
}

/// 描述文件（.mobileprovision）解析信息
struct ProvisioningProfile: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var uuid: String
    var appIDName: String
    var teamIdentifier: String
    var bundleIDPattern: String
    var provisionedDevices: [String]
    var expirationDate: Date
    var fileName: String
    var isEnterprise: Bool

    var isExpired: Bool {
        expirationDate <= Date()
    }
}

/// 本地 Apple ID 签名账号（仅用于本地自签与 7 天续期）
struct AppleSigningAccount: Identifiable, Codable, Hashable {
    let id: UUID
    var appleID: String
    var teamID: String
    var teamName: String
    var anisetteServerURL: String
    var lastAuthenticatedAt: Date?
    var isFreeAccount: Bool
}

/// 签名配置选项
struct SigningOptions: Codable, Hashable {
    var customBundleID: String = ""
    var customDisplayName: String = ""
    var customVersion: String = ""
    var enableFileSharing: Bool = true
    var removeURLSchemes: Bool = false
    var autoInstallAfterSign: Bool = true
}

/// 签名任务状态
enum SigningTaskState: Equatable {
    case idle
    case unpacking
    case patchingPlist
    case signing
    case repacking
    case installing
    case completed(String)
    case failed(String)

    var descriptionText: String {
        switch self {
        case .idle: return "待命"
        case .unpacking: return "正在解包 IPA..."
        case .patchingPlist: return "正在写入描述文件与标识..."
        case .signing: return "正在执行 Mach-O 代码签名..."
        case .repacking: return "正在重新打包 IPA..."
        case .installing: return "正在唤醒系统 OTA 安装..."
        case .completed(let msg): return "完成：\(msg)"
        case .failed(let err): return "失败：\(err)"
        }
    }
}
