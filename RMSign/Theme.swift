import SwiftUI

enum Theme {
    static let orange = Color(red: 0.99, green: 0.38, blue: 0.02)
    static let orangeLight = Color(red: 1.0, green: 0.60, blue: 0.16)
    static let amber = Color(red: 1.0, green: 0.76, blue: 0.25)
    static let bg = Color(red: 0.055, green: 0.06, blue: 0.075)

    static var gradient: LinearGradient {
        LinearGradient(colors: [amber, orangeLight, orange],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct AppBackground: View {
    var body: some View {
        ZStack {
            Theme.bg
            RadialGradient(colors: [Theme.orange.opacity(0.38), .clear],
                           center: .topTrailing, startRadius: 0, endRadius: 430)
            RadialGradient(colors: [Color.purple.opacity(0.16), .clear],
                           center: .bottomLeading, startRadius: 0, endRadius: 470)
            RadialGradient(colors: [Theme.amber.opacity(0.12), .clear],
                           center: .center, startRadius: 0, endRadius: 520)
        }
        .ignoresSafeArea()
    }
}

struct GlassCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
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
                        Image(systemName: icon).foregroundStyle(Theme.orangeLight)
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
            .background(Theme.gradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .foregroundStyle(.white)
            .opacity(disabled ? 0.45 : 1)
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
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .foregroundStyle(.primary)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

/// 頁面頂部品牌標題卡
struct HeaderCard: View {
    var title: String
    var subtitle: String
    var icon: String

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Theme.gradient)
                    .frame(width: 58, height: 58)
                Image(systemName: icon)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(.white)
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
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [Theme.orange.opacity(0.28), Color.white.opacity(0.05)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Theme.orangeLight.opacity(0.35), lineWidth: 1)
        )
    }
}
