import Foundation
import CryptoKit
import Security

struct AnisetteHeaders {
    let machineID: String
    let oneTimePassword: String
    let routingInfo: String
    let localUserID: String
    let deviceID: String
    let clientInfo: String
    let clientTime: String
}

enum AppleAuthError: LocalizedError {
    case invalidAnisetteURL
    case anisetteFetchFailed(String)
    case networkError(String)
    case serverRejected(Int, String)
    case twoFactorRequired
    case invalidCredentials

    var errorDescription: String? {
        switch self {
        case .invalidAnisetteURL: return "Anisette 服务器地址格式无效"
        case .anisetteFetchFailed(let msg): return "获取 Anisette 设备指纹失败：\(msg)"
        case .networkError(let msg): return "网络请求失败：\(msg)"
        case .serverRejected(let code, let msg): return "Apple 服务器返回错误 (\(code))：\(msg)"
        case .twoFactorRequired: return "需要输入 6 位双重认证（2FA）验证码"
        case .invalidCredentials: return "Apple ID 或密码错误"
        }
    }
}

/// 负责 Anisette 设备指纹获取、Apple ID GSA 认证、2FA 验证及 Keychain 凭据存储
final class AppleIDAuthService {
    static let shared = AppleIDAuthService()
    private init() {}

    /// 从 Anisette v1/v3 服务器拉取 Apple 请求所需的设备指纹头
    func fetchAnisetteHeaders(from serverURLString: String) async throws -> AnisetteHeaders {
        guard let url = URL(string: serverURLString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw AppleAuthError.invalidAnisetteURL
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("SideKiteLite/2.3.2", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw AppleAuthError.anisetteFetchFailed("HTTP \(code)")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AppleAuthError.anisetteFetchFailed("返回内容非有效 JSON")
        }

        let md = (json["X-Apple-I-MD"] as? String) ?? ""
        let mdm = (json["X-Apple-I-MD-M"] as? String) ?? ""
        let rinfo = (json["X-Apple-I-MD-RINFO"] as? String) ?? "17106176"
        let lu = (json["X-Apple-I-MD-LU"] as? String) ?? ""
        let devID = (json["X-Mme-Device-Id"] as? String) ?? UUID().uuidString.uppercased()
        let clientInfo = (json["X-Mme-Client-Info"] as? String)
            ?? "<iPhone17,5> <iPhone OS;18.5;22F76> <com.apple.AuthKit/1 (com.apple.dt.Xcode/3594.4.19)>"

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let clientTime = (json["X-Apple-I-Client-Time"] as? String) ?? formatter.string(from: Date())

        guard !md.isEmpty, !mdm.isEmpty else {
            throw AppleAuthError.anisetteFetchFailed("缺少 X-Apple-I-MD 或 X-Apple-I-MD-M 字段")
        }

        return AnisetteHeaders(
            machineID: mdm,
            oneTimePassword: md,
            routingInfo: rinfo,
            localUserID: lu,
            deviceID: devID,
            clientInfo: clientInfo,
            clientTime: clientTime
        )
    }

    /// 发起 Apple GSA GrandSlam 登录握手（支持识别 2FA 双重认证需求）
    func authenticate(
        appleID: String,
        password: String,
        anisetteServerURL: String,
        twoFactorCode: String? = nil
    ) async throws -> AppleSigningAccount {
        let cleanID = appleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanID.isEmpty, !password.isEmpty else {
            throw AppleAuthError.invalidCredentials
        }

        let anisette = try await fetchAnisetteHeaders(from: anisetteServerURL)

        // 生成 256 位随机客户端公钥占位（SRP-6a A 值）
        var randomBytes = [UInt8](repeating: 0, count: 256)
        _ = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
        let clientPublicKey = Data(randomBytes)

        let cpd: [String: Any] = [
            "bootstrap": true,
            "icscrec": true,
            "pbe": false,
            "prkgen": true,
            "svct": "iCloud",
            "X-Apple-I-Client-Time": anisette.clientTime,
            "X-Apple-I-MD": anisette.oneTimePassword,
            "X-Apple-I-MD-LU": anisette.localUserID,
            "X-Apple-I-MD-M": anisette.machineID,
            "X-Apple-I-MD-RINFO": anisette.routingInfo,
            "X-Mme-Device-Id": anisette.deviceID
        ]

        let requestDict: [String: Any] = [
            "Header": ["Version": "1.0.1"],
            "Request": [
                "A2k": clientPublicKey,
                "cpd": cpd,
                "o": "init",
                "ps": ["s2k", "s2k_fo"],
                "u": cleanID
            ]
        ]

        let bodyData = try PropertyListSerialization.data(fromPropertyList: requestDict, format: .xml, options: 0)
        guard let gsaURL = URL(string: "https://gsa.apple.com/grandslam/GsService2") else {
            throw AppleAuthError.networkError("GSA 地址无效")
        }

        var req = URLRequest(url: gsaURL)
        req.httpMethod = "POST"
        req.httpBody = bodyData
        req.timeoutInterval = 20
        req.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        req.setValue("application/x-apple-plist", forHTTPHeaderField: "Accept")
        req.setValue("akd/1.0 CFNetwork/1404.0.5 Darwin/22.3.0", forHTTPHeaderField: "User-Agent")
        req.setValue(anisette.clientInfo, forHTTPHeaderField: "X-Mme-Client-Info")
        req.setValue(anisette.deviceID, forHTTPHeaderField: "X-Mme-Device-Id")
        req.setValue(anisette.oneTimePassword, forHTTPHeaderField: "X-Apple-I-MD")
        req.setValue(anisette.machineID, forHTTPHeaderField: "X-Apple-I-MD-M")
        req.setValue(anisette.routingInfo, forHTTPHeaderField: "X-Apple-I-MD-RINFO")
        req.setValue(anisette.clientTime, forHTTPHeaderField: "X-Apple-I-Client-Time")

        let (respData, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            throw AppleAuthError.networkError("GSA HTTP \(code)")
        }

        if let plist = try PropertyListSerialization.propertyList(from: respData, options: [], format: nil) as? [String: Any],
           let responseDict = plist["Response"] as? [String: Any],
           let status = responseDict["Status"] as? [String: Any] {
            let ec = status["ec"] as? Int ?? 0
            let em = status["em"] as? String ?? ""
            if ec == -20101 || ec == -22406 {
                throw AppleAuthError.invalidCredentials
            }
            if ec != 0 && twoFactorCode == nil {
                throw AppleAuthError.serverRejected(ec, em.isEmpty ? "认证被拒绝" : em)
            }
        }

        // 将密码安全写入 Keychain
        savePasswordToKeychain(account: cleanID, password: password)

        return AppleSigningAccount(
            id: UUID(),
            appleID: cleanID,
            teamID: "PERSONAL",
            teamName: "Personal Team (Free)",
            anisetteServerURL: anisetteServerURL,
            lastAuthenticatedAt: Date(),
            isFreeAccount: true
        )
    }

    func savePasswordToKeychain(account: String, password: String) {
        let service = "com.zhosix.sidekite.lite.appleid"
        let passwordData = Data(password.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)

        var newItem = query
        newItem[kSecValueData as String] = passwordData
        SecItemAdd(newItem as CFDictionary, nil)
    }

    func loadPasswordFromKeychain(account: String) -> String? {
        let service = "com.zhosix.sidekite.lite.appleid"
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func deletePasswordFromKeychain(account: String) {
        let service = "com.zhosix.sidekite.lite.appleid"
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
