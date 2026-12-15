import CryptoKit
import Foundation
import ZIPFoundation
import Zip

/// 證書備份/還原。
/// 備份 zip 內容：metadata.json（[CertificateSet]，不含密碼）+
/// 每組證書一個 <uuid>/ 目錄（cert.p12、profile.mobileprovision）。
/// 密碼只在 Keychain、永不進備份；還原後需在證書頁逐組補填。
struct CertRestoreResult {
    var importedNames: [String] = []
    var skippedCount = 0
}

extension Store {

    /// 匯出全部證書為 zip，回傳暫存檔 URL（呼叫端用 ShareLink 分享）。
    func exportCertificatesBackup() throws -> URL {
        guard !certificates.isEmpty else {
            throw RMSignError.copyFailed(L("尚無證書可備份，請先匯入證書。"))
        }
        let fm = FileManager.default
        let staging = fm.temporaryDirectory
            .appendingPathComponent("CertBackup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        var paths: [URL] = []
        for cert in certificates {
            let p12 = FileLayout.p12URL(id: cert.id)
            let provision = FileLayout.provisionURL(id: cert.id)
            guard fm.fileExists(atPath: p12.path), fm.fileExists(atPath: provision.path) else {
                throw RMSignError.certificateFilesMissing
            }
            let dir = staging.appendingPathComponent(cert.id.uuidString, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.copyItem(at: p12, to: dir.appendingPathComponent("cert.p12"))
            try fm.copyItem(at: provision, to: dir.appendingPathComponent("profile.mobileprovision"))
            paths.append(dir)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let metadataURL = staging.appendingPathComponent("metadata.json")
        try encoder.encode(certificates).write(to: metadataURL, options: .atomic)
        paths.insert(metadataURL, at: 0)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmm"
        let destination = fm.temporaryDirectory.appendingPathComponent(
            "RMSign-Certificates-Backup-\(formatter.string(from: Date())).zip")
        try? fm.removeItem(at: destination)
        do {
            try Zip.zipFiles(paths: paths, zipFilePath: destination, password: nil, progress: nil)
        } catch {
            throw RMSignError.zipFailed(error.localizedDescription)
        }
        return destination
    }

    /// 從備份 zip 還原證書。以描述檔 UUID 去重（無 UUID 時用 p12 內容 hash），
    /// 已存在的略過。還原的證書沒有密碼，需在證書頁補填後才能簽名。
    func restoreCertificatesBackup(from zipURL: URL) throws -> CertRestoreResult {
        let fm = FileManager.default
        let accessed = zipURL.startAccessingSecurityScopedResource()
        defer { if accessed { zipURL.stopAccessingSecurityScopedResource() } }
        guard let archive = Archive(url: zipURL, accessMode: .read) else {
            throw RMSignError.copyFailed(L("打不開這個 zip 檔案，請確認是 RM 簽名匯出的證書備份。"))
        }
        let workDir = fm.temporaryDirectory
            .appendingPathComponent("CertRestore-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        // 只抽需要的檔案，且路徑必須是相對路徑、不可含 ..（防 zip 路徑穿越）
        var metadataEntryPath: String?
        for entry in archive {
            let parts = entry.path.split(separator: "/").map(String.init)
            guard !parts.isEmpty, !parts.contains(".."), !entry.path.hasPrefix("/") else { continue }
            let fileName = parts.last ?? ""
            let isMetadata = fileName == "metadata.json" && parts.count <= 2
            let isCertFile = (fileName == "cert.p12" || fileName == "profile.mobileprovision")
                && (parts.count == 2 || parts.count == 3)
            guard isMetadata || isCertFile else { continue }
            let destination = workDir.appendingPathComponent(entry.path)
            try fm.createDirectory(at: destination.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            _ = try archive.extract(entry, to: destination)
            if isMetadata { metadataEntryPath = entry.path }
        }
        guard let metadataEntryPath else {
            throw RMSignError.copyFailed(L("備份裡找不到 metadata.json，這可能不是 RM 簽名的證書備份。"))
        }
        let root = workDir.appendingPathComponent(metadataEntryPath).deletingLastPathComponent()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: root.appendingPathComponent("metadata.json")),
              let backupCerts = try? decoder.decode([CertificateSet].self, from: data) else {
            throw RMSignError.copyFailed(L("備份的 metadata.json 讀取失敗，檔案可能已損壞。"))
        }

        var result = CertRestoreResult()
        var knownProvisionUUIDs = Set(certificates.compactMap(\.provisionUUID))
        var knownIDs = Set(certificates.map(\.id))
        var knownP12Hashes: Set<String>?
        let wasEmpty = certificates.isEmpty
        var imported: [CertificateSet] = []
        var importedDefaultIndex: Int?

        for var cert in backupCerts {
            let sourceDir = root.appendingPathComponent(cert.id.uuidString, isDirectory: true)
            let p12Source = sourceDir.appendingPathComponent("cert.p12")
            let provisionSource = sourceDir.appendingPathComponent("profile.mobileprovision")
            guard fm.fileExists(atPath: p12Source.path),
                  fm.fileExists(atPath: provisionSource.path) else {
                result.skippedCount += 1
                continue
            }
            // 以實際描述檔為準更新 UUID / 裝置清單，並用 UUID 去重
            let provisionInfo = (try? Data(contentsOf: provisionSource))
                .flatMap { ProvisionParser.parse(data: $0) }
            if let uuid = provisionInfo?.uuid { cert.provisionUUID = uuid }
            if let devices = provisionInfo?.provisionedDevices, !devices.isEmpty {
                cert.provisionedDevices = devices
            }
            if let uuid = cert.provisionUUID {
                if knownProvisionUUIDs.contains(uuid) {
                    result.skippedCount += 1
                    continue
                }
            } else if let p12Data = try? Data(contentsOf: p12Source) {
                // 無 UUID 的舊備份：用 p12 內容 hash 去重
                if knownP12Hashes == nil {
                    knownP12Hashes = Set(certificates.compactMap { existing in
                        (try? Data(contentsOf: FileLayout.p12URL(id: existing.id)))
                            .map { SHA256.hash(data: $0).description }
                    })
                }
                let hash = SHA256.hash(data: p12Data).description
                if knownP12Hashes?.contains(hash) == true {
                    result.skippedCount += 1
                    continue
                }
                knownP12Hashes?.insert(hash)
            }
            // id 撞名或目錄已被占用（孤兒目錄）就換新 id，不覆蓋既有檔案
            if knownIDs.contains(cert.id)
                || fm.fileExists(atPath: FileLayout.newCertificateDir(id: cert.id).path) {
                cert.id = UUID()
            }
            let dir = FileLayout.newCertificateDir(id: cert.id)
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                try fm.copyItem(at: p12Source, to: dir.appendingPathComponent("cert.p12"))
                try fm.copyItem(at: provisionSource,
                                to: dir.appendingPathComponent("profile.mobileprovision"))
            } catch {
                try? fm.removeItem(at: dir)
                result.skippedCount += 1
                continue
            }
            if cert.isDefault, importedDefaultIndex == nil {
                importedDefaultIndex = imported.count
            }
            cert.isDefault = false
            imported.append(cert)
            knownIDs.insert(cert.id)
            if let uuid = cert.provisionUUID { knownProvisionUUIDs.insert(uuid) }
            result.importedNames.append(cert.name)
        }

        if !imported.isEmpty {
            certificates.append(contentsOf: imported)
            if wasEmpty {
                // 原本沒證書：備份裡標預設的那組優先，否則第一組
                certificates[importedDefaultIndex ?? 0].isDefault = true
            }
            saveMetadata()
            CertNotifications.rescheduleExpiryReminders(certificates: certificates)
        }
        return result
    }

    /// 補填/更新證書密碼（還原後用）：先驗證 p12 密碼正確才寫入 Keychain。
    func setPassword(_ password: String, for cert: CertificateSet) throws {
        let password = password.trimmingCharacters(in: .whitespacesAndNewlines)
        let p12Data = try Data(contentsOf: FileLayout.p12URL(id: cert.id))
        let subject = try ProvisionParser.validateP12(data: p12Data, password: password)
        guard Keychain.save(password: password, account: cert.id.uuidString) else {
            throw RMSignError.copyFailed(L("密碼寫入 Keychain 失敗。"))
        }
        if let index = certificates.firstIndex(where: { $0.id == cert.id }),
           certificates[index].certSubject != subject {
            certificates[index].certSubject = subject
            saveMetadata()
        }
    }
}
