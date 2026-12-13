import SwiftUI

struct SignedView: View {
    @EnvironmentObject var store: Store
    @StateObject private var installer = Installer()
    @State private var fileToDelete: StoredFile?
    @State private var preparingInstallID: String?
    @State private var installErrorText: String?

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView {
                    VStack(spacing: 16) {
                        HeaderCard(title: L("已簽名 IPA"),
                                   subtitle: L("簽名完成的 IPA 存在 Signed 資料夾。按「安裝到桌面」直接安裝，也可以分享匯出備份。"),
                                   icon: "checkmark.seal.fill")

                        if let installErrorText {
                            GlassCard {
                                Label(installErrorText, systemImage: "exclamationmark.triangle.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(.red)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        SectionTitle(text: L("已簽名（%@）", String(describing: (store.signedIPAs.count))))
                        if store.signedIPAs.isEmpty {
                            emptyCard(text: L("還沒有已簽名的 IPA。到「簽名」分頁選一個 IPA 開始簽名，完成後會出現在這裡。"))
                        } else {
                            ForEach(store.signedIPAs) { file in
                                fileCard(file, icon: "checkmark.seal.fill", iconColor: .green, showInstall: true)
                            }
                        }

                        SectionTitle(text: L("已匯入的 IPA（%@）", String(describing: (store.importedIPAs.count))))
                        if store.importedIPAs.isEmpty {
                            emptyCard(text: L("還沒有匯入的 IPA。在「簽名」分頁選擇 IPA 時，會自動複製一份到 Imports 資料夾，方便之後重簽。"))
                        } else {
                            ForEach(store.importedIPAs) { file in
                                fileCard(file, icon: "tray.full.fill", iconColor: Color.primary, showInstall: false)
                            }
                        }

                        GlassCard {
                            Label(L("直接安裝提醒：請連上 Wi-Fi 並允許「本地網路」權限，跳出系統提示時按「安裝」，安裝期間不要關閉 RM 簽名。若提示無法安裝，通常是證書描述檔沒有包含這台裝置。"),
                                  systemImage: "info.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L("已簽名"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        store.refreshFiles()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .confirmationDialog(L("刪除這個檔案？"),
                                isPresented: Binding(get: { fileToDelete != nil },
                                                     set: { if !$0 { fileToDelete = nil } }),
                                titleVisibility: .visible) {
                Button(L("刪除"), role: .destructive) {
                    if let file = fileToDelete {
                        store.deleteFile(file)
                    }
                    fileToDelete = nil
                }
                Button(L("取消"), role: .cancel) { fileToDelete = nil }
            } message: {
                Text(fileToDelete?.name ?? "")
            }
            .sheet(isPresented: $installer.showInstallSheet) {
                InstallSheetView(installer: installer)
            }
            .onAppear { store.refreshFiles() }
        }
    }

    /// 已簽名舊檔：先解析 Info.plist 取得 bundle id/版本/名稱，再交給 Installer 直接安裝
    private func startInstall(file: StoredFile) {
        guard preparingInstallID == nil else { return }
        preparingInstallID = file.id
        installErrorText = nil
        Task {
            do {
                let info = try await Task.detached(priority: .userInitiated) {
                    try SigningEngine.inspect(ipaURL: file.url)
                }.value
                installer.install(target: InstallTarget(
                    ipaURL: file.url,
                    bundleID: info.bundleID,
                    version: info.version,
                    title: info.displayName
                ))
            } catch {
                installErrorText = L("讀取 IPA 資訊失敗，無法安裝：%@", String(describing: ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)))
            }
            preparingInstallID = nil
        }
    }

    private func emptyCard(text: String) -> some View {
        GlassCard {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func fileCard(_ file: StoredFile, icon: String, iconColor: Color, showInstall: Bool) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: icon)
                        .font(.title3)
                        .foregroundStyle(iconColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.name).font(.subheadline.bold()).lineLimit(2)
                        Text("\(file.sizeText) · \(file.dateText)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                if showInstall {
                    PrimaryButton(title: preparingInstallID == file.id ? L("讀取 IPA 資訊中…") : L("安裝到桌面"),
                                  icon: "arrow.down.app.fill",
                                  disabled: preparingInstallID != nil) {
                        startInstall(file: file)
                    }
                }
                HStack(spacing: 10) {
                    ShareLink(item: file.url) {
                        HStack(spacing: 6) {
                            Image(systemName: "square.and.arrow.up")
                            Text(L("分享 / 匯出")).font(.subheadline.bold())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(showInstall ? Theme.field : Theme.accent,
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(showInstall ? Color.primary : Theme.onAccent)
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Theme.border, lineWidth: showInstall ? 1 : 0)
                        )
                    }
                    Button(role: .destructive) {
                        fileToDelete = file
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "trash.fill")
                            Text(L("刪除")).font(.subheadline.bold())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.red.opacity(0.15), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
