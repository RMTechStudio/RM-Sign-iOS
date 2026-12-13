import Foundation
import ZIPFoundation
import Zsign

/// 簽名核心：解壓 IPA → 用 Zsign 簽 .app bundle → 把 Payload 打包回 .ipa。
/// 所有函式都是同步阻塞的，呼叫端必須放在背景執行（Task.detached），不可卡 UI。
enum SigningEngine {

    /// 簽名日誌寫入 Documents/sign-log.txt，閃退後重開 App 也能看卡在哪一步。
    static func log(_ message: String) {
        let fm = FileManager.default
        let url = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sign-log.txt")
        let line = "[\(Date().formatted(date: .omitted, time: .standard))] \(message)\n"
        if let data = line.data(using: .utf8) {
            if fm.fileExists(atPath: url.path), let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile(); handle.write(data); try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    static func clearLog() {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sign-log.txt")
        try? "".write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - 檢查 IPA

    /// 解壓到暫存並解析 .app 的 Info.plist，給 UI 預覽用。暫存目錄用完由呼叫端刪除。
    static func inspect(ipaURL: URL) throws -> AppBundleInfo {
        // 只抽 Info.plist 與圖示，不整包解壓：349MB 級 IPA 預覽時全解壓
        // 會累積記憶體壓力，之後簽名解壓容易被系統殺掉閃退。
        let fm = FileManager.default
        let workDir = try makeTempDir(prefix: "inspect")
        defer { try? fm.removeItem(at: workDir) }
        guard let archive = Archive(url: ipaURL, accessMode: .read) else {
            throw RMSignError.unzipFailed("無法開啟 IPA（zip）檔案。")
        }
        var appDirName: String?
        for entry in archive {
            let parts = entry.path.split(separator: "/").map(String.init)
            guard parts.count >= 3, parts[0] == "Payload", parts[1].hasSuffix(".app") else { continue }
            let fileName = parts.last ?? ""
            let isInfoPlist = parts.count == 3 && fileName == "Info.plist"
            let isIcon = parts.count == 3 && fileName.lowercased().hasSuffix(".png")
                && fileName.lowercased().contains("appicon")
            guard isInfoPlist || isIcon else { continue }
            appDirName = parts[1]
            let destination = workDir.appendingPathComponent(entry.path)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = try archive.extract(entry, to: destination)
        }
        guard let appDirName else { throw RMSignError.noAppBundle }
        let appURL = workDir.appendingPathComponent("Payload").appendingPathComponent(appDirName)
        return try readAppInfo(appURL: appURL)
    }

    // MARK: - 簽名

    /// 完整簽名流程。custom* 只在使用者有修改時傳入，否則傳空字串（不修改）。
    /// progress 會在背景執行緒被呼叫，呼叫端自行切回 MainActor 更新 UI。
    static func sign(ipaURL: URL,
                     certificate: CertificateSet,
                     password: String,
                     customName: String,
                     customBundleID: String,
                     customVersion: String,
                     progress: @escaping @Sendable (String) -> Void) throws -> URL {
        let fm = FileManager.default
        clearLog()
        let ipaSize = (try? fm.attributesOfItem(atPath: ipaURL.path)[.size] as? Int64) ?? -1
        log("開始簽名：\(ipaURL.lastPathComponent)（\(ipaSize) bytes）")
        log("自訂名稱=\(customName) BundleID=\(customBundleID) 版本=\(customVersion)")
        let p12URL = FileLayout.p12URL(id: certificate.id)
        let provisionURL = FileLayout.provisionURL(id: certificate.id)
        guard fm.fileExists(atPath: p12URL.path), fm.fileExists(atPath: provisionURL.path) else {
            throw RMSignError.certificateFilesMissing
        }


        let workDir = try makeTempDir(prefix: "sign")
        defer { try? fm.removeItem(at: workDir) }

        log("解壓 IPA 中"); progress("解壓 IPA 中…")
        let appURL = try extractAppBundle(ipaURL: ipaURL, into: workDir)
        log("解壓完成：\(appURL.lastPathComponent)")
        let originalInfo = try readAppInfo(appURL: appURL)
        log("App 資訊：\(originalInfo.displayName) \(originalInfo.bundleID) \(originalInfo.version)")


        // 照 Feather 的呼叫方式：名稱/BundleID/版本自己改 Info.plist，
        // entitlements 從描述檔產生後傳路徑，不傳空字串自訂欄位（實測閃退）。
        // 移除擴展：Widget/分享擴展需要各自描述檔，用主 App 的 entitlements 簽
        // 會導致無法安裝（2026-12-14 IG 實測）。成熟工具預設移除 PlugIns/Watch。
        for sub in ["PlugIns", "Watch"] {
            let dir = appURL.appendingPathComponent(sub)
            if fm.fileExists(atPath: dir.path) {
                try? fm.removeItem(at: dir)
                log("已移除 \(sub)")
            }
        }
        try applyInfoPlistEdits(appURL: appURL, customName: customName,
                                customBundleID: customBundleID, customVersion: customVersion)
        let effectiveBundleID = customBundleID.isEmpty ? originalInfo.bundleID : customBundleID
        let entitlementsURL = try makeEntitlementsFile(provisionURL: provisionURL,
                                                        bundleID: effectiveBundleID,
                                                        in: workDir)
        // ZIPFoundation 解壓不還原 Unix 執行權限，主程式沒 +x 會「無法驗證完整性」
        // （2026-12-14 公車 App 實測）。簽名前把 .app 內檔案權限設為 755。
        if let enumerator = fm.enumerator(at: appURL, includingPropertiesForKeys: nil) {
            for case let fileURL as URL in enumerator {
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fileURL.path)
            }
        }
        log("已設定執行權限，entitlements 已產生，呼叫 Zsign 簽名")
        progress("簽名中…（大型 App 可能需要一點時間）")
        var completionOK: Bool?
        let ok = Zsign.sign(appPath: appURL.path,
                            provisionPath: provisionURL.path,
                            p12Path: p12URL.path,
                            p12Password: password,
                            entitlementsPath: entitlementsURL.path,
                            removeProvision: false) { success in
            completionOK = success
        }
        log("Zsign 回傳：\(ok)，completion：\(String(describing: completionOK))")
        guard ok else {
            throw RMSignError.signFailed("Zsign 回傳失敗。")
        }

        log("打包中"); progress("打包已簽名 IPA 中…")
        FileLayout.ensureDirectories()
        let outputName = FileLayout.sanitizedFileName(customName.isEmpty ? originalInfo.displayName : customName) + "-signed.ipa"
        let destination = FileLayout.signedDir.appendingPathComponent(outputName)
        // 同名舊檔直接取代，避免 Signed 資料夾越積越多
        try? fm.removeItem(at: destination)
        let payloadDir = workDir.appendingPathComponent("Payload", isDirectory: true)
        do {
            // shouldKeepParent: true 確保 zip 根目錄是 Payload/，符合 IPA 結構
            try fm.zipItem(at: payloadDir, to: destination, shouldKeepParent: true, compressionMethod: .deflate, progress: nil)
        } catch {
            throw RMSignError.zipFailed(error.localizedDescription)
        }
        log("完成：\(destination.lastPathComponent)"); progress("完成")
        return destination
    }

    // MARK: - 內部工具

    /// 修改 .app/Info.plist 的名稱、Bundle ID、版本（只改有傳入的欄位）
    private static func applyInfoPlistEdits(appURL: URL, customName: String,
                                            customBundleID: String, customVersion: String) throws {
        guard !customName.isEmpty || !customBundleID.isEmpty || !customVersion.isEmpty else { return }
        let plistURL = appURL.appendingPathComponent("Info.plist")
        guard var dict = NSDictionary(contentsOf: plistURL) as? [String: Any] else {
            throw RMSignError.invalidIPA(".app 內沒有可讀的 Info.plist。")
        }
        if !customName.isEmpty {
            dict["CFBundleDisplayName"] = customName
            dict["CFBundleName"] = customName
        }
        if !customBundleID.isEmpty { dict["CFBundleIdentifier"] = customBundleID }
        if !customVersion.isEmpty { dict["CFBundleShortVersionString"] = customVersion }
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
        try data.write(to: plistURL)
        log("Info.plist 已修改")
    }

    /// 從描述檔 Entitlements 產生 entitlements.plist，application-identifier
    /// 與 keychain-access-groups 換成目標 Bundle ID。
    private static func makeEntitlementsFile(provisionURL: URL, bundleID: String, in workDir: URL) throws -> URL {
        let data = try Data(contentsOf: provisionURL)
        guard let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>"),
              let xmlData = String(text[start.lowerBound..<end.upperBound]).data(using: .isoLatin1),
              let plist = try PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil) as? [String: Any],
              var entitlements = plist["Entitlements"] as? [String: Any] else {
            throw RMSignError.invalidIPA("描述檔解析失敗，無法產生 entitlements。")
        }
        let teamID = (plist["TeamIdentifier"] as? [String])?.first ?? ""
        if !teamID.isEmpty {
            entitlements["application-identifier"] = "\(teamID).\(bundleID)"
            entitlements["com.apple.developer.team-identifier"] = teamID
            if entitlements["keychain-access-groups"] != nil {
                entitlements["keychain-access-groups"] = ["\(teamID).\(bundleID)"]
            }
        }
        // 移除擴展後，app groups / associated domains 等權限與描述檔不符會擋安裝
        for key in ["com.apple.security.application-groups",
                    "com.apple.developer.associated-domains",
                    "com.apple.developer.icloud-container-identifiers",
                    "com.apple.developer.ubiquity-container-identifiers",
                    "com.apple.developer.icloud-services"] {
            entitlements.removeValue(forKey: key)
        }
        let outURL = workDir.appendingPathComponent("entitlements.plist")
        let outData = try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
        try outData.write(to: outURL)
        return outURL
    }

    private static func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RMSign-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            throw RMSignError.invalidIPA("建立暫存目錄失敗：\(error.localizedDescription)")
        }
        return dir
    }

    /// 解壓 IPA 到 workDir，回傳 Payload/*.app 的路徑
    private static func extractAppBundle(ipaURL: URL, into workDir: URL) throws -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: ipaURL.path) else {
            throw RMSignError.invalidIPA("找不到 IPA 檔案，可能已被刪除。")
        }
        do {
            // 逐檔串流解壓。路徑用字串拼接，不可用 appendingPathComponent(entry.path)
            // （含斜線的路徑會被編碼，2026-12-14 實測找不到 Payload 即此因）。
            guard let archive = Archive(url: ipaURL, accessMode: .read) else {
                throw RMSignError.unzipFailed("無法開啟 IPA（zip）檔案。")
            }
            var entryCount = 0
            for entry in archive {
                entryCount += 1
                guard !entry.path.split(separator: "/").contains("..") else { continue }
                let destination = URL(fileURLWithPath: workDir.path + "/" + entry.path)
                if entry.type == .directory {
                    try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                } else {
                    try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    _ = try archive.extract(entry, to: destination)
                }
            }
            log("解壓條目數：\(entryCount)")
        } catch let error as RMSignError {
            log("解壓失敗：\(error.localizedDescription)")
            throw error
        } catch {
            log("解壓失敗：\(error.localizedDescription)")
            throw RMSignError.unzipFailed(error.localizedDescription)
        }
        let payloadDir = workDir.appendingPathComponent("Payload", isDirectory: true)
        guard let contents = try? fm.contentsOfDirectory(at: payloadDir, includingPropertiesForKeys: nil) else {
            throw RMSignError.noAppBundle
        }
        guard let appURL = contents.first(where: { $0.pathExtension.lowercased() == "app" }) else {
            throw RMSignError.noAppBundle
        }
        return appURL
    }

    private static func readAppInfo(appURL: URL) throws -> AppBundleInfo {
        let plistURL = appURL.appendingPathComponent("Info.plist")
        guard let dict = NSDictionary(contentsOf: plistURL) as? [String: Any] else {
            throw RMSignError.invalidIPA(".app 內沒有可讀的 Info.plist。")
        }
        let displayName = (dict["CFBundleDisplayName"] as? String)
            ?? (dict["CFBundleName"] as? String)
            ?? appURL.deletingPathExtension().lastPathComponent
        return AppBundleInfo(
            displayName: displayName,
            bundleID: dict["CFBundleIdentifier"] as? String ?? "",
            version: dict["CFBundleShortVersionString"] as? String ?? "",
            build: dict["CFBundleVersion"] as? String ?? "",
            minimumOS: dict["MinimumOSVersion"] as? String ?? "",
            iconData: loadIconData(appURL: appURL, info: dict)
        )
    }

    /// 盡量找 App 圖示：先看 CFBundleIcons 宣告的檔名，再掃 .app 根目錄的 AppIcon*.png，取最大的
    private static func loadIconData(appURL: URL, info: [String: Any]) -> Data? {
        let fm = FileManager.default
        var candidateNames: [String] = []
        if let icons = info["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            for base in files {
                candidateNames.append(base + "@3x.png")
                candidateNames.append(base + "@2x.png")
                candidateNames.append(base + ".png")
            }
        }
        for name in candidateNames {
            let url = appURL.appendingPathComponent(name)
            if let data = try? Data(contentsOf: url) { return data }
        }
        guard let contents = try? fm.contentsOfDirectory(at: appURL, includingPropertiesForKeys: [.fileSizeKey]) else {
            return nil
        }
        let pngs = contents.filter {
            $0.pathExtension.lowercased() == "png" &&
            $0.lastPathComponent.lowercased().contains("appicon")
        }
        func fileSize(_ url: URL) -> Int {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey])
            return values?.fileSize ?? 0
        }
        let largest = pngs.max { fileSize($0) < fileSize($1) }
        guard let largest else { return nil }
        return try? Data(contentsOf: largest)
    }
}
