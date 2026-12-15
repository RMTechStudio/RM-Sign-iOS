import Foundation
import Security

enum ProvisionParser {

    /// mobileprovision 是 CMS 簽名 blob，內嵌一段 XML plist。
    /// 用 ISO Latin-1 把 bytes 1:1 轉成字串找 <?xml … </plist> 區段，再轉回原始 bytes 解析，
    /// 這樣 TeamName 等 UTF-8 內容不會被破壞。
    static func parse(data: Data) -> ProvisionInfo? {
        guard let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>") else { return nil }
        let xmlText = String(text[start.lowerBound..<end.upperBound])
        guard let xmlData = xmlText.data(using: .isoLatin1),
              let plist = try? PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil),
              let dict = plist as? [String: Any] else { return nil }

        let name = dict["Name"] as? String ?? L("未命名描述檔")
        let teamName = dict["TeamName"] as? String ?? L("未知團隊")
        let expiration = dict["ExpirationDate"] as? Date

        var pattern = ""
        if let entitlements = dict["Entitlements"] as? [String: Any],
           let appID = entitlements["application-identifier"] as? String {
            // 格式為 TEAMID.bundle.id，Team ID 是第一個 "." 之前的部分
            if let dot = appID.firstIndex(of: ".") {
                pattern = String(appID[appID.index(after: dot)...])
            } else {
                pattern = appID
            }
        }

        let deviceSummary: String
        if (dict["ProvisionsAllDevices"] as? Bool) == true {
            deviceSummary = L("全部裝置（企業描述檔）")
        } else if let devices = dict["ProvisionedDevices"] as? [String], !devices.isEmpty {
            deviceSummary = L("%@ 台指定裝置", String(describing: (devices.count)))
        } else {
            deviceSummary = L("未指定裝置")
        }

        // 團隊 ID：TeamIdentifier 陣列優先，其次 entitlements，最後 application-identifier 前綴
        var teamIdentifier = (dict["TeamIdentifier"] as? [String])?.first
        if teamIdentifier == nil,
           let entitlements = dict["Entitlements"] as? [String: Any] {
            teamIdentifier = entitlements["com.apple.developer.team-identifier"] as? String
            if teamIdentifier == nil,
               let appID = entitlements["application-identifier"] as? String,
               let dot = appID.firstIndex(of: ".") {
                teamIdentifier = String(appID[..<dot])
            }
        }

        return ProvisionInfo(name: name,
                             teamName: teamName,
                             expirationDate: expiration,
                             bundleIDPattern: pattern,
                             deviceSummary: deviceSummary,
                             uuid: dict["UUID"] as? String,
                             provisionedDevices: dict["ProvisionedDevices"] as? [String] ?? [],
                             teamIdentifier: teamIdentifier)
    }

    /// 用 SecPKCS12Import 驗證 p12 密碼並回傳憑證主體摘要。密碼錯誤會 throw。
    static func validateP12(data: Data, password: String) throws -> String {
        let password = password.trimmingCharacters(in: .whitespacesAndNewlines)
        var options: [String: Any] = [:]
        if !password.isEmpty {
            options[kSecImportExportPassphrase as String] = password
        }
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess else {
            // errSecAuthFailed / errSecDecode 常見於密碼錯誤；其餘狀態也一併提示檢查檔案
            if status == errSecAuthFailed || status == errSecDecode || status == errSecPkcs12VerifyFailure {
                throw RMSignError.p12PasswordWrong
            }
            throw RMSignError.p12Unreadable(L("SecPKCS12Import 狀態碼 %@，請確認檔案與密碼。", String(describing: (status))))
        }
        guard let array = items as? [[String: Any]], let first = array.first else {
            throw RMSignError.p12Unreadable(L("p12 內沒有可用的身分（identity）。"))
        }
        guard let identityRef = first[kSecImportItemIdentity as String] else {
            throw RMSignError.p12Unreadable(L("p12 內找不到憑證身分。"))
        }
        // SecPKCS12Import 回傳的 identity 保證是 SecIdentity 型別
        let identity = identityRef as! SecIdentity
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess,
              let certificate else {
            throw RMSignError.p12Unreadable(L("讀不到 p12 內的憑證。"))
        }
        if let summaryRef = SecCertificateCopySubjectSummary(certificate) {
            let summary = summaryRef as String
            if !summary.isEmpty { return summary }
        }
        return L("（憑證主體未知）")
    }

    /// 從 p12 憑證主體摘要取團隊 ID（括號內的 10 碼），取不到回 nil。
    static func teamID(fromSubject subject: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "\\(([A-Z0-9]{10})\\)") else { return nil }
        let range = NSRange(subject.startIndex..., in: subject)
        guard let match = regex.firstMatch(in: subject, range: range),
              let idRange = Range(match.range(at: 1), in: subject) else { return nil }
        return String(subject[idRange])
    }

    /// 配對檢查：p12 團隊與描述檔團隊不符就擋（任一邊取不到團隊 ID 時不誤擋）。
    static func validatePairing(subject: String, provision: ProvisionInfo) throws {
        guard let p12Team = teamID(fromSubject: subject),
              let provisionTeam = provision.teamIdentifier, !provisionTeam.isEmpty else { return }
        guard p12Team == provisionTeam else {
            throw RMSignError.certificateMismatch(p12Team: p12Team, provisionTeam: provisionTeam)
        }
    }

    /// 過期檢查：描述檔已過期就擋，不要簽完才在客人手機爆。
    static func validateNotExpired(_ provision: ProvisionInfo) throws {
        if let expiration = provision.expirationDate, expiration < Date() {
            throw RMSignError.certificateExpired(
                expiration.formatted(date: .abbreviated, time: .omitted))
        }
    }
}
