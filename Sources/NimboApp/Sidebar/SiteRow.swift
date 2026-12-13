import SwiftUI
import NimboCore

struct SiteRow: View {
    let site: Site
    var isConnected: Bool

    var body: some View {
        HStack(spacing: Theme.Spacing.s + 2) {
            SiteTile(color: site.color, size: 28, isConnected: isConnected)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: site.name.isEmpty ? site.host : site.name)
                    .lineLimit(1)
                Text(verbatim: site.host)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: Theme.Spacing.xs)
            ProtocolBadge(kind: site.kind)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "\(site.name), \(site.kind.displayName), \(site.host)\(isConnected ? ", " + appL("status.connected", "Conectado") : "")"))
    }
}
