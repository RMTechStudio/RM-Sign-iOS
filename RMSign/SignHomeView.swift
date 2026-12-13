import SwiftUI

/// 簽名分頁的狀態與流程。UI 狀態在 MainActor，解壓/簽名/打包在背景執行。
@MainActor
final class SigningViewModel: ObservableObject {
    @Published var selectedIPAURL: URL?
    @Published var appInfo: AppBundleInfo?
    @Published var isInspecting = false
    @Published var isSigning = false
    @Published var stageText = ""
    @Published var errorText: String?
    @Published var resultURL: URL?
    /// 簽名完成後的有效 App 資訊（已套用使用者修改），供直接安裝組 manifest 用
    @Published var resultInfo: AppBundleInfo?
    @Published var selectedCertificateID: UUID?

    @Published var customName = ""
    @Published var customBundleID = ""
    @Published var customVersion = ""
    private var selectionGeneration = 0

    func selectIPA(url: URL, store: Store) {
        errorText = nil
        resultURL = nil
        resultInfo = nil
        appInfo = nil
        selectedIPAURL = url
        selectionGeneration += 1
        let generation = selectionGeneration
        isInspecting = true
        stageText = "讀取 IPA 資訊中…"
        Task {
            do {
                let info = try await Task.detached(priority: .userInitiated) {
                    try SigningEngine.inspect(ipaURL: url)
                }.value
                guard generation == selectionGeneration else { return }
                appInfo = info
                customName = info.displayName
                customBundleID = info.bundleID
                customVersion = info.version
                applyFixedBundleIDIfNeeded(store: store)
                stageText = ""
            } catch {
                guard generation == selectionGeneration else { return }
                errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                stageText = ""
            }
            if generation == selectionGeneration { isInspecting = false }
        }
    }

    func selectedCertificate(store: Store) -> CertificateSet? {
        if let id = selectedCertificateID,
           let cert = store.certificates.first(where: { $0.id == id }) {
            return cert
        }
        return store.defaultCertificate
    }

    /// 描述檔是固定 Bundle ID 時，自動把欄位帶成該值（不然簽出來裝不起來）
    func applyFixedBundleIDIfNeeded(store: Store) {
        guard let cert = selectedCertificate(store: store),
              let fixed = cert.fixedBundleID,
              customBundleID != fixed else { return }
        customBundleID = fixed
    }

    func startSigning(store: Store) {
        guard let ipaURL = selectedIPAURL, let info = appInfo else {
            errorText = "請先選擇 IPA 檔案。"
            return
        }
        guard let cert = selectedCertificate(store: store) else {
            errorText = "尚未匯入證書，請先到「證書」分頁匯入 p12 + 描述檔。"
            return
        }
        guard let password = store.password(for: cert) else {
            errorText = RMSignError.passwordMissing.errorDescription
            return
        }
        let nameToPass = customName != info.displayName ? customName : ""
        let bundleToPass = customBundleID != info.bundleID ? customBundleID : ""
        let versionToPass = customVersion != info.version ? customVersion : ""
        let effectiveName = customName.isEmpty ? info.displayName : customName
        let effectiveBundleID = customBundleID.isEmpty ? info.bundleID : customBundleID
        let effectiveVersion = customVersion.isEmpty ? info.version : customVersion

        isSigning = true
        errorText = nil
        resultURL = nil
        resultInfo = nil
        stageText = "準備中…"
        Task {
            do {
                let output = try await Task.detached(priority: .userInitiated) { [weak self] in
                    try SigningEngine.sign(ipaURL: ipaURL,
                                           certificate: cert,
                                           password: password,
                                           customName: nameToPass,
                                           customBundleID: bundleToPass,
                                           customVersion: versionToPass) { stage in
                        Task { @MainActor in self?.stageText = stage }
                    }
                }.value
                resultURL = output
                resultInfo = AppBundleInfo(
                    displayName: effectiveName,
                    bundleID: effectiveBundleID,
                    version: effectiveVersion,
                    build: info.build,
                    minimumOS: info.minimumOS,
                    iconData: info.iconData
                )
                stageText = "簽名完成"
                store.refreshFiles()
            } catch {
                errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                stageText = ""
            }
            isSigning = false
        }
    }
}

struct SignHomeView: View {
    @EnvironmentObject var store: Store
    @StateObject private var vm = SigningViewModel()
    @StateObject private var installer = Installer()
    @State private var showIPAImporter = false

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView {
                    VStack(spacing: 16) {
                        HeaderCard(title: "RM 簽名",
                                   subtitle: "用你自己的 p12 證書 + 描述檔，在手機上簽 IPA。證書與密碼只存本機，不上傳。",
                                   icon: "signature")
                        statsRow
                        stepsCard
                        signCard
                        if !store.signedIPAs.isEmpty {
                            recentSignedCard
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("簽名")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showIPAImporter) {
                DocumentPicker(isPresented: $showIPAImporter) { url in
                    handlePickedIPA(.success([url]))
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: $installer.showInstallSheet) {
                InstallSheetView(installer: installer)
            }
            .onChange(of: store.pendingIPASelection) { _, newValue in
                if let url = newValue {
                    vm.selectIPA(url: url, store: store)
                    store.pendingIPASelection = nil
                }
            }
            .onAppear {
                store.refreshFiles()
                if vm.selectedCertificateID == nil {
                    vm.selectedCertificateID = store.defaultCertificate?.id
                }
            }
        }
    }

    // MARK: - 區塊

    private var statsRow: some View {
        HStack(spacing: 12) {
            KPIView(label: "證書", value: "\(store.certificates.count) 組",
                    note: store.defaultCertificate.map { "預設：\($0.name)" } ?? "尚未匯入",
                    icon: "checkmark.shield.fill")
            KPIView(label: "已簽名", value: "\(store.signedIPAs.count) 個",
                    note: store.signedIPAs.first.map { "最新：\($0.name)" } ?? "還沒有簽名紀錄",
                    icon: "checkmark.seal.fill")
            KPIView(label: "證書到期", value: expiryValue,
                    note: store.defaultCertificate?.expirationText ?? "匯入證書後顯示",
                    icon: "calendar.badge.clock")
        }
    }

    private var expiryValue: String {
        guard let days = store.defaultCertificate?.daysUntilExpiration else { return "—" }
        if days < 0 { return "已過期" }
        return "剩 \(days) 天"
    }

    private var stepsCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: "使用步驟")
                stepRow(number: 1, text: "到「證書」分頁匯入 p12 + mobileprovision 並輸入密碼")
                stepRow(number: 2, text: "在下方選擇 IPA，確認 App 資訊與要用的證書")
                stepRow(number: 3, text: "按「開始簽名」，等解壓 → 簽名 → 打包完成")
                stepRow(number: 4, text: "按「安裝到桌面」，跳出系統提示時按「安裝」就裝好了")
            }
        }
    }

    private func stepRow(number: Int, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .font(.caption.bold())
                .foregroundStyle(Theme.onAccent)
                .frame(width: 22, height: 22)
                .background(Theme.accent, in: Circle())
            Text(text).font(.subheadline).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }

    private var signCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(text: "簽名 IPA")

                HStack(spacing: 10) {
                    SecondaryButton(title: "選擇 IPA 檔案", icon: "doc.badge.plus") {
                        showIPAImporter = true
                    }
                    if !store.importedIPAs.isEmpty {
                        Menu {
                            ForEach(store.importedIPAs) { file in
                                Button(file.name) { vm.selectIPA(url: file.url, store: store) }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "tray.full.fill")
                                Text("已匯入").font(.subheadline.bold())
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Theme.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(.primary)
                        }
                    }
                }

                if vm.isInspecting {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(vm.stageText).font(.subheadline).foregroundStyle(.secondary)
                    }
                }

                if let info = vm.appInfo {
                    appInfoRow(info)
                    Divider().overlay(Color.primary.opacity(0.12))
                    certificatePicker
                    editFields(info: info)
                    bundleWarning
                } else if !vm.isInspecting {
                    Text("尚未選擇 IPA。選好後這裡會顯示 App 名稱、Bundle ID、版本與圖示。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if vm.isSigning {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(vm.stageText).font(.subheadline).foregroundStyle(.secondary)
                    }
                }

                PrimaryButton(title: vm.isSigning ? "簽名中…" : "開始簽名",
                              icon: "signature",
                              disabled: vm.isSigning || vm.isInspecting || vm.appInfo == nil || store.certificates.isEmpty) {
                    vm.startSigning(store: store)
                }

                if store.certificates.isEmpty {
                    Text("尚未匯入任何證書，請先到「證書」分頁匯入 p12 + 描述檔。")
                        .font(.caption)
                        .foregroundStyle(Color.orange)
                }

                if let error = vm.errorText {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let result = vm.resultURL {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("簽名完成：\(result.lastPathComponent)", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.bold())
                            .foregroundStyle(.green)
                        PrimaryButton(title: "安裝到桌面", icon: "arrow.down.app.fill") {
                            let info = vm.resultInfo
                            installer.install(target: InstallTarget(
                                ipaURL: result,
                                bundleID: info?.bundleID ?? "",
                                version: info?.version ?? "",
                                title: info?.displayName ?? result.deletingPathExtension().lastPathComponent
                            ))
                        }
                        ShareLink(item: result) {
                            HStack(spacing: 8) {
                                Image(systemName: "square.and.arrow.up")
                                Text("分享 / 匯出 IPA").font(.subheadline.bold())
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Theme.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(.primary)
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Theme.border, lineWidth: 1)
                            )
                        }
                        Text("按「安裝到桌面」會跳系統安裝提示，裝好就出現在桌面。檔案也存在「已簽名」分頁，之後可隨時再安裝或匯出。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func appInfoRow(_ info: AppBundleInfo) -> some View {
        HStack(spacing: 14) {
            if let data = info.iconData, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: 58, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Theme.field)
                        .frame(width: 58, height: 58)
                    Image(systemName: "app.fill").font(.title2).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(info.displayName).font(.headline)
                Text(info.bundleID).font(.caption).foregroundStyle(.secondary)
                Text("版本 \(info.version)（\(info.build)）· 最低 iOS \(info.minimumOS.isEmpty ? "未知" : info.minimumOS)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let url = vm.selectedIPAURL {
                    Text(url.lastPathComponent).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var certificatePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("使用證書").font(.caption).foregroundStyle(.secondary)
            if store.certificates.isEmpty {
                Text("尚無證書").font(.subheadline).foregroundStyle(.secondary)
            } else {
                Picker("使用證書", selection: $vm.selectedCertificateID) {
                    ForEach(store.certificates) { cert in
                        Text(cert.isDefault ? "\(cert.name)（預設）" : cert.name)
                            .tag(Optional(cert.id))
                    }
                }
                .pickerStyle(.menu)
                .tint(Color.primary)
                .onChange(of: vm.selectedCertificateID) { _, _ in
                    vm.applyFixedBundleIDIfNeeded(store: store)
                }
                if let cert = vm.selectedCertificate(store: store) {
                    Text("描述檔 Bundle ID 樣式：\(cert.bundleIDPattern.isEmpty ? "未知" : cert.bundleIDPattern) · \(cert.expirationText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func editFields(info: AppBundleInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            fieldRow(label: "顯示名稱", text: $vm.customName, original: info.displayName)
            fieldRow(label: "Bundle ID", text: $vm.customBundleID, original: info.bundleID)
            fieldRow(label: "版本", text: $vm.customVersion, original: info.version)
            Text("欄位已預填原值，只改你想改的；沒改的項目簽名時不會動。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func fieldRow(label: String, text: Binding<String>, original: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(.caption).foregroundStyle(.secondary)
                if text.wrappedValue != original {
                    Text("已修改").font(.caption2.bold()).foregroundStyle(Color.orange)
                }
            }
            TextField(original, text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Theme.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    @ViewBuilder
    private var bundleWarning: some View {
        if let cert = vm.selectedCertificate(store: store),
           !vm.customBundleID.isEmpty,
           !cert.matches(bundleID: vm.customBundleID) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Bundle ID 與描述檔樣式「\(cert.bundleIDPattern)」不符，簽出來也無法安裝。",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                if let fixed = cert.fixedBundleID {
                    SecondaryButton(title: "改成描述檔的 \(fixed)", icon: "wand.and.stars") {
                        vm.customBundleID = fixed
                    }
                }
            }
        }
    }

    private var recentSignedCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: "最近簽名")
                ForEach(Array(store.signedIPAs.prefix(3))) { file in
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.name).font(.subheadline).lineLimit(1)
                            Text("\(file.sizeText) · \(file.dateText)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        ShareLink(item: file.url) {
                            Image(systemName: "square.and.arrow.up")
                                .foregroundStyle(Color.primary)
                        }
                    }
                }
                Text("完整清單與刪除在「已簽名」分頁。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 動作

    private func handlePickedIPA(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            do {
                let copied = try store.importIPA(from: url)
                vm.selectIPA(url: copied, store: store)
            } catch {
                vm.errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        case .failure(let error):
            vm.errorText = "選擇檔案失敗：\(error.localizedDescription)"
        }
    }
}
