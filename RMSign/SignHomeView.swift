import PhotosUI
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
    // 進階選項，全部預設關閉
    @Published var fileSharingEnabled = false
    @Published var customMinimumOS = ""
    @Published var removeDeviceLimit = false
    @Published var injectDylibURLs: [URL] = []
    @Published var customIconData: Data?
    @Published var logLines: [String] = []
    private var selectionGeneration = 0

    func selectIPA(url: URL, store: Store) {
        errorText = nil
        resultURL = nil
        resultInfo = nil
        appInfo = nil
        customIconData = nil
        selectedIPAURL = url
        selectionGeneration += 1
        let generation = selectionGeneration
        isInspecting = true
        stageText = L("讀取 IPA 資訊中…")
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


    func startSigning(store: Store) {
        guard let ipaURL = selectedIPAURL, let info = appInfo else {
            errorText = L("請先選擇 IPA 檔案。")
            return
        }
        guard let cert = selectedCertificate(store: store) else {
            errorText = L("尚未匯入證書，請先到「證書」分頁匯入 p12 + 描述檔。")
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

        let options = SigningOptions(fileSharingEnabled: fileSharingEnabled,
                                     customMinimumOS: customMinimumOS.trimmingCharacters(in: .whitespaces),
                                     removeDeviceLimit: removeDeviceLimit,
                                     injectDylibURLs: injectDylibURLs,
                                     customIconData: customIconData)
        logLines = []
        SigningEngine.logHandler = { [weak self] line in
            Task { @MainActor in self?.logLines.append(line) }
        }
        isSigning = true
        errorText = nil
        resultURL = nil
        resultInfo = nil
        stageText = L("準備中…")
        Task {
            do {
                let output = try await Task.detached(priority: .userInitiated) { [weak self] in
                    try SigningEngine.sign(ipaURL: ipaURL,
                                           certificate: cert,
                                           password: password,
                                           customName: nameToPass,
                                           customBundleID: bundleToPass,
                                           customVersion: versionToPass,
                                           options: options) { stage in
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
                    iconData: customIconData ?? info.iconData
                )
                stageText = L("簽名完成")
                store.refreshFiles()
            } catch {
                errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                stageText = ""
            }
            SigningEngine.logHandler = nil
            isSigning = false
        }
    }
}

struct SignHomeView: View {
    @EnvironmentObject var store: Store
    @StateObject private var vm = SigningViewModel()
    @StateObject private var installer = Installer()
    @State private var showIPAImporter = false
    @State private var showDylibImporter = false
    @State private var iconPickerItem: PhotosPickerItem?

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView {
                    VStack(spacing: 16) {
                        HeaderCard(title: L("RM 簽名"),
                                   subtitle: L("用你自己的 p12 證書 + 描述檔，在手機上簽 IPA。證書與密碼只存本機，不上傳。"),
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
            .navigationTitle(L("簽名"))
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showIPAImporter) {
                DocumentPicker(isPresented: $showIPAImporter) { url in
                    handlePickedIPA(.success([url]))
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showDylibImporter) {
                DocumentPicker(isPresented: $showDylibImporter) { url in
                    if url.pathExtension.lowercased() == "dylib" {
                        vm.injectDylibURLs.append(url)
                    } else {
                        vm.errorText = L("請選擇 .dylib 檔案。")
                    }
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
            KPIView(label: L("證書"), value: L("%@ 組", String(describing: (store.certificates.count))),
                    note: store.defaultCertificate.map { L("預設：%@", String(describing: ($0.name))) } ?? L("尚未匯入"),
                    icon: "checkmark.shield.fill")
            KPIView(label: L("已簽名"), value: L("%@ 個", String(describing: (store.signedIPAs.count))),
                    note: store.signedIPAs.first.map { L("最新：%@", String(describing: ($0.name))) } ?? L("還沒有簽名紀錄"),
                    icon: "checkmark.seal.fill")
            KPIView(label: L("證書到期"), value: expiryValue,
                    note: store.defaultCertificate?.expirationText ?? L("匯入證書後顯示"),
                    icon: "calendar.badge.clock")
        }
    }

    private var expiryValue: String {
        guard let days = store.defaultCertificate?.daysUntilExpiration else { return "—" }
        if days < 0 { return L("已過期") }
        return L("剩 %@ 天", String(describing: (days)))
    }

    private var stepsCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: L("使用步驟"))
                stepRow(number: 1, text: L("到「證書」分頁匯入 p12 + mobileprovision 並輸入密碼"))
                stepRow(number: 2, text: L("在下方選擇 IPA，確認 App 資訊與要用的證書"))
                stepRow(number: 3, text: L("按「開始簽名」，等解壓 → 簽名 → 打包完成"))
                stepRow(number: 4, text: L("按「安裝到桌面」，跳出系統提示時按「安裝」就裝好了"))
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
                SectionTitle(text: L("簽名 IPA"))

                HStack(spacing: 10) {
                    SecondaryButton(title: L("選擇 IPA 檔案"), icon: "doc.badge.plus") {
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
                                Text(L("已匯入")).font(.subheadline.bold())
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
                    advancedOptions
                } else if !vm.isInspecting {
                    Text(L("尚未選擇 IPA。選好後這裡會顯示 App 名稱、Bundle ID、版本與圖示。"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if vm.isSigning {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(vm.stageText).font(.subheadline).foregroundStyle(.secondary)
                    }
                }

                if !vm.logLines.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(vm.logLines.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .frame(height: 160)
                    .padding(10)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                PrimaryButton(title: vm.isSigning ? L("簽名中…") : L("開始簽名"),
                              icon: "signature",
                              disabled: vm.isSigning || vm.isInspecting || vm.appInfo == nil || store.certificates.isEmpty) {
                    vm.startSigning(store: store)
                }

                if store.certificates.isEmpty {
                    Text(L("尚未匯入任何證書，請先到「證書」分頁匯入 p12 + 描述檔。"))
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
                        Label(L("簽名完成：%@", String(describing: (result.lastPathComponent))), systemImage: "checkmark.circle.fill")
                            .font(.subheadline.bold())
                            .foregroundStyle(.green)
                        PrimaryButton(title: L("安裝到桌面"), icon: "arrow.down.app.fill") {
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
                                Text(L("分享 / 匯出 IPA")).font(.subheadline.bold())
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
                        Text(L("按「安裝到桌面」會跳系統安裝提示，裝好就出現在桌面。檔案也存在「已簽名」分頁，之後可隨時再安裝或匯出。"))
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
                Text(L("版本 %@（%@）· 最低 iOS %@", String(describing: (info.version)), String(describing: (info.build)), String(describing: (info.minimumOS.isEmpty ? L("未知") : info.minimumOS))))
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
            Text(L("使用證書")).font(.caption).foregroundStyle(.secondary)
            if store.certificates.isEmpty {
                Text(L("尚無證書")).font(.subheadline).foregroundStyle(.secondary)
            } else {
                Picker(L("使用證書"), selection: $vm.selectedCertificateID) {
                    ForEach(store.certificates) { cert in
                        Text(cert.isDefault ? L("%@（預設）", String(describing: (cert.name))) : cert.name)
                            .tag(Optional(cert.id))
                    }
                }
                .pickerStyle(.menu)
                .tint(Color.primary)
                if let cert = vm.selectedCertificate(store: store) {
                    Text(L("描述檔 Bundle ID 樣式：%@ · %@", String(describing: (cert.bundleIDPattern.isEmpty ? L("未知") : cert.bundleIDPattern)), String(describing: (cert.expirationText))))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func editFields(info: AppBundleInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            fieldRow(label: L("顯示名稱"), text: $vm.customName, original: info.displayName)
            fieldRow(label: "Bundle ID", text: $vm.customBundleID, original: info.bundleID)
            fieldRow(label: L("版本"), text: $vm.customVersion, original: info.version)
            Text(L("欄位已預填原值，只改你想改的；沒改的項目簽名時不會動。"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func fieldRow(label: String, text: Binding<String>, original: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(.caption).foregroundStyle(.secondary)
                if text.wrappedValue != original {
                    Text(L("已修改")).font(.caption2.bold()).foregroundStyle(Color.orange)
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

    /// Bundle ID 可自由修改（分身/多開）：2026-12-14 實測同一張證書在全能簽
    /// 改 Bundle ID 後綴可成功安裝，描述檔 application-identifier 非固定限制，
    /// 因此不自動套用描述檔值、也不警告不符，只提供隨機後綴方便分身。
    @ViewBuilder
    private var bundleWarning: some View {
        SecondaryButton(title: L("Bundle ID 加隨機後綴（分身多開）"), icon: "dice") {
            let suffix = String(format: "%04d", Int.random(in: 0...9999))
            if !vm.customBundleID.isEmpty {
                vm.customBundleID += suffix
            }
        }
    }


    /// 進階選項：全部預設關閉，沒開時簽名行為與之前完全相同。
    private var advancedOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider().overlay(Color.primary.opacity(0.12))
            Text(L("進階選項")).font(.caption).foregroundStyle(.secondary)
            Toggle(L("檔案訪問（檔案 App 可見資料夾）"), isOn: $vm.fileSharingEnabled)
                .font(.subheadline)
            Toggle(L("移除裝置限制"), isOn: $vm.removeDeviceLimit)
                .font(.subheadline)
            fieldRow(label: L("最低 iOS 版本（留空不改）"), text: $vm.customMinimumOS, original: "")
            HStack(spacing: 10) {
                if let data = vm.customIconData, let image = UIImage(data: data) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                PhotosPicker(selection: $iconPickerItem, matching: .images) {
                    HStack(spacing: 8) {
                        Image(systemName: "photo.on.rectangle")
                        Text(vm.customIconData == nil ? L("自訂圖示") : L("換一張圖示")).font(.subheadline.bold())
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
                if vm.customIconData != nil {
                    Button {
                        vm.customIconData = nil
                        iconPickerItem = nil
                    } label: {
                        Image(systemName: "trash").foregroundStyle(.red)
                    }
                }
            }
            .onChange(of: iconPickerItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self),
                       UIImage(data: data) != nil {
                        vm.customIconData = data
                    } else {
                        vm.errorText = L("這張圖片讀不到，請換一張。")
                    }
                }
            }
            HStack(spacing: 10) {
                SecondaryButton(title: L("加入注入 dylib"), icon: "syringe") {
                    showDylibImporter = true
                }
            }
            ForEach(Array(vm.injectDylibURLs.enumerated()), id: \.offset) { index, url in
                HStack(spacing: 8) {
                    Image(systemName: "doc.badge.gearshape").foregroundStyle(.secondary)
                    Text(url.lastPathComponent).font(.subheadline).lineLimit(1)
                    Spacer()
                    Button {
                        vm.injectDylibURLs.remove(at: index)
                    } label: {
                        Image(systemName: "trash").foregroundStyle(.red)
                    }
                }
            }
            Text(L("進階選項預設關閉；開啟後才會修改 App。自訂圖示會換掉桌面圖示；注入 dylib 會複製進 App 並加入載入連結。"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var recentSignedCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: L("最近簽名"))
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
                Text(L("完整清單與刪除在「已簽名」分頁。"))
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
            vm.errorText = L("選擇檔案失敗：%@", String(describing: (error.localizedDescription)))
        }
    }
}
