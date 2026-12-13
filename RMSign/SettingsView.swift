import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: Store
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
                                stepText(4, "在結果卡或「已簽名」分頁分享匯出 IPA，用你原有的方式安裝。簽完不能點檔案直接安裝，這是 iOS 的限制。")
                            }
                        }

                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                SectionTitle(text: "安全與隱私")
                                Label("證書檔案只存在本 App 沙盒的 Documents/Certificates，密碼只存 iOS Keychain。", systemImage: "lock.shield.fill")
                                Label("簽名全程在本機完成，IPA、證書、密碼都不會上傳任何伺服器。", systemImage: "iphone.gen3")
                                Label("只有你主動按「檢查撤銷狀態」時，才會連網查詢證書狀態。", systemImage: "antenna.radiowaves.left.and.right")
                                Label("不要把 p12 和密碼傳給任何人，拿到的人就能用你的證書簽任何 App。", systemImage: "exclamationmark.triangle.fill")
                            }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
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
                                Text("・含 Widget / Live Activity 等 extension 的 App，每個 extension 需要各自的描述檔，v1 只處理主 App，簽這類 IPA 可能失敗或 extension 無法使用。")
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
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Theme.gradient, in: Circle())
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
