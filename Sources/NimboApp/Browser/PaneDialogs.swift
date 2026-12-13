import SwiftUI
import NimboCore

/// Sheet used for "Nueva carpeta" and "Renombrar".
struct NameDialog: View {
    let title: String
    let confirmTitle: String
    let symbol: String
    let model: BrowserModel
    let excluding: FileEntry?
    @StateObject private var nameBox: Box<String>
    let onConfirm: (String) -> Void

    init(title: String, confirmTitle: String, symbol: String, model: BrowserModel, excluding: FileEntry? = nil,
         initialName: String, onConfirm: @escaping (String) -> Void) {
        self.title = title
        self.confirmTitle = confirmTitle
        self.symbol = symbol
        self.model = model
        self.excluding = excluding
        self.onConfirm = onConfirm
        _nameBox = StateObject(wrappedValue: Box(initialName))
    }
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    private var name: String { nameBox.value }
    private var error: String? { name.isEmpty ? nil : model.validate(name: name, excluding: excluding) }
    private var isValid: Bool { model.validate(name: name, excluding: excluding) == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: symbol).font(.headline)
            TextField(bs("browser.dialog.name", "Nombre"), text: $nameBox.value)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { confirm() }
            Text(error ?? " ")
                .font(.caption)
                .foregroundStyle(.red)
                .frame(height: 14, alignment: .leading)
            HStack {
                Spacer()
                Button(bs("browser.dialog.cancel", "Cancelar"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(confirmTitle) { confirm() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!isValid)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear {
            focused = true
            // Select the base name (without extension) like Finder does.
            DispatchQueue.main.async {
                if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                    let base = (name as NSString).deletingPathExtension.count
                    editor.setSelectedRange(NSRange(location: 0, length: base == 0 ? (name as NSString).length : base))
                }
            }
        }
    }

    private func confirm() {
        guard isValid else { return }
        onConfirm(name.trimmingCharacters(in: .whitespaces))
        dismiss()
    }
}

/// chmod dialog: 3x3 grid of toggles synchronised with an octal field.
struct PermissionsDialog: View {
    let entry: FileEntry
    let onConfirm: (UInt16) -> Void
    @StateObject private var modeBox: Box<UInt16>
    @StateObject private var octalBox: Box<String>
    private var mode: UInt16 { modeBox.value }
    @Environment(\.dismiss) private var dismiss

    init(entry: FileEntry, onConfirm: @escaping (UInt16) -> Void) {
        self.entry = entry
        self.onConfirm = onConfirm
        let m = (entry.permissions ?? 0o644) & 0o777
        _modeBox = StateObject(wrappedValue: Box(m))
        _octalBox = StateObject(wrappedValue: Box(String(m, radix: 8)))
    }

    private let classes: [(String, UInt16)] = [
        (bs("browser.perm.owner", "Propietario"), 6),
        (bs("browser.perm.group", "Grupo"), 3),
        (bs("browser.perm.others", "Otros"), 0),
    ]
    private let bits: [(String, UInt16)] = [
        (bs("browser.perm.read", "Lectura"), 4),
        (bs("browser.perm.write", "Escritura"), 2),
        (bs("browser.perm.execute", "Ejecución"), 1),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(bs("browser.perm.title", "Permisos de «\(entry.name)»"), systemImage: "lock.shield")
                .font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    ForEach(bits, id: \.1) { Text($0.0).font(.caption).foregroundStyle(.secondary) }
                }
                ForEach(classes, id: \.1) { cls in
                    GridRow {
                        Text(cls.0)
                        ForEach(bits, id: \.1) { bit in
                            Toggle(isOn: binding(shift: cls.1, bit: bit.1)) { EmptyView() }
                                .labelsHidden()
                                .accessibilityLabel("\(cls.0) \(bit.0)")
                        }
                    }
                }
            }
            HStack {
                Text(bs("browser.perm.octal", "Octal")).foregroundStyle(.secondary)
                TextField("", text: $octalBox.value)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 60)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: octalBox.value) { _, new in
                        if let v = UInt16(new, radix: 8), v <= 0o777 { modeBox.value = v }
                    }
                Text(BrowserFormat.permissions(mode, kind: entry.kind))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(bs("browser.dialog.cancel", "Cancelar"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(bs("browser.perm.apply", "Aplicar")) { onConfirm(mode); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func binding(shift: UInt16, bit: UInt16) -> Binding<Bool> {
        Binding(
            get: { mode & (bit << shift) != 0 },
            set: { on in
                if on { modeBox.value |= bit << shift } else { modeBox.value &= ~(bit << shift) }
                octalBox.value = String(modeBox.value, radix: 8)
            })
    }
}
