#if DEBUG
import SwiftUI
import AppKit
import NimboCore

/// DEBUG-only visual QA: `NIMBO_SHOTS=<dir> Nimbo --demo` walks through the main states and writes PNGs of every
/// window in light and dark. Renders the app's own views, so it needs no screen-recording permission.
@MainActor
enum DebugSnapshots {
    static weak var model: WindowModel?
    static var services: AppServices?

    static func runIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["NIMBO_SHOTS"] else { return }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard let model else { return }
            @MainActor func texts(_ v: NSView, _ out: inout [String]) {
                if let t = v as? NSTextField, !t.stringValue.isEmpty { out.append(t.stringValue) }
                if let t = v as? NSTableView { out.append("[table rows=\(t.numberOfRows)]") }
                for c in v.subviews { texts(c, &out) }
            }
            var found: [String] = []
            if let root = NSApp.windows.first?.contentView?.superview { texts(root, &found) }
            try? found.joined(separator: "\n").write(to: dir.appending(path: "texts.txt"), atomically: true, encoding: .utf8)
            @MainActor func table(_ v: NSView) -> NSView? {
                if v is NSTableView { return v }
                for c in v.subviews { if let t = table(c) { return t } }
                return nil
            }
            if let t = NSApp.windows.first?.contentView.flatMap(table),
               let rep = t.bitmapImageRepForCachingDisplay(in: t.bounds) {
                t.cacheDisplay(in: t.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appending(path: "sidebar-table.png"))
            }
            await shoot("1-empty", dir)
            model.selection = SidebarID(section: .favorites, siteID: model.services.sites.first { $0.isFavorite }!.id)
            await shoot("2-card", dir)
            model.showQuickConnect = true
            await shoot("3-quick", dir)
            model.showQuickConnect = false
            if let s = model.selectedSite { model.edit(s) }
            await shoot("4-editor", dir)
            model.sheet = nil
            try? await Task.sleep(for: .seconds(0.5))
            if let s = model.selectedSite { model.connect(s) }
            try? await Task.sleep(for: .seconds(2))
            await shoot("5-connected", dir)
            model.disconnect()
            model.searchText = ""
            if let s = model.services.sites.first(where: { $0.host == "ftp.example.org" }) {
                model.connect(s, password: "x")
            }
            try? await Task.sleep(for: .seconds(2))
            await shoot("6-failed", dir)
            model.disconnect()
            NSApp.terminate(nil)
        }
    }

    private static func shoot(_ name: String, _ dir: URL) async {
        for (label, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            try? await Task.sleep(for: .seconds(0.7))
            for (n, window) in NSApp.windows.enumerated() where window.isVisible && window.contentView != nil {
                guard let view = window.contentView?.superview ?? window.contentView else { continue }
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: rep)
                if let data = rep.representation(using: .png, properties: [:]) {
                    try? data.write(to: dir.appending(path: "\(name)-\(label)-w\(n).png"))
                }
            }
        }
    }
}
#endif
