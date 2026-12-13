import SwiftUI
import NimboCore

/// Detail area while a connection exists: local pane | remote pane on top, collapsible queue panel below.
struct ConnectedWorkspaceView: View {
    let session: ConnectionSession
    @Environment(WorkspaceActions.self) private var actions: WorkspaceActions?
    @AppStorage(SettingsKeys.showQueue) private var showQueue = true
    @AppStorage("workspace.queueHeight") private var storedHeight = 250.0
    @StateObject private var dragBox = Box<Double?>(nil)

    var body: some View {
        Group {
            switch session.status {
            case .connected: workspace
            case .connecting, .disconnected: connecting
            case .failed(let message): failed(message)
            }
        }
        .conflictSheet()
        .onAppear { registerActions() }
        .onDisappear { actions?.clear() }
        .onChange(of: session.local.selection) { _, _ in registerActions() }
        .onChange(of: session.remote.selection) { _, _ in registerActions() }
        .onChange(of: session.status) { _, _ in registerActions() }
        .onChange(of: session.queueModel.completionCount(siteID: session.site.id, direction: .upload)) { _, _ in
            refreshSoon(session.remote)
        }
        .onChange(of: session.queueModel.completionCount(siteID: session.site.id, direction: .download)) { _, _ in
            refreshSoon(session.local)
        }
    }

    // MARK: States

    private var connecting: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text(bs("browser.connecting", "Conectando con \(session.site.name.isEmpty ? session.site.host : session.site.name)…"))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func failed(_ message: String) -> some View {
        ContentUnavailableView {
            Label(bs("browser.failed.title", "No se pudo conectar"), systemImage: "bolt.horizontal.circle")
        } description: {
            Text(message)
        } actions: {
            Button(bs("browser.retry", "Reintentar")) { Task { await session.reconnect() } }
                .buttonStyle(.borderedProminent)
        }
    }

    // MARK: Workspace

    private var workspace: some View {
        GeometryReader { geo in
            let maxQueue = max(140, geo.size.height - 220)
            let height = min(maxQueue, max(120, dragBox.value ?? storedHeight))
            VStack(spacing: 0) {
                HSplitView {
                    FilePaneView(model: session.local, session: session).frame(minWidth: 320)
                    FilePaneView(model: session.remote, session: session).frame(minWidth: 320)
                }
                .frame(maxHeight: .infinity)
                if showQueue {
                    resizeHandle(current: height, maxHeight: maxQueue)
                    QueuePanelView(model: session.queueModel)
                        .frame(height: height)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: showQueue)
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func resizeHandle(current: Double, maxHeight: Double) -> some View {
        Rectangle()
            .fill(Color(nsColor: .windowBackgroundColor))
            .frame(height: 7)
            .overlay(alignment: .center) { Divider() }
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        dragBox.value = min(maxHeight, max(120, current - value.translation.height))
                    }
                    .onEnded { _ in
                        if let v = dragBox.value { storedHeight = v }
                        dragBox.value = nil
                    }
            )
            .accessibilityHidden(true)
    }

    // MARK: Toolbar bridge

    private func registerActions() {
        guard let actions else { return }
        guard session.isConnected else { actions.clear(); return }
        actions.refresh = { [session] in session.refreshAll() }
        actions.newFolder = { [session] in session.newFolderInFocusedPane() }
        actions.upload = session.canUpload ? { [session] in session.uploadSelection() } : nil
        actions.download = session.canDownload ? { [session] in session.downloadSelection() } : nil
    }

    private func refreshSoon(_ model: BrowserModel) {
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            model.refresh()
        }
    }
}
