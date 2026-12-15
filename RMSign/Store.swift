import CryptoKit
import Foundation
import SwiftUI
import Zsign

/// 全 App 狀態：證書清單、匯入的 IPA、已簽名的 IPA。
/// 證書檔案在 Application Support/Certificates/<uuid>/（檔案 App 看不到），密碼在 Keychain，
/// metadata 在 Application Support/certificates.json。舊版 Documents 位置啟動時自動遷移。
@MainActor
final class Store: ObservableObject {
    @Published var certificates: [CertificateSet] = []
    @Published var importedIPAs: [StoredFile] = []
    @Published var signedIPAs: [StoredFile] = []
    /// 預設證書狀態異常橫幅文字（nil 表示正常/未檢查）
    @Published var certStatusWarning: String?

    /// 從其他 App「用 RM 簽名開啟」進來的檔案，交給對應分頁處理
    @Published var pendingIPASelection: URL?
    @Published var pendingP12URL: URL?
    @Published var pendingProvisionURL: URL?

    init() {
        FileLayout.ensureDirectories()
        migrateLegacyCertificates()
        loadMetadata()
        importBundledCertificateIfNeeded()
        refreshFiles()
        CertNotifications.rescheduleExpiryReminders(certificates: certificates)
    }

    /// 把舊版 Documents/Certificates 與 certificates.json 遷移到 Application Support。
    /// metadata 只存證書 UUID、不存絕對路徑，所以路徑由 FileLayout 推導，
    /// 遷移只需搬檔案，不用改寫 metadata 內容。
    /// 安全原則：先複製、驗證內容一致後才刪舊檔；任一步失敗就保留舊檔，
    /// FileLayout 讀取時會 fallback 到舊路徑，證書不會遺失，下次啟動再試。
    private func migrateLegacyCertificates() {
        let fm = FileManager.default
        // 1) 逐組搬證書目錄（包含 metadata 沒記錄的孤兒目錄）
        if let items = try? fm.contentsOfDirectory(at: FileLayout.legacyCertificatesDir,
                                                   includingPropertiesForKeys: [.isDirectoryKey]) {
            for item in items {
                let destination = FileLayout.certificatesDir.appendingPathComponent(item.lastPathComponent)
                migrateItem(from: item, to: destination)
            }
            // 舊目錄搬空了就移除，避免檔案 App 還看得到空資料夾
            if let remaining = try? fm.contentsOfDirectory(atPath: FileLayout.legacyCertificatesDir.path),
               remaining.isEmpty {
                try? fm.removeItem(at: FileLayout.legacyCertificatesDir)
            }
        }
        // 2) metadata：新位置還沒有就複製過去並驗證可解碼，成功才刪舊檔。
        //    兩邊都有時交給 loadMetadata 合併（新位置優先），合併存檔成功後再刪舊檔。
        let legacyMeta = FileLayout.legacyMetadataFile
        let newMeta = FileLayout.metadataFile
        if fm.fileExists(atPath: legacyMeta.path), !fm.fileExists(atPath: newMeta.path) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let data = try? Data(contentsOf: legacyMeta),
               (try? decoder.decode([CertificateSet].self, from: data)) != nil,
               (try? data.write(to: newMeta, options: .atomic)) != nil,
               let written = try? Data(contentsOf: newMeta), written == data {
                try? fm.removeItem(at: legacyMeta)
            }
        }
    }

    /// 搬移單一檔案/目錄：複製 → 逐檔比對內容 → 一致才刪來源。
    /// 目標已存在且內容相同視為已遷移（刪來源）；內容不同則保留兩邊，不覆蓋。
    private func migrateItem(from source: URL, to destination: URL) {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            if directoryContentsEqual(source, destination) {
                try? fm.removeItem(at: source)
            }
            return
        }
        do {
            try fm.copyItem(at: source, to: destination)
        } catch {
            try? fm.removeItem(at: destination) // 清掉複製一半的殘檔，來源保留
            return
        }
        if directoryContentsEqual(source, destination) {
            try? fm.removeItem(at: source)
        }
    }

    /// 比對兩個檔案或目錄樹的相對路徑集合與每個檔案內容是否完全一致
    private func directoryContentsEqual(_ a: URL, _ b: URL) -> Bool {
        let fm = FileManager.default
        func snapshot(_ root: URL) -> [String: Data]? {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir) else { return nil }
            if !isDir.boolValue {
                guard let data = try? Data(contentsOf: root) else { return nil }
                return ["": data]
            }
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else {
                return nil
            }
            var result: [String: Data] = [:]
            for case let fileURL as URL in enumerator {
                guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                let relative = String(fileURL.path.dropFirst(root.path.count))
                guard let data = try? Data(contentsOf: fileURL) else { return nil }
                result[relative] = data
            }
            return result
        }
        guard let left = snapshot(a), let right = snapshot(b) else { return false }
        return left == right
    }

    var defaultCertificate: CertificateSet? {
        certificates.first(where: { $0.isDefault }) ?? certificates.first
    }

    // MARK: - Metadata

    private func loadMetadata() {
        func decode(_ url: URL) -> [CertificateSet]? {
            guard let data = try? Data(contentsOf: url) else { return nil }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try? decoder.decode([CertificateSet].self, from: data)
        }
        let current = decode(FileLayout.metadataFile) ?? []
        let legacy = decode(FileLayout.legacyMetadataFile) ?? []
        if legacy.isEmpty {
            certificates = current
            return
        }
        // 遷移中斷等情況造成兩邊都有 metadata：以 id 合併，新位置優先，舊的補上缺的
        var merged = current
        let knownIDs = Set(current.map(\.id))
        merged.append(contentsOf: legacy.filter { !knownIDs.contains($0.id) })
        certificates = merged
        // 合併結果成功寫入新位置後，才刪舊 metadata
        if saveMetadata() {
            try? FileManager.default.removeItem(at: FileLayout.legacyMetadataFile)
        }
    }

    @discardableResult
    func saveMetadata() -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(certificates) else { return false }
        FileLayout.ensureDirectories()
        do {
            try data.write(to: FileLayout.metadataFile, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func refreshFiles() {
        FileLayout.ensureDirectories()
        importedIPAs = listIPAs(in: FileLayout.importsDir)
        signedIPAs = listIPAs(in: FileLayout.signedDir)
    }

    private func listIPAs(in dir: URL) -> [StoredFile] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else {
            return []
        }
        return urls
            .filter { FileTypes.normalizedExtension(of: $0) == "ipa" }
            .map { url in
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                return StoredFile(url: url,
                                  size: Int64(values?.fileSize ?? 0),
                                  modifiedAt: values?.contentModificationDate ?? Date.distantPast)
            }
            .sorted { $0.modifiedAt > $1.modifiedAt }
    }

    // MARK: - 證書

    /// 匯入一組證書。會先驗證 p12 密碼與解析描述檔，任一失敗都不會留下半套資料。
    @discardableResult
    func importCertificate(name: String, p12URL: URL, provisionURL: URL, password: String) throws -> CertificateSet {
        let p12Data = try readSecurityScoped(p12URL)
        let provisionData = try readSecurityScoped(provisionURL)

        let password = password.trimmingCharacters(in: .whitespacesAndNewlines)
        let subject = try ProvisionParser.validateP12(data: p12Data, password: password)
        guard let provision = ProvisionParser.parse(data: provisionData) else {
            throw RMSignError.provisionUnreadable
        }
        try ProvisionParser.validatePairing(subject: subject, provision: provision)
        try ProvisionParser.validateNotExpired(provision)

        let id = UUID()
        let dir = FileLayout.newCertificateDir(id: id)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try p12Data.write(to: dir.appendingPathComponent("cert.p12"), options: .atomic)
            try provisionData.write(to: dir.appendingPathComponent("profile.mobileprovision"), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw RMSignError.copyFailed(error.localizedDescription)
        }
        guard Keychain.save(password: password, account: id.uuidString) else {
            try? FileManager.default.removeItem(at: dir)
            throw RMSignError.copyFailed(L("密碼寫入 Keychain 失敗。"))
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cert = CertificateSet(
            id: id,
            name: trimmedName.isEmpty ? provision.name : trimmedName,
            createdAt: Date(),
            provisionName: provision.name,
            teamName: provision.teamName,
            expirationDate: provision.expirationDate,
            bundleIDPattern: provision.bundleIDPattern,
            deviceSummary: provision.deviceSummary,
            certSubject: subject,
            isDefault: certificates.isEmpty,
            provisionUUID: provision.uuid,
            provisionedDevices: provision.provisionedDevices
        )
        certificates.append(cert)
        saveMetadata()
        CertNotifications.rescheduleExpiryReminders(certificates: certificates)
        return cert
    }

    /// 客人交付版：App bundle 內含 BundledCert/（cert.p12、cert.mobileprovision、
    /// cert.json 含 name/password）時，啟動自動匯入並設為預設。
    /// 以描述檔 UUID 或 p12 內容 hash 去重，重開 App 不會重複匯入。
    /// 注意：清除所有資料後下次啟動會再自動匯入（客人版的預期行為）。
    private func importBundledCertificateIfNeeded() {
        let dir = Bundle.main.bundleURL.appendingPathComponent("BundledCert", isDirectory: true)
        let p12URL = dir.appendingPathComponent("cert.p12")
        let provisionURL = dir.appendingPathComponent("cert.mobileprovision")
        let jsonURL = dir.appendingPathComponent("cert.json")
        let fm = FileManager.default
        guard fm.fileExists(atPath: p12URL.path),
              fm.fileExists(atPath: provisionURL.path),
              let jsonData = try? Data(contentsOf: jsonURL),
              let meta = try? JSONDecoder().decode(BundledCertMeta.self, from: jsonData) else { return }
        // 去重：描述檔 UUID 或 p12 內容 hash 已存在時，不重複匯入，
        // 但仍把該組設為預設並補齊/更新密碼（舊版可能缺密碼或預設被別組佔走）。
        var existing: CertificateSet?
        if let provisionData = try? Data(contentsOf: provisionURL),
           let uuid = ProvisionParser.parse(data: provisionData)?.uuid {
            existing = certificates.first(where: { $0.provisionUUID == uuid })
        }
        if existing == nil, let p12Data = try? Data(contentsOf: p12URL) {
            let hash = SHA256.hash(data: p12Data)
            existing = certificates.first(where: { cert in
                guard let data = try? Data(contentsOf: FileLayout.p12URL(id: cert.id)) else { return false }
                return SHA256.hash(data: data) == hash
            })
        }
        if let existing {
            let password = meta.password.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = Keychain.save(password: password, account: existing.id.uuidString)
            setDefaultCertificate(id: existing.id)
            return
        }
        do {
            let cert = try importCertificate(name: meta.name, p12URL: p12URL,
                                             provisionURL: provisionURL, password: meta.password)
            setDefaultCertificate(id: cert.id)
        } catch {
            // 不擋啟動，但要讓使用者看得到原因（證書頁橫幅＋日誌），不要靜默失敗
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            certStatusWarning = L("內建證書自動匯入失敗：%@，請聯絡客服。", message)
            SigningEngine.log(certStatusWarning ?? message)
        }
    }

    func setDefaultCertificate(id: UUID) {
        for index in certificates.indices {
            certificates[index].isDefault = certificates[index].id == id
        }
        saveMetadata()
    }

    func deleteCertificate(id: UUID) {
        Keychain.delete(account: id.uuidString)
        try? FileManager.default.removeItem(at: FileLayout.newCertificateDir(id: id))
        try? FileManager.default.removeItem(at: FileLayout.legacyCertificateDir(id: id))
        let wasDefault = certificates.first(where: { $0.id == id })?.isDefault ?? false
        certificates.removeAll { $0.id == id }
        if wasDefault, !certificates.isEmpty {
            certificates[0].isDefault = true
        }
        saveMetadata()
        CertNotifications.rescheduleExpiryReminders(certificates: certificates)
    }

    func password(for cert: CertificateSet) -> String? {
        Keychain.load(account: cert.id.uuidString)
    }

    /// 本機 UDID：從預設證書描述檔 ProvisionedDevices 取第一台。
    /// 只在本機顯示/複製，不記錄、不上傳。舊 metadata 沒存時即時解析描述檔。
    var deviceUDID: String? {
        guard let cert = defaultCertificate else { return nil }
        if let udid = cert.provisionedDevices?.first, !udid.isEmpty { return udid }
        guard let data = try? Data(contentsOf: FileLayout.provisionURL(id: cert.id)) else { return nil }
        return ProvisionParser.parse(data: data)?.provisionedDevices.first
    }

    /// 檢查預設證書狀態（啟動與證書頁下拉時呼叫）。
    /// checkRevokage 狀態碼語意未完全確認：非 0 視為異常，文案不斷言已撤銷。
    func checkDefaultCertificateStatus() async {
        guard let cert = defaultCertificate, let password = password(for: cert) else { return }
        let status: Int32 = await withCheckedContinuation { continuation in
            Zsign.checkRevokage(provisionPath: FileLayout.provisionURL(id: cert.id).path,
                                p12Path: FileLayout.p12URL(id: cert.id).path,
                                p12Password: password) { status, _, _ in
                continuation.resume(returning: status)
            }
        }
        if status != 0 {
            certStatusWarning = L("證書狀態異常，請聯絡客服。")
            CertNotifications.notifyStatusAbnormal(cert: cert)
        } else {
            certStatusWarning = nil
        }
    }

    // MARK: - IPA 檔案

    /// 把外部 IPA 複製進 Documents/Imports（已在 Imports 內則直接回傳原路徑）
    @discardableResult
    func importIPA(from url: URL) throws -> URL {
        guard FileTypes.normalizedExtension(of: url) == "ipa" else {
            throw RMSignError.wrongExtension(expected: "ipa", got: url.pathExtension.lowercased())
        }
        if url.deletingLastPathComponent().path == FileLayout.importsDir.path {
            return url
        }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        FileLayout.ensureDirectories()
        var importName = url.lastPathComponent
        if url.pathExtension.lowercased() != "ipa" {
            // .ipa4 之類匯入後統一改回 .ipa，後續清單/簽名才認得
            importName = (importName as NSString).deletingPathExtension + ".ipa"
        }
        let destination = FileLayout.uniqueURL(in: FileLayout.importsDir, fileName: importName)
        do {
            try FileManager.default.copyItem(at: url, to: destination)
        } catch {
            throw RMSignError.copyFailed(error.localizedDescription)
        }
        refreshFiles()
        return destination
    }

    func deleteFile(_ file: StoredFile) {
        try? FileManager.default.removeItem(at: file.url)
        refreshFiles()
    }

    /// 清除所有資料：證書（含 Keychain 密碼）、匯入 IPA、已簽名 IPA
    func clearAllData() {
        for cert in certificates {
            Keychain.delete(account: cert.id.uuidString)
        }
        let fm = FileManager.default
        for dir in [FileLayout.certificatesDir, FileLayout.legacyCertificatesDir,
                    FileLayout.importsDir, FileLayout.signedDir] {
            try? fm.removeItem(at: dir)
        }
        try? fm.removeItem(at: FileLayout.metadataFile)
        try? fm.removeItem(at: FileLayout.legacyMetadataFile)
        certificates = []
        certStatusWarning = nil
        CertNotifications.rescheduleExpiryReminders(certificates: [])
        FileLayout.ensureDirectories()
        refreshFiles()
    }

    // MARK: - 從其他 App 開啟檔案

    /// 回傳應該切換到的分頁 index（0 簽名、1 證書），無法處理回傳 nil
    func handleIncoming(url: URL) -> Int? {
        switch FileTypes.normalizedExtension(of: url) {
        case "ipa":
            if let copied = try? importIPA(from: url) {
                pendingIPASelection = copied
                return 0
            }
            return nil
        case "p12":
            if let copied = copyToInboxTemp(url) {
                pendingP12URL = copied
                return 1
            }
            return nil
        case "mobileprovision":
            if let copied = copyToInboxTemp(url) {
                pendingProvisionURL = copied
                return 1
            }
            return nil
        default:
            return nil
        }
    }

    /// p12 / mobileprovision 先複製到暫存，等使用者在證書頁輸入密碼確認匯入
    private func copyToInboxTemp(_ url: URL) -> URL? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Incoming", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let destination = FileLayout.uniqueURL(in: dir, fileName: url.lastPathComponent)
        do {
            try FileManager.default.copyItem(at: url, to: destination)
            return destination
        } catch {
            return nil
        }
    }

    private func readSecurityScoped(_ url: URL) throws -> Data {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            return try Data(contentsOf: url)
        } catch {
            throw RMSignError.copyFailed(L("讀不到 %@：%@", String(describing: (url.lastPathComponent)), String(describing: (error.localizedDescription))))
        }
    }
}


/// 客人交付版 bundle 內 BundledCert/cert.json 的格式
struct BundledCertMeta: Codable {
    var name: String
    var password: String
}
