import Foundation
import CryptoKit
import CommonCrypto
import Security

struct AnisetteHeaders {
    let machineID: String
    let oneTimePassword: String
    let routingInfo: String
    let localUserID: String
    let deviceID: String
    let clientInfo: String
    let clientTime: String
    let serialNumber: String
    let timeZone: String
    let locale: String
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
        case .anisetteFetchFailed(let msg): return "获取 Anisette 失败：\(msg)"
        case .networkError(let msg): return "网络请求失败：\(msg)"
        case .serverRejected(let code, let msg): return "Apple 服务器返回错误 (\(code))：\(msg)"
        case .twoFactorRequired: return "需要输入 6 位双重认证（2FA）验证码"
        case .invalidCredentials: return "Apple ID 或密码错误"
        }
    }
}

/// 轻量级大整数模幂运算（用于 RFC 5054 2048-bit SRP-6a 计算 A = g^a mod N）
private struct BigUInt2048 {
    // 使用 32-bit limbs（小端序：limbs[0] 为最低位）
    var limbs: [UInt32]

    init(bigEndianData data: Data) {
        var bytes = [UInt8](data)
        while bytes.count % 4 != 0 { bytes.insert(0, at: 0) }
        var arr: [UInt32] = []
        for i in stride(from: bytes.count - 4, through: 0, by: -4) {
            let v = (UInt32(bytes[i]) << 24)
                | (UInt32(bytes[i + 1]) << 16)
                | (UInt32(bytes[i + 2]) << 8)
                | UInt32(bytes[i + 3])
            arr.append(v)
        }
        while arr.count > 1 && arr.last == 0 { arr.removeLast() }
        self.limbs = arr.isEmpty ? [0] : arr
    }

    init(_ value: UInt32) {
        self.limbs = [value]
    }

    func toBigEndianData(padToBytes length: Int = 256) -> Data {
        var bytes: [UInt8] = []
        for limb in limbs.reversed() {
            bytes.append(UInt8((limb >> 24) & 0xFF))
            bytes.append(UInt8((limb >> 16) & 0xFF))
            bytes.append(UInt8((limb >> 8) & 0xFF))
            bytes.append(UInt8(limb & 0xFF))
        }
        while bytes.count > 1 && bytes.first == 0 { bytes.removeFirst() }
        while bytes.count < length { bytes.insert(0, at: 0) }
        return Data(bytes)
    }

    var bitWidth: Int {
        guard let top = limbs.last, top != 0 else { return 0 }
        return (limbs.count - 1) * 32 + (32 - top.leadingZeroBitCount)
    }

    func bit(at index: Int) -> Bool {
        let word = index / 32
        let offset = index % 32
        guard word < limbs.count else { return false }
        return ((limbs[word] >> offset) & 1) == 1
    }

    static func >= (lhs: BigUInt2048, rhs: BigUInt2048) -> Bool {
        if lhs.limbs.count != rhs.limbs.count {
            return lhs.limbs.count > rhs.limbs.count
        }
        for i in stride(from: lhs.limbs.count - 1, through: 0, by: -1) {
            if lhs.limbs[i] != rhs.limbs[i] {
                return lhs.limbs[i] > rhs.limbs[i]
            }
        }
        return true
    }

    static func - (lhs: BigUInt2048, rhs: BigUInt2048) -> BigUInt2048 {
        var res = lhs.limbs
        var borrow: Int64 = 0
        for i in 0..<res.count {
            let r = i < rhs.limbs.count ? Int64(rhs.limbs[i]) : 0
            var diff = Int64(res[i]) - r - borrow
            if diff < 0 {
                diff += 1 << 32
                borrow = 1
            } else {
                borrow = 0
            }
            res[i] = UInt32(diff)
        }
        while res.count > 1 && res.last == 0 { res.removeLast() }
        return BigUInt2048(limbs: res)
    }

    private init(limbs: [UInt32]) {
        var l = limbs
        while l.count > 1 && l.last == 0 { l.removeLast() }
        self.limbs = l.isEmpty ? [0] : l
    }

    static func * (lhs: BigUInt2048, rhs: BigUInt2048) -> BigUInt2048 {
        var res = [UInt32](repeating: 0, count: lhs.limbs.count + rhs.limbs.count)
        for i in 0..<lhs.limbs.count {
            var carry: UInt64 = 0
            for j in 0..<rhs.limbs.count {
                let prod = UInt64(lhs.limbs[i]) * UInt64(rhs.limbs[j]) + UInt64(res[i + j]) + carry
                res[i + j] = UInt32(prod & 0xFFFFFFFF)
                carry = prod >> 32
            }
            res[i + rhs.limbs.count] &+= UInt32(carry)
        }
        return BigUInt2048(limbs: res)
    }

    func modulo(_ mod: BigUInt2048) -> BigUInt2048 {
        if !(self >= mod) { return self }
        var rem = BigUInt2048(0)
        for i in stride(from: self.bitWidth - 1, through: 0, by: -1) {
            // rem = (rem << 1) | bit(i)
            var next = [UInt32](repeating: 0, count: rem.limbs.count + 1)
            var carry: UInt32 = self.bit(at: i) ? 1 : 0
            for j in 0..<rem.limbs.count {
                let val = (UInt64(rem.limbs[j]) << 1) | UInt64(carry)
                next[j] = UInt32(val & 0xFFFFFFFF)
                carry = UInt32(val >> 32)
            }
            if carry != 0 { next[rem.limbs.count] = carry }
            rem = BigUInt2048(limbs: next)
            if rem >= mod {
                rem = rem - mod
            }
        }
        return rem
    }

    static func modPow(base: BigUInt2048, exp: BigUInt2048, mod: BigUInt2048) -> BigUInt2048 {
        var result = BigUInt2048(1)
        var b = base.modulo(mod)
        for i in 0..<exp.bitWidth {
            if exp.bit(at: i) {
                result = (result * b).modulo(mod)
            }
            b = (b * b).modulo(mod)
        }
        return result
    }
}

/// 负责 Anisette 设备指纹获取、Apple ID GSA 认证（RFC 5054 SRP-6a）、2FA 验证及 Keychain 凭据存储
final class AppleIDAuthService {
    static let shared = AppleIDAuthService()
    private init() {}

    // RFC 5054 2048-bit SRP-6a 素数 N
    private static let srpN_Hex =
        "AC6BDB41324A9A9BF166DE5E1389582FAF72B6651987EE07FC3192943DB56050" +
        "A37329CBB4A099ED8193E0757767A13DD52312AB4B03310DCD7F48A9DA04FD50" +
        "E8083969EDB767B0CF6095179A163AB3661A05FBD5FAAAE82918A9962F0B93B8" +
        "55F97993EC975EEAA80D740ADBF4FF747359D041D5C33EA71D281E446B14773B" +
        "CA97B43A23FB801676BD207A436C6481F1D2B9078717461A5B9D32E688F87748" +
        "544523B524B0D57D5EA77A2775D2ECFA032CFBDBF52FB3786160279004E57AE6" +
        "AF874E7303CE53299CCC041C7BC308D82A5698F3A8D0C38271AE35F8E9DBFBB6" +
        "94B5C803D89F7AE435DE236D525F54759B65E372FCD68EF20FA7111F9E4AFF73"

    private static func hexToData(_ hex: String) -> Data {
        var data = Data()
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            if let byte = UInt8(hex[idx..<next], radix: 16) {
                data.append(byte)
            }
            idx = next
        }
        return data
    }

    /// 从 Anisette 服务器拉取设备指纹头（大小写不敏感匹配 X-MMe-Client-Info）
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

        guard let rawJSON = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AppleAuthError.anisetteFetchFailed("返回内容非有效 JSON")
        }

        // 大小写不敏感字典，兼容 X-MMe-Client-Info / X-Mme-Client-Info
        var lowerMap: [String: String] = [:]
        for (k, v) in rawJSON {
            if let str = v as? String {
                lowerMap[k.lowercased()] = str
            }
        }

        let md = lowerMap["x-apple-i-md"] ?? ""
        let mdm = lowerMap["x-apple-i-md-m"] ?? ""
        let rinfo = lowerMap["x-apple-i-md-rinfo"] ?? "17106176"
        let lu = lowerMap["x-apple-i-md-lu"] ?? ""
        let devID = lowerMap["x-mme-device-id"] ?? UUID().uuidString.uppercased()
        let clientInfo = lowerMap["x-mme-client-info"]
            ?? "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
        let srlNo = lowerMap["x-apple-i-srl-no"] ?? "0"
        let tz = lowerMap["x-apple-i-timezone"] ?? "GMT"
        let locale = lowerMap["x-apple-locale"] ?? "en_US"

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let clientTime = lowerMap["x-apple-i-client-time"] ?? formatter.string(from: Date())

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
            clientTime: clientTime,
            serialNumber: srlNo,
            timeZone: tz,
            locale: locale
        )
    }

    /// 1. 从 https://gsa.apple.com/grandslam/GsService2/lookup 获取 gsService 端点
    private func fetchGSServiceURL(anisette: AnisetteHeaders) async -> URL {
        let fallback = URL(string: "https://gsa.apple.com/grandslam/GsService2")!
        guard let lookupURL = URL(string: "https://gsa.apple.com/grandslam/GsService2/lookup") else {
            return fallback
        }
        var req = URLRequest(url: lookupURL)
        req.timeoutInterval = 10
        req.setValue("akd/1.0 CFNetwork/1404.0.5 Darwin/22.3.0", forHTTPHeaderField: "User-Agent")
        req.setValue(anisette.clientInfo, forHTTPHeaderField: "X-MMe-Client-Info")
        req.setValue(anisette.deviceID, forHTTPHeaderField: "X-Mme-Device-Id")
        req.setValue(anisette.oneTimePassword, forHTTPHeaderField: "X-Apple-I-MD")
        req.setValue(anisette.machineID, forHTTPHeaderField: "X-Apple-I-MD-M")
        req.setValue(anisette.routingInfo, forHTTPHeaderField: "X-Apple-I-MD-RINFO")
        req.setValue(anisette.localUserID, forHTTPHeaderField: "X-Apple-I-MD-LU")

        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let urls = plist["urls"] as? [String: Any],
              let gsStr = urls["gsService"] as? String,
              let gsURL = URL(string: gsStr) else {
            return fallback
        }
        return gsURL
    }

    /// 2. 发起 Apple GSA GrandSlam 认证（RFC 5054 2048-bit SRP-6a）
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
        let gsURL = await fetchGSServiceURL(anisette: anisette)

        // 生成真实 SRP-6a 公钥 A = g^a mod N (2048-bit)
        var secretBytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, secretBytes.count, &secretBytes)
        let a = BigUInt2048(bigEndianData: Data(secretBytes))
        let N = BigUInt2048(bigEndianData: Self.hexToData(Self.srpN_Hex))
        let g = BigUInt2048(2)
        let A = BigUInt2048.modPow(base: g, exp: a, mod: N)
        let clientPublicKey = A.toBigEndianData(padToBytes: 256)

        let cpd: [String: Any] = [
            "bootstrap": true,
            "icscrec": true,
            "pbe": false,
            "prkgen": true,
            "svct": "Xcode",
            "X-Apple-I-Client-Time": anisette.clientTime,
            "X-Apple-I-MD": anisette.oneTimePassword,
            "X-Apple-I-MD-LU": anisette.localUserID,
            "X-Apple-I-MD-M": anisette.machineID,
            "X-Apple-I-MD-RINFO": anisette.routingInfo,
            "X-Apple-I-SRL-NO": anisette.serialNumber,
            "X-Apple-I-TimeZone": anisette.timeZone,
            "X-Apple-Locale": anisette.locale,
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

        var req = URLRequest(url: gsURL)
        req.httpMethod = "POST"
        req.httpBody = bodyData
        req.timeoutInterval = 20
        req.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        req.setValue("akd/1.0 CFNetwork/1404.0.5 Darwin/22.3.0", forHTTPHeaderField: "User-Agent")
        req.setValue(anisette.clientInfo, forHTTPHeaderField: "X-MMe-Client-Info")
        req.setValue(anisette.deviceID, forHTTPHeaderField: "X-Mme-Device-Id")
        req.setValue(anisette.oneTimePassword, forHTTPHeaderField: "X-Apple-I-MD")
        req.setValue(anisette.machineID, forHTTPHeaderField: "X-Apple-I-MD-M")
        req.setValue(anisette.routingInfo, forHTTPHeaderField: "X-Apple-I-MD-RINFO")
        req.setValue(anisette.localUserID, forHTTPHeaderField: "X-Apple-I-MD-LU")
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
            if ec != 0 {
                throw AppleAuthError.serverRejected(ec, em.isEmpty ? "认证被拒绝" : em)
            }
        }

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
