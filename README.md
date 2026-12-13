# RM 簽名（RMSign）

原生 SwiftUI iOS 簽名 App：用你自己的 p12 證書 + mobileprovision 描述檔，在手機上把 IPA 重新簽名並匯出。
Bundle ID `com.cpmrm.RMSign`，iOS 17，繁體中文 UI，深色 + 橘色漸層 + 玻璃卡片。

> 狀態：v1 程式已寫完，但**尚未編譯驗證**（本機無 Xcode）。第一次編譯若報錯，請提供 log 再修。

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
- 完成後顯示結果與分享按鈕；失敗顯示可理解的錯誤（密碼錯、描述檔不符、IPA 結構異常、解壓/打包失敗等）。

### 已簽名 / 已匯入
- 列出 `Documents/Signed` 與 `Documents/Imports` 的 .ipa（名稱、大小、日期），可分享匯出、刪除。
- `UIFileSharingEnabled` 已開啟，「檔案」App 也看得到 Signed / Imports / Certificates 資料夾。

### 設定
- 使用步驟、安全說明、版本資訊、資料統計、清除所有資料（證書 + Keychain 密碼 + 匯入 + 已簽名，需確認）。

## 安全

- 證書與密碼**只存本機**（沙盒 + Keychain），簽名全程在本機完成，不上傳任何伺服器。
- 專案內不含任何證書、密碼或 secret；不要把 p12 和密碼傳給任何人。
- 只有主動按「檢查撤銷狀態」時才會連網查詢。

## 限制

- **需要 p12 + mobileprovision 兩者齊全**，只有 p12 無法簽名。
- 含 Widget / Live Activity 等 extension 的 App，每個 extension 需要各自的描述檔；v1 只處理主 App，簽這類 IPA 可能失敗或 extension 無法使用。
- **簽完不能點 IPA 檔案直接安裝**（iOS 限制），請分享匯出後用你原有的方式安裝；直接安裝（itms-services + HTTPS manifest）是之後的版本再考慮。
- 本 App 無法上架 App Store，只能自行簽名側載；它本身第一版也要用你現有的方式簽名安裝。
- 證書被撤銷或描述檔過期後，已簽名的 App 會無法開啟，需換證書重簽。

## 依賴

在 `project.yml` 宣告（宣告本身不會下載或執行外部程式碼；實際抓套件發生在你確認後的編譯階段）：

- [Zsign-Package](https://github.com/khcrysalis/Zsign-Package)（branch `package`；因其 Package.swift 使用 `unsafeFlags`，SwiftPM 規定只能用 branch/revision 引用，不能用 version）— 簽名引擎，`Zsign.sign(...)` 簽 `.app` bundle 路徑、`Zsign.checkRevokage(...)` 查撤銷狀態。
- [ZIPFoundation](https://github.com/weichsel/ZIPFoundation)（from 0.9.19）— IPA 解壓/打包，`FileManager.unzipItem` / `zipItem(shouldKeepParent: true)` 確保 zip 根目錄是 `Payload/`。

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
  Theme.swift                   深色/橘色漸層/玻璃卡片
  Models.swift                  CertificateSet、StoredFile、AppBundleInfo、錯誤型別、檔案佈局
  Keychain.swift                p12 密碼 Keychain wrapper
  ProvisionParser.swift         mobileprovision 解析 + p12 密碼驗證
  Store.swift                   全域狀態：證書/匯入/已簽名 CRUD
  SigningEngine.swift           解壓 → Zsign 簽名 → 打包
  SignHomeView.swift            簽名分頁（首頁 + 簽名流程）
  CertificatesView.swift        證書分頁 + 匯入表單
  SignedView.swift              已簽名 / 已匯入清單
  SettingsView.swift            設定分頁
  Assets.xcassets/              AppIcon 1024x1024
```
