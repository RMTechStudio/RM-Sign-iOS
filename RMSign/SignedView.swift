import SwiftUI

struct SignedView: View {
    @EnvironmentObject var store: Store
    @State private var fileToDelete: StoredFile?

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView {
                    VStack(spacing: 16) {
                        HeaderCard(title: "已簽名 IPA",
                                   subtitle: "簽名完成的 IPA 存在 Signed 資料夾，也可以在「檔案」App 裡找到。分享匯出後用你原有的方式安裝。",
                                   icon: "checkmark.seal.fill")

                        SectionTitle(text: "已簽名（\(store.signedIPAs.count)）")
                        if store.signedIPAs.isEmpty {
                            emptyCard(text: "還沒有已簽名的 IPA。到「簽名」分頁選一個 IPA 開始簽名，完成後會出現在這裡。")
                        } else {
                            ForEach(store.signedIPAs) { file in
                                fileCard(file, icon: "checkmark.seal.fill", iconColor: .green)
                            }
                        }

                        SectionTitle(text: "已匯入的 IPA（\(store.importedIPAs.count)）")
                        if store.importedIPAs.isEmpty {
                            emptyCard(text: "還沒有匯入的 IPA。在「簽名」分頁選擇 IPA 時，會自動複製一份到 Imports 資料夾，方便之後重簽。")
                        } else {
                            ForEach(store.importedIPAs) { file in
                                fileCard(file, icon: "tray.full.fill", iconColor: Theme.orangeLight)
                            }
                        }

                        GlassCard {
                            Label("提醒：iOS 不能點 IPA 檔案直接安裝。請把已簽名 IPA 分享匯出，用你原有的安裝方式處理。",
                                  systemImage: "info.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("已簽名")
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
            .confirmationDialog("刪除這個檔案？",
                                isPresented: Binding(get: { fileToDelete != nil },
                                                     set: { if !$0 { fileToDelete = nil } }),
                                titleVisibility: .visible) {
                Button("刪除", role: .destructive) {
                    if let file = fileToDelete {
                        store.deleteFile(file)
                    }
                    fileToDelete = nil
                }
                Button("取消", role: .cancel) { fileToDelete = nil }
            } message: {
                Text(fileToDelete?.name ?? "")
            }
            .onAppear { store.refreshFiles() }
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

    private func fileCard(_ file: StoredFile, icon: String, iconColor: Color) -> some View {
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
                HStack(spacing: 10) {
                    ShareLink(item: file.url) {
                        HStack(spacing: 6) {
                            Image(systemName: "square.and.arrow.up")
                            Text("分享 / 匯出").font(.subheadline.bold())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Theme.gradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(.white)
                    }
                    Button(role: .destructive) {
                        fileToDelete = file
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "trash.fill")
                            Text("刪除").font(.subheadline.bold())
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
