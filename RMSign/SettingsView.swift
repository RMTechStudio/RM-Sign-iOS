import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @AppStorage(InstallRelay.userDefaultsKey) private var relayURLString = InstallRelay.defaultURLString
    @State private var showClearConfirm = false
    @State private var clearedMessage: String?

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
            .onAppear { store.refreshFiles() }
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
