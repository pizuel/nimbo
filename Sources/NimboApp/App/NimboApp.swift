import SwiftUI
import AppKit
import NimboCore

@main
struct NimboApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// One container for the whole process (a `let` in the App struct could be re-created on struct re-init).
    private static let sharedServices = AppServices(demo: ProcessInfo.processInfo.arguments.contains("--demo"))
    private var services: AppServices { Self.sharedServices }

    var body: some Scene {
        WindowGroup(id: "main") {
            RootView()
                .environment(services)
        }
        .defaultSize(width: 1280, height: 800)
        .commands { NimboCommands() }

        Settings {
            SettingsView()
                .environment(services)
        }
    }
}

/// Under `swift run` the process has no bundle: force a regular activation policy so the window shows up.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        #if DEBUG
        DebugSnapshots.runIfRequested()
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
