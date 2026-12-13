import Combine
import Foundation
import SwiftUI
import UIKit
import WebKit

/// 安裝 manifest 中繼設定。
/// 中繼只收到 bundle id / 版本 / 名稱 / 本機 IPA 網址，產生 OTA manifest plist；
/// IPA 本體與證書都不會上傳。
enum InstallRelay {
    static let defaultURLString = "https://sign-manifest.rmcpmstore.workers.dev/manifest"
    static let userDefaultsKey = "installRelayURL"

    static var currentURLString: String {
        let stored = UserDefaults.standard.string(forKey: userDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return stored.isEmpty ? defaultURLString : stored
    }
}

/// 要直接安裝的已簽名 IPA 資訊
struct InstallTarget {
    var ipaURL: URL
    var bundleID: String
    var version: String
    var title: String
}

/// 直接安裝流程（semi-local）：
/// 1. App 內啟動本機 HTTP 伺服器 serve 簽好的 IPA。
/// 2. 向 HTTPS 中繼取得 manifest plist 網址（manifest 內的 IPA 網址指向本機伺服器）。
/// 3. WKWebView 載入本機 /install 頁，JS redirect 到 itms-services:// 觸發系統安裝提示。
@MainActor
final class Installer: ObservableObject {
    @Published var showInstallSheet = false
    @Published private(set) var isPreparing = false
    @Published private(set) var statusText = ""
    @Published private(set) var errorText: String?
    @Published private(set) var installPageURL: URL?
    @Published private(set) var targetTitle = ""

    let server = InstallServer()
    private var cancellables: Set<AnyCancellable> = []

    init() {
        // 把伺服器狀態（下載中/已送出）同步到安裝畫面
        server.$statusText
            .sink { [weak self] text in
                guard let self, !text.isEmpty, self.errorText == nil else { return }
                if self.server.state == .serving || self.server.state == .delivered {
                    self.statusText = text
                }
            }
            .store(in: &cancellables)
    }

    func install(target: InstallTarget) {
        guard !isPreparing else { return }
        isPreparing = true
        errorText = nil
        installPageURL = nil
        targetTitle = target.title
        statusText = L("準備安裝中…")
        showInstallSheet = true

        Task {
            do {
                try await prepare(target: target)
            } catch {
                errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                statusText = ""
                server.stop()
            }
            isPreparing = false
        }
    }

    func stop() {
        server.stop()
        installPageURL = nil
        statusText = L("安裝伺服器已停止。")
    }

    private func prepare(target: InstallTarget) async throws {
        let bundleID = target.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundleID.isEmpty else {
            throw InstallerError.missingBundleID
        }
        let version = target.version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "1.0" : target.version
        let title = target.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? target.ipaURL.deletingPathExtension().lastPathComponent : target.title
        guard FileManager.default.fileExists(atPath: target.ipaURL.path) else {
            throw InstallerError.ipaMissing
        }

        let relayString = InstallRelay.currentURLString
        guard let relayURL = URL(string: relayString),
              relayURL.scheme?.lowercased() == "https",
              relayURL.host != nil else {
            throw InstallerError.invalidRelay(relayString)
        }

        statusText = L("啟動本機安裝伺服器中…")
        let endpoint = try await server.start(ipaURL: target.ipaURL)

        let manifestURL = Self.manifestURL(relayURL: relayURL,
                                           bundleID: bundleID,
                                           version: version,
                                           title: title,
                                           localIPAURL: endpoint.ipaURL)
        statusText = L("連接安裝中繼伺服器中…")
        try await Self.checkRelay(manifestURL: manifestURL)

        let itmsURL = Self.itmsServicesURL(manifestURL: manifestURL)
        server.setInstallPage(html: Self.installPageHTML(itmsURL: itmsURL, title: title))
        installPageURL = endpoint.installPageURL
        statusText = endpoint.isLoopbackFallback
            ? L("取不到區網 IP，先用 127.0.0.1 嘗試。若沒有跳出安裝提示，請連上 Wi-Fi 後重試，並允許「本地網路」權限。")
            : L("即將跳出系統安裝提示，請按「安裝」。安裝期間不要關閉 App，也不要切換 Wi-Fi。")
    }

    // MARK: - URL 組裝

    /// 嚴格 percent-encode query 值（只保留英數字與 -._~），避免巢狀 URL 的 & = 干擾解析
    nonisolated static func strictQueryEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    nonisolated static func manifestURL(relayURL: URL, bundleID: String, version: String,
                                        title: String, localIPAURL: URL) -> URL {
        let base = relayURL.absoluteString
        let separator = base.contains("?") ? "&" : "?"
        let query = [
            "bundle=\(strictQueryEncode(bundleID))",
            "version=\(strictQueryEncode(version))",
            "title=\(strictQueryEncode(title))",
            "url=\(strictQueryEncode(localIPAURL.absoluteString))"
        ].joined(separator: "&")
        return URL(string: base + separator + query)!
    }

    nonisolated static func itmsServicesURL(manifestURL: URL) -> URL {
        URL(string: "itms-services://?action=download-manifest&url=\(strictQueryEncode(manifestURL.absoluteString))")!
    }

    /// 先向中繼要一次 manifest，確認中繼已部署且回應正確，避免跳出安裝提示後才失敗
    private nonisolated static func checkRelay(manifestURL: URL) async throws {
        var request = URLRequest(url: manifestURL)
        request.timeoutInterval = 12
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw InstallerError.relayUnreachable(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw InstallerError.relayBadResponse(code)
        }
        let body = String(data: data, encoding: .utf8) ?? ""
        guard body.contains("software-package") else {
            throw InstallerError.relayBadResponse(http.statusCode)
        }
    }

    // MARK: - /install 頁

    nonisolated static func installPageHTML(itmsURL: URL, title: String) -> String {
        let href = htmlEscape(itmsURL.absoluteString)
        let safeTitle = htmlEscape(title)
        return """
        <!DOCTYPE html>
        <html lang="zh-Hant">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>安裝 \(safeTitle)</title>
        <style>
          body { font-family: -apple-system, sans-serif; background: #fff; color: #111;
                 margin: 0; padding: 40px 24px; text-align: center; }
          @media (prefers-color-scheme: dark) { body { background: #000; color: #fff; } }
          h1 { font-size: 20px; margin: 0 0 8px; }
          p { color: #888; font-size: 15px; line-height: 1.5; }
          a.button { display: inline-block; margin-top: 20px; padding: 14px 36px;
                     background: #111; color: #fff; border-radius: 14px;
                     text-decoration: none; font-weight: 600; font-size: 17px; }
          @media (prefers-color-scheme: dark) { a.button { background: #fff; color: #000; } }
        </style>
        </head>
        <body>
          <h1>安裝「\(safeTitle)」</h1>
          <p>即將跳出系統安裝提示，請按「安裝」。<br>若沒有自動跳出，請按下方按鈕。</p>
          <a class="button" href="\(href)">安裝到桌面</a>
          <script>
            setTimeout(function () { window.location.href = "\(href)"; }, 400);
          </script>
        </body>
        </html>
        """
    }

    nonisolated static func htmlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

enum InstallerError: LocalizedError {
    case missingBundleID
    case ipaMissing
    case invalidRelay(String)
    case relayUnreachable(String)
    case relayBadResponse(Int)

    var errorDescription: String? {
        switch self {
        case .missingBundleID:
            return L("讀不到這個 IPA 的 Bundle ID，無法產生安裝清單。請重新簽名一次再安裝。")
        case .ipaMissing:
            return L("找不到已簽名的 IPA 檔案，可能已被刪除，請重新簽名。")
        case .invalidRelay(let value):
            return L("安裝中繼伺服器網址不正確（需 https:// 開頭）：%@ 請到「設定」檢查。", String(describing: (value)))
        case .relayUnreachable(let detail):
            return L("安裝中繼伺服器連不上：%@ 請確認網路正常，且中繼 Worker 已部署（設定頁可改網址）。", String(describing: (detail)))
        case .relayBadResponse(let code):
            return L("安裝中繼伺服器回應異常（HTTP %@）。中繼可能尚未部署，或網址設定錯誤，請到「設定」檢查。", String(describing: (code)))
        }
    }
}

// MARK: - WKWebView

/// 載入本機 /install 頁的 WebView；頁面 redirect 到 itms-services:// 時交給系統處理
struct InstallWebView: UIViewRepresentable {
    var url: URL

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        // 只在目標 URL 真正改變時載入一次；redirect 到 itms-services 後
        // webView.url 會變，若用它判斷會反覆重載 /install 重複跳安裝提示。
        if context.coordinator.loadedURL != url {
            context.coordinator.loadedURL = url
            webView.load(URLRequest(url: url))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedURL: URL?
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // itms-services 交給系統跳安裝提示，不要在 WebView 內當一般網頁載入
            if let target = navigationAction.request.url,
               target.scheme?.lowercased() == "itms-services" {
                decisionHandler(.cancel)
                UIApplication.shared.open(target)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView,
                     didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            // redirect 到 itms-services 後的載入失敗是預期行為，忽略避免畫面卡住
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
                return
            }
        }
    }
}

// MARK: - 安裝畫面

/// 簽名成功與已簽名清單共用的安裝 sheet。
/// 關閉 sheet 不會停止伺服器（安裝可能還在下載），需按「停止安裝伺服器」才停。
struct InstallSheetView: View {
    @ObservedObject var installer: Installer
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView {
                    VStack(spacing: 16) {
                        HeaderCard(title: installer.targetTitle.isEmpty ? L("安裝到桌面") : L("安裝「%@」", String(describing: (installer.targetTitle))),
                                   subtitle: L("簽好的 IPA 直接裝到這台裝置，跟全能簽一樣。IPA 只在本機傳輸，不上傳。"),
                                   icon: "arrow.down.app.fill")

                        GlassCard {
                            VStack(alignment: .leading, spacing: 12) {
                                if installer.isPreparing {
                                    HStack(spacing: 10) {
                                        ProgressView()
                                        Text(installer.statusText).font(.subheadline).foregroundStyle(.secondary)
                                    }
                                } else if let error = installer.errorText {
                                    Label(error, systemImage: "exclamationmark.triangle.fill")
                                        .font(.subheadline)
                                        .foregroundStyle(.red)
                                        .fixedSize(horizontal: false, vertical: true)
                                } else {
                                    Label(installer.statusText.isEmpty ? L("等待系統安裝提示…") : installer.statusText,
                                          systemImage: "info.circle.fill")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                if let pageURL = installer.installPageURL {
                                    InstallWebView(url: pageURL)
                                        .frame(height: 280)
                                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                                .strokeBorder(Theme.border, lineWidth: 1)
                                        )
                                }

                                Text(L("步驟：跳出系統提示時按「安裝」→ 回到桌面看安裝進度。安裝期間不要關閉 RM 簽名、不要切換 Wi-Fi；若提示無法安裝，通常是證書描述檔沒有包含這台裝置，或證書已被撤銷。"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        SecondaryButton(title: L("停止安裝伺服器"), icon: "stop.circle.fill") {
                            installer.stop()
                            dismiss()
                        }
                        Text(L("關閉這個畫面不會停止安裝下載；伺服器會在 10 分鐘後自動停止。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L("直接安裝"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("關閉")) { dismiss() }
                }
            }
        }
    }
}
