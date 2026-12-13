import SwiftUI
import Observation

/// Bridge between the window toolbar / menu commands (W5) and the connected workspace (W6).
///
/// One instance per window, injected with `.environment(actions)` into the detail area. W6's
/// `ConnectedWorkspaceView` reads it with `@Environment(WorkspaceActions.self)` and registers the handlers it
/// supports (typically in `.onAppear`, clearing them in `.onDisappear`). A toolbar button is enabled only while its
/// handler is non-nil. The queue panel visibility is the `@AppStorage(SettingsKeys.showQueue)` Bool, shared with W6.
@MainActor @Observable
final class WorkspaceActions {
    var refresh: (() -> Void)?
    var newFolder: (() -> Void)?
    var upload: (() -> Void)?
    var download: (() -> Void)?

    func clear() {
        refresh = nil
        newFolder = nil
        upload = nil
        download = nil
    }
}
