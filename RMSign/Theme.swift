import SwiftUI

/// 簡潔黑白灰主題：白底黑字，跟隨系統深色模式自動變黑底白字。
/// 全部使用語意化系統顏色，不用彩色漸層或光暈；
/// 只有狀態色（成功綠、警告橘、錯誤紅）保留在小圖示/文字。
enum Theme {
    /// 頁面背景：淺色白、深色黑
    static let background = Color(.systemBackground)
    /// 卡片背景：淺色淺灰、深色深灰
    static let card = Color(.secondarySystemBackground)
    /// 輸入框/內嵌區塊背景：與卡片拉開一階，淺深色都看得見邊界
    static let field = Color(.tertiarySystemBackground)
    /// 卡片邊框
    static let border = Color.primary.opacity(0.08)
    /// 主色（主按鈕底、圖示方塊）：淺色黑、深色白，自動反轉
    static let accent = Color.primary
    /// 主色上的文字/圖示：與 accent 相反，淺色白、深色黑
    static let onAccent = Color(.systemBackground)
}

struct AppBackground: View {
    var body: some View {
        Theme.background
            .ignoresSafeArea()
    }
}

/// 平面卡片（沿用舊名稱避免改動各 View）：淺灰/深灰底 + 細邊框，無玻璃材質
struct GlassCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 1)
            )
    }
}

struct KPIView: View {
    var label: String
    var value: String
    var note: String = ""
    var icon: String = ""

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    if !icon.isEmpty {
                        Image(systemName: icon).foregroundStyle(.primary)
                    }
                    Text(label).font(.caption).foregroundStyle(.secondary)
                }
                Text(value).font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.65)
                if !note.isEmpty {
                    Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }
}

struct SectionTitle: View {
    var text: String
    var body: some View {
        Text(text).font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PrimaryButton: View {
    var title: String
    var icon: String = ""
    var disabled: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if !icon.isEmpty { Image(systemName: icon) }
                Text(title).font(.headline)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .foregroundStyle(Theme.onAccent)
            .opacity(disabled ? 0.35 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

struct SecondaryButton: View {
    var title: String
    var icon: String = ""
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if !icon.isEmpty { Image(systemName: icon) }
                Text(title).font(.subheadline.bold())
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
        .buttonStyle(.plain)
    }
}

/// 頁面頂部品牌標題卡：平面灰卡 + 黑白反轉圖示方塊
struct HeaderCard: View {
    var title: String
    var subtitle: String
    var icon: String

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Theme.accent)
                    .frame(width: 58, height: 58)
                Image(systemName: icon)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(Theme.onAccent)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title2.bold())
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
    }
}


/// RM STUDIO 商店連結（購買/續約證書）
enum RMStore {
    static let url = URL(string: "https://rmtechstudio.github.io/RM-STUDIO-Store/")!
}

/// 證書到期/狀態異常紅色橫幅，附購買連結
struct CertWarningBanner: View {
    let message: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.bold())
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
            Link(destination: RMStore.url) {
                Label(L("購買證書 / RM STUDIO 商店"), systemImage: "cart.fill")
                    .font(.subheadline.bold())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
