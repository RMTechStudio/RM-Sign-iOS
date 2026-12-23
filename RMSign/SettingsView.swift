import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var language = LanguageStore.shared
    @AppStorage(InstallRelay.userDefaultsKey) private var relayURLString = InstallRelay.defaultURLString
    @State private var showClearConfirm = false
    @State private var clearedMessage: String?
    // 製作客人交付版
    @State private var deliveryCertID: UUID?
    @State private var deliveryIPAURL: URL?
    @State private var deliveryIPAInfo: String?
    @State private var showDeliveryPicker = false
    @State private var isMakingDelivery = false
    @State private var deliveryStage = ""
    @State private var deliveryResultURL: URL?
    @State private var deliveryError: String?
    // 賣家模式
    @State private var sellerUnlocked = SellerKey.isUnlocked
    @State private var sellerKeyInput = ""
    @State private var sellerMessage: String?
    @State private var isUploadingDelivery = false
    @State private var uploadProgress: Double = 0
    @State private var uploadError: String?
    @State private var uploadTooLarge = false
    @State private var lastInstallURL: String?
    @State private var linkCopied = false
    @State private var deliveryRecords: [DeliveryRecord] = DeliveryHistory.load()
    @State private var recordStatuses: [String: InstallWorker.StatusResult] = [:]
    @State private var statusLoadingIDs: Set<String> = []
    @State private var statusErrors: [String: String] = [:]
    @State private var lastDeliveryCertName = ""
    @State private var udidCopied = false
    // 證書備份/還原
    @State private var showBackupWarning = false
    @State private var backupURL: URL?
    @State private var showRestorePicker = false
    @State private var backupMessage: String?
    @State private var backupError: String?

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView {
                    VStack(spacing: 16) {
                        HeaderCard(title: L("設定"),
                                   subtitle: L("RM 簽名 %@ · 原生 SwiftUI · 簽名引擎 Zsign", String(describing: (appVersion))),
                                   icon: "gearshape.fill")

                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                SectionTitle(text: L("語言"))
                                ForEach(AppLanguage.allCases) { option in
                                    Button {
                                        language.current = option
                                    } label: {
                                        HStack {
                                            Text(option.displayName)
                                                .font(.subheadline)
                                                .foregroundStyle(Color.primary)
                                            Spacer()
                                            if language.current == option {
                                                Image(systemName: "checkmark")
                                                    .font(.subheadline.bold())
                                            }
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                SectionTitle(text: L("裝置 UDID"))
                                if let udid = store.deviceUDID {
                                    Text(udid)
                                        .font(.subheadline.monospaced())
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                    SecondaryButton(title: udidCopied ? L("已複製") : L("複製 UDID"), icon: "doc.on.doc.fill") {
                                        UIPasteboard.general.string = udid
                                        udidCopied = true
                                    }
                                } else {
                                    Text(L("匯入證書後顯示")).font(.subheadline).foregroundStyle(.secondary)
                                    Link(destination: URL(string: "https://rm-udid.rmcpmstore.workers.dev/")!) {
                                        Label(L("取得 UDID"), systemImage: "iphone.gen3")
                                            .font(.subheadline.bold())
                                    }
                                }
                                Link(destination: RMStore.url) {
                                    Label(L("購買證書 / RM STUDIO 商店"), systemImage: "cart.fill")
                                        .font(.subheadline.bold())
                                }
                                Link(destination: URL(string: "https://www.facebook.com/share/1A6n2Chf5n/")!) {
                                    Label(L("Facebook 聯絡客服"), systemImage: "person.crop.circle.fill")
                                        .font(.subheadline.bold())
                                }
                                Link(destination: URL(string: "https://www.instagram.com/rm_studio_27")!) {
                                    Label("Instagram", systemImage: "camera.fill")
                                        .font(.subheadline)
                                }
                                Link(destination: URL(string: "https://t.me/rmstudio_store")!) {
                                    Label("Telegram", systemImage: "paperplane.fill")
                                        .font(.subheadline)
                                }
                            }
                        }

                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                SectionTitle(text: L("使用步驟"))
                                stepText(1, L("先到「證書」分頁匯入一組 p12 + mobileprovision，輸入 p12 密碼。"))
                                stepText(2, L("到「簽名」分頁選擇 IPA，確認 App 資訊，必要時改名稱 / Bundle ID / 版本。"))
                                stepText(3, L("選擇要用的證書，按「開始簽名」，等待解壓 → 簽名 → 打包完成。"))
                                stepText(4, L("按「安裝到桌面」，跳出系統提示時按「安裝」，裝好就出現在桌面。也可以在「已簽名」分頁隨時再安裝。"))
                            }
                        }

                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                SectionTitle(text: L("安全與隱私"))
                                Label(L("證書檔案只存在本 App 沙盒的 Application Support（檔案 App 看不到），密碼只存 iOS Keychain。"), systemImage: "lock.shield.fill")
                                Label(L("簽名全程在本機完成，IPA、證書、密碼都不會上傳任何伺服器。"), systemImage: "iphone.gen3")
                                Label(L("直接安裝時，只有 App 名稱、Bundle ID、版本與手機本機網址會送到安裝中繼產生 manifest；IPA 本體只在本機區網傳給系統安裝。"), systemImage: "arrow.down.app.fill")
                                Label(L("啟動與證書頁下拉時會連網查詢預設證書狀態；到期提醒為本機通知。"), systemImage: "antenna.radiowaves.left.and.right")
                                Label(L("不要把 p12 和密碼傳給任何人，拿到的人就能用你的證書簽任何 App。"), systemImage: "exclamationmark.triangle.fill")
                            }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        }

                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                SectionTitle(text: L("直接安裝"))
                                Text(L("安裝中繼伺服器（HTTPS）"))
                                    .font(.caption).foregroundStyle(.secondary)
                                TextField(InstallRelay.defaultURLString, text: $relayURLString)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .keyboardType(.URL)
                                    .font(.subheadline)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                if !relayURLString.trimmingCharacters(in: .whitespacesAndNewlines)
                                    .lowercased().hasPrefix("https://") {
                                    Label(L("中繼網址必須是 https:// 開頭，否則系統不會接受安裝清單。"),
                                          systemImage: "exclamationmark.triangle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                                Text(L("中繼只產生安裝 manifest（App 名稱、Bundle ID、版本、手機本機 IPA 網址），IPA 與證書都不上傳。一般使用者不用改這個欄位。"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                SecondaryButton(title: L("恢復預設中繼網址"), icon: "arrow.counterclockwise") {
                                    relayURLString = InstallRelay.defaultURLString
                                }
                            }
                        }

                        backupCard

                        sellerModeCard

                        if sellerUnlocked {
                            deliveryCard
                            deliveryHistoryCard
                        }

                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                SectionTitle(text: L("資料"))
                                infoRow(label: L("證書"), value: L("%@ 組", String(describing: (store.certificates.count))))
                                infoRow(label: L("已匯入 IPA"), value: L("%@ 個", String(describing: (store.importedIPAs.count))))
                                infoRow(label: L("已簽名 IPA"), value: L("%@ 個", String(describing: (store.signedIPAs.count))))
                                SecondaryButton(title: L("重新整理檔案清單"), icon: "arrow.clockwise") {
                                    store.refreshFiles()
                                }
                                if let clearedMessage {
                                    Text(clearedMessage)
                                        .font(.caption)
                                        .foregroundStyle(.green)
                                }
                                Button(role: .destructive) {
                                    showClearConfirm = true
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "trash.fill")
                                        Text(L("清除所有資料")).font(.headline)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                                    .background(Color.red.opacity(0.16), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .foregroundStyle(.red)
                                }
                                .buttonStyle(.plain)
                                Text(L("會刪除全部證書（含 Keychain 密碼）、匯入的 IPA 與已簽名的 IPA，無法復原。"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        GlassCard {
                            VStack(alignment: .leading, spacing: 8) {
                                SectionTitle(text: L("限制說明"))
                                Text(L("・需要 p12 + mobileprovision 兩者齊全，只有 p12 無法簽名。"))
                                Text(L("・直接安裝需連上 Wi-Fi 並允許「本地網路」權限，安裝期間不要關閉 App；描述檔需包含這台裝置（或使用企業證書），否則系統會提示無法安裝。"))
                                Text(L("・含 Widget / Live Activity 等 extension 的 App，每個 extension 需要各自的描述檔，目前只處理主 App，簽這類 IPA 可能失敗或 extension 無法使用。"))
                                Text(L("・本 App 無法上架 App Store，只能自行簽名側載；它本身第一版也要用你現有的方式簽名安裝。"))
                                Text(L("・證書被撤銷或描述檔過期後，已簽名的 App 會無法開啟，需換證書重簽。"))
                            }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        }

                        Text(L("RM 簽名 %@ · Bundle ID com.cpmrm.RMSign", String(describing: (appVersion))))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L("設定"))
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog(L("清除所有資料？"),
                                isPresented: $showClearConfirm,
                                titleVisibility: .visible) {
                Button(L("全部清除"), role: .destructive) {
                    store.clearAllData()
                    clearedMessage = L("已清除全部證書、匯入與已簽名檔案。")
                }
                Button(L("取消"), role: .cancel) {}
            } message: {
                Text(L("證書、Keychain 密碼、匯入的 IPA、已簽名的 IPA 都會被刪除，無法復原。"))
            }
            .sheet(isPresented: $showDeliveryPicker) {
                DocumentPicker(isPresented: $showDeliveryPicker) { url in
                    if FileTypes.normalizedExtension(of: url) == "ipa" {
                        deliveryIPAURL = url
                        deliveryIPAInfo = nil
                        deliveryError = nil
                        let infoBinding = $deliveryIPAInfo
                        Task.detached(priority: .userInitiated) {
                            let info = try? SigningEngine.inspect(ipaURL: url)
                            await MainActor.run {
                                if let info {
                                    infoBinding.wrappedValue = L("輸入 IPA：%@ %@（%@）",
                                                                info.displayName, info.version, info.bundleID)
                                }
                            }
                        }
                    } else {
                        deliveryError = RMSignError.wrongExtension(expected: "ipa",
                                                                  got: url.pathExtension.lowercased()).errorDescription
                    }
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showRestorePicker) {
                DocumentPicker(isPresented: $showRestorePicker) { url in
                    restoreBackup(from: url)
                }
                .ignoresSafeArea()
            }
            .confirmationDialog(L("匯出證書備份？"),
                                isPresented: $showBackupWarning,
                                titleVisibility: .visible) {
                Button(L("匯出備份 zip")) { exportBackup() }
                Button(L("取消"), role: .cancel) {}
            } message: {
                Text(L("備份 zip 內含全部證書的 p12 與描述檔（不含密碼）。拿到備份加密碼的人就能用你的證書簽名，請勿外流、勿公開分享。"))
            }
            .onAppear { store.refreshFiles() }
        }
    }

/// 證書備份/還原：匯出 zip 分享、選 zip 還原（密碼不進備份，還原後補填）。
    private var backupCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: L("證書備份"))
                Text(L("把全部證書（p12 + 描述檔 + 資訊）打包成 zip，換手機或重裝時可還原。密碼不放進備份，還原後到「證書」分頁逐組補填。"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Label(L("備份含證書檔案，請勿外流。"),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                SecondaryButton(title: L("匯出證書備份"), icon: "square.and.arrow.up.on.square") {
                    showBackupWarning = true
                }
                if let backupURL {
                    ShareLink(item: backupURL) {
                        HStack(spacing: 8) {
                            Image(systemName: "square.and.arrow.up")
                            Text(L("分享 / 儲存備份 zip")).font(.subheadline.bold())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Theme.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(Color.primary)
                    }
                    Text(backupURL.lastPathComponent)
                        .font(.caption).foregroundStyle(.secondary)
                }
                SecondaryButton(title: L("從備份還原"), icon: "square.and.arrow.down.on.square") {
                    showRestorePicker = true
                }
                if let backupMessage {
                    Label(backupMessage, systemImage: "checkmark.circle.fill")
                        .font(.subheadline).foregroundStyle(.green)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let backupError {
                    Label(backupError, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func exportBackup() {
        backupMessage = nil
        backupError = nil
        do {
            backupURL = try store.exportCertificatesBackup()
        } catch {
            backupURL = nil
            backupError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func restoreBackup(from url: URL) {
        backupMessage = nil
        backupError = nil
        guard url.pathExtension.lowercased() == "zip" else {
            backupError = RMSignError.wrongExtension(expected: "zip",
                                                     got: url.pathExtension.lowercased()).errorDescription
            return
        }
        do {
            let result = try store.restoreCertificatesBackup(from: url)
            var parts: [String] = []
            if !result.importedNames.isEmpty {
                parts.append(L("已還原 %@ 組證書（%@），請到「證書」分頁逐組補填 p12 密碼後才能簽名。",
                               String(describing: result.importedNames.count),
                               result.importedNames.joined(separator: "、")))
            }
            if result.skippedCount > 0 {
                parts.append(L("略過 %@ 組（已存在或檔案不全）。",
                               String(describing: result.skippedCount)))
            }
            backupMessage = parts.isEmpty ? L("備份裡沒有可還原的證書。") : parts.joined(separator: "\n")
        } catch {
            backupError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// 製作客人交付版：選客人證書 + 任意 IPA，用該證書簽名產安裝連結；
    /// 輸入是 RM 簽名時內建證書，客人安裝後自動匯入。
    private var deliveryCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: L("製作客人交付版"))
                Text(L("選客人的證書與任意 IPA，用該證書簽名後產生安裝連結。輸入是 RM 簽名時會內建證書，客人安裝後首次開啟自動匯入並設為預設；其他 App 只簽名，不內建證書。"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if store.certificates.isEmpty {
                    Text(L("尚無證書，請先到「證書」分頁匯入客人證書。"))
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Picker(L("客人證書"), selection: $deliveryCertID) {
                        Text(L("請選擇")).tag(Optional<UUID>.none)
                        ForEach(store.certificates) { cert in
                            Text(cert.isDefault ? L("%@（預設）", String(describing: (cert.name))) : cert.name)
                                .tag(Optional(cert.id))
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(Color.primary)
                    if let cert = selectedDeliveryCert {
                        Label(L("已選：%@，到期 %@，綁定 %@ 台裝置",
                                cert.name, cert.expirationText,
                                deliveryDeviceCountText(cert)),
                              systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Label(L("請選擇客人證書"), systemImage: "exclamationmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                SecondaryButton(title: deliveryIPAURL.map { "IPA：\($0.lastPathComponent)" } ?? L("選擇 IPA（任意 App）"),
                                icon: "doc.zipper") {
                    showDeliveryPicker = true
                }
                if let deliveryIPAInfo {
                    Label(deliveryIPAInfo, systemImage: "info.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Label(L("只有 RM 簽名交付版內含客人的 p12 與密碼，安裝連結請勿公開；其他 App 不內建證書。個人證書綁客人 UDID，其他裝置無法使用。安裝連結上限 500MB，超過請改用分享/匯出 IPA。"),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                if isMakingDelivery {
                    Text(deliveryStage).font(.subheadline).foregroundStyle(.secondary)
                }
                if let deliveryError {
                    Label(deliveryError, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                PrimaryButton(title: isMakingDelivery ? L("製作中…") : L("製作客人交付版"),
                              icon: "gift.fill",
                              disabled: isMakingDelivery || selectedDeliveryCert == nil || deliveryIPAURL == nil) {
                    makeDelivery()
                }
                if let deliveryResultURL {
                    Label(L("完成：%@", String(describing: (deliveryResultURL.lastPathComponent))),
                          systemImage: "checkmark.circle.fill")
                        .font(.subheadline).foregroundStyle(.green)
                    if isUploadingDelivery {
                        Label(L("上傳中 %@%，產生安裝連結…", String(describing: Int(uploadProgress * 100))), systemImage: "icloud.and.arrow.up")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let lastInstallURL {
                        Label(L("安裝連結（安裝後 7 天自動刪除）"), systemImage: "link")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(lastInstallURL)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            SecondaryButton(title: linkCopied ? L("已複製") : L("複製連結"),
                                            icon: "doc.on.doc") {
                                UIPasteboard.general.string = lastInstallURL
                                linkCopied = true
                            }
                            ShareLink(item: lastInstallURL) {
                                HStack(spacing: 8) {
                                    Image(systemName: "square.and.arrow.up")
                                    Text(L("分享連結")).font(.subheadline.bold())
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Theme.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .foregroundStyle(Color.primary)
                            }
                        }
                    }
                    if let uploadError {
                        Label(L("上傳失敗：%@", String(describing: (uploadError))),
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                        if !uploadTooLarge {
                            SecondaryButton(title: L("重新上傳"), icon: "arrow.clockwise") {
                                uploadDelivery(ipaURL: deliveryResultURL)
                            }
                        }
                    }
                    ShareLink(item: deliveryResultURL) {
                        HStack(spacing: 8) {
                            Image(systemName: "square.and.arrow.up")
                            Text(L("分享 / 匯出交付版 IPA")).font(.subheadline.bold())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Theme.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(Color.primary)
                    }
                }
            }
        }
    }

    /// 明確選定的客人證書；未選回 nil，絕不 fallback 到預設證書
    ///（用自己的證書簽交付版，客人裝置不在描述檔內會驗證失敗）。
    private var selectedDeliveryCert: CertificateSet? {
        guard let deliveryCertID else { return nil }
        return store.certificates.first(where: { $0.id == deliveryCertID })
    }

    /// 綁定裝置數：metadata 沒存時即時解析描述檔，解析不到顯示未知。
    private func deliveryDeviceCountText(_ cert: CertificateSet) -> String {
        if let devices = cert.provisionedDevices { return String(devices.count) }
        if let data = try? Data(contentsOf: FileLayout.provisionURL(id: cert.id)),
           let parsed = ProvisionParser.parse(data: data) {
            return String(parsed.provisionedDevices.count)
        }
        return L("未知")
    }

    private func makeDelivery() {
        guard let ipaURL = deliveryIPAURL else { return }
        guard let cert = selectedDeliveryCert else {
            deliveryError = L("請選擇客人證書")
            return
        }
        guard let password = store.password(for: cert) else {
            deliveryError = RMSignError.passwordMissing.errorDescription
            return
        }
        isMakingDelivery = true
        deliveryError = nil
        deliveryResultURL = nil
        uploadError = nil
        uploadTooLarge = false
        lastInstallURL = nil
        linkCopied = false
        lastDeliveryCertName = cert.name
        deliveryStage = L("準備中…")
        let stageBinding = $deliveryStage
        Task {
            do {
                let output = try await Task.detached(priority: .userInitiated) {
                    try SigningEngine.makeCustomerDelivery(ipaURL: ipaURL,
                                                           certificate: cert,
                                                           password: password) { stage in
                        Task { @MainActor in stageBinding.wrappedValue = stage }
                    }
                }.value
                deliveryResultURL = output
                deliveryStage = ""
                store.refreshFiles()
                uploadDelivery(ipaURL: output)
            } catch {
                deliveryError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                deliveryStage = ""
            }
            isMakingDelivery = false
        }
    }

    /// 賣家模式入口：輸入金鑰存 Keychain 解鎖賣家功能；未解鎖只顯示這張卡。
    private var sellerModeCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: L("賣家模式"))
                if sellerUnlocked {
                    Label(L("已解鎖：製作客人交付版、安裝連結與交付清單已顯示。"),
                          systemImage: "lock.open.fill")
                        .font(.subheadline).foregroundStyle(.green)
                    SecondaryButton(title: L("鎖定賣家模式（刪除金鑰）"), icon: "lock.fill") {
                        SellerKey.clear()
                        sellerUnlocked = false
                        sellerMessage = L("已鎖定，金鑰已從 Keychain 刪除。")
                    }
                } else {
                    Text(L("輸入賣家上傳金鑰以顯示製作客人交付版功能。金鑰只存本機 Keychain。"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    SecureField(L("上傳金鑰"), text: $sellerKeyInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.subheadline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Theme.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    PrimaryButton(title: L("解鎖賣家模式"), icon: "key.fill",
                                  disabled: sellerKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                        if SellerKey.save(sellerKeyInput) {
                            sellerKeyInput = ""
                            sellerUnlocked = true
                            sellerMessage = nil
                        } else {
                            sellerMessage = L("金鑰儲存失敗，請再試一次。")
                        }
                    }
                }
                if let sellerMessage {
                    Text(sellerMessage).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// 最近交付清單：每筆可查客人安裝狀態。
    private var deliveryHistoryCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: L("最近交付"))
                if deliveryRecords.isEmpty {
                    Text(L("尚無交付紀錄。製作客人交付版並上傳成功後會記錄在這裡。"))
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ForEach(deliveryRecords) { record in
                        deliveryRecordRow(record)
                        if record.id != deliveryRecords.last?.id {
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private func deliveryRecordRow(_ record: DeliveryRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(record.certName).font(.subheadline.bold())
                Spacer()
                Text(DeliveryDateFormat.display(date: record.createdAt))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(record.installURL)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let status = recordStatuses[record.id] {
                if status.isInstalled {
                    Label(L("已安裝 · 下載 %@ 次", String(describing: (status.downloads ?? 0))),
                          systemImage: "checkmark.circle.fill")
                        .font(.subheadline).foregroundStyle(.green)
                } else {
                    Label(L("未安裝"), systemImage: "clock")
                        .font(.subheadline).foregroundStyle(.orange)
                }
                if let installed = DeliveryDateFormat.display(epochMs: status.installedAt) {
                    Text(L("安裝時間：%@", String(describing: (installed)))).font(.caption).foregroundStyle(.secondary)
                }
                if let expires = DeliveryDateFormat.display(epochMs: status.expiresAt) {
                    Text(L("連結到期：%@", String(describing: (expires)))).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error = statusErrors[record.id] {
                Text(L("查狀態失敗：%@", String(describing: (error)))).font(.caption).foregroundStyle(.red)
            }
            HStack(spacing: 10) {
                SecondaryButton(title: statusLoadingIDs.contains(record.id) ? L("查詢中…") : L("查狀態"),
                                icon: "arrow.clockwise") {
                    checkStatus(record: record)
                }
                SecondaryButton(title: L("複製連結"), icon: "doc.on.doc") {
                    UIPasteboard.general.string = record.installURL
                }
                Button(role: .destructive) {
                    deliveryRecords = DeliveryHistory.remove(id: record.id)
                    recordStatuses[record.id] = nil
                    statusErrors[record.id] = nil
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.red)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 14)
                        .background(Color.red.opacity(0.16), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// 製作完成後自動上傳交付版 IPA，拿安裝連結並記錄交付。
    /// 安裝連結上限 500MB（分片上傳）：超過不嘗試上傳，提示改用分享/匯出。
    private func uploadDelivery(ipaURL: URL) {
        guard let key = SellerKey.current else {
            uploadError = L("尚未解鎖賣家模式。")
            return
        }
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: ipaURL.path)[.size] as? Int64) ?? 0
        if fileSize > InstallWorker.maxUploadBytes {
            uploadTooLarge = true
            uploadError = L("IPA 超過 500MB（%@ MB），無法產生安裝連結，請改用下方分享/匯出 IPA。",
                            String(format: "%.1f", Double(fileSize) / 1024 / 1024))
            return
        }
        uploadTooLarge = false
        uploadProgress = 0
        isUploadingDelivery = true
        uploadError = nil
        linkCopied = false
        let certName = lastDeliveryCertName
        Task {
            do {
                let info = try await Task.detached(priority: .userInitiated) {
                    try SigningEngine.inspect(ipaURL: ipaURL)
                }.value
                let progressBinding = $uploadProgress
                let result = try await InstallWorker.upload(
                    ipaURL: ipaURL,
                    bundle: info.bundleID,
                    version: info.version,
                    title: info.displayName,
                    key: key) { fraction in
                    Task { @MainActor in progressBinding.wrappedValue = fraction }
                }
                lastInstallURL = result.installUrl
                deliveryRecords = DeliveryHistory.add(
                    DeliveryRecord(id: result.id, certName: certName,
                                   createdAt: Date(), installURL: result.installUrl))
            } catch {
                uploadError = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
            isUploadingDelivery = false
        }
    }

    private func checkStatus(record: DeliveryRecord) {
        guard let key = SellerKey.current else {
            statusErrors[record.id] = L("尚未解鎖賣家模式。")
            return
        }
        statusLoadingIDs.insert(record.id)
        statusErrors[record.id] = nil
        Task {
            do {
                recordStatuses[record.id] = try await InstallWorker.status(id: record.id, key: key)
            } catch {
                statusErrors[record.id] = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
            statusLoadingIDs.remove(record.id)
        }
    }

    private func stepText(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .font(.caption.bold())
                .foregroundStyle(Theme.onAccent)
                .frame(width: 22, height: 22)
                .background(Theme.accent, in: Circle())
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func infoRow(label: String, value: String) -> some View {
        HStack {
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.subheadline.bold())
        }
    }
}
