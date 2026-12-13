import SwiftUI
import AppKit

struct NimboCommands: Commands {
    @FocusedValue(\.windowModel) private var model
    @AppStorage(SettingsKeys.showQueue) private var showQueue = true

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(appL("cmd.newSite", "Nuevo sitio…")) { model?.newSite() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(model == nil)
            Button(appL("cmd.import", "Importar sitios de FileZilla…")) { model?.showImporter = true }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(model == nil)
            Button(appL("cmd.quickConnect", "Conexión rápida…")) { model?.showQuickConnect = true }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(model == nil)
            Button(appL("cmd.newTab", "Nueva pestaña")) {
                NSApp.sendAction(#selector(NSResponder.newWindowForTab(_:)), to: nil, from: nil)
            }
            .keyboardShortcut("t", modifiers: .command)
            Divider()
            Button(appL("cmd.connect", "Conectar")) { model?.connectSelected() }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(model?.selectedSite == nil || model?.session != nil)
            Button(appL("cmd.disconnect", "Desconectar")) { model?.disconnect() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(model?.session == nil)
        }
        CommandGroup(after: .toolbar) {
            Button(appL("cmd.refresh", "Actualizar")) { model?.actions.refresh?() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model?.actions.refresh == nil)
            Button(showQueue ? appL("cmd.queue.hide", "Ocultar cola de transferencias") : appL("cmd.queue.show", "Mostrar cola de transferencias")) {
                showQueue.toggle()
            }
            .keyboardShortcut("q", modifiers: [.command, .option])
            .disabled(model?.isConnected != true)
        }
    }
}
