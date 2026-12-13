import SwiftUI
import Zsign

struct CertificatesView: View {
    @EnvironmentObject var store: Store
    @State private var showAddSheet = false
    @State private var certToDelete: CertificateSet?
    @State private var revokeMessages: [UUID: String] = [:]
    @State private var checkingRevokeID: UUID?

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView {
                    VStack(spacing: 16) {
                        HeaderCard(title: "證書管理",
                                   subtitle: "一組證書 = p12 + mobileprovision + 密碼。檔案存本機沙盒，密碼存 Keychain，不上傳。",
                                   icon: "checkmark.shield.fill")
                        if let warning = store.certStatusWarning {
                            CertWarningBanner(message: warning)
                        } else if let cert = store.defaultCertificate,
                                  let days = cert.daysUntilExpiration, days <= 30 {
                            CertWarningBanner(message: days < 0
                                ? "預設證書已過期，請購買新證書。"
                                : "預設證書將於 \(days) 天後到期，請提前續約。")
                        }
                        PrimaryButton(title: "匯入證書", icon: "plus.circle.fill") {
                            showAddSheet = true
                        }
                        if store.certificates.isEmpty {
                            emptyCard
                        } else {
                            ForEach(store.certificates) { cert in
                                certificateCard(cert)
                            }
                        }
                        GlassCard {
                            VStack(alignment: .leading, spacing: 8) {
                                SectionTitle(text: "注意事項")
                                Text("・光有 p12 不夠，必須搭配對應的 mobileprovision 描述檔。")
                                Text("・描述檔 Bundle ID 是固定值時，簽名時 App 的 Bundle ID 必須改成該值；萬用（*）描述檔則可保留或自訂。")
                                Text("・證書被撤銷或描述檔過期後，簽出來的 App 會無法開啟，需要換新證書重簽。")
                                Text("・含 Widget / Live Activity 等 extension 的 App，每個 extension 需要各自的描述檔，v1 只處理主 App。")
                            }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .padding(16)
                }
                .refreshable { await store.checkDefaultCertificateStatus() }
            }
            .navigationTitle("證書")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showAddSheet) {
                AddCertificateView()
                    .environmentObject(store)
            }
            .confirmationDialog("刪除這組證書？",
                                isPresented: Binding(get: { certToDelete != nil },
                                                     set: { if !$0 { certToDelete = nil } }),
                                titleVisibility: .visible) {
                Button("刪除證書與密碼", role: .destructive) {
                    if let cert = certToDelete {
                        store.deleteCertificate(id: cert.id)
                    }
                    certToDelete = nil
                }
                Button("取消", role: .cancel) { certToDelete = nil }
            } message: {
                Text("會連同 p12、描述檔檔案與 Keychain 裡的密碼一起刪除，無法復原。")
            }
            .onChange(of: store.pendingP12URL) { _, newValue in
                if newValue != nil { showAddSheet = true }
            }
            .onChange(of: store.pendingProvisionURL) { _, newValue in
                if newValue != nil { showAddSheet = true }
            }
        }
    }

    private var emptyCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "shield.slash.fill")
                        .font(.title2)
                        .foregroundStyle(Color.orange)
                    Text("尚未匯入任何證書").font(.headline)
                }
                Text("按上方「匯入證書」，選擇你的 .p12 檔案與 .mobileprovision 描述檔，輸入 p12 密碼。匯入時會先驗證密碼，密碼錯誤會直接擋下。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func certificateCard(_ cert: CertificateSet) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(Color.primary)
                    Text(cert.name).font(.headline)
                    if cert.isDefault {
                        Text("預設")
                            .font(.caption2.bold())
                            .foregroundStyle(Theme.onAccent)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Theme.accent, in: Capsule())
                    }
                    Spacer()
                }
                infoRow(label: "團隊", value: cert.teamName)
                infoRow(label: "描述檔", value: cert.provisionName)
                infoRow(label: "憑證主體", value: cert.certSubject)
                infoRow(label: "Bundle ID 樣式", value: cert.bundleIDPattern.isEmpty ? "未知" : cert.bundleIDPattern)
                infoRow(label: "裝置限制", value: cert.deviceSummary)
                HStack(spacing: 6) {
                    Image(systemName: "calendar.badge.clock")
                        .foregroundStyle(expirationColor(cert))
                    Text("到期：\(cert.expirationText)")
                        .font(.subheadline.bold())
                        .foregroundStyle(expirationColor(cert))
                }
                if let message = revokeMessages[cert.id] {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    if !cert.isDefault {
                        SecondaryButton(title: "設為預設", icon: "star.fill") {
                            store.setDefaultCertificate(id: cert.id)
                        }
                    }
                    SecondaryButton(title: checkingRevokeID == cert.id ? "檢查中…" : "檢查撤銷狀態",
                                    icon: "antenna.radiowaves.left.and.right") {
                        checkRevocation(cert)
                    }
                    Button(role: .destructive) {
                        certToDelete = cert
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "trash.fill")
                            Text("刪除").font(.subheadline.bold())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.red.opacity(0.15), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func infoRow(label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 92, alignment: .leading)
            Text(value).font(.subheadline)
            Spacer(minLength: 0)
        }
    }

    private func expirationColor(_ cert: CertificateSet) -> Color {
        guard let days = cert.daysUntilExpiration else { return .secondary }
        if days < 0 { return .red }
        if days <= 30 { return .orange }
        return .green
    }

    /// 用 Zsign 檢查證書撤銷狀態。回傳狀態碼語意以 Zsign 文件為準，這裡原樣顯示狀態碼、日期與訊息。
    private func checkRevocation(_ cert: CertificateSet) {
        guard let password = store.password(for: cert) else {
            revokeMessages[cert.id] = RMSignError.passwordMissing.errorDescription
            return
        }
        checkingRevokeID = cert.id
        revokeMessages[cert.id] = "檢查中…（需要網路連線）"
        Zsign.checkRevokage(provisionPath: FileLayout.provisionURL(id: cert.id).path,
                            p12Path: FileLayout.p12URL(id: cert.id).path,
                            p12Password: password) { status, date, message in
            Task { @MainActor in
                checkingRevokeID = nil
                var parts = ["撤銷檢查回傳狀態碼：\(status)"]
                if let date {
                    parts.append("日期：\(date.formatted(date: .abbreviated, time: .shortened))")
                }
                if let message, !message.isEmpty {
                    parts.append(message)
                }
                revokeMessages[cert.id] = parts.joined(separator: "\n")
            }
        }
    }
}

/// 匯入證書表單：名稱 + p12 + 描述檔 + 密碼
struct AddCertificateView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var p12URL: URL?
    @State private var provisionURL: URL?
    @State private var password = ""
    @State private var errorText: String?
    @State private var isImporting = false

    private enum PickerTarget { case p12, provision }
    @State private var pickerTarget: PickerTarget?
    @State private var showImporter = false

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView {
                    VStack(spacing: 16) {
                        GlassCard {
                            VStack(alignment: .leading, spacing: 14) {
                                SectionTitle(text: "匯入證書")
                                field(label: "名稱（可留空，自動用描述檔名稱）") {
                                    TextField("例如：我的開發者證書", text: $name)
                                        .autocorrectionDisabled()
                                }
                                fileRow(label: "p12 證書檔案", url: p12URL, icon: "key.fill") {
                                    pickerTarget = .p12
                                    showImporter = true
                                }
                                fileRow(label: "mobileprovision 描述檔", url: provisionURL, icon: "doc.text.fill") {
                                    pickerTarget = .provision
                                    showImporter = true
                                }
                                field(label: "p12 密碼") {
                                    SecureField("輸入 p12 密碼", text: $password)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                }
                                Text("匯入時會驗證密碼並解析描述檔（團隊、到期日、Bundle ID 樣式）。密碼只存本機 Keychain，不上傳。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let errorText {
                                    Label(errorText, systemImage: "exclamationmark.triangle.fill")
                                        .font(.subheadline)
                                        .foregroundStyle(.red)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                PrimaryButton(title: isImporting ? "匯入中…" : "確認匯入",
                                              icon: "checkmark.shield.fill",
                                              disabled: isImporting || p12URL == nil || provisionURL == nil) {
                                    doImport()
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("匯入證書")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .sheet(isPresented: $showImporter) {
                DocumentPicker(isPresented: $showImporter) { url in
                    handlePicked(.success([url]))
                }
                .ignoresSafeArea()
            }
            .onAppear {
                if p12URL == nil { p12URL = store.pendingP12URL }
                if provisionURL == nil { provisionURL = store.pendingProvisionURL }
            }
        }
    }

    private func field<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            content()
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Theme.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func fileRow(label: String, url: URL?, icon: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Button(action: action) {
                HStack(spacing: 10) {
                    Image(systemName: icon).foregroundStyle(Color.primary)
                    Text(url?.lastPathComponent ?? "點選選擇檔案")
                        .font(.subheadline)
                        .foregroundStyle(url == nil ? .secondary : .primary)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .background(Theme.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private func handlePicked(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let expected = pickerTarget == .p12 ? "p12" : "mobileprovision"
            guard FileTypes.normalizedExtension(of: url) == expected else {
                errorText = RMSignError.wrongExtension(expected: expected,
                                                      got: url.pathExtension.lowercased()).errorDescription
                return
            }
            errorText = nil
            if pickerTarget == .p12 {
                p12URL = url
            } else {
                provisionURL = url
            }
        case .failure(let error):
            errorText = "選擇檔案失敗：\(error.localizedDescription)"
        }
    }

    private func doImport() {
        guard let p12URL, let provisionURL else { return }
        isImporting = true
        errorText = nil
        do {
            try store.importCertificate(name: name,
                                        p12URL: p12URL,
                                        provisionURL: provisionURL,
                                        password: password)
            store.pendingP12URL = nil
            store.pendingProvisionURL = nil
            dismiss()
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        isImporting = false
    }
}
