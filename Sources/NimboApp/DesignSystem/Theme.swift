import SwiftUI
import NimboCore

/// Shared visual constants. Colours are semantic or system colours so light/dark adapt automatically.
enum Theme {
    /// Cyan -> indigo accent: only for the app icon, empty states and hero symbols.
    static let accentGradient = LinearGradient(colors: [.cyan, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)

    enum Spacing {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
    }

    static func color(for color: SiteColor?) -> Color {
        switch color {
        case .gray: .gray
        case .blue: .blue
        case .green: .green
        case .orange: .orange
        case .red: .red
        case .purple: .purple
        case .pink: .pink
        case .teal: .teal
        case nil: .accentColor
        }
    }

    static func colorName(_ color: SiteColor) -> String {
        switch color {
        case .gray: appL("color.gray", "Gris")
        case .blue: appL("color.blue", "Azul")
        case .green: appL("color.green", "Verde")
        case .orange: appL("color.orange", "Naranja")
        case .red: appL("color.red", "Rojo")
        case .purple: appL("color.purple", "Morado")
        case .pink: appL("color.pink", "Rosa")
        case .teal: appL("color.teal", "Turquesa")
        }
    }
}

extension TransferProtocol {
    var displayName: String {
        switch self {
        case .ftp: "FTP"
        case .ftps: "FTPS"
        case .sftp: "SFTP"
        }
    }

    var badgeColor: Color {
        switch self {
        case .ftp: .gray
        case .ftps: .green
        case .sftp: .teal
        }
    }

    var badgeSymbol: String? {
        switch self {
        case .ftp: nil
        case .ftps: "lock.fill"
        case .sftp: "key.fill"
        }
    }
}

/// Large hero symbol with the accent gradient (empty states, cards).
struct HeroSymbol: View {
    let systemName: String
    var size: CGFloat = 56

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size, weight: .light))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(Theme.accentGradient)
            .accessibilityHidden(true)
    }
}

/// Rounded tile with a symbol, tinted with the site colour. Optional "connected" dot in the corner.
struct SiteTile: View {
    var color: SiteColor?
    var size: CGFloat = 28
    var isConnected = false

    var body: some View {
        let tint = Theme.color(for: color)
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(tint.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "server.rack")
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .overlay(alignment: .bottomTrailing) {
                if isConnected {
                    StatusDot(isActive: true, size: max(8, size * 0.32))
                        .overlay(Circle().strokeBorder(.background, lineWidth: 1.5))
                        .offset(x: 3, y: 3)
                }
            }
            .accessibilityHidden(true)
    }
}
