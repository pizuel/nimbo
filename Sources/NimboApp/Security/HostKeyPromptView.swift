import SwiftUI
import NimboCore

struct HostKeyPromptView: View {
    let request: HostKeyPromptCoordinator.Request
    let onDecision: (HostKeyDecision) -> Void

    var body: some View {
        let changed = request.isChanged
        VStack(spacing: Theme.Spacing.l) {
            Image(systemName: changed ? "exclamationmark.shield.fill" : "lock.shield.fill")
                .font(.system(size: 44, weight: .light))
                .symbolRenderingMode(.palette)
                .foregroundStyle(changed ? Color.white : Color.accentColor, changed ? Color.red : Color.accentColor.opacity(0.6))
                .accessibilityHidden(true)

            VStack(spacing: Theme.Spacing.xs) {
                Text(verbatim: changed ? appL("hostkey.changed.title", "¡La clave del servidor ha cambiado!")
                                       : appL("hostkey.new.title", "¿Confiar en este servidor?"))
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(verbatim: fmt(appL("hostkey.endpoint", "%@, puerto %lld"), request.key.host, request.key.port))
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
            }

            if changed {
                Label {
                    Text(verbatim: appL("hostkey.changed.warning",
                        "La huella no coincide con la guardada. Puede que el servidor se haya reinstalado, pero también podría ser un ataque de intermediario. No continúes si no esperabas este cambio."))
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
                .padding(Theme.Spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Text(verbatim: appL("hostkey.new.explanation",
                    "Es la primera vez que te conectas a este servidor. Comprueba que la huella coincide con la que te dio el administrador."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                fingerprintRow(title: changed ? fmt(appL("hostkey.fingerprint.new", "Huella nueva (%@)"), request.key.keyType)
                                              : fmt(appL("hostkey.fingerprint.type", "Huella SHA256 (%@)"), request.key.keyType),
                               value: request.key.fingerprintSHA256, tint: changed ? .red : nil)
                if let known = request.known {
                    fingerprintRow(title: appL("hostkey.fingerprint.saved", "Huella guardada"), value: known, tint: nil)
                }
            }

            HStack {
                Button(appL("hostkey.cancel", "Cancelar"), role: .cancel) { onDecision(.reject) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(appL("hostkey.once", "Solo esta vez")) { onDecision(.trustOnce) }
                if changed {
                    Button(appL("hostkey.replace", "Sustituir y confiar"), role: .destructive) { onDecision(.trustAndRemember) }
                } else {
                    Button(appL("hostkey.always", "Confiar siempre")) { onDecision(.trustAndRemember) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)
        }
        .padding(Theme.Spacing.xl)
        .frame(width: 460)
        .interactiveDismissDisabled()
    }

    private func fingerprintRow(title: String, value: String, tint: Color?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: title).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .foregroundStyle(tint ?? Color.primary)
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.vertical, Theme.Spacing.s)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}

