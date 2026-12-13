# RM 簽名（RMSign）

原生 SwiftUI iOS 簽名 App：用你自己的 p12 證書 + mobileprovision 描述檔，在手機上把 IPA 重新簽名，簽好直接安裝到桌面（跟全能簽一樣），也可匯出備份。
Bundle ID `com.cpmrm.RMSign`，iOS 17，繁體中文 UI，簡潔黑白灰（白底黑字，跟隨系統深色模式自動變黑底白字，無彩色漸層）。

> 狀態：v1.2（直接安裝）程式已寫完，**尚未編譯/實機驗證**（本機無 Xcode），manifest 中繼 Worker **尚未部署**。第一次編譯若報錯，請提供 log 再修。

## 功能

四個分頁：簽名、證書、已簽名、設定。

### 證書管理
- 匯入一組 p12 + mobileprovision，輸入名稱與 p12 密碼。
- 匯入時用 `SecPKCS12Import` 驗證密碼並取得憑證主體摘要，密碼錯誤直接擋下。
- 解析描述檔（CMS blob 內嵌 XML plist）：名稱、團隊、到期日、Bundle ID 樣式（由 `application-identifier` 推導）、裝置限制（全部裝置 / N 台指定裝置）。
- 檔案存 `Documents/Certificates/<uuid>/`，密碼只存 iOS Keychain，metadata 存 `Documents/certificates.json`。
- 清單顯示到期倒數（過期紅字、30 天內橘字）、團隊、Bundle ID 樣式、裝置限制；可設預設、刪除（連同 Keychain 與檔案）、檢查撤銷狀態（Zsign `checkRevokage`，需連網，結果原樣顯示狀態碼/日期/訊息）。

### 簽名流程
- 匯入 IPA（檔案選擇器，或從「已匯入」清單選；也可從其他 App「用 RM 簽名開啟」.ipa/.p12/.mobileprovision）。
- IPA 複製進 `Documents/Imports`，解壓解析 `Payload/*.app/Info.plist`，顯示名稱 / Bundle ID / 版本 / 最低 iOS 版本與 App 圖示。
- 選擇證書（預設自動帶入），可改顯示名稱 / Bundle ID / 版本（預填原值，只傳有改的給 Zsign）。
- 描述檔是固定 Bundle ID 時自動帶入該值；不符時顯示警告並可一鍵套用，簽名前也會擋下不符的組合。
- 背景執行：解壓 → Zsign 簽 `.app` bundle → 把 `Payload/` 打包成 `Documents/Signed/<名稱>-signed.ipa`，全程顯示階段文字（解壓中 / 簽名中 / 打包中），不卡 UI。
- 完成後主按鈕是「安裝到桌面」，分享/匯出降為次要；失敗顯示可理解的錯誤（密碼錯、描述檔不符、IPA 結構異常、解壓/打包失敗等）。

### 直接安裝（簽好裝到桌面）
semi-local 架構，不需特殊 entitlements：

```
RM 簽名 App（手機）                          Cloudflare Worker（中繼）
┌──────────────────────────────┐            ┌─────────────────────────┐
│ 本機 HTTP 伺服器 (NWListener) │            │ GET /manifest?bundle=…  │
│  /<token>.ipa  ← installd 下載│            │  → 回 OTA manifest plist │
│  /install 頁 → JS redirect   │            │ GET /health → {"ok":true}│
└──────────────────────────────┘            └─────────────────────────┘
        │ itms-services://?action=download-manifest&url=<中繼 manifest 網址>
        ▼
   iOS 系統安裝提示 → 按「安裝」→ installd 向本機伺服器下載 IPA 安裝
```

- iOS OTA 安裝要求 manifest 放在 HTTPS，所以 manifest 由中繼 Worker 即時產生；IPA 本體只在本機區網（`http://<手機區網IP>:<port>/<token>.ipa`）傳給系統安裝，**不上傳**。中繼只收到 bundle id、版本、名稱與本機 IPA 網址。
- 觸發方式：WKWebView 載入本機 `/install` 頁，JS redirect 到 `itms-services://` 跳系統安裝提示（頁面也有手動按鈕備援）。
- 本機伺服器支援 HTTP Range 分段下載、分段讀檔（大 IPA 不整檔載入記憶體），安裝期間以 background task 保活，10 分鐘自動停止；關閉安裝畫面不會中斷下載。
- 安裝前會先向中繼要一次 manifest 確認可達，中繼未部署/網址錯誤會直接顯示錯誤，不會跳了提示才失敗。
- 「已簽名」清單每筆都有「安裝到桌面」，舊檔會先解析 Info.plist 取得 bundle id/版本/名稱再安裝。

### 已簽名 / 已匯入
- 列出 `Documents/Signed` 與 `Documents/Imports` 的 .ipa（名稱、大小、日期）；已簽名可直接安裝、分享匯出、刪除。
- `UIFileSharingEnabled` 已開啟，「檔案」App 也看得到 Signed / Imports / Certificates 資料夾。

### 設定
- 使用步驟、安全說明、安裝中繼伺服器網址（預設 `https://sign-manifest.rmcpmstore.workers.dev/manifest`，可改，存 UserDefaults）、版本資訊、資料統計、清除所有資料（證書 + Keychain 密碼 + 匯入 + 已簽名，需確認）。

## 安全

- 證書與密碼**只存本機**（沙盒 + Keychain），簽名全程在本機完成，不上傳任何伺服器。
- 直接安裝時送到中繼的只有 manifest 資訊（bundle id、版本、名稱、本機 IPA 網址）；IPA 與證書不上傳。中繼 Worker 限制 `url` host 必須是私人/區網 IP 或 `.local`，避免被當公開 manifest 中繼濫用。
- 專案內不含任何證書、密碼或 secret；不要把 p12 和密碼傳給任何人。
- 只有主動按「檢查撤銷狀態」或「安裝到桌面」時才會連網。

## 限制

- **需要 p12 + mobileprovision 兩者齊全**，只有 p12 無法簽名。
- 直接安裝需連上 Wi-Fi 取得區網 IP 並允許「本地網路」權限；取不到 IP 時會用 127.0.0.1 嘗試，不保證成功。安裝期間不要關閉 App、不要切換 Wi-Fi。
- 描述檔需包含這台裝置（開發/Ad Hoc）或使用企業證書，否則系統會提示無法安裝；證書被撤銷或描述檔過期後，已簽名的 App 會無法開啟，需換證書重簽。
- 直接安裝依賴中繼 Worker 已部署且可達（預設 `sign-manifest.rmcpmstore.workers.dev`）；中繼掛掉時仍可匯出 IPA 用其他方式安裝。
- 含 Widget / Live Activity 等 extension 的 App，每個 extension 需要各自的描述檔；目前只處理主 App，簽這類 IPA 可能失敗或 extension 無法使用。
- 本 App 無法上架 App Store，只能自行簽名側載；它本身第一版也要用你現有的方式簽名安裝。

## 依賴

在 `project.yml` 宣告（宣告本身不會下載或執行外部程式碼；實際抓套件發生在你確認後的編譯階段）：

- [Zsign-Package](https://github.com/khcrysalis/Zsign-Package)（branch `package`；因其 Package.swift 使用 `unsafeFlags`，SwiftPM 規定只能用 branch/revision 引用，不能用 version）— 簽名引擎，`Zsign.sign(...)` 簽 `.app` bundle 路徑、`Zsign.checkRevokage(...)` 查撤銷狀態。
- [ZIPFoundation](https://github.com/weichsel/ZIPFoundation)（from 0.9.19）— IPA 解壓/打包，`FileManager.unzipItem` / `zipItem(shouldKeepParent: true)` 確保 zip 根目錄是 `Payload/`。

## 中繼 Worker 部署（直接安裝必要）

程式碼在 `worker/`（`src/index.js` + `wrangler.toml`，name `sign-manifest`）。部署方式擇一：

```sh
cd worker
npx wrangler deploy
```

或到 Cloudflare 後台建立名為 `sign-manifest` 的 Worker，把 `src/index.js` 內容貼上部署。部署後確認：

- `https://sign-manifest.<你的子網域>.workers.dev/health` 回 `{"ok":true}`
- App 設定頁的「安裝中繼伺服器」網址與實際部署網址一致（預設已填 `https://sign-manifest.rmcpmstore.workers.dev/manifest`）

本機測試：`cd worker && node --test test/manifest.test.mjs`（manifest 產生、XML escape、私人 IP 檢查、參數驗證）。

## 編譯方式

比照 RM Run：XcodeGen 產生專案，GitHub Actions（macos-15 + Xcode 26.3）archive 未簽名 IPA。

本機（有 Xcode + XcodeGen 時）：

```sh
xcodegen generate
open RMSign.xcodeproj
```

GitHub Actions：`.github/workflows/build-ipa.yml` 會在 push 到 `main` 或手動觸發時編譯，
產出 artifact `RMSign-unsigned-ipa`（未簽名 IPA），下載後用你自己的證書簽名安裝。
注意：CI 編譯時會依 `project.yml` 宣告抓取上述兩個 Swift Package。

## 專案結構

```
project.yml                     XcodeGen 設定（packages、Info.plist、document types）
.github/workflows/build-ipa.yml 未簽名 IPA CI
RMSign/
  RMSignApp.swift               App 入口 + 四分頁 + onOpenURL
  Theme.swift                   簡潔黑白灰主題（語意化系統顏色、平面卡片）
  Models.swift                  CertificateSet、StoredFile、AppBundleInfo、錯誤型別、檔案佈局
  Keychain.swift                p12 密碼 Keychain wrapper
  ProvisionParser.swift         mobileprovision 解析 + p12 密碼驗證
  Store.swift                   全域狀態：證書/匯入/已簽名 CRUD
  SigningEngine.swift           解壓 → Zsign 簽名 → 打包
  InstallServer.swift           本機 HTTP 伺服器（NWListener，serve IPA + /install 頁，支援 Range）
  Installer.swift               直接安裝流程（manifest 中繼、itms-services、WKWebView、安裝畫面）
  SignHomeView.swift            簽名分頁（首頁 + 簽名流程 + 安裝到桌面）
  CertificatesView.swift        證書分頁 + 匯入表單
  SignedView.swift              已簽名 / 已匯入清單（已簽名可直接安裝）
  SettingsView.swift            設定分頁（安裝中繼網址）
  Assets.xcassets/              AppIcon 1024x1024
worker/
  src/index.js                  manifest 中繼 Worker（私人 IP 限制、XML escape）
  wrangler.toml                 Worker 設定（name: sign-manifest）
  test/manifest.test.mjs        Worker 本機測試（node --test）
```
