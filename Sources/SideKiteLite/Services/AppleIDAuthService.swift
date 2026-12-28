import Foundation
import Network
import Security

enum AppleAuthError: LocalizedError {
    case rustLoginFailed(String)
    case invalidCredentials

    var errorDescription: String? {
        switch self {
        case .rustLoginFailed(let msg): return msg
        case .invalidCredentials: return "Apple ID 或密码不能为空"
        }
    }
}

private final class TwoFactorBridgeContext {
    let semaphore = DispatchSemaphore(value: 0)
    var code: String?
    var codeCString: UnsafeMutablePointer<CChar>?
    let onRequestCode: () -> Void

    init(onRequestCode: @escaping () -> Void) {
        self.onRequestCode = onRequestCode
    }

    deinit {
        if let ptr = codeCString {
            free(ptr)
        }
    }
}

private final class RenewalProgressBridgeContext {
    let onProgress: (Int, Int, String) -> Void
    init(onProgress: @escaping (Int, Int, String) -> Void) {
        self.onProgress = onProgress
    }
}

private func rustRenewalProgressCallback(
    _ ctx: UnsafeMutableRawPointer?,
    _ current: Int,
    _ total: Int,
    _ bundleID: UnsafePointer<CChar>
) {
    guard let ctx else { return }
    let bridge = Unmanaged<RenewalProgressBridgeContext>.fromOpaque(ctx).takeUnretainedValue()
    let bid = String(cString: bundleID)
    DispatchQueue.main.async {
        bridge.onProgress(current, total, bid)
    }
}

private func rustTwoFactorCallback(_ ctx: UnsafeMutableRawPointer?) -> UnsafePointer<CChar>? {
    guard let ctx else { return nil }
    let context = Unmanaged<TwoFactorBridgeContext>.fromOpaque(ctx).takeUnretainedValue()
    DispatchQueue.main.async {
        context.onRequestCode()
    }
    context.semaphore.wait()
    guard let code = context.code, !code.isEmpty else { return nil }
    if let old = context.codeCString {
        free(old)
    }
    context.codeCString = strdup(code)
    return UnsafePointer(context.codeCString)
}

/// 通过 iloader 同款 Rust (isideload + Anisette v3 + GrandSlam) 引擎执行 Apple ID 登录与团队拉取
final class AppleIDAuthService {
    static let shared = AppleIDAuthService()
    private init() {}

    private var active2FAContext: TwoFactorBridgeContext?

    func submitTwoFactorCode(_ code: String) {
        active2FAContext?.code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        active2FAContext?.semaphore.signal()
    }

    func cancelTwoFactor() {
        active2FAContext?.code = nil
        active2FAContext?.semaphore.signal()
    }

    func authenticate(
        appleID: String,
        password: String,
        anisetteServerURL: String,
        onTwoFactorRequested: @escaping () -> Void
    ) async throws -> AppleSigningAccount {
        let cleanID = appleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanID.isEmpty, !password.isEmpty else {
            throw AppleAuthError.invalidCredentials
        }

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let storageDir = docs.appendingPathComponent("iloader_auth_storage", isDirectory: true).path

        let context = TwoFactorBridgeContext(onRequestCode: onTwoFactorRequested)
        self.active2FAContext = context

        let resultJSON: String = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let ctxPtr = Unmanaged.passUnretained(context).toOpaque()
                var errPtr: UnsafeMutablePointer<CChar>?

                let outPtr = cleanID.withCString { emailC in
                    password.withCString { passC in
                        anisetteServerURL.withCString { aniC in
                            storageDir.withCString { dirC in
                                sidekite_iloader_login(
                                    emailC,
                                    passC,
                                    aniC,
                                    dirC,
                                    rustTwoFactorCallback,
                                    ctxPtr,
                                    &errPtr
                                )
                            }
                        }
                    }
                }

                if let outPtr {
                    let str = String(cString: outPtr)
                    sidekite_free_cstr(outPtr)
                    continuation.resume(returning: str)
                } else {
                    let errStr = errPtr.map { String(cString: $0) } ?? "未知登录错误"
                    if let errPtr { sidekite_free_cstr(errPtr) }
                    continuation.resume(throwing: AppleAuthError.rustLoginFailed(errStr))
                }
            }
        }

        self.active2FAContext = nil

        var teamID = "PERSONAL"
        var teamName = "Personal Team"
        if let data = resultJSON.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            teamID = (obj["team_id"] as? String) ?? teamID
            teamName = (obj["team_name"] as? String) ?? teamName
        }

        savePasswordToKeychain(account: cleanID, password: password)

        return AppleSigningAccount(
            id: UUID(),
            appleID: cleanID,
            teamID: teamID,
            teamName: teamName,
            anisetteServerURL: anisetteServerURL,
            lastAuthenticatedAt: Date(),
            isFreeAccount: true
        )
    }

    /// 探测本机 _remotepairing._tcp 服务并解析出 (host, port)
    private func resolveRemotePairingEndpoint() async -> (String, UInt16) {
        await withCheckedContinuation { continuation in
            let lock = NSLock()
            var finished = false
            let browser = NWBrowser(for: .bonjour(type: "_remotepairing._tcp", domain: nil), using: .tcp)
            var activeConn: NWConnection?

            func finish(_ host: String, _ port: UInt16) {
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                activeConn?.cancel()
                browser.cancel()
                continuation.resume(returning: (host, port))
            }

            browser.browseResultsChangedHandler = { results, _ in
                guard let first = results.first else { return }
                let params = NWParameters.tcp
                if let ipOpts = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
                    ipOpts.version = .v4
                }
                let conn = NWConnection(to: first.endpoint, using: params)
                activeConn = conn
                conn.stateUpdateHandler = { state in
                    if case .ready = state,
                       case let .hostPort(host, port) = conn.currentPath?.remoteEndpoint {
                        let rawHost: String
                        switch host {
                        case .ipv4(let v4):
                            rawHost = v4.debugDescription.components(separatedBy: "%").first ?? "127.0.0.1"
                        case .ipv6(let v6):
                            let clean = v6.debugDescription.components(separatedBy: "%").first ?? "::1"
                            rawHost = "[\(clean)]"
                        case .name(let name, _):
                            rawHost = name
                        @unknown default:
                            rawHost = "127.0.0.1"
                        }
                        finish(rawHost, port.rawValue)
                    }
                }
                conn.start(queue: .global(qos: .userInitiated))
            }

            browser.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + 3.5) {
                finish("", 0)
            }
        }
    }

    /// 使用 iloader (isideload) + 配对文件通过免 VPN 直连 / RemotePairing 真签名并安装 IPA
    func installIPA(
        ipaPath: String,
        pairingPath: String,
        account: AppleSigningAccount,
        customBundleID: String = "",
        customDisplayName: String = "",
        onTwoFactorRequested: @escaping () -> Void
    ) async throws {
        let password = loadPasswordFromKeychain(account: account.appleID) ?? ""
        guard !password.isEmpty else {
            throw AppleAuthError.rustLoginFailed("未在 Keychain 找到 \(account.appleID) 的密码，请先重新登录 Apple ID")
        }

        let (rpHost, rpPort) = await resolveRemotePairingEndpoint()
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let storageDir = docs.appendingPathComponent("iloader_auth_storage", isDirectory: true).path
        let context = TwoFactorBridgeContext(onRequestCode: onTwoFactorRequested)
        self.active2FAContext = context

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let ctxPtr = Unmanaged.passUnretained(context).toOpaque()
                var errPtr: UnsafeMutablePointer<CChar>?

                let ok = account.appleID.withCString { emailC in
                    password.withCString { passC in
                        account.anisetteServerURL.withCString { aniC in
                            storageDir.withCString { dirC in
                                ipaPath.withCString { ipaC in
                                    pairingPath.withCString { pairC in
                                        rpHost.withCString { rpHostC in
                                            customBundleID.withCString { bidC in
                                                customDisplayName.withCString { nameC in
                                                    sidekite_iloader_install_ipa(
                                                        emailC,
                                                        passC,
                                                        aniC,
                                                        dirC,
                                                        ipaC,
                                                        pairC,
                                                        rpHostC,
                                                        rpPort,
                                                        bidC,
                                                        nameC,
                                                        rustTwoFactorCallback,
                                                        ctxPtr,
                                                        &errPtr
                                                    )
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                if ok {
                    continuation.resume()
                } else {
                    let errStr = errPtr.map { String(cString: $0) } ?? "安装失败"
                    if let errPtr { sidekite_free_cstr(errPtr) }
                    continuation.resume(throwing: AppleAuthError.rustLoginFailed(errStr))
                }
            }
        }
    }

    /// 从已登录 Apple ID 拉取/生成 .p12 证书与 .mobileprovision 描述文件
    func exportCertAndProfile(
        account: AppleSigningAccount,
        p12Path: String,
        p12Password: String,
        profilePath: String,
        bundleID: String = "",
        onTwoFactorRequested: @escaping () -> Void
    ) async throws {
        let password = loadPasswordFromKeychain(account: account.appleID) ?? ""
        guard !password.isEmpty else {
            throw AppleAuthError.rustLoginFailed("未在 Keychain 找到 \(account.appleID) 的密码，请先重新登录 Apple ID")
        }

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let storageDir = docs.appendingPathComponent("iloader_auth_storage", isDirectory: true).path
        let context = TwoFactorBridgeContext(onRequestCode: onTwoFactorRequested)
        self.active2FAContext = context

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let ctxPtr = Unmanaged.passUnretained(context).toOpaque()
                var errPtr: UnsafeMutablePointer<CChar>?

                let ok = account.appleID.withCString { emailC in
                    password.withCString { passC in
                        account.anisetteServerURL.withCString { aniC in
                            storageDir.withCString { dirC in
                                p12Path.withCString { p12C in
                                    p12Password.withCString { p12PassC in
                                        profilePath.withCString { profC in
                                            bundleID.withCString { bidC in
                                                sidekite_iloader_export_cert_and_profile(
                                                    emailC,
                                                    passC,
                                                    aniC,
                                                    dirC,
                                                    p12C,
                                                    p12PassC,
                                                    profC,
                                                    bidC,
                                                    rustTwoFactorCallback,
                                                    ctxPtr,
                                                    &errPtr
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                if ok {
                    continuation.resume()
                } else {
                    let errStr = errPtr.map { String(cString: $0) } ?? "拉取证书与描述文件失败"
                    if let errPtr { sidekite_free_cstr(errPtr) }
                    continuation.resume(throwing: AppleAuthError.rustLoginFailed(errStr))
                }
            }
        }
    }

    /// 使用本地 P12 + 描述文件执行真签名并通过免 VPN iDevice 直连安装 IPA
    func installIPAWithP12(
        ipaPath: String,
        p12Path: String,
        p12Password: String,
        profilePath: String,
        pairingPath: String,
        customBundleID: String,
        customDisplayName: String = ""
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                var errPtr: UnsafeMutablePointer<CChar>?
                let ok = ipaPath.withCString { ipaC in
                    p12Path.withCString { p12C in
                        p12Password.withCString { passC in
                            profilePath.withCString { profC in
                                pairingPath.withCString { pairC in
                                    customBundleID.withCString { bidC in
                                        customDisplayName.withCString { nameC in
                                            sidekite_p12_sign_and_install_ipa(
                                                ipaC,
                                                p12C,
                                                passC,
                                                profC,
                                                pairC,
                                                bidC,
                                                nameC,
                                                &errPtr
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                if ok {
                    continuation.resume()
                } else {
                    let errStr = errPtr.map { String(cString: $0) } ?? "P12 签名安装失败"
                    if let errPtr { sidekite_free_cstr(errPtr) }
                    continuation.resume(throwing: AppleAuthError.rustLoginFailed(errStr))
                }
            }
        }
    }

    /// 单次登录复用 DeveloperSession + HeartbeatClient + MisagentClient 批量极速续签（仅更新描述文件，几秒完成且不退出）
    func batchRenewProfiles(
        account: AppleSigningAccount,
        pairingPath: String,
        bundleIDs: [String],
        onProgress: @escaping (Int, Int, String) -> Void = { _, _, _ in },
        onTwoFactorRequested: @escaping () -> Void
    ) async throws -> Int {
        let password = loadPasswordFromKeychain(account: account.appleID) ?? ""
        guard !password.isEmpty else {
            throw AppleAuthError.rustLoginFailed("未在 Keychain 找到 \(account.appleID) 的密码，请先重新登录 Apple ID")
        }

        let jsonData = try JSONSerialization.data(withJSONObject: bundleIDs)
        let jsonString = String(data: jsonData, encoding: .utf8) ?? "[]"

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let storageDir = docs.appendingPathComponent("iloader_auth_storage", isDirectory: true).path
        let context = TwoFactorBridgeContext(onRequestCode: onTwoFactorRequested)
        let progressContext = RenewalProgressBridgeContext(onProgress: onProgress)
        self.active2FAContext = context

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let ctxPtr = Unmanaged.passUnretained(context).toOpaque()
                let progPtr = Unmanaged.passUnretained(progressContext).toOpaque()
                var errPtr: UnsafeMutablePointer<CChar>?

                let outPtr = withExtendedLifetime(progressContext) {
                    account.appleID.withCString { emailC in
                        password.withCString { passC in
                            account.anisetteServerURL.withCString { aniC in
                                storageDir.withCString { dirC in
                                    pairingPath.withCString { pairC in
                                        jsonString.withCString { jsonC in
                                            sidekite_batch_renew_profiles(
                                                emailC,
                                                passC,
                                                aniC,
                                                dirC,
                                                pairC,
                                                jsonC,
                                                rustRenewalProgressCallback,
                                                progPtr,
                                                rustTwoFactorCallback,
                                                ctxPtr,
                                                &errPtr
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                if let outPtr {
                    let str = String(cString: outPtr)
                    sidekite_free_cstr(outPtr)
                    continuation.resume(returning: Int(str) ?? bundleIDs.count)
                } else {
                    let errStr = errPtr.map { String(cString: $0) } ?? "批量续签失败"
                    if let errPtr { sidekite_free_cstr(errPtr) }
                    continuation.resume(throwing: AppleAuthError.rustLoginFailed(errStr))
                }
            }
        }
    }

    /// 仅通过 com.apple.misagent 更新自身最新 7 天描述文件（无需覆盖二进制，不退出本应用）
    func renewSelfProfile(
        account: AppleSigningAccount,
        pairingPath: String,
        bundleID: String,
        onTwoFactorRequested: @escaping () -> Void
    ) async throws {
        let password = loadPasswordFromKeychain(account: account.appleID) ?? ""
        guard !password.isEmpty else {
            throw AppleAuthError.rustLoginFailed("未在 Keychain 找到 \(account.appleID) 的密码，请先重新登录 Apple ID")
        }

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let storageDir = docs.appendingPathComponent("iloader_auth_storage", isDirectory: true).path
        let context = TwoFactorBridgeContext(onRequestCode: onTwoFactorRequested)
        self.active2FAContext = context

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let ctxPtr = Unmanaged.passUnretained(context).toOpaque()
                var errPtr: UnsafeMutablePointer<CChar>?

                let ok = account.appleID.withCString { emailC in
                    password.withCString { passC in
                        account.anisetteServerURL.withCString { aniC in
                            storageDir.withCString { dirC in
                                pairingPath.withCString { pairC in
                                    bundleID.withCString { bidC in
                                        sidekite_renew_self_profile(
                                            emailC,
                                            passC,
                                            aniC,
                                            dirC,
                                            pairC,
                                            bidC,
                                            rustTwoFactorCallback,
                                            ctxPtr,
                                            &errPtr
                                        )
                                    }
                                }
                            }
                        }
                    }
                }

                if ok {
                    continuation.resume()
                } else {
                    let errStr = errPtr.map { String(cString: $0) } ?? "自身描述文件续签失败"
                    if let errPtr { sidekite_free_cstr(errPtr) }
                    continuation.resume(throwing: AppleAuthError.rustLoginFailed(errStr))
                }
            }
        }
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
