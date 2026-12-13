import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @AppStorage(InstallRelay.userDefaultsKey) private var relayURLString = InstallRelay.defaultURLString
    @State private var showClearConfirm = false
    @State private var clearedMessage: String?
    // 製作客人交付版
    @State private var deliveryCertID: UUID?
    @State private var deliveryIPAURL: URL?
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
    @State private var uploadError: String?
    @State private var lastInstallURL: String?
    @State private var linkCopied = false
    @State private var deliveryRecords: [DeliveryRecord] = DeliveryHistory.load()
    @State private var recordStatuses: [String: InstallWorker.StatusResult] = [:]
    @State private var statusLoadingIDs: Set<String> = []
    @State private var statusErrors: [String: String] = [:]
    @State private var lastDeliveryCertName = ""
    @State private var udidCopied = false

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
                        HeaderCard(title: "設定",
                                   subtitle: "RM 簽名 \(appVersion) · 原生 SwiftUI · 簽名引擎 Zsign",
                                   icon: "gearshape.fill")

                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                SectionTitle(text: "裝置 UDID")
                                if let udid = store.deviceUDID {
                                    Text(udid)
                                        .font(.subheadline.monospaced())
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                    SecondaryButton(title: udidCopied ? "已複製" : "複製 UDID", icon: "doc.on.doc.fill") {
                                        UIPasteboard.general.string = udid
                                        udidCopied = true
                                    }
                                } else {
                                    Text("匯入證書後顯示").font(.subheadline).foregroundStyle(.secondary)
                                    Link(destination: URL(string: "https://rm-udid.rmcpmstore.workers.dev/")!) {
                                        Label("取得 UDID", systemImage: "iphone.gen3")
                                            .font(.subheadline.bold())
                                    }
                                }
                                Link(destination: RMStore.url) {
                                    Label("購買證書 / RM STUDIO 商店", systemImage: "cart.fill")
                                        .font(.subheadline.bold())
                                }
                                Link(destination: URL(string: "https://www.facebook.com/share/1A6n2Chf5n/")!) {
                                    Label("Facebook 聯絡客服", systemImage: "person.crop.circle.fill")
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
                                SectionTitle(text: "使用步驟")
                                stepText(1, "先到「證書」分頁匯入一組 p12 + mobileprovision，輸入 p12 密碼。")
                                stepText(2, "到「簽名」分頁選擇 IPA，確認 App 資訊，必要時改名稱 / Bundle ID / 版本。")
                                stepText(3, "選擇要用的證書，按「開始簽名」，等待解壓 → 簽名 → 打包完成。")
                                stepText(4, "按「安裝到桌面」，跳出系統提示時按「安裝」，裝好就出現在桌面。也可以在「已簽名」分頁隨時再安裝。")
                            }
                        }

                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                SectionTitle(text: "安全與隱私")
                                Label("證書檔案只存在本 App 沙盒的 Application Support（檔案 App 看不到），密碼只存 iOS Keychain。", systemImage: "lock.shield.fill")
                                Label("簽名全程在本機完成，IPA、證書、密碼都不會上傳任何伺服器。", systemImage: "iphone.gen3")
                                Label("直接安裝時，只有 App 名稱、Bundle ID、版本與手機本機網址會送到安裝中繼產生 manifest；IPA 本體只在本機區網傳給系統安裝。", systemImage: "arrow.down.app.fill")
                                Label("啟動與證書頁下拉時會連網查詢預設證書狀態；到期提醒為本機通知。", systemImage: "antenna.radiowaves.left.and.right")
                                Label("不要把 p12 和密碼傳給任何人，拿到的人就能用你的證書簽任何 App。", systemImage: "exclamationmark.triangle.fill")
                            }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        }

                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                SectionTitle(text: "直接安裝")
                                Text("安裝中繼伺服器（HTTPS）")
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
                                    Label("中繼網址必須是 https:// 開頭，否則系統不會接受安裝清單。",
                                          systemImage: "exclamationmark.triangle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                                Text("中繼只產生安裝 manifest（App 名稱、Bundle ID、版本、手機本機 IPA 網址），IPA 與證書都不上傳。一般使用者不用改這個欄位。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                SecondaryButton(title: "恢復預設中繼網址", icon: "arrow.counterclockwise") {
                                    relayURLString = InstallRelay.defaultURLString
                                }
                            }
                        }

                        sellerModeCard

                        if sellerUnlocked {
                            deliveryCard
                            deliveryHistoryCard
                        }

                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                SectionTitle(text: "資料")
                                infoRow(label: "證書", value: "\(store.certificates.count) 組")
                                infoRow(label: "已匯入 IPA", value: "\(store.importedIPAs.count) 個")
                                infoRow(label: "已簽名 IPA", value: "\(store.signedIPAs.count) 個")
                                SecondaryButton(title: "重新整理檔案清單", icon: "arrow.clockwise") {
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
                                        Text("清除所有資料").font(.headline)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                                    .background(Color.red.opacity(0.16), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .foregroundStyle(.red)
                                }
                                .buttonStyle(.plain)
                                Text("會刪除全部證書（含 Keychain 密碼）、匯入的 IPA 與已簽名的 IPA，無法復原。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        GlassCard {
                            VStack(alignment: .leading, spacing: 8) {
                                SectionTitle(text: "限制說明")
                                Text("・需要 p12 + mobileprovision 兩者齊全，只有 p12 無法簽名。")
                                Text("・直接安裝需連上 Wi-Fi 並允許「本地網路」權限，安裝期間不要關閉 App；描述檔需包含這台裝置（或使用企業證書），否則系統會提示無法安裝。")
                                Text("・含 Widget / Live Activity 等 extension 的 App，每個 extension 需要各自的描述檔，目前只處理主 App，簽這類 IPA 可能失敗或 extension 無法使用。")
                                Text("・本 App 無法上架 App Store，只能自行簽名側載；它本身第一版也要用你現有的方式簽名安裝。")
                                Text("・證書被撤銷或描述檔過期後，已簽名的 App 會無法開啟，需換證書重簽。")
                            }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        }

                        Text("RM 簽名 \(appVersion) · Bundle ID com.cpmrm.RMSign")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .padding(16)
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("清除所有資料？",
                                isPresented: $showClearConfirm,
                                titleVisibility: .visible) {
                Button("全部清除", role: .destructive) {
                    store.clearAllData()
                    clearedMessage = "已清除全部證書、匯入與已簽名檔案。"
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("證書、Keychain 密碼、匯入的 IPA、已簽名的 IPA 都會被刪除，無法復原。")
            }
            .sheet(isPresented: $showDeliveryPicker) {
                DocumentPicker(isPresented: $showDeliveryPicker) { url in
                    if FileTypes.normalizedExtension(of: url) == "ipa" {
                        deliveryIPAURL = url
                        deliveryError = nil
                    } else {
                        deliveryError = RMSignError.wrongExtension(expected: "ipa",
                                                                  got: url.pathExtension.lowercased()).errorDescription
                    }
                }
                .ignoresSafeArea()
            }
            .onAppear { store.refreshFiles() }
        }
    }

    /// 製作客人交付版：選客人證書 + 未簽名 RM 簽名 IPA，
    /// 產出內建證書的已簽名 IPA，客人安裝後自動匯入證書。
    private var deliveryCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: "製作客人交付版")
                Text("選客人的證書與未簽名的 RM 簽名 IPA，產出內建證書的交付版。客人安裝後首次開啟，證書會自動匯入並設為預設。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if store.certificates.isEmpty {
                    Text("尚無證書，請先到「證書」分頁匯入客人證書。")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Picker("客人證書", selection: $deliveryCertID) {
                        ForEach(store.certificates) { cert in
                            Text(cert.isDefault ? "\(cert.name)（預設）" : cert.name)
                                .tag(Optional(cert.id))
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(Color.primary)
                }
                SecondaryButton(title: deliveryIPAURL.map { "IPA：\($0.lastPathComponent)" } ?? "選擇未簽名 RM 簽名 IPA",
                                icon: "doc.zipper") {
                    showDeliveryPicker = true
                }
                Label("交付版 IPA 內含客人的 p12 與密碼，安裝連結請勿公開；個人證書綁客人 UDID，其他裝置無法使用。",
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
                PrimaryButton(title: isMakingDelivery ? "製作中…" : "製作客人交付版",
                              icon: "gift.fill",
                              disabled: isMakingDelivery || store.certificates.isEmpty || deliveryIPAURL == nil) {
                    makeDelivery()
                }
                if let deliveryResultURL {
                    Label("完成：\(deliveryResultURL.lastPathComponent)",
                          systemImage: "checkmark.circle.fill")
                        .font(.subheadline).foregroundStyle(.green)
                    if isUploadingDelivery {
                        Label("上傳中，產生安裝連結…", systemImage: "icloud.and.arrow.up")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let lastInstallURL {
                        Label("安裝連結（安裝後 7 天自動刪除）", systemImage: "link")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(lastInstallURL)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            SecondaryButton(title: linkCopied ? "已複製" : "複製連結",
                                            icon: "doc.on.doc") {
                                UIPasteboard.general.string = lastInstallURL
                                linkCopied = true
                            }
                            ShareLink(item: lastInstallURL) {
                                HStack(spacing: 8) {
                                    Image(systemName: "square.and.arrow.up")
                                    Text("分享連結").font(.subheadline.bold())
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Theme.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .foregroundStyle(Color.primary)
                            }
                        }
                    }
                    if let uploadError {
                        Label("上傳失敗：\(uploadError)",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                        SecondaryButton(title: "重新上傳", icon: "arrow.clockwise") {
                            uploadDelivery(ipaURL: deliveryResultURL)
                        }
                    }
                    ShareLink(item: deliveryResultURL) {
                        HStack(spacing: 8) {
                            Image(systemName: "square.and.arrow.up")
                            Text("分享 / 匯出交付版 IPA").font(.subheadline.bold())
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

    private func makeDelivery() {
        guard let ipaURL = deliveryIPAURL else { return }
        let cert = store.certificates.first(where: { $0.id == deliveryCertID }) ?? store.defaultCertificate
        guard let cert else {
            deliveryError = "尚未匯入證書。"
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
        lastInstallURL = nil
        linkCopied = false
        lastDeliveryCertName = cert.name
        deliveryStage = "準備中…"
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
                SectionTitle(text: "賣家模式")
                if sellerUnlocked {
                    Label("已解鎖：製作客人交付版、安裝連結與交付清單已顯示。",
                          systemImage: "lock.open.fill")
                        .font(.subheadline).foregroundStyle(.green)
                    SecondaryButton(title: "鎖定賣家模式（刪除金鑰）", icon: "lock.fill") {
                        SellerKey.clear()
                        sellerUnlocked = false
                        sellerMessage = "已鎖定，金鑰已從 Keychain 刪除。"
                    }
                } else {
                    Text("輸入賣家上傳金鑰以顯示製作客人交付版功能。金鑰只存本機 Keychain。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    SecureField("上傳金鑰", text: $sellerKeyInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.subheadline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Theme.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    PrimaryButton(title: "解鎖賣家模式", icon: "key.fill",
                                  disabled: sellerKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                        if SellerKey.save(sellerKeyInput) {
                            sellerKeyInput = ""
                            sellerUnlocked = true
                            sellerMessage = nil
                        } else {
                            sellerMessage = "金鑰儲存失敗，請再試一次。"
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
                SectionTitle(text: "最近交付")
                if deliveryRecords.isEmpty {
                    Text("尚無交付紀錄。製作客人交付版並上傳成功後會記錄在這裡。")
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
                    Label("已安裝 · 下載 \(status.downloads ?? 0) 次",
                          systemImage: "checkmark.circle.fill")
                        .font(.subheadline).foregroundStyle(.green)
                } else {
                    Label("未安裝", systemImage: "clock")
                        .font(.subheadline).foregroundStyle(.orange)
                }
                if let installed = DeliveryDateFormat.display(epochMs: status.installedAt) {
                    Text("安裝時間：\(installed)").font(.caption).foregroundStyle(.secondary)
                }
                if let expires = DeliveryDateFormat.display(epochMs: status.expiresAt) {
                    Text("連結到期：\(expires)").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error = statusErrors[record.id] {
                Text("查狀態失敗：\(error)").font(.caption).foregroundStyle(.red)
            }
            HStack(spacing: 10) {
                SecondaryButton(title: statusLoadingIDs.contains(record.id) ? "查詢中…" : "查狀態",
                                icon: "arrow.clockwise") {
                    checkStatus(record: record)
                }
                SecondaryButton(title: "複製連結", icon: "doc.on.doc") {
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

    /// 製作完成後自動上傳客人版 IPA，拿安裝連結並記錄交付。
    private func uploadDelivery(ipaURL: URL) {
        guard let key = SellerKey.current else {
            uploadError = "尚未解鎖賣家模式。"
            return
        }
        isUploadingDelivery = true
        uploadError = nil
        linkCopied = false
        let certName = lastDeliveryCertName
        Task {
            do {
                let info = try await Task.detached(priority: .userInitiated) {
                    try SigningEngine.inspect(ipaURL: ipaURL)
                }.value
                let result = try await InstallWorker.upload(
                    ipaURL: ipaURL,
                    bundle: info.bundleID,
                    version: info.version,
                    title: info.displayName,
                    key: key)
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
            statusErrors[record.id] = "尚未解鎖賣家模式。"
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
