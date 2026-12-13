import SwiftUI
import NimboCore

struct PasswordRequest: Identifiable {
    let id = UUID()
    let site: Site
    var isRetry = false
    var message: String?
}

struct PasswordPromptView: View {
    let request: PasswordRequest
    let onSubmit: (String) -> Void
    let onCancel: () -> Void
    @Local private var password = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: Theme.Spacing.l) {
            HeroSymbol(systemName: "key.horizontal.fill", size: 40)
            VStack(spacing: Theme.Spacing.xs) {
                Text(verbatim: request.isRetry ? appL("password.retry.title", "Contraseña incorrecta")
                                               : appL("password.title", "Introduce la contraseña"))
                    .font(.title3.weight(.semibold))
                Text(verbatim: fmt(appL("password.subtitle", "%@ en %@"), request.site.username.isEmpty ? "—" : request.site.username, request.site.host))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let message = request.message {
                    Text(verbatim: message).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center)
                }
            }
            SecureField(appL("password.field", "Contraseña"), text: $password)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(submit)
            Text(verbatim: appL("password.note", "No se guarda. Para recordarla, edita el sitio."))
                .font(.caption)
                .foregroundStyle(.tertiary)
            HStack {
                Button(appL("password.cancel", "Cancelar"), role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(appL("password.connect", "Conectar"), action: submit)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(Theme.Spacing.xl)
        .frame(width: 380)
        .onAppear { focused = true }
    }

    private func submit() { onSubmit(password) }
}
