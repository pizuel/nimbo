import SwiftUI
import NimboCore

struct QuickConnectView: View {
    @Environment(\.dismiss) private var dismiss
    let onConnect: (TransferProtocol, String, Int, String, String, FTPSMode) -> Void

    @AppStorage("quickConnect.kind") private var kindRaw = TransferProtocol.sftp.rawValue
    @AppStorage("quickConnect.host") private var host = ""
    @AppStorage("quickConnect.user") private var user = ""
    @Local private var password = ""
    @Local private var portText = ""
    @FocusState private var focus: Field?
    private enum Field { case host, user, password }

    private var kind: TransferProtocol { TransferProtocol(rawValue: kindRaw) ?? .sftp }
    private var port: Int { Int(portText) ?? kind.defaultPort }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text(verbatim: siteL("quick.title", "Conexión rápida")).font(.headline)
            Picker(siteL("editor.protocol", "Protocolo"), selection: $kindRaw) {
                ForEach(TransferProtocol.allCases, id: \.self) { Text(verbatim: $0.displayName).tag($0.rawValue) }
            }
            .pickerStyle(.segmented).labelsHidden()
            if kind.sendsCredentialsInClear { PlainFTPWarning() }
            HStack {
                TextField(siteL("editor.host", "Servidor"), text: $host, prompt: Text(verbatim: "ejemplo.com"))
                    .focused($focus, equals: .host)
                TextField(siteL("editor.port", "Puerto"), text: $portText, prompt: Text(verbatim: String(kind.defaultPort)))
                    .frame(width: 64)
            }
            TextField(siteL("editor.user", "Usuario"), text: $user).focused($focus, equals: .user)
            SecureField(siteL("editor.password", "Contraseña"), text: $password).focused($focus, equals: .password)
            HStack {
                Spacer()
                Button(siteL("quick.connect", "Conectar")) { connect() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .autocorrectionDisabled()
        .padding(Theme.Spacing.l)
        .frame(width: 320)
        .onAppear { focus = host.isEmpty ? .host : .password }
    }

    private func connect() {
        onConnect(kind, host.trimmingCharacters(in: .whitespaces), port, user, password, .explicit)
        password = ""
        dismiss()
    }
}
