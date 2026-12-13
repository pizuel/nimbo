import SwiftUI
import NimboCore

/// Capsule with the protocol name: FTP grey, FTPS green with a lock, SFTP teal with a key.
struct ProtocolBadge: View {
    let kind: TransferProtocol

    var body: some View {
        HStack(spacing: 3) {
            if let symbol = kind.badgeSymbol {
                Image(systemName: symbol).font(.system(size: 7, weight: .bold))
            }
            Text(verbatim: kind.displayName)
        }
        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
        .foregroundStyle(kind.badgeColor == .gray ? Color.secondary : kind.badgeColor)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(kind.badgeColor.opacity(0.16), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: kind.displayName))
    }
}

/// Small coloured dot; green with a soft halo when active.
struct StatusDot: View {
    var isActive: Bool
    var size: CGFloat = 8
    var activeColor: Color = .green

    var body: some View {
        Circle()
            .fill(isActive ? activeColor : Color.secondary.opacity(0.4))
            .frame(width: size, height: size)
            .shadow(color: isActive ? activeColor.opacity(0.55) : .clear, radius: 2.5)
            .accessibilityLabel(Text(verbatim: isActive ? appL("status.connected", "Conectado") : appL("status.disconnected", "Sin conexión")))
    }
}
