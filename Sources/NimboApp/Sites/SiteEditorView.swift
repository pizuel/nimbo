import SwiftUI
import UniformTypeIdentifiers
import NimboCore

struct SiteEditorView: View {
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    let isNew: Bool
    let onSaved: (Site) -> Void

    @Local private var draft: Site
    @Local private var passwordText = ""
    @Local private var savePassword: Bool
    @Local private var hadStoredPassword: Bool
    @Local private var passphraseText = ""
    @Local private var hadStoredPassphrase: Bool
    @Local private var pickingKey = false
    @Local private var pickingFolder = false
    @Local private var testState: TestState = .idle
    @Local private var saveError: String?
    @Local private var isSaving = false

    enum TestState: Equatable { case idle, running, success(String), failure(String) }

    init(site: Site, isNew: Bool, onSaved: @escaping (Site) -> Void) {
        self.isNew = isNew
        self.onSaved = onSaved
        _draft = Local(wrappedValue: site)
        _savePassword = Local(wrappedValue: site.password != nil || isNew)
        _hadStoredPassword = Local(wrappedValue: site.password != nil)
        _hadStoredPassphrase = Local(wrappedValue: site.privateKeyPassphrase != nil)
    }

    private var usesPassword: Bool { draft.kind != .sftp || draft.sshAuth == .password }
    private var canSave: Bool { !draft.host.trimmingCharacters(in: .whitespaces).isEmpty && draft.port > 0 && !isSaving }
    private var existingFolders: [String] {
        Array(Set(services.sites.compactMap(\.folder).filter { !$0.isEmpty })).sorted()
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                generalSection
                authSection
                advancedSection
                organizationSection
                Section(siteL("editor.notes", "Notas")) {
                    TextEditor(text: $draft.notes)
                        .font(.body)
                        .frame(minHeight: 56)
                        .scrollContentBackground(.hidden)
                        .accessibilityLabel(Text(verbatim: siteL("editor.notes", "Notas")))
                }
            }
            .formStyle(.grouped)
            footer
        }
        .frame(width: 540, height: 640)
        .hostKeyPrompt(services.hostKeyCoordinator)
        .fileImporter(isPresented: $pickingKey, allowedContentTypes: [.data, .item], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first { draft.privateKeyPath = url.path }
        }
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { draft.initialLocalPath = url.path }
        }
        .alert(siteL("editor.saveError", "No se pudo guardar"), isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button(siteL("editor.ok", "Aceptar")) {}
        } message: { Text(verbatim: saveError ?? "") }
    }

    // MARK: Sections

    private var generalSection: some View {
        Section(siteL("editor.general", "General")) {
            TextField(siteL("editor.name", "Nombre"), text: $draft.name, prompt: Text(verbatim: siteL("editor.name.prompt", "Mi servidor")))
            Picker(siteL("editor.protocol", "Protocolo"), selection: kindBinding) {
                ForEach(TransferProtocol.allCases, id: \.self) { Text(verbatim: $0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            if draft.kind.sendsCredentialsInClear { PlainFTPWarning() }
            TextField(siteL("editor.host", "Servidor"), text: $draft.host, prompt: Text(verbatim: "ejemplo.com"))
                .autocorrectionDisabled()
            TextField(siteL("editor.port", "Puerto"), value: $draft.port, format: .number.grouping(.never))
            if draft.kind == .ftps {
                Picker(siteL("editor.ftpsMode", "Modo FTPS"), selection: ftpsBinding) {
                    Text(verbatim: siteL("editor.ftps.explicit", "Explícito (STARTTLS)")).tag(FTPSMode.explicit)
                    Text(verbatim: siteL("editor.ftps.implicit", "Implícito (puerto 990)")).tag(FTPSMode.implicit)
                }
            }
        }
    }

    private var authSection: some View {
        Section(siteL("editor.auth", "Autenticación")) {
            TextField(siteL("editor.user", "Usuario"), text: $draft.username)
                .autocorrectionDisabled()
            if draft.kind == .sftp {
                Picker(siteL("editor.sshAuth", "Método"), selection: $draft.sshAuth) {
                    Text(verbatim: siteL("editor.sshAuth.password", "Contraseña")).tag(SSHAuthMethod.password)
                    Text(verbatim: siteL("editor.sshAuth.key", "Clave privada")).tag(SSHAuthMethod.privateKey)
                }
                .pickerStyle(.segmented)
            }
            if usesPassword {
                Toggle(siteL("editor.savePassword", "Guardar contraseña"), isOn: $savePassword)
                if savePassword {
                    SecureField(siteL("editor.password", "Contraseña"), text: $passwordText,
                                prompt: Text(verbatim: hadStoredPassword ? siteL("editor.password.unchanged", "Sin cambios") : ""))
                    Text(verbatim: siteL("editor.password.note", "Se guarda en un archivo local, fuera del Llavero (ver Ajustes → Seguridad). Si la dejas vacía se pedirá al conectar."))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(verbatim: siteL("editor.password.ask", "Se pedirá la contraseña cada vez que te conectes."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                LabeledContent(siteL("editor.keyFile", "Clave")) {
                    HStack {
                        Text(verbatim: draft.privateKeyPath.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? siteL("editor.key.none", "Ninguna"))
                            .foregroundStyle(draft.privateKeyPath == nil ? .secondary : .primary)
                            .lineLimit(1).truncationMode(.middle)
                        Button(siteL("editor.key.choose", "Elegir…")) { pickingKey = true }
                    }
                }
                SecureField(siteL("editor.passphrase", "Frase de paso"), text: $passphraseText,
                            prompt: Text(verbatim: hadStoredPassphrase ? siteL("editor.password.unchanged", "Sin cambios") : siteL("editor.passphrase.optional", "Opcional")))
            }
        }
    }

    private var advancedSection: some View {
        Section(siteL("editor.advanced", "Avanzado")) {
            if draft.kind != .sftp {
                Toggle(siteL("editor.passive", "Modo pasivo"), isOn: $draft.passiveMode)
            }
            Stepper(value: Binding(
                get: { draft.timeoutSeconds ?? Site.defaultTimeoutSeconds },
                set: { draft.timeoutSeconds = $0 == Site.defaultTimeoutSeconds ? nil : $0 }),
                in: Site.timeoutRange, step: 5) {
                LabeledContent(siteL("editor.timeout", "Tiempo de espera")) {
                    Text(verbatim: fmt(siteL("editor.timeout.value", "%d s"), draft.timeoutSeconds ?? Site.defaultTimeoutSeconds))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }
            TextField(siteL("editor.remotePath", "Ruta remota inicial"), text: Binding(
                get: { draft.initialRemotePath ?? "" }, set: { draft.initialRemotePath = $0.isEmpty ? nil : $0 }),
                prompt: Text(verbatim: "/public_html"))
            LabeledContent(siteL("editor.localPath", "Carpeta local inicial")) {
                HStack {
                    Text(verbatim: draft.initialLocalPath.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? siteL("editor.local.default", "Predeterminada"))
                        .foregroundStyle(draft.initialLocalPath == nil ? .secondary : .primary)
                        .lineLimit(1).truncationMode(.head)
                    Button(siteL("editor.key.choose", "Elegir…")) { pickingFolder = true }
                    if draft.initialLocalPath != nil {
                        Button { draft.initialLocalPath = nil } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .accessibilityLabel(Text(verbatim: siteL("editor.local.clear", "Quitar carpeta local")))
                    }
                }
            }
            if draft.kind == .ftps {
                Toggle(siteL("editor.invalidCerts", "Aceptar certificados no válidos"), isOn: $draft.allowInvalidCertificates)
                if draft.allowInvalidCertificates {
                    Label {
                        Text(verbatim: siteL("editor.invalidCerts.warning", "La conexión seguirá cifrada, pero no se comprobará la identidad del servidor: es vulnerable a ataques de intermediario. Úsalo solo con servidores de confianza."))
                    } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    .font(.caption)
                }
            }
        }
    }

    private var organizationSection: some View {
        Section(siteL("editor.organization", "Organización")) {
            HStack {
                TextField(siteL("editor.folder", "Carpeta"), text: Binding(
                    get: { draft.folder ?? "" }, set: { draft.folder = $0.isEmpty ? nil : $0 }),
                    prompt: Text(verbatim: siteL("editor.folder.prompt", "Sin carpeta")))
                if !existingFolders.isEmpty {
                    Menu {
                        ForEach(existingFolders, id: \.self) { name in Button(name) { draft.folder = name } }
                    } label: { Image(systemName: "chevron.down.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .accessibilityLabel(Text(verbatim: siteL("editor.folder.existing", "Carpetas existentes")))
                }
            }
            LabeledContent(siteL("editor.color", "Color")) { colorPicker }
            Toggle(siteL("editor.favorite", "Favorito"), isOn: $draft.isFavorite)
        }
    }

    private var colorPicker: some View {
        HStack(spacing: 8) {
            swatch(nil)
            ForEach(SiteColor.allCases, id: \.self) { swatch($0) }
        }
    }

    private func swatch(_ color: SiteColor?) -> some View {
        let selected = draft.color == color
        return Button { draft.color = color } label: {
            Circle().fill(Theme.color(for: color).gradient).frame(width: 18, height: 18)
                .overlay(Circle().strokeBorder(.primary.opacity(selected ? 0.9 : 0), lineWidth: 2).padding(-3))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: color.map(Theme.colorName) ?? siteL("editor.color.default", "Predeterminado")))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: Theme.Spacing.m) {
            Button { Task { await runTest() } } label: {
                Text(verbatim: siteL("editor.test", "Probar conexión"))
            }
            .disabled(draft.host.isEmpty || testState == .running)
            testIndicator
            Spacer()
            Button(siteL("editor.cancel", "Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(isNew ? siteL("editor.add", "Añadir") : siteL("editor.save", "Guardar")) { Task { await save() } }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
        }
        .padding(Theme.Spacing.l)
        .background(.bar)
    }

    @ViewBuilder
    private var testIndicator: some View {
        switch testState {
        case .idle: EmptyView()
        case .running:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text(verbatim: siteL("editor.test.running", "Conectando…")).foregroundStyle(.secondary) }
        case .success(let detail):
            Label { Text(verbatim: detail).lineLimit(1) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                .font(.callout)
        case .failure(let message):
            Label { Text(verbatim: message).lineLimit(2).help(message) } icon: { Image(systemName: "xmark.octagon.fill").foregroundStyle(.red) }
                .font(.callout)
        }
    }

    // MARK: Logic

    private var kindBinding: Binding<TransferProtocol> {
        Binding(get: { draft.kind }, set: { new in
            let old = draft.kind
            let wasDefault = draft.port == defaultPort(old, draft.ftpsMode)
            draft.kind = new
            if wasDefault || draft.port == 0 { draft.port = defaultPort(new, draft.ftpsMode) }
        })
    }

    private var ftpsBinding: Binding<FTPSMode> {
        Binding(get: { draft.ftpsMode }, set: { new in
            let wasDefault = draft.port == defaultPort(draft.kind, draft.ftpsMode)
            draft.ftpsMode = new
            if wasDefault { draft.port = defaultPort(draft.kind, new) }
        })
    }

    private func defaultPort(_ kind: TransferProtocol, _ mode: FTPSMode) -> Int {
        kind == .ftps && mode == .implicit ? 990 : kind.defaultPort
    }

    private func plainPassword() async -> String? {
        if !passwordText.isEmpty { return passwordText }
        if let stored = draft.password { return try? await services.reveal(stored) }
        return nil
    }

    private func runTest() async {
        testState = .running
        let passphrase: String?
        if !passphraseText.isEmpty { passphrase = passphraseText }
        else if let stored = draft.privateKeyPassphrase { passphrase = try? await services.reveal(stored) }
        else { passphrase = nil }
        let config = ConnectionConfig(
            kind: draft.kind, host: draft.host.trimmingCharacters(in: .whitespaces), port: draft.port,
            username: draft.username, password: usesPassword ? await plainPassword() : nil,
            ftpsMode: draft.ftpsMode, passiveMode: draft.passiveMode,
            allowInvalidCertificates: draft.allowInvalidCertificates, sshAuth: draft.sshAuth,
            privateKeyURL: draft.privateKeyPath.map { URL(fileURLWithPath: $0) }, privateKeyPassphrase: passphrase,
            connectTimeout: .seconds(draft.timeoutSeconds ?? Site.defaultTimeoutSeconds))
        let fs = services.makeFileSystem(config)
        do {
            try await fs.connect()
            let home = try await fs.homeDirectory()
            await fs.disconnect()
            testState = .success(fmt(siteL("editor.test.ok", "Conexión correcta · %@"), home.string))
        } catch {
            await fs.disconnect()
            testState = .failure(error.localizedDescription)
        }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            var site = draft
            site.host = site.host.trimmingCharacters(in: .whitespaces)
            if site.name.trimmingCharacters(in: .whitespaces).isEmpty { site.name = site.host }
            if usesPassword {
                if !savePassword { site.password = nil }
                else if !passwordText.isEmpty { site.password = try await services.seal(passwordText) }
            }
            if !usesPassword, !passphraseText.isEmpty { site.privateKeyPassphrase = try await services.seal(passphraseText) }
            try await services.saveSite(site)
            onSaved(site)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

/// Shown wherever plain FTP can be chosen.
struct PlainFTPWarning: View {
    var body: some View {
        Label {
            Text(verbatim: siteL("editor.ftp.warning", "FTP no cifra: el usuario, la contraseña y los archivos viajan en claro. Usa SFTP o FTPS si el servidor lo admite."))
                .fixedSize(horizontal: false, vertical: true)
        } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
        .font(.caption)
    }
}
