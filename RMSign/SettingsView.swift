import SwiftUI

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
                                Label("證書檔案只存在本 App 沙盒的 Documents/Certificates，密碼只存 iOS Keychain。", systemImage: "lock.shield.fill")
                                Label("簽名全程在本機完成，IPA、證書、密碼都不會上傳任何伺服器。", systemImage: "iphone.gen3")
                                Label("直接安裝時，只有 App 名稱、Bundle ID、版本與手機本機網址會送到安裝中繼產生 manifest；IPA 本體只在本機區網傳給系統安裝。", systemImage: "arrow.down.app.fill")
                                Label("只有你主動按「檢查撤銷狀態」時，才會連網查詢證書狀態。", systemImage: "antenna.radiowaves.left.and.right")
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

                        deliveryCard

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
            } catch {
                deliveryError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                deliveryStage = ""
            }
            isMakingDelivery = false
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
