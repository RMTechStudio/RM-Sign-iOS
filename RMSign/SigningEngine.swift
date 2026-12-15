import Foundation
import UIKit
import ZIPFoundation
import Zip
import Zsign

/// 簽名核心：解壓 IPA → 用 Zsign 簽 .app bundle → 把 Payload 打包回 .ipa。
/// 所有函式都是同步阻塞的，呼叫端必須放在背景執行（Task.detached），不可卡 UI。
/// 進階簽名選項，全部預設關閉；沒開時行為與 v1.3.7 完全相同。
struct SigningOptions: Sendable {
    var fileSharingEnabled = false
    var customMinimumOS = ""
    var removeDeviceLimit = false
    var injectDylibURLs: [URL] = []
    /// 自訂 App 圖示圖片資料（nil 不改圖示）
    var customIconData: Data?
    /// 客人交付版：簽名前把證書三檔塞進 .app/BundledCert/（密碼寫入 cert.json）
    var embedCertificate = false
    var embedCertificateName = ""
    var embedCertificatePassword = ""
    /// 指定輸出檔名（空字串用預設 <名稱>-signed.ipa）
    var outputFileName = ""
    /// 指定輸出資料夾（nil 用 Signed；客人交付版用獨立資料夾，不進已簽名列表）
    var outputDirectory: URL?
}

enum SigningEngine {

    /// 即時日誌回呼（UI 顯示用），簽名結束後由呼叫端清掉。
    nonisolated(unsafe) static var logHandler: (@Sendable (String) -> Void)?

    /// 簽名日誌寫入 Documents/sign-log.txt，閃退後重開 App 也能看卡在哪一步。
    static func log(_ message: String) {
        logHandler?(message)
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
        // 選檔器 asCopy 檔案在沙盒內不需授權，但外部開啟的檔案要 security-scoped
        let accessed = ipaURL.startAccessingSecurityScopedResource()
        defer { if accessed { ipaURL.stopAccessingSecurityScopedResource() } }
        guard fm.fileExists(atPath: ipaURL.path) else {
            throw RMSignError.invalidIPA(L("找不到 IPA 檔案，可能已被刪除。"))
        }
        let workDir = try makeTempDir(prefix: "inspect")
        defer { try? fm.removeItem(at: workDir) }
        guard let archive = Archive(url: ipaURL, accessMode: .read) else {
            throw RMSignError.unzipFailed(L("無法開啟 IPA（zip）檔案。"))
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
                     options: SigningOptions = SigningOptions(),
                     progress: @escaping @Sendable (String) -> Void) throws -> URL {
        let fm = FileManager.default
        clearLog()
        let ipaSize = (try? fm.attributesOfItem(atPath: ipaURL.path)[.size] as? Int64) ?? -1
        log(L("開始簽名：%@（%@ bytes）", String(describing: (ipaURL.lastPathComponent)), String(describing: (ipaSize))))
        log(L("自訂名稱=%@ BundleID=%@ 版本=%@", String(describing: (customName)), String(describing: (customBundleID)), String(describing: (customVersion))))
        let password = password.trimmingCharacters(in: .whitespacesAndNewlines)
        let p12URL = FileLayout.p12URL(id: certificate.id)
        let provisionURL = FileLayout.provisionURL(id: certificate.id)
        guard fm.fileExists(atPath: p12URL.path), fm.fileExists(atPath: provisionURL.path) else {
            throw RMSignError.certificateFilesMissing
        }
        // 簽名前先擋配錯組/過期，不要簽完才在客人手機完整性失敗
        if let provisionData = try? Data(contentsOf: provisionURL),
           let provision = ProvisionParser.parse(data: provisionData) {
            try ProvisionParser.validatePairing(subject: certificate.certSubject, provision: provision)
            try ProvisionParser.validateNotExpired(provision)
        } else if let expiration = certificate.expirationDate, expiration < Date() {
            throw RMSignError.certificateExpired(
                expiration.formatted(date: .abbreviated, time: .omitted))
        }


        let workDir = try makeTempDir(prefix: "sign")
        defer { try? fm.removeItem(at: workDir) }

        log(L("解壓 IPA 中")); progress(L("解壓 IPA 中…"))
        let appURL = try extractAppBundle(ipaURL: ipaURL, into: workDir)
        log(L("解壓完成：%@", String(describing: (appURL.lastPathComponent))))
        let originalInfo = try readAppInfo(appURL: appURL)
        log(L("App 資訊：%@ %@ %@", String(describing: (originalInfo.displayName)), String(describing: (originalInfo.bundleID)), String(describing: (originalInfo.version))))


        // 照 Feather 的呼叫方式：名稱/BundleID/版本自己改 Info.plist，
        // entitlements 從描述檔產生後傳路徑，不傳空字串自訂欄位（實測閃退）。
        // 保留擴展（Feather 做法）：改 Bundle ID 時同步改寫擴展識別碼，
        // 不刪 PlugIns/Watch，避免功能消失。
        if !customBundleID.isEmpty {
            rewriteExtensionIdentifiers(appURL: appURL, originalBundleID: originalInfo.bundleID, newBundleID: customBundleID)
        }
        // 照 Feather：先刪舊描述檔與舊簽名，Zsign 簽名時重新嵌入
        for sub in ["embedded.mobileprovision", "_CodeSignature", "com.apple.WatchPlaceholder", "SignedByEsign"] {
            let item = appURL.appendingPathComponent(sub)
            if fm.fileExists(atPath: item.path) {
                try? fm.removeItem(at: item)
                log(L("已移除舊 %@", String(describing: (sub))))
            }
        }
        // 刪巢狀 _CodeSignature（Frameworks 內殘留舊簽名會干擾重簽）
        if let enumerator = fm.enumerator(at: appURL, includingPropertiesForKeys: nil) {
            for case let fileURL as URL in enumerator where fileURL.lastPathComponent == "_CodeSignature" {
                try? fm.removeItem(at: fileURL)
            }
        }
        try applyInfoPlistEdits(appURL: appURL, customName: customName,
                                customBundleID: customBundleID, customVersion: customVersion,
                                options: options)
        if let iconData = options.customIconData {
            try applyCustomIcon(iconData, into: appURL)
        }
        if !options.injectDylibURLs.isEmpty {
            try injectDylibs(options.injectDylibURLs, into: appURL)
        }
        if options.embedCertificate {
            try embedBundledCertificate(into: appURL, p12URL: p12URL, provisionURL: provisionURL,
                                        name: options.embedCertificateName,
                                        password: options.embedCertificatePassword)
        }
        // arm64e slice 修正（Feather 無條件執行）：主執行檔與 Frameworks 內 Mach-O
        fixupARM64eSlices(appURL: appURL)
        // 產生最小 entitlements：application-identifier 對齊實際 Bundle ID。
        // 不傳的話 Zsign 用描述檔整包 entitlements（app-id 是描述檔樣式、
        // 含不相符 app groups），客人裝置完整性驗證失敗（全能簽亦重寫 app-id）。
        let finalBundleID = customBundleID.isEmpty ? originalInfo.bundleID : customBundleID
        let entitlementsURL = try makeEntitlementsFile(provisionURL: provisionURL,
                                                        bundleID: finalBundleID, in: workDir)
        log(L("已產生 entitlements：%@", finalBundleID))
        log(L("呼叫 Zsign 簽名"))
        progress(L("簽名中…（大型 App 可能需要一點時間）"))
        var completionOK: Bool?
        let ok = Zsign.sign(appPath: appURL.path,
                            provisionPath: provisionURL.path,
                            p12Path: p12URL.path,
                            p12Password: password,
                            entitlementsPath: entitlementsURL.path,
                            removeProvision: false) { success in // false=保留 embedded.mobileprovision（實測 true 會移除，客人裝不了）
            completionOK = success
        }
        log(L("Zsign 回傳：%@，completion：%@", String(describing: (ok)), String(describing: (String(describing: completionOK)))))
        guard ok else {
            throw RMSignError.signFailed(L("Zsign 回傳失敗。"))
        }
        guard completionOK == true else {
            throw RMSignError.signFailed(L("Zsign 簽名未完成（completion 非成功），已停止打包。"))
        }
        // 簽後完整性自檢：CodeResources 沒生成代表半失敗，不產出裝不了的 IPA
        let codeResources = appURL.appendingPathComponent("_CodeSignature/CodeResources")
        guard fm.fileExists(atPath: codeResources.path) else {
            throw RMSignError.signFailed(L("簽名後缺少 _CodeSignature/CodeResources，已停止打包。"))
        }
        log(L("已確認簽名完整性（CodeResources 存在）"))
        // 此 Zsign wrapper 不嵌入描述檔（removeProvision true/false 實測都缺），
        // 簽後自行補入；embedded.mobileprovision 不在 CodeResources 封簽範圍，不破壞簽名。
        // 缺了它，沒裝過描述檔的裝置會完整性驗證失敗。
        let embeddedProvision = appURL.appendingPathComponent("embedded.mobileprovision")
        if !fm.fileExists(atPath: embeddedProvision.path) {
            try? fm.copyItem(at: provisionURL, to: embeddedProvision)
            log(L("已補入 embedded.mobileprovision"))
        }
        guard fm.fileExists(atPath: embeddedProvision.path) else {
            throw RMSignError.signFailed(L("簽名後缺少 embedded.mobileprovision，已停止打包。"))
        }
        log(L("已確認 embedded.mobileprovision 存在"))

        log(L("打包中")); progress(L("打包已簽名 IPA 中…"))
        FileLayout.ensureDirectories()
        let outputName = options.outputFileName.isEmpty
            ? FileLayout.sanitizedFileName(customName.isEmpty ? originalInfo.displayName : customName) + "-signed.ipa"
            : options.outputFileName
        let outputDir = options.outputDirectory ?? FileLayout.signedDir
        do {
            try fm.createDirectory(at: outputDir, withIntermediateDirectories: true)
        } catch {
            throw RMSignError.zipFailed(
                L("建立輸出資料夾失敗：%@", String(describing: (error.localizedDescription))))
        }
        let destination = outputDir.appendingPathComponent(outputName)
        let payloadDir = workDir.appendingPathComponent("Payload", isDirectory: true)
        // 先打包到暫存檔，成功才取代同名舊檔；打包失敗不毀掉上一份好的
        let tempOutput = outputDir
            .appendingPathComponent(".tmp-\(UUID().uuidString).ipa")
        do {
            // shouldKeepParent: true 確保 zip 根目錄是 Payload/，符合 IPA 結構
            try Zip.zipFiles(paths: [payloadDir], zipFilePath: tempOutput, password: nil, progress: nil)
            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: tempOutput)
            } else {
                try fm.moveItem(at: tempOutput, to: destination)
            }
        } catch {
            try? fm.removeItem(at: tempOutput)
            throw RMSignError.zipFailed(error.localizedDescription)
        }
        log(L("完成：%@", String(describing: (destination.lastPathComponent)))); progress(L("完成"))
        return destination
    }

    /// 製作客人交付版：把證書塞進未簽名 RM 簽名 IPA 的 .app/BundledCert/，
    /// 再用該證書簽名，輸出 Signed/RMSign-客人版-signed.ipa。
    /// 客人安裝後首次啟動會自動匯入內建證書並設為預設。
    /// 注意：交付版 IPA 內含 p12 與密碼，安裝連結勿公開（個人證書綁 UDID，
    /// 其他裝置裝不了，但仍不應公開散布）。
    static func makeCustomerDelivery(ipaURL: URL,
                                     certificate: CertificateSet,
                                     password: String,
                                     progress: @escaping @Sendable (String) -> Void) throws -> URL {
        // 先驗輸入身分：選錯成別的 App 會產出不會自動匯入證書的交付版
        let inputInfo = try inspect(ipaURL: ipaURL)
        guard inputInfo.bundleID == "com.cpmrm.RMSign" else {
            throw RMSignError.deliveryWrongApp(bundleID: inputInfo.bundleID)
        }
        log(L("客人交付版輸入版本：%@", inputInfo.version))
        var options = SigningOptions()
        options.embedCertificate = true
        options.embedCertificateName = certificate.name
        options.embedCertificatePassword = password
        options.outputFileName = "RMSign-客人版-signed.ipa"
        options.outputDirectory = FileLayout.deliveryDir
        return try sign(ipaURL: ipaURL, certificate: certificate, password: password,
                        customName: "", customBundleID: "", customVersion: "",
                        options: options, progress: progress)
    }

    /// 把證書三檔寫入 .app/BundledCert/（簽名前執行，Zsign 一併封簽）
    private static func embedBundledCertificate(into appURL: URL, p12URL: URL, provisionURL: URL,
                                                name: String, password: String) throws {
        let fm = FileManager.default
        let dir = appURL.appendingPathComponent("BundledCert", isDirectory: true)
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try fm.copyItem(at: p12URL, to: dir.appendingPathComponent("cert.p12"))
        try fm.copyItem(at: provisionURL, to: dir.appendingPathComponent("cert.mobileprovision"))
        let meta = BundledCertMeta(name: name, password: password)
        let data = try JSONEncoder().encode(meta)
        try data.write(to: dir.appendingPathComponent("cert.json"), options: .atomic)
        log(L("已內建證書到 BundledCert/（客人交付版）"))
    }

    // MARK: - 內部工具

    /// 修改 .app/Info.plist 的名稱、Bundle ID、版本（只改有傳入的欄位）
    private static func applyInfoPlistEdits(appURL: URL, customName: String,
                                            customBundleID: String, customVersion: String,
                                            options: SigningOptions = SigningOptions()) throws {
        guard !customName.isEmpty || !customBundleID.isEmpty || !customVersion.isEmpty
            || options.fileSharingEnabled || !options.customMinimumOS.isEmpty
            || options.removeDeviceLimit else { return }
        let plistURL = appURL.appendingPathComponent("Info.plist")
        guard var dict = NSDictionary(contentsOf: plistURL) as? [String: Any] else {
            throw RMSignError.invalidIPA(L(".app 內沒有可讀的 Info.plist。"))
        }
        if !customName.isEmpty {
            dict["CFBundleDisplayName"] = customName
            dict["CFBundleName"] = customName
        }
        if !customBundleID.isEmpty { dict["CFBundleIdentifier"] = customBundleID }
        if !customVersion.isEmpty { dict["CFBundleShortVersionString"] = customVersion; dict["CFBundleVersion"] = customVersion }
        if options.fileSharingEnabled {
            dict["UIFileSharingEnabled"] = true
            dict["LSSupportsOpeningDocumentsInPlace"] = true
            log(L("已開啟檔案訪問"))
        }
        if !options.customMinimumOS.isEmpty {
            dict["MinimumOSVersion"] = options.customMinimumOS
            log(L("最低版本改為 %@", String(describing: (options.customMinimumOS))))
        }
        if options.removeDeviceLimit {
            dict.removeValue(forKey: "UISupportedDevices")
            log(L("已移除裝置限制"))
        }
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
        try data.write(to: plistURL)
        log(L("Info.plist 已修改"))
    }

    /// 自訂 App 圖示：中心裁切成正方形、縮放成多尺寸 PNG 寫入 .app 根目錄，
    /// 更新 Info.plist 的 CFBundleIcons 指向新圖示，並刪舊圖示檔與
    /// CFBundleIconName（資產目錄引用），避免系統還用舊圖示。
    /// Assets.car 本身不刪（裡面可能還有其他素材），只移除圖示引用。
    private static func applyCustomIcon(_ imageData: Data, into appURL: URL) throws {
        guard let source = UIImage(data: imageData) else {
            throw RMSignError.signFailed(L("自訂圖示圖片無法讀取，請換一張圖片。"))
        }
        let fm = FileManager.default
        // (檔名不含副檔名, 像素邊長)：iPhone 60pt@2x/@3x、iPad 76pt@2x、83.5pt@2x、行銷 1024
        let variants: [(name: String, pixels: Int)] = [
            ("RMSignCustomIcon@2x", 120),
            ("RMSignCustomIcon@3x", 180),
            ("RMSignCustomIcon-76@2x", 152),
            ("RMSignCustomIcon-83.5@2x", 167),
            ("RMSignCustomIcon-1024", 1024),
        ]
        for variant in variants {
            guard let png = resizedIconPNG(source, pixels: variant.pixels) else {
                throw RMSignError.signFailed(L("自訂圖示產生失敗，請換一張圖片。"))
            }
            try png.write(to: appURL.appendingPathComponent(variant.name + ".png"), options: .atomic)
        }

        let plistURL = appURL.appendingPathComponent("Info.plist")
        guard var dict = NSDictionary(contentsOf: plistURL) as? [String: Any] else {
            throw RMSignError.invalidIPA(L(".app 內沒有可讀的 Info.plist。"))
        }
        // 先收集舊圖示檔名，更新引用後刪除
        var oldIconNames = Set<String>()
        func collectIconNames(from icons: Any?) {
            guard let icons = icons as? [String: Any],
                  let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
                  let files = primary["CFBundleIconFiles"] as? [String] else { return }
            for base in files {
                oldIconNames.insert(base)
                oldIconNames.insert(base + "@2x")
                oldIconNames.insert(base + "@3x")
            }
        }
        collectIconNames(from: dict["CFBundleIcons"])
        collectIconNames(from: dict["CFBundleIcons~ipad"])
        if let files = dict["CFBundleIconFiles"] as? [String] {
            for base in files {
                oldIconNames.insert(base)
                oldIconNames.insert(base + "@2x")
                oldIconNames.insert(base + "@3x")
            }
        }

        let iphoneIcons: [String: Any] = ["CFBundlePrimaryIcon": ["CFBundleIconFiles": ["RMSignCustomIcon"]]]
        let ipadIcons: [String: Any] = ["CFBundlePrimaryIcon": ["CFBundleIconFiles": ["RMSignCustomIcon-76", "RMSignCustomIcon-83.5"]]]
        dict["CFBundleIcons"] = iphoneIcons
        dict["CFBundleIcons~ipad"] = ipadIcons
        dict["CFBundleIconFiles"] = ["RMSignCustomIcon", "RMSignCustomIcon-76", "RMSignCustomIcon-83.5"]
        dict.removeValue(forKey: "CFBundleIconName")
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
        try data.write(to: plistURL)

        // 刪舊圖示檔（不刪剛寫的新圖示）；根目錄 AppIcon*.png 一併清掉
        let newNames = Set(variants.map { $0.name + ".png" })
        for name in oldIconNames {
            let fileName = name.hasSuffix(".png") ? name : name + ".png"
            if !newNames.contains(fileName) {
                try? fm.removeItem(at: appURL.appendingPathComponent(fileName))
            }
        }
        if let contents = try? fm.contentsOfDirectory(at: appURL, includingPropertiesForKeys: nil) {
            for fileURL in contents
            where fileURL.pathExtension.lowercased() == "png"
                && fileURL.lastPathComponent.lowercased().hasPrefix("appicon")
                && !newNames.contains(fileURL.lastPathComponent) {
                try? fm.removeItem(at: fileURL)
            }
        }
        log(L("已套用自訂圖示"))
    }

    /// 中心裁切正方形後縮放到指定像素，輸出不透明 PNG（透明處填白，App 圖示不可有 alpha）
    private static func resizedIconPNG(_ image: UIImage, pixels: Int) -> Data? {
        let size = CGSize(width: pixels, height: pixels)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let rendered = renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            // aspect-fill：短邊對齊畫布，長邊溢出裁掉（置中）
            let scale = max(size.width / image.size.width, size.height / image.size.height)
            let drawSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let origin = CGPoint(x: (size.width - drawSize.width) / 2,
                                 y: (size.height - drawSize.height) / 2)
            image.draw(in: CGRect(origin: origin, size: drawSize))
        }
        return rendered.pngData()
    }

    /// 產生最小 entitlements.plist：只留 application-identifier（團隊ID.BundleID）、
    /// team-identifier、get-task-allow=false、keychain-access-groups。
    /// 不帶入描述檔的 app groups/associated domains/icloud 等不相符權限，
    /// 否則客人裝置完整性驗證失敗。團隊 ID 取自描述檔 TeamIdentifier，
    /// 取不到時退回 application-identifier 前綴。
    private static func makeEntitlementsFile(provisionURL: URL, bundleID: String, in workDir: URL) throws -> URL {
        let data = try Data(contentsOf: provisionURL)
        guard let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>"),
              let xmlData = String(text[start.lowerBound..<end.upperBound]).data(using: .isoLatin1),
              let plist = try PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil) as? [String: Any] else {
            throw RMSignError.invalidIPA(L("描述檔解析失敗，無法產生 entitlements。"))
        }
        var teamID = (plist["TeamIdentifier"] as? [String])?.first ?? ""
        if teamID.isEmpty,
           let ent = plist["Entitlements"] as? [String: Any],
           let appID = ent["application-identifier"] as? String,
           let dot = appID.firstIndex(of: ".") {
            teamID = String(appID[..<dot])
        }
        guard !teamID.isEmpty else {
            throw RMSignError.invalidIPA(L("描述檔解析失敗，無法產生 entitlements。"))
        }
        let entitlements: [String: Any] = [
            "application-identifier": "\(teamID).\(bundleID)",
            "com.apple.developer.team-identifier": teamID,
            "get-task-allow": false,
            "keychain-access-groups": ["\(teamID).\(bundleID)"],
        ]
        let outURL = workDir.appendingPathComponent("entitlements.plist")
        let outData = try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
        try outData.write(to: outURL)
        return outURL
    }

    /// 修正 arm64e slice 的 CPU subtype（加上 CPU_SUBTYPE_LIB64 0x80000000），
    /// 否則 iOS 26 重簽後可能拒絕安裝。處理 fat 與 thin Mach-O。
    private static func fixupARM64eSlices(appURL: URL) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: appURL, includingPropertiesForKeys: [.isRegularFileKey]) else { return }
        for case let fileURL as URL in enumerator {
            guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  let handle = try? FileHandle(forUpdating: fileURL) else { continue }
            defer { try? handle.close() }
            guard let magicData = try? handle.read(upToCount: 4), magicData.count == 4 else { continue }
            let magic = magicData.withUnsafeBytes { $0.load(as: UInt32.self) }
            // fat: 0xcafebabe (big-endian in file)
            if magic == 0xBEBAFECA {
                try? handle.seek(toOffset: 4)
                guard let nData = try? handle.read(upToCount: 4), nData.count == 4 else { continue }
                let nArch = UInt32(bigEndian: nData.withUnsafeBytes { $0.load(as: UInt32.self) })
                for i in 0..<min(nArch, 16) {
                    let entryOffset = UInt64(8 + i * 20)
                    try? handle.seek(toOffset: entryOffset)
                    guard let entry = try? handle.read(upToCount: 20), entry.count == 20 else { continue }
                    let cpuType = UInt32(bigEndian: entry.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt32.self) })
                    let cpuSubtype = UInt32(bigEndian: entry.withUnsafeBytes { $0.load(fromByteOffset: 4, as: UInt32.self) })
                    // CPU_TYPE_ARM64 = 0x0100000C, arm64e subtype = 2
                    if cpuType == 0x0100000C && (cpuSubtype & 0x00FFFFFF) == 2 && (cpuSubtype & 0x80000000) == 0 {
                        var newSubtype = (cpuSubtype | 0x80000000).bigEndian
                        try? handle.seek(toOffset: entryOffset + 4)
                        try? handle.write(contentsOf: Data(bytes: &newSubtype, count: 4))
                        log(L("arm64e 修正：%@", String(describing: (fileURL.lastPathComponent))))
                    }
                }
            } else if magic == 0xFEEDFACF { // thin 64-bit, little-endian
                try? handle.seek(toOffset: 4)
                guard let cpuData = try? handle.read(upToCount: 8), cpuData.count == 8 else { continue }
                let cpuType = cpuData.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt32.self) }
                let cpuSubtype = cpuData.withUnsafeBytes { $0.load(fromByteOffset: 4, as: UInt32.self) }
                if cpuType == 0x0100000C && (cpuSubtype & 0x00FFFFFF) == 2 && (cpuSubtype & 0x80000000) == 0 {
                    var newSubtype = cpuSubtype | 0x80000000
                    try? handle.seek(toOffset: 8)
                    try? handle.write(contentsOf: Data(bytes: &newSubtype, count: 4))
                    log(L("arm64e 修正：%@", String(describing: (fileURL.lastPathComponent))))
                }
            }
        }
    }

    /// 改寫所有 .appex/.app（擴展與 Watch）的 Info.plist 識別碼前綴
    private static func rewriteExtensionIdentifiers(appURL: URL, originalBundleID: String, newBundleID: String) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: appURL, includingPropertiesForKeys: nil) else { return }
        for case let fileURL as URL in enumerator where fileURL.lastPathComponent == "Info.plist" {
            guard fileURL.deletingLastPathComponent() != appURL,
                  var dict = NSDictionary(contentsOf: fileURL) as? [String: Any] else { continue }
            var changed = false
            for key in ["CFBundleIdentifier", "WKCompanionAppBundleIdentifier", "WKAppBundleIdentifier"] {
                if let value = dict[key] as? String, value.hasPrefix(originalBundleID) {
                    dict[key] = newBundleID + value.dropFirst(originalBundleID.count)
                    changed = true
                }
            }
            if changed, let data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0) {
                try? data.write(to: fileURL)
                log(L("擴展識別碼已改寫：%@", String(describing: (fileURL.deletingLastPathComponent().lastPathComponent))))
            }
        }
    }


    // MARK: - dylib 注入

    /// 複製 dylib 進 .app 根目錄、改寫 CydiaSubstrate 路徑、
    /// 插入 LC_LOAD_DYLIB 到主執行檔。簽名前執行，Zsign 會一併重簽。
    private static func injectDylibs(_ dylibURLs: [URL], into appURL: URL) throws {
        let fm = FileManager.default
        let plistURL = appURL.appendingPathComponent("Info.plist")
        guard let dict = NSDictionary(contentsOf: plistURL) as? [String: Any],
              let executableName = dict["CFBundleExecutable"] as? String else {
            throw RMSignError.invalidIPA(L("找不到主執行檔名稱，無法注入 dylib。"))
        }
        let executableURL = appURL.appendingPathComponent(executableName)
        for source in dylibURLs {
            let destination = appURL.appendingPathComponent(source.lastPathComponent)
            try? fm.removeItem(at: destination)
            try fm.copyItem(at: source, to: destination)
            rewriteSubstratePath(in: destination)
            try insertLoadDylibCommand(into: executableURL,
                                       dylibPath: "@executable_path/\(source.lastPathComponent)")
            log(L("已注入 dylib：%@", String(describing: (source.lastPathComponent))))
        }
    }

    /// 把 dylib 內寫死的 CydiaSubstrate 路徑改成 @rpath 版本（原地改寫，尾端補 0）
    private static func rewriteSubstratePath(in fileURL: URL) {
        let oldPath = "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"
        let newPath = "@rpath/CydiaSubstrate.framework/CydiaSubstrate"
        guard var data = try? Data(contentsOf: fileURL),
              let oldData = oldPath.data(using: .utf8),
              let newData = newPath.data(using: .utf8) else { return }
        var replaced = false
        var searchRange = data.startIndex..<data.endIndex
        while let range = data.range(of: oldData, in: searchRange) {
            data.replaceSubrange(range.lowerBound..<range.lowerBound + newData.count, with: newData)
            for i in (range.lowerBound + newData.count)..<range.upperBound { data[i] = 0 }
            replaced = true
            searchRange = range.upperBound..<data.endIndex
        }
        if replaced {
            try? data.write(to: fileURL)
            log(L("已改寫 CydiaSubstrate 路徑：%@", String(describing: (fileURL.lastPathComponent))))
        }
    }

    /// 插入 LC_LOAD_DYLIB load command，處理 fat 與 thin 64-bit Mach-O。
    /// 利用 header 後的 padding 空間；空間不足時拋錯，不硬寫。
    private static func insertLoadDylibCommand(into executableURL: URL, dylibPath: String) throws {
        var data = try Data(contentsOf: executableURL)
        guard data.count >= 4 else { throw RMSignError.signFailed(L("主執行檔不是有效的 Mach-O。")) }
        let magic = data.withUnsafeBytes { $0.load(as: UInt32.self) }
        var sliceOffsets: [Int] = []
        if magic == 0xBEBAFECA { // fat, big-endian
            let nArch = Int(UInt32(bigEndian: data.withUnsafeBytes { $0.load(fromByteOffset: 4, as: UInt32.self) }))
            for i in 0..<min(nArch, 16) {
                let entry = 8 + i * 20
                guard entry + 20 <= data.count else { break }
                let offset = Int(UInt32(bigEndian: data.withUnsafeBytes { $0.load(fromByteOffset: entry + 8, as: UInt32.self) }))
                sliceOffsets.append(offset)
            }
        } else if magic == 0xFEEDFACF { // thin 64-bit
            sliceOffsets = [0]
        } else {
            throw RMSignError.signFailed(L("主執行檔不是 64-bit Mach-O，無法注入 dylib。"))
        }
        for slice in sliceOffsets {
            try insertLoadCommand(in: &data, sliceOffset: slice, dylibPath: dylibPath)
        }
        try data.write(to: executableURL)
    }

    private static func insertLoadCommand(in data: inout Data, sliceOffset: Int, dylibPath: String) throws {
        let headerSize = 32 // mach_header_64
        guard sliceOffset + headerSize <= data.count else {
            throw RMSignError.signFailed(L("Mach-O header 不完整。"))
        }
        func read32(_ offset: Int) -> UInt32 {
            data.withUnsafeBytes { $0.load(fromByteOffset: offset, as: UInt32.self) }
        }
        func write32(_ value: UInt32, at offset: Int) {
            var v = value
            data.replaceSubrange(offset..<offset + 4, with: Data(bytes: &v, count: 4))
        }
        let ncmds = read32(sliceOffset + 16)
        let sizeofcmds = Int(read32(sliceOffset + 20))
        // 已有相同路徑的 load command 就不重複插入
        let commandsStart = sliceOffset + headerSize
        let commandsEnd = commandsStart + sizeofcmds
        guard commandsEnd <= data.count else { throw RMSignError.signFailed(L("Mach-O load commands 超出檔案範圍。")) }
        if let pathData = dylibPath.data(using: .utf8),
           data.range(of: pathData, in: commandsStart..<commandsEnd) != nil {
            log(L("dylib 已存在於 load commands，略過：%@", String(describing: (dylibPath))))
            return
        }
        let pathBytes = Array(dylibPath.utf8) + [0]
        let cmdSize = (24 + pathBytes.count + 7) / 8 * 8
        // header 後 padding 必須全為 0 且足夠放新 command
        guard commandsEnd + cmdSize <= data.count,
              data[commandsEnd..<commandsEnd + cmdSize].allSatisfy({ $0 == 0 }) else {
            throw RMSignError.signFailed(L("主執行檔沒有足夠空間插入 dylib 連結。"))
        }
        var command = Data()
        for value: UInt32 in [0xC, UInt32(cmdSize), 24, 2, 0, 0] { // LC_LOAD_DYLIB
            var v = value
            command.append(Data(bytes: &v, count: 4))
        }
        command.append(contentsOf: pathBytes)
        command.append(Data(count: cmdSize - command.count))
        data.replaceSubrange(commandsEnd..<commandsEnd + cmdSize, with: command)
        write32(ncmds + 1, at: sliceOffset + 16)
        write32(UInt32(sizeofcmds + cmdSize), at: sliceOffset + 20)
    }

    private static func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RMSign-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            throw RMSignError.invalidIPA(L("建立暫存目錄失敗：%@", String(describing: (error.localizedDescription))))
        }
        return dir
    }

    /// 解壓 IPA 到 workDir，回傳 Payload/*.app 的路徑。
    /// 先把輸入複製成暫存 input.ipa 再解壓：Zip 函式庫只認登記過的副檔名，
    /// 下載/轉傳變體（.ipa 2、.ipa.1、.ipa4）直接解壓會丟 ZipError error 0
    /// （2026-12-15 交付製作實測；inspect 用 ZIPFoundation 不查副檔名所以預覽正常）。
    /// 複製同時避開 security-scoped 與選檔器暫存檔被系統清掉的問題。
    private static func extractAppBundle(ipaURL: URL, into workDir: URL) throws -> URL {
        let fm = FileManager.default
        let accessed = ipaURL.startAccessingSecurityScopedResource()
        defer { if accessed { ipaURL.stopAccessingSecurityScopedResource() } }
        guard fm.fileExists(atPath: ipaURL.path) else {
            throw RMSignError.invalidIPA(L("找不到 IPA 檔案，可能已被刪除。"))
        }
        let inputSize = (try? fm.attributesOfItem(atPath: ipaURL.path)[.size] as? Int64) ?? -1
        guard inputSize != 0 else {
            throw RMSignError.invalidIPA(L("IPA 檔案是空的（0 bytes），請重新下載或重新選擇。"))
        }
        do {
            try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        } catch {
            throw RMSignError.invalidIPA(L("建立暫存目錄失敗：%@", String(describing: (error.localizedDescription))))
        }
        let stagedIPA = workDir.appendingPathComponent("input.ipa")
        do {
            try? fm.removeItem(at: stagedIPA)
            try fm.copyItem(at: ipaURL, to: stagedIPA)
        } catch {
            throw RMSignError.unzipFailed(
                L("複製 IPA 到暫存失敗：%@（檔案可能已被移動或刪除，請重新選擇 IPA）",
                  String(describing: (error.localizedDescription))))
        }
        log(L("已複製 IPA 到暫存 input.ipa（原檔名 %@，%@ bytes）",
              String(describing: (ipaURL.lastPathComponent)), String(describing: (inputSize))))
        do {
            // 照 Feather 用 Zip 函式庫解壓（保留執行權限，ZIPFoundation 會遺失，
            // 2026-12-14 實測「無法驗證完整性」）。
            Zip.addCustomFileExtension("ipa")
            try Zip.unzipFile(stagedIPA, destination: workDir, overwrite: true, password: nil, progress: nil)
            log(L("Zip 解壓完成"))
        } catch let error as RMSignError {
            log(L("解壓失敗：%@", String(describing: (error.localizedDescription))))
            throw error
        } catch {
            log(L("解壓失敗：%@", String(describing: (error))))
            throw RMSignError.unzipFailed(
                L("Zip 解壓失敗（%@），檔案可能已損壞或不是完整 IPA，請重新下載後再試。",
                  String(describing: (error))))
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
            throw RMSignError.invalidIPA(L(".app 內沒有可讀的 Info.plist。"))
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
