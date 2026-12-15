import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// UIKit 文件選取器（取代 SwiftUI fileImporter）。
/// 2026-12-14 實機：fileImporter 在匯入證書 sheet 內點任何檔案都沒反應，
/// 改用 UIDocumentPickerViewController 直接呈現，asCopy 讓系統先把檔案
/// 複製進 App 沙盒暫存，避免 security-scoped / iCloud 佔位檔讀不到。
struct DocumentPicker: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    var onPick: (URL) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: DocumentPicker
        init(parent: DocumentPicker) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            parent.isPresented = false
            if let url = urls.first { parent.onPick(url) }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.isPresented = false
        }
    }
}

/// App 沙盒內的檔案佈局。
/// 證書與其 metadata 放在 Application Support（「檔案」App 看不到，避免 p12 被複製走）；
/// Imports / Signed 放 Documents，配合 UIFileSharingEnabled 讓「檔案」App 看得到。
/// 舊版證書在 Documents/Certificates，啟動時由 Store 遷移；遷移完成前
/// p12URL/provisionURL 會 fallback 到舊路徑，確保遷移失敗也不會遺失證書。
enum FileLayout {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    static var applicationSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }
    static var certificatesDir: URL { applicationSupport.appendingPathComponent("Certificates", isDirectory: true) }
    static var importsDir: URL { documents.appendingPathComponent("Imports", isDirectory: true) }
    static var signedDir: URL { documents.appendingPathComponent("Signed", isDirectory: true) }
    /// 客人交付版獨立資料夾（Application Support，不出現在已簽名列表、檔案 App 看不到）
    static var deliveryDir: URL { applicationSupport.appendingPathComponent("Delivery", isDirectory: true) }
    static var metadataFile: URL { applicationSupport.appendingPathComponent("certificates.json") }

    /// 舊版（v1.6.0 以前）證書位置，僅供遷移與 fallback 讀取
    static var legacyCertificatesDir: URL { documents.appendingPathComponent("Certificates", isDirectory: true) }
    static var legacyMetadataFile: URL { documents.appendingPathComponent("certificates.json") }

    /// 新匯入證書的目錄（一律寫 Application Support）
    static func newCertificateDir(id: UUID) -> URL {
        certificatesDir.appendingPathComponent(id.uuidString, isDirectory: true)
    }
    static func legacyCertificateDir(id: UUID) -> URL {
        legacyCertificatesDir.appendingPathComponent(id.uuidString, isDirectory: true)
    }
    /// 解析證書目錄：新位置存在用新位置，否則 fallback 舊位置（遷移未完成/失敗時），
    /// 兩邊都不存在回傳新位置。
    static func certificateDir(id: UUID) -> URL {
        let fm = FileManager.default
        let newDir = newCertificateDir(id: id)
        if fm.fileExists(atPath: newDir.path) { return newDir }
        let legacyDir = legacyCertificateDir(id: id)
        if fm.fileExists(atPath: legacyDir.path) { return legacyDir }
        return newDir
    }
    static func p12URL(id: UUID) -> URL {
        certificateDir(id: id).appendingPathComponent("cert.p12")
    }
    static func provisionURL(id: UUID) -> URL {
        certificateDir(id: id).appendingPathComponent("profile.mobileprovision")
    }

    static func ensureDirectories() {
        let fm = FileManager.default
        for dir in [certificatesDir, importsDir, signedDir, deliveryDir] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    /// 若目標已存在，回傳加了 -2、-3… 的不衝突路徑
    static func uniqueURL(in dir: URL, fileName: String) -> URL {
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent(fileName)
        if !fm.fileExists(atPath: candidate.path) { return candidate }
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var index = 2
        while true {
            let name = ext.isEmpty ? "\(base)-\(index)" : "\(base)-\(index).\(ext)"
            candidate = dir.appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            index += 1
        }
    }

    static func sanitizedFileName(_ raw: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let cleaned = raw.components(separatedBy: bad).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "App" : cleaned
    }
}

/// 一組證書（p12 + mobileprovision）的 metadata。密碼不存這裡，只存 Keychain。
struct CertificateSet: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var createdAt: Date
    var provisionName: String
    var teamName: String
    var expirationDate: Date?
    /// 由描述檔 application-identifier 推導的 Bundle ID 樣式，例如 com.example.* 或 com.example.app
    var bundleIDPattern: String
    var deviceSummary: String
    /// p12 內憑證的主體摘要（SecCertificateCopySubjectSummary）
    var certSubject: String
    var isDefault: Bool
    /// 描述檔 UUID，內建證書自動匯入去重用（舊 metadata 無此欄位，optional 相容）
    var provisionUUID: String?
    /// 描述檔 ProvisionedDevices（本機顯示 UDID 用，不上傳；舊 metadata 無此欄位）
    var provisionedDevices: [String]?

    var isWildcard: Bool { bundleIDPattern.contains("*") }

    var daysUntilExpiration: Int? {
        guard let expirationDate else { return nil }
        return Calendar.current.dateComponents([.day], from: Date(), to: expirationDate).day
    }

    var expirationText: String {
        guard let expirationDate else { return L("到期日未知") }
        let dateText = expirationDate.formatted(date: .abbreviated, time: .omitted)
        guard let days = daysUntilExpiration else { return dateText }
        if days < 0 { return L("%@（已過期 %@ 天）", String(describing: (dateText)), String(describing: (-days))) }
        if days == 0 { return L("%@（今天到期）", String(describing: (dateText))) }
        return L("%@（剩 %@ 天）", String(describing: (dateText)), String(describing: (days)))
    }

    /// 固定 Bundle ID 的描述檔回傳該值；萬用描述檔回傳 nil
    var fixedBundleID: String? {
        guard !bundleIDPattern.isEmpty, !isWildcard else { return nil }
        return bundleIDPattern
    }

    func matches(bundleID: String) -> Bool {
        if bundleIDPattern.isEmpty || bundleIDPattern == "*" { return true }
        if isWildcard {
            let prefix = String(bundleIDPattern.dropLast()) // 去掉結尾 *
            return bundleID.hasPrefix(prefix)
        }
        return bundleID == bundleIDPattern
    }
}

/// 解析 mobileprovision 得到的資訊
struct ProvisionInfo {
    var name: String
    var teamName: String
    var expirationDate: Date?
    var bundleIDPattern: String
    var deviceSummary: String
    var uuid: String?
    var provisionedDevices: [String] = []
    /// 描述檔團隊 ID（TeamIdentifier / entitlements team-identifier），配對檢查用
    var teamIdentifier: String?
}

/// Documents 內的一個 .ipa 檔案（匯入或已簽名）
struct StoredFile: Identifiable, Equatable {
    var url: URL
    var size: Int64
    var modifiedAt: Date

    var id: String { url.path }
    var name: String { url.lastPathComponent }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }
    var dateText: String { modifiedAt.formatted(date: .abbreviated, time: .shortened) }
}

/// 解壓 IPA 後從 .app/Info.plist 讀到的資訊
struct AppBundleInfo {
    var displayName: String
    var bundleID: String
    var version: String
    var build: String
    var minimumOS: String
    var iconData: Data?
}

/// fileImporter 用的 UTType。
/// p12 / mobileprovision / ipa 在 iOS 上沒有穩定的系統 UTI：以副檔名建立的
/// UTType 與檔案實際的 UTI 對不上時，Files 選檔畫面會把檔案反灰不能點
/// （2026-12-14 實機發生）。因此一律用 .data 放行所有檔案，
/// 選檔後再由各畫面檢查副檔名（handlePicked 已檢查，IPA 由 importIPA 檢查）。
enum FileTypes {
    static func types(forExtension ext: String) -> [UTType] {
        [.data]
    }
    static var ipa: [UTType] { types(forExtension: "ipa") }
    static var p12: [UTType] { types(forExtension: "p12") }
    static var mobileprovision: [UTType] { types(forExtension: "mobileprovision") }

    /// 正規化副檔名：下載/轉傳常變成 .ipa4、.ipa.1、.IPA 等，一律視為 ipa。
    static func normalizedExtension(of url: URL) -> String {
        var ext = url.pathExtension.lowercased()
        while let last = ext.last, last.isNumber || last == "." || last == " " { ext.removeLast() }
        if ["ipa", "p12", "mobileprovision"].contains(ext) { return ext }
        let name = url.lastPathComponent.lowercased()
        for known in ["mobileprovision", "p12", "ipa"] {
            if name.range(of: "\\." + known + "([ .][0-9]+)?$", options: .regularExpression) != nil
                || name.range(of: "\\." + known + "[0-9]+$", options: .regularExpression) != nil {
                return known
            }
        }
        return ext
    }
}

enum RMSignError: LocalizedError {
    case wrongExtension(expected: String, got: String)
    case p12PasswordWrong
    case p12Unreadable(String)
    case provisionUnreadable
    case copyFailed(String)
    case invalidIPA(String)
    case noAppBundle
    case unzipFailed(String)
    case zipFailed(String)
    case signFailed(String)
    case certificateFilesMissing
    case passwordMissing
    case bundleIDMismatch(pattern: String, bundleID: String)
    case certificateMismatch(p12Team: String, provisionTeam: String)
    case certificateExpired(String)
    case deliveryWrongApp(bundleID: String)

    var errorDescription: String? {
        switch self {
        case .wrongExtension(let expected, let got):
            return L("檔案類型不對：需要 .%@ 檔案，你選的是 .%@。", String(describing: (expected)), String(describing: (got)))
        case .p12PasswordWrong:
            return L("p12 密碼錯誤（或檔案已損壞），請確認密碼後再匯入。")
        case .p12Unreadable(let detail):
            return L("讀不到 p12 內容：%@", String(describing: (detail)))
        case .provisionUnreadable:
            return L("解析 mobileprovision 失敗，檔案可能已損壞或不是有效的描述檔。")
        case .copyFailed(let detail):
            return L("複製檔案失敗：%@", String(describing: (detail)))
        case .invalidIPA(let detail):
            return L("IPA 結構異常：%@", String(describing: (detail)))
        case .noAppBundle:
            return L("IPA 裡找不到 Payload/*.app，這可能不是有效的 IPA 檔案。")
        case .unzipFailed(let detail):
            return L("解壓 IPA 失敗：%@", String(describing: (detail)))
        case .zipFailed(let detail):
            return L("打包簽名後 IPA 失敗：%@", String(describing: (detail)))
        case .signFailed(let detail):
            return L("簽名失敗：%@ 常見原因：證書已被撤銷或過期、描述檔與證書不配對、Bundle ID 與描述檔不符。", String(describing: (detail)))
        case .certificateFilesMissing:
            return L("找不到這組證書的 p12 或描述檔檔案，請重新匯入證書。")
        case .passwordMissing:
            return L("Keychain 裡找不到這組證書的密碼，請刪除後重新匯入證書。")
        case .bundleIDMismatch(let pattern, let bundleID):
            return L("Bundle ID「%@」與描述檔樣式「%@」不符，簽出來也無法安裝，請先改成符合的值。", String(describing: (bundleID)), String(describing: (pattern)))
        case .certificateMismatch(let p12Team, let provisionTeam):
            return L("證書與描述檔不配對：p12 團隊 %@，描述檔團隊 %@，請確認是同一組證書。", p12Team, provisionTeam)
        case .certificateExpired(let dateText):
            return L("證書已過期（到期 %@），無法匯入或簽名，請換新證書。", dateText)
        case .deliveryWrongApp(let bundleID):
            return L("這不是 RM 簽名的 IPA（Bundle ID：%@），客人交付版只能用 RM 簽名未簽名 IPA。", bundleID)
        }
    }
}
