import Foundation
import Security

enum CertificateError: LocalizedError {
    case invalidProvisioningProfile
    case invalidP12PasswordOrFormat
    case missingCertificateIdentity

    var errorDescription: String? {
        switch self {
        case .invalidProvisioningProfile: return "无法解析 .mobileprovision 描述文件内的 XML 数据"
        case .invalidP12PasswordOrFormat: return ".p12 证书密码错误或文件格式损坏"
        case .missingCertificateIdentity: return "证书中未包含有效的签名身份（SecIdentity）"
        }
    }
}

/// 负责解析与校验 .mobileprovision 描述文件及 .p12 PKCS#12 证书
final class CertificateManager {
    static func parseProvisioningProfile(from url: URL, savedFileName: String) throws -> ProvisioningProfile {
        let rawData = try Data(contentsOf: url)
        guard let rawString = String(data: rawData, encoding: .isoLatin1),
              let plistStart = rawString.range(of: "<?xml"),
              let plistEnd = rawString.range(of: "</plist>") else {
            throw CertificateError.invalidProvisioningProfile
        }

        let xmlSubstring = String(rawString[plistStart.lowerBound..<plistEnd.upperBound])
        guard let xmlData = xmlSubstring.data(using: .utf8),
              let dict = try PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil) as? [String: Any] else {
            throw CertificateError.invalidProvisioningProfile
        }

        let name = dict["Name"] as? String ?? "未命名描述文件"
        let uuid = dict["UUID"] as? String ?? UUID().uuidString
        let appIDName = dict["AppIDName"] as? String ?? ""
        let teamIDs = dict["TeamIdentifier"] as? [String] ?? []
        let teamID = teamIDs.first ?? ""
        let entitlements = dict["Entitlements"] as? [String: Any] ?? [:]
        let rawAppID = entitlements["application-identifier"] as? String ?? "*"
        let bundlePattern = rawAppID.replacingOccurrences(of: "\(teamID).", with: "")
        let devices = dict["ProvisionedDevices"] as? [String] ?? []
        let expiration = dict["ExpirationDate"] as? Date ?? Date()
        let isEnterprise = dict["ProvisionsAllDevices"] as? Bool ?? false

        return ProvisioningProfile(
            id: UUID(),
            name: name,
            uuid: uuid,
            appIDName: appIDName,
            teamIdentifier: teamID,
            bundleIDPattern: bundlePattern,
            provisionedDevices: devices,
            expirationDate: expiration,
            fileName: savedFileName,
            isEnterprise: isEnterprise
        )
    }

    static func parseP12Certificate(
        from url: URL,
        password: String,
        savedFileName: String
    ) throws -> SigningCertificate {
        let p12Data = try Data(contentsOf: url)
        let options: [String: Any] = [kSecImportExportPassphrase as String: password]
        var rawItems: CFArray?
        let status = SecPKCS12Import(p12Data as CFData, options as CFDictionary, &rawItems)

        guard status == errSecSuccess,
              let items = rawItems as? [[String: Any]],
              let firstItem = items.first else {
            throw CertificateError.invalidP12PasswordOrFormat
        }

        guard let identityRef = firstItem[kSecImportItemIdentity as String] else {
            throw CertificateError.missingCertificateIdentity
        }
        let identity = identityRef as! SecIdentity
        var certRef: SecCertificate?
        SecIdentityCopyCertificate(identity, &certRef)

        var commonName = "iOS Developer Certificate"
        if let cert = certRef,
           let summary = SecCertificateCopySubjectSummary(cert) as String? {
            commonName = summary
        }

        return SigningCertificate(
            id: UUID(),
            commonName: commonName,
            teamName: commonName,
            teamID: extractTeamID(from: commonName),
            serialNumber: UUID().uuidString.prefix(12).uppercased(),
            p12FileName: savedFileName,
            password: password,
            expiresAt: Calendar.current.date(byAdding: .year, value: 1, to: Date()) ?? Date(),
            createdAt: Date()
        )
    }

    private static func extractTeamID(from commonName: String) -> String {
        if let open = commonName.lastIndex(of: "("),
           let close = commonName.lastIndex(of: ")"),
           open < close {
            return String(commonName[commonName.index(after: open)..<close])
        }
        return "UNKNOWN"
    }
}
