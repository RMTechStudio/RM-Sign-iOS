import SwiftUI

@main
struct RMSignApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .task {
                    CertNotifications.requestAuthorizationIfNeeded()
                    await store.checkDefaultCertificateStatus()
                }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var language = LanguageStore.shared
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            SignHomeView()
                .tabItem { Label(L("簽名"), systemImage: "signature") }
                .tag(0)
            CertificatesView()
                .tabItem { Label(L("證書"), systemImage: "checkmark.shield.fill") }
                .tag(1)
            SignedView()
                .tabItem { Label(L("已簽名"), systemImage: "checkmark.seal.fill") }
                .tag(2)
            SettingsView()
                .tabItem { Label(L("設定"), systemImage: "gearshape.fill") }
                .tag(3)
        }
        // 語言切換即時生效：依語言重建分頁內容（selectedTab 在外層，不會跳回第一頁）
        .id(language.current.rawValue)
        .environment(\.locale, language.current.locale)
        .tint(Color.primary)
        .onOpenURL { url in
            // 從「檔案」或其他 App 用 RM 簽名開啟 .ipa / .p12 / .mobileprovision
            if let tab = store.handleIncoming(url: url) {
                selectedTab = tab
            }
        }
    }
}
