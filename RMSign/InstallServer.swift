import Foundation
import Network
import UIKit

/// 直接安裝用的本機 HTTP 伺服器（semi-local 模式）。
///
/// 只 serve 兩個路徑：
/// - `/<token>.ipa`：簽好的 IPA，供 iOS 系統安裝程序（installd）下載，支援 Range 分段。
/// - `/install`：一個會 redirect 到 `itms-services://` 的 HTML 頁，由 WKWebView 載入觸發安裝提示。
///
/// IPA 本體只在本機區網傳輸，不上傳任何伺服器；外部中繼只產生 manifest plist。
@MainActor
final class InstallServer: ObservableObject {

    enum State: Equatable {
        case idle
        case starting
        case waitingForInstall
        case serving
        case delivered
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var statusText = ""
    /// 取得的區網 IP；取不到 en0 時為 127.0.0.1
    @Published private(set) var hostIP: String?
    @Published private(set) var isLoopbackFallback = false
    @Published private(set) var port: UInt16?

    private var listener: NWListener?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var autoStopTask: Task<Void, Never>?
    private var sessionID = 0

    /// 供連線處理（背景 queue）讀取的設定，集中在 lock 保護的共享狀態裡，
    /// 避免 @MainActor 隔離的 property 被 nonisolated 連線處理直接存取。
    private final class SharedState: @unchecked Sendable {
        private let lock = NSLock()
        private var ipaURL: URL?
        private var token: String?
        private var html: String?
        private var connections: [UUID: NWConnection] = [:]

        func configure(ipaURL: URL, token: String) {
            lock.lock()
            self.ipaURL = ipaURL
            self.token = token
            html = nil
            lock.unlock()
        }

        func setHTML(_ html: String) {
            lock.lock()
            self.html = html
            lock.unlock()
        }

        /// 清除設定並回傳目前所有連線供呼叫端取消
        func reset() -> [NWConnection] {
            lock.lock()
            let active = Array(connections.values)
            connections.removeAll()
            ipaURL = nil
            token = nil
            html = nil
            lock.unlock()
            return active
        }

        func addConnection(_ connection: NWConnection, id: UUID) {
            lock.lock()
            connections[id] = connection
            lock.unlock()
        }

        func removeConnection(id: UUID) {
            lock.lock()
            connections.removeValue(forKey: id)
            lock.unlock()
        }

        func snapshot() -> (ipaURL: URL?, token: String?, html: String?) {
            lock.lock()
            defer { lock.unlock() }
            return (ipaURL, token, html)
        }
    }

    private let shared = SharedState()

    private let queue = DispatchQueue(label: "com.cpmrm.RMSign.install-server")

    /// 安裝觸發後伺服器至少維持的時間（秒），讓 installd 有時間下載完 IPA
    private let keepAliveSeconds: UInt64 = 600

    // MARK: - 啟動 / 停止

    struct Endpoint {
        var hostIP: String
        var isLoopbackFallback: Bool
        var port: UInt16
        var token: String
        var ipaURL: URL {
            // token 只含英數字，組 URL 不需再 encode
            URL(string: "http://\(hostIP):\(port)/\(token).ipa")!
        }
        var installPageURL: URL {
            URL(string: "http://\(hostIP):\(port)/install")!
        }
    }

    /// 啟動伺服器並開始 serve 指定 IPA。成功回傳 endpoint（IP/port/token）。
    func start(ipaURL: URL) async throws -> Endpoint {
        stop()
        sessionID += 1
        let session = sessionID
        state = .starting
        statusText = L("啟動本機安裝伺服器中…")

        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        shared.configure(ipaURL: ipaURL, token: token)

        let ip = Self.localIPv4Address()
        hostIP = ip ?? "127.0.0.1"
        isLoopbackFallback = (ip == nil)

        do {
            let boundPort = try await startListener()
            guard session == sessionID else { throw InstallServerError.cancelled }
            port = boundPort
            state = .waitingForInstall
            statusText = isLoopbackFallback
                ? L("取不到區網 IP，先用 127.0.0.1 嘗試；若安裝沒反應，請連上 Wi-Fi 後重試。")
                : L("伺服器已啟動，等待系統安裝提示…")
            beginBackgroundTask()
            scheduleAutoStop(session: session)
            return Endpoint(hostIP: hostIP ?? "127.0.0.1",
                            isLoopbackFallback: isLoopbackFallback,
                            port: boundPort,
                            token: token)
        } catch {
            if session == sessionID {
                state = .failed(error.localizedDescription)
                statusText = error.localizedDescription
            }
            throw error
        }
    }

    /// 設定 /install 頁內容（需先知道 port/IP 組 itms-services 連結，所以啟動後才設定）
    func setInstallPage(html: String) {
        shared.setHTML(html)
    }

    func stop() {
        sessionID += 1
        autoStopTask?.cancel()
        autoStopTask = nil
        listener?.cancel()
        listener = nil
        for connection in shared.reset() { connection.cancel() }
        endBackgroundTask()
        if state != .idle {
            state = .idle
            statusText = ""
        }
        port = nil
    }

    var isRunning: Bool { listener != nil }

    // MARK: - Listener

    /// 先試固定 port 8765，佔用或失敗時改用系統分配的 port 重試一次
    private func startListener() async throws -> UInt16 {
        do {
            return try await startListener(on: NWEndpoint.Port(rawValue: 8765)!)
        } catch {
            return try await startListener(on: .any)
        }
    }

    private func startListener(on requestedPort: NWEndpoint.Port) async throws -> UInt16 {
        let listener = try NWListener(using: .tcp, on: requestedPort)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection: connection)
        }
        let box = ResumeBox()
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] newState in
                switch newState {
                case .ready:
                    if let bound = listener.port?.rawValue {
                        box.resume { continuation.resume(returning: bound) }
                    } else {
                        box.resume {
                            continuation.resume(throwing: InstallServerError.startFailed(L("伺服器啟動後取不到 port。")))
                        }
                    }
                case .failed(let error):
                    let message = L("本機伺服器啟動失敗：%@（可能未允許「本地網路」權限，請到設定開啟後重試）", String(describing: (error.localizedDescription)))
                    if !box.resume({ continuation.resume(throwing: InstallServerError.startFailed(message)) }) {
                        Task { @MainActor in self?.noteListenerFailure(message) }
                    }
                case .cancelled:
                    box.resume { continuation.resume(throwing: InstallServerError.cancelled) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    private func noteListenerFailure(_ message: String) {
        guard listener != nil else { return }
        state = .failed(message)
        statusText = message
    }

    // MARK: - 背景保活 / 自動停止

    private func beginBackgroundTask() {
        endBackgroundTask()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "RMSignInstallServer") { [weak self] in
            Task { @MainActor in self?.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    private func scheduleAutoStop(session: Int) {
        autoStopTask?.cancel()
        autoStopTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: (self?.keepAliveSeconds ?? 600) * 1_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.sessionID == session else { return }
                self.stop()
            }
        }
    }

    // MARK: - 連線處理（背景 queue）

    private nonisolated func handle(connection: NWConnection) {
        let id = UUID()
        shared.addConnection(connection, id: id)
        connection.stateUpdateHandler = { [weak self] newState in
            switch newState {
            case .failed, .cancelled:
                self?.removeConnection(id: id)
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveRequest(connection: connection, id: id, buffer: Data())
    }

    private nonisolated func removeConnection(id: UUID) {
        shared.removeConnection(id: id)
    }

    private nonisolated func receiveRequest(connection: NWConnection, id: UUID, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var accumulated = buffer
            if let data { accumulated.append(data) }
            if let headerEnd = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = accumulated.subdata(in: accumulated.startIndex..<headerEnd.lowerBound)
                self.respond(connection: connection, id: id, headerData: headerData)
                return
            }
            if error != nil || isComplete || accumulated.count > 65_536 {
                self.sendText(connection: connection, id: id, status: "400 Bad Request", body: "Bad Request")
                return
            }
            self.receiveRequest(connection: connection, id: id, buffer: accumulated)
        }
    }

    private nonisolated func respond(connection: NWConnection, id: UUID, headerData: Data) {
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            sendText(connection: connection, id: id, status: "400 Bad Request", body: "Bad Request")
            return
        }
        let lines = headerText.components(separatedBy: "\r\n")
        let requestParts = (lines.first ?? "").split(separator: " ")
        guard requestParts.count >= 2 else {
            sendText(connection: connection, id: id, status: "400 Bad Request", body: "Bad Request")
            return
        }
        let method = String(requestParts[0]).uppercased()
        let rawPath = String(requestParts[1])
        let path = rawPath.split(separator: "?").first.map(String.init) ?? rawPath

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        guard method == "GET" || method == "HEAD" else {
            sendText(connection: connection, id: id, status: "405 Method Not Allowed", body: "Method Not Allowed")
            return
        }

        let snapshot = shared.snapshot()
        let ipaURL = snapshot.ipaURL
        let token = snapshot.token
        let html = snapshot.html

        if path == "/install" {
            guard let html else {
                sendText(connection: connection, id: id, status: "503 Service Unavailable", body: "Install page not ready")
                return
            }
            sendData(connection: connection, id: id, status: "200 OK",
                     contentType: "text/html; charset=utf-8",
                     body: Data(html.utf8), headOnly: method == "HEAD")
            return
        }

        if let token, let ipaURL, path == "/\(token).ipa" {
            serveIPA(connection: connection, id: id, fileURL: ipaURL,
                     rangeHeader: headers["range"], headOnly: method == "HEAD")
            return
        }

        sendText(connection: connection, id: id, status: "404 Not Found", body: "Not Found")
    }

    // MARK: - IPA 檔案傳送（含 Range）

    private nonisolated func serveIPA(connection: NWConnection, id: UUID, fileURL: URL,
                                      rangeHeader: String?, headOnly: Bool) {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
              let fileSize = (attrs[.size] as? NSNumber)?.int64Value, fileSize > 0 else {
            sendText(connection: connection, id: id, status: "404 Not Found", body: "IPA not found")
            return
        }

        var start: Int64 = 0
        var end: Int64 = fileSize - 1
        var isPartial = false
        if let rangeHeader, let parsed = Self.parseRange(rangeHeader, fileSize: fileSize) {
            switch parsed {
            case .range(let s, let e):
                start = s
                end = e
                isPartial = true
            case .unsatisfiable:
                let header = "HTTP/1.1 416 Range Not Satisfiable\r\n"
                    + "Content-Range: bytes */\(fileSize)\r\n"
                    + "Content-Length: 0\r\nConnection: close\r\n\r\n"
                sendRaw(connection: connection, id: id, data: Data(header.utf8), thenClose: true)
                return
            }
        }

        let length = end - start + 1
        var header = isPartial ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n"
        header += "Content-Type: application/octet-stream\r\n"
        header += "Content-Length: \(length)\r\n"
        header += "Accept-Ranges: bytes\r\n"
        if isPartial {
            header += "Content-Range: bytes \(start)-\(end)/\(fileSize)\r\n"
        }
        header += "Cache-Control: no-store\r\nConnection: close\r\n\r\n"

        Task { @MainActor [weak self] in self?.noteServing() }

        if headOnly {
            sendRaw(connection: connection, id: id, data: Data(header.utf8), thenClose: true)
            return
        }

        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            sendText(connection: connection, id: id, status: "500 Internal Server Error", body: "Cannot open IPA")
            return
        }
        try? handle.seek(toOffset: UInt64(start))
        sendRaw(connection: connection, id: id, data: Data(header.utf8), thenClose: false) { [weak self] in
            self?.sendFileChunks(connection: connection, id: id, handle: handle, remaining: length)
        }
    }

    /// 分段讀檔傳送，避免把數百 MB 的 IPA 整檔載入記憶體
    private nonisolated func sendFileChunks(connection: NWConnection, id: UUID,
                                            handle: FileHandle, remaining: Int64) {
        if remaining <= 0 {
            try? handle.close()
            finish(connection: connection, id: id)
            Task { @MainActor [weak self] in self?.noteDelivered() }
            return
        }
        let chunkSize = Int(min(Int64(256 * 1024), remaining))
        let chunk = handle.readData(ofLength: chunkSize)
        if chunk.isEmpty {
            try? handle.close()
            finish(connection: connection, id: id)
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error != nil {
                try? handle.close()
                self.finish(connection: connection, id: id)
                return
            }
            self.sendFileChunks(connection: connection, id: id,
                                handle: handle, remaining: remaining - Int64(chunk.count))
        })
    }

    private enum RangeParse {
        case range(Int64, Int64)
        case unsatisfiable
    }

    private nonisolated static func parseRange(_ header: String, fileSize: Int64) -> RangeParse? {
        // 只處理單一區間：bytes=start-end / bytes=start- / bytes=-suffix
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = String(trimmed.dropFirst("bytes=".count))
        guard !spec.contains(",") else { return nil }
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let startText = parts[0].trimmingCharacters(in: .whitespaces)
        let endText = parts[1].trimmingCharacters(in: .whitespaces)
        if startText.isEmpty {
            // suffix：最後 N bytes
            guard let suffix = Int64(endText), suffix > 0 else { return .unsatisfiable }
            let start = max(Int64(0), fileSize - suffix)
            return .range(start, fileSize - 1)
        }
        guard let start = Int64(startText), start >= 0 else { return nil }
        if start >= fileSize { return .unsatisfiable }
        if endText.isEmpty { return .range(start, fileSize - 1) }
        guard let end = Int64(endText), end >= start else { return .unsatisfiable }
        return .range(start, min(end, fileSize - 1))
    }

    // MARK: - 通用回應

    private nonisolated func sendText(connection: NWConnection, id: UUID, status: String, body: String) {
        sendData(connection: connection, id: id, status: status,
                 contentType: "text/plain; charset=utf-8",
                 body: Data(body.utf8), headOnly: false)
    }

    private nonisolated func sendData(connection: NWConnection, id: UUID, status: String,
                                      contentType: String, body: Data, headOnly: Bool) {
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        if !headOnly { payload.append(body) }
        sendRaw(connection: connection, id: id, data: payload, thenClose: true)
    }

    private nonisolated func sendRaw(connection: NWConnection, id: UUID, data: Data,
                                     thenClose: Bool, completion: (@Sendable () -> Void)? = nil) {
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error != nil || thenClose {
                self.finish(connection: connection, id: id)
                return
            }
            completion?()
        })
    }

    private nonisolated func finish(connection: NWConnection, id: UUID) {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [weak self] _ in
            connection.cancel()
            self?.removeConnection(id: id)
        })
    }

    private func noteServing() {
        guard listener != nil else { return }
        state = .serving
        statusText = L("系統正在下載 IPA 安裝中，請不要關閉 App…")
    }

    private func noteDelivered() {
        guard listener != nil else { return }
        state = .delivered
        statusText = L("IPA 已送交系統安裝。回到桌面查看安裝進度；若圖示沒出現，請確認證書描述檔包含這台裝置。")
    }

    // MARK: - 區網 IP

    /// 取 en0（Wi-Fi）的 IPv4 位址；取不到回 nil
    nonisolated static func localIPv4Address() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let interface = cursor {
            defer { cursor = interface.pointee.ifa_next }
            guard let addr = interface.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: interface.pointee.ifa_name)
            guard name == "en0" else { continue }
            var sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &sin.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let ip = String(cString: buffer)
            if !ip.isEmpty, ip != "0.0.0.0" { return ip }
        }
        return nil
    }
}

enum InstallServerError: LocalizedError {
    case startFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .startFailed(let message): return message
        case .cancelled: return L("安裝伺服器已停止。")
        }
    }
}

/// 確保 continuation 只 resume 一次（listener state 可能多次回報）
private final class ResumeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false

    @discardableResult
    func resume(_ action: () -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if resumed { return false }
        resumed = true
        action()
        return true
    }
}
