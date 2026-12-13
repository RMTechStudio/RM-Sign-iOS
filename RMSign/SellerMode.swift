import Foundation

/// 賣家模式：上傳金鑰只存 Keychain（account 固定字串），不寫死、不進 repo。
/// 沒輸入金鑰時設定頁隱藏「製作客人交付版」與交付清單，客人版看不到賣家功能。
enum SellerKey {
    private static let account = "seller-upload-key"

    static var current: String? {
        let key = Keychain.load(account: account)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (key?.isEmpty == false) ? key : nil
    }

    static var isUnlocked: Bool { current != nil }

    @discardableResult
    static func save(_ key: String) -> Bool {
        Keychain.save(password: key.trimmingCharacters(in: .whitespacesAndNewlines),
                      account: account)
    }

    static func clear() {
        Keychain.delete(account: account)
    }
}

/// 一次客人交付的本機紀錄（id / 客人證書名 / 時間 / 安裝連結）。
struct DeliveryRecord: Identifiable, Codable, Equatable {
    var id: String          // Worker 回傳的 id
    var certName: String    // 客人證書名稱
    var createdAt: Date
    var installURL: String
}

/// 交付紀錄本機保存（UserDefaults JSON，最多留 50 筆，新的在前）。
enum DeliveryHistory {
    private static let defaultsKey = "deliveryHistory"
    private static let maxRecords = 50

    static func load() -> [DeliveryRecord] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let records = try? JSONDecoder().decode([DeliveryRecord].self, from: data) else {
            return []
        }
        return records
    }

    static func add(_ record: DeliveryRecord) -> [DeliveryRecord] {
        var records = load().filter { $0.id != record.id }
        records.insert(record, at: 0)
        records = Array(records.prefix(maxRecords))
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
        return records
    }

    static func remove(id: String) -> [DeliveryRecord] {
        let records = load().filter { $0.id != id }
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
        return records
    }
}

/// 安裝連結 Worker client：上傳客人版 IPA 拿安裝連結、查安裝狀態。
enum InstallWorker {
    static let baseURL = URL(string: "https://rm-sign-install.rmcpmstore.workers.dev")!

    struct UploadResult: Decodable {
        var id: String
        var installUrl: String
    }

    /// GET /status/<id> 回傳；欄位都 optional，Worker 多回的欄位忽略。
    struct StatusResult: Decodable {
        var downloads: Int?
        var lastDownloadAt: Double?
        var installedAt: Double?
        var expiresAt: Double?

        var isInstalled: Bool { installedAt != nil || (downloads ?? 0) > 0 }
    }

    enum WorkerError: LocalizedError {
        case http(status: Int, body: String)
        case badResponse

        var errorDescription: String? {
            switch self {
            case .http(let status, let body):
                let detail = body.trimmingCharacters(in: .whitespacesAndNewlines)
                return detail.isEmpty
                    ? L("伺服器回應錯誤（HTTP %@）", String(describing: (status)))
                    : L("伺服器回應錯誤（HTTP %@）：%@", String(describing: (status)), String(describing: (detail)))
            case .badResponse:
                return L("伺服器回應格式不正確。")
            }
        }
    }

    /// 上傳 IPA binary，回傳 id 與安裝連結。
    static func upload(ipaURL: URL, bundle: String, version: String,
                       title: String, key: String) async throws -> UploadResult {
        var components = URLComponents(url: baseURL.appendingPathComponent("upload"),
                                       resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "bundle", value: bundle),
            URLQueryItem(name: "version", value: version),
            URLQueryItem(name: "title", value: title)
        ]
        guard let url = components.url else { throw WorkerError.badResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "X-Upload-Key")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 120
        let (data, response) = try await URLSession.shared.upload(for: request, fromFile: ipaURL)
        try check(response: response, data: data)
        guard let result = try? JSONDecoder().decode(UploadResult.self, from: data) else {
            throw WorkerError.badResponse
        }
        return result
    }

    /// 查某次交付的安裝狀態。
    static func status(id: String, key: String) async throws -> StatusResult {
        let url = baseURL.appendingPathComponent("status").appendingPathComponent(id)
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: "X-Upload-Key")
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        try check(response: response, data: data)
        guard let result = try? JSONDecoder().decode(StatusResult.self, from: data) else {
            throw WorkerError.badResponse
        }
        return result
    }

    private static func check(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw WorkerError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw WorkerError.http(status: http.statusCode,
                                   body: String(data: data, encoding: .utf8) ?? "")
        }
    }
}

/// ISO8601 字串轉本機日期顯示（Worker 回傳時間用）。
enum DeliveryDateFormat {
    static func display(isoString: String?) -> String? {
        guard let isoString, !isoString.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = formatter.date(from: isoString) ?? ISO8601DateFormatter().date(from: isoString)
        guard let date else { return isoString }
        return display(date: date)
    }

    static func display(epochMs: Double?) -> String? {
        guard let epochMs else { return nil }
        return display(date: Date(timeIntervalSince1970: epochMs / 1000))
    }

    static func display(date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hant_TW")
        formatter.dateFormat = "yyyy/MM/dd HH:mm"
        return formatter.string(from: date)
    }
}
