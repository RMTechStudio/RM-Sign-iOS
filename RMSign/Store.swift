import CryptoKit
import Foundation
import SwiftUI

/// 全 App 狀態：證書清單、匯入的 IPA、已簽名的 IPA。
/// 證書檔案在 Documents/Certificates/<uuid>/，密碼在 Keychain，metadata 在 Documents/certificates.json。
@MainActor
final class Store: ObservableObject {
    @Published var certificates: [CertificateSet] = []
    @Published var importedIPAs: [StoredFile] = []
    @Published var signedIPAs: [StoredFile] = []

    /// 從其他 App「用 RM 簽名開啟」進來的檔案，交給對應分頁處理
    @Published var pendingIPASelection: URL?
    @Published var pendingP12URL: URL?
    @Published var pendingProvisionURL: URL?

    init() {
        FileLayout.ensureDirectories()
        loadMetadata()
        importBundledCertificateIfNeeded()
        refreshFiles()
    }

    var defaultCertificate: CertificateSet? {
        certificates.first(where: { $0.isDefault }) ?? certificates.first
    }

    // MARK: - Metadata

    private func loadMetadata() {
        guard let data = try? Data(contentsOf: FileLayout.metadataFile) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([CertificateSet].self, from: data) {
            certificates = decoded
        }
    }

    private func saveMetadata() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(certificates) {
            try? data.write(to: FileLayout.metadataFile, options: .atomic)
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

        let subject = try ProvisionParser.validateP12(data: p12Data, password: password)
        guard let provision = ProvisionParser.parse(data: provisionData) else {
            throw RMSignError.provisionUnreadable
        }

        let id = UUID()
        let dir = FileLayout.certificateDir(id: id)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try p12Data.write(to: FileLayout.p12URL(id: id), options: .atomic)
            try provisionData.write(to: FileLayout.provisionURL(id: id), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw RMSignError.copyFailed(error.localizedDescription)
        }
        guard Keychain.save(password: password, account: id.uuidString) else {
            try? FileManager.default.removeItem(at: dir)
            throw RMSignError.copyFailed("密碼寫入 Keychain 失敗。")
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
            provisionUUID: provision.uuid
        )
        certificates.append(cert)
        saveMetadata()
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
        // 去重 1：描述檔 UUID 已存在
        if let provisionData = try? Data(contentsOf: provisionURL),
           let uuid = ProvisionParser.parse(data: provisionData)?.uuid,
           certificates.contains(where: { $0.provisionUUID == uuid }) { return }
        // 去重 2：p12 內容 hash 已存在（舊 metadata 沒有 UUID 時的備援）
        if let p12Data = try? Data(contentsOf: p12URL) {
            let hash = SHA256.hash(data: p12Data)
            for cert in certificates {
                if let existing = try? Data(contentsOf: FileLayout.p12URL(id: cert.id)),
                   SHA256.hash(data: existing) == hash { return }
            }
        }
        do {
            let cert = try importCertificate(name: meta.name, p12URL: p12URL,
                                             provisionURL: provisionURL, password: meta.password)
            setDefaultCertificate(id: cert.id)
        } catch {
            // 內建證書損壞不擋啟動，使用者仍可手動匯入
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
        try? FileManager.default.removeItem(at: FileLayout.certificateDir(id: id))
        let wasDefault = certificates.first(where: { $0.id == id })?.isDefault ?? false
        certificates.removeAll { $0.id == id }
        if wasDefault, !certificates.isEmpty {
            certificates[0].isDefault = true
        }
        saveMetadata()
    }

    func password(for cert: CertificateSet) -> String? {
        Keychain.load(account: cert.id.uuidString)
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
        for dir in [FileLayout.certificatesDir, FileLayout.importsDir, FileLayout.signedDir] {
            try? fm.removeItem(at: dir)
        }
        try? fm.removeItem(at: FileLayout.metadataFile)
        certificates = []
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
            throw RMSignError.copyFailed("讀不到 \(url.lastPathComponent)：\(error.localizedDescription)")
        }
    }
}


/// 客人交付版 bundle 內 BundledCert/cert.json 的格式
struct BundledCertMeta: Codable {
    var name: String
    var password: String
}
